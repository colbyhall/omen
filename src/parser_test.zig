const std = @import("std");
const parser = @import("parser.zig");
const dump = @import("dump.zig");

fn expectTree(source: []const u8, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostic: parser.Diagnostic = undefined;
    const tree = parser.parse(arena.allocator(), source, 0, &diagnostic) catch |e| {
        if (e == error.ParseFailed) std.debug.print("{s}\n", .{diagnostic.message});
        return e;
    };
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try dump.file(&out.writer, tree);
    try std.testing.expectEqualStrings(expected, std.mem.trimEnd(u8, out.written(), "\n"));
}

/// Parses `source` as the value of a declaration.
fn expectExpr(comptime source: []const u8, comptime expected: []const u8) !void {
    try expectTree("const x = " ++ source ++ ";", "(const x = " ++ expected ++ ")");
}

/// Parses `source` as the body of a function.
fn expectBody(comptime source: []const u8, comptime expected: []const u8) !void {
    try expectExpr("fn() void {" ++ source ++ "}", "(fn () void (block\n" ++ expected ++ "))");
}

/// `at` is the text that the error should point to.
fn expectError(source: []const u8, at: []const u8, message: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostic: parser.Diagnostic = undefined;
    try std.testing.expectError(error.ParseFailed, parser.parse(arena.allocator(), source, 0, &diagnostic));
    try std.testing.expectEqualStrings(message, diagnostic.message);
    try std.testing.expectEqualStrings(at, source[diagnostic.span.start..diagnostic.span.end]);
}

test "the sample program parses" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostic: parser.Diagnostic = undefined;
    const tree = try parser.parse(arena.allocator(), @embedFile("calc.omen"), 0, &diagnostic);
    try std.testing.expect(tree.members.len > 0);
}

test "every prefix of the sample either parses or gives an error" {
    const source = @embedFile("calc.omen");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (0..source.len) |end| {
        _ = arena.reset(.retain_capacity);
        var diagnostic: parser.Diagnostic = undefined;
        _ = parser.parse(arena.allocator(), source[0..end], 0, &diagnostic) catch |e| {
            try std.testing.expectEqual(error.ParseFailed, e);
            try std.testing.expect(diagnostic.span.start <= diagnostic.span.end);
            try std.testing.expect(diagnostic.span.end <= end);
        };
    }
}

test "precedence" {
    try expectExpr("1 + 2 * 3 - 4", "(- (+ 1 (* 2 3)) 4)");
    try expectExpr("a || b && c == d | e", "(|| a (&& b (== c (| d e))))");
    try expectExpr("(1 + 2) * -x.y", "(* (+ 1 2) (- (field x y)))");
    try expectExpr("a +% b +| c", "(+| (+% a b) c)");
}

test "types are expressions" {
    try expectExpr("?*const []u8", "?*const []u8");
    try expectExpr("[4]List(u8)", "[4](call List u8)");
    try expectExpr("fn(i32, *T) bool", "(fn (i32, *T) bool)");
    try expectExpr("enum(u8) { a = 1, b }", "(enum(u8)\n  (field a = 1)\n  (field b))");
}

test "literals" {
    try expectExpr("Point.{ .x = 1, .y = .a }", "(literal Point .x=1 .y=.a)");
    try expectExpr(".{ .a == .b, 2 }", "(literal (== .a .b) 2)");
    try expectExpr("info.@\"struct\"", "(field info struct)");
}

test "a brace after a condition starts the body" {
    try expectExpr("if p == q { 1 } else { 2 }",
        \\(if (== p q) (block
        \\  (value 1)) else (block
        \\  (value 2)))
    );
}

test "block values" {
    try expectExpr("{ f(); 1 }", "(block\n  (call f)\n  (value 1))");
    try expectExpr("{ f(); 1; }", "(block\n  (call f)\n  1)");
    try expectExpr("{ if a { b(); } }", "(block\n  (if a (block\n    (call b))))");
}

test "statements that end in a brace need no semicolon" {
    try expectBody("if a { } -b;", "  (if a (block))\n  (- b)");
    try expectBody("switch a { _ => b } c();", "  (switch a\n    (_ => b))\n  (call c)");
}

test "patterns" {
    try expectBody("switch x { u32 | T => a, .b(c) => c, .d(*e) => e, .f(.g(_)) => 1, 0..=9 => 2 }",
        \\  (switch x
        \\    (== u32 | == T => a)
        \\    (.b(new c) => c)
        \\    (.d(new *e) => e)
        \\    (.f(.g(_)) => 1)
        \\    (0..=9 => 2))
    );
}

test "try, defer and else" {
    try expectBody("const a = try(.ok) b.c();", "  (const a = (try .ok (call (field b c))))");
    try expectBody("defer a.close(); defer(.x | .y(_)) b();", "  (defer (call (field a close)))\n  (defer on .x | .y(_) (call b))");
    try expectBody("const .ok(a) = b() else .err(e) { return e; };",
        \\  (const .ok(new a) = (call b) else .err(new e) (block
        \\    (return e)))
    );
}

test "an arm can be an assignment" {
    const same = "  (switch x\n    (== 1 => (block\n      (= y 2)))\n    (_ => (block\n      (+= (field y z) 3))))";
    try expectBody("switch x { 1 => y = 2, _ => y.z += 3 }", same);
    try expectBody("switch x { 1 => { y = 2; }, _ => { y.z += 3; } }", same);
    try expectError("const f = fn() void { switch x { 1 => y = 2; } };", "", "expected ','");
}

test "defer can take an assignment" {
    try expectBody("defer a.b -= 1;", "  (defer (block\n    (-= (field a b) 1)))");
    try expectBody("defer { a.b -= 1; }", "  (defer (block\n    (-= (field a b) 1)))");
    try expectBody("defer(.err) a = b;", "  (defer on .err (block\n    (= a b)))");
}

test "loops and labels" {
    try expectBody("for *a, i in b, 0.. { }", "  (for *a, i in b, 0.. (block))");
    try expectBody("while const .some(a) = b.next() { }", "  (while (const .some(new a) = (call (field b next))) (block))");
    try expectBody("s: switch a { .b => { continue :s .c; }, _ => {} }",
        \\  (switch :s a
        \\    (.b => (block
        \\      (continue :s .c)))
        \\    (_ => (block)))
    );
    try expectBody("comptime for f in fields { }", "  (comptime (for f in fields (block)))");
}

test "an arm can be a bare return, break or continue" {
    const tree =
        \\  (switch a
        \\    (.b => (block
        \\      (return)))
        \\    (.c => (block
        \\      (break :d e)))
        \\    (_ => (block
        \\      (continue))))
    ;
    try expectBody("switch a { .b => return, .c => break :d e, _ => continue }", tree);
    try expectBody("switch a { .b => { return; }, .c => { break :d e; }, _ => { continue; } }", tree);
}

test "errors" {
    try expectError("const a = 1", "", "expected ';'");
    try expectError("const a = 1 $ 2;", "$", "unexpected character");
    try expectError("const a = \"b;", "\"b;", "string is not closed");
    try expectError("const a = b == c == d;", "==", "expected '&&' or '||', since comparisons can't be chained, found '=='");
    try expectError("const a = [_]u8.{ 1 };", "u8.{ 1 }", "put the type on the name instead, as in 'const x: [_]u8 = .{ 1, 2 };'");
    try expectError("const a = .{ 1, .b = 2 };", ".b = 2", "a literal can't mix named and unnamed values");
    try expectError("const a = fn() { };", "{", "expected a return type, such as 'void', found '{'");
    try expectError("const a = fn() -> b { };", "->", "expected a return type without an arrow, found '->'");
    try expectError("const a = fn(b) c { };", "b", "this parameter needs a name, as in 'x: T'");
    try expectError("const a = fn() b { c };", "c", "a function body needs 'return' to produce a value");
    try expectError("const a = { if const b = c { } };", "b", "expected a pattern such as '.some(x)', found 'b'");
    try expectError("const a = { const .b(c) = d; };", ";", "expected 'else', since the pattern might not match, found ';'");
    try expectError("const a = try b;", "b", "expected the variant to unwrap, as in 'try(.ok)', found 'b'");
    try expectError("const a = fn() b { defer return; };", "return", "expected an expression, found 'return'");
    try expectError("const a = fn() b { defer const c = 1; };", "const", "expected an expression, found 'const'");
    try expectError("const a = fn() b { defer c = 1 };", "", "expected ';'");
    try expectError("const a = return b;", "return", "expected an expression, found 'return'");
    try expectError("const a = { for b, c in d { } };", "d", "this loop has 2 name(s) but 1 input(s)");
    try expectError("a,", "a", "field 'a' needs a type");
    try expectError("const a = enum { b: u8 };", "b: u8", "enum field 'b' can't have a type");
    try expectError("const a = { b: if c { } };", "if", "expected a block, loop or 'switch' after a label, found 'if'");
}

test "a function type leaves the block after it alone" {
    try expectExpr("fn() fn(i32) bool { return f; }", "(fn () (fn (i32) bool) (block\n  (return f)))");
    try expectBody("if t == fn() void { a(); }", "  (if (== t (fn () void)) (block\n    (call a)))");
    try expectBody("if t == (fn() void { }) { a(); }", "  (if (== t (fn () void (block))) (block\n    (call a)))");
    try expectBody("if f(fn() void { }) { a(); }", "  (if (call f (fn () void (block))) (block\n    (call a)))");
}

test "extern functions" {
    try expectExpr("extern fn(i32) bool", "(extern (fn (i32) bool))");
    try expectExpr("extern(\"b\") fn(x: *void) void", "(extern \"b\" (fn (x: *void) void))");
    try expectError("const a = extern i32;", "i32", "expected 'fn' after 'extern', found 'i32'");
    try expectError("const a = extern fn() void { };", "{", "expected no body, since that is in C, found '{'");
}

test "test blocks" {
    try expectTree("test \"adds\" { a(); }", "(test \"adds\" (block\n  (call a)))");
    try expectTree("const test = 1;", "(const test = 1)");
    try expectError("test { }", "test", "a test needs a name, as in 'test \"adds numbers\" { ... }'");
    try expectError("const S = struct { test \"a\" { } };", "test", "a 'test' can't be inside a type; put it next to the functions of the file");
}

test "strings next to each other" {
    try expectExpr("\"a\" // first\n  \"b\"", "(string \"a\" \"b\")");
    try expectExpr("f(\"a\" \"b\", \"c\")", "(call f (string \"a\" \"b\") \"c\")");
    try expectExpr("\"a\" \"b\".len", "(field (string \"a\" \"b\") len)");
    try expectError("const a = \"a\" \"b;", "\"b;", "string is not closed");
}
