const std = @import("std");
const parser = @import("parser.zig");
const compileToC = @import("main.zig").compileToC;

/// Each error is the text it should point to, then its message.
fn expectErrors(source: []const u8, expected: []const [2][]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(parser.Diagnostic) = .empty;
    try std.testing.expectEqual(null, try compileToC(arena.allocator(), "test.lang", source, &diagnostics));
    for (diagnostics.items, 0..) |diagnostic, i| {
        if (i >= expected.len) {
            std.debug.print("unexpected error: {s}\n", .{diagnostic.message});
            return error.TestUnexpectedResult;
        }
        try std.testing.expectEqualStrings(expected[i][1], diagnostic.message);
        try std.testing.expectEqualStrings(expected[i][0], source[diagnostic.span.start..diagnostic.span.end]);
    }
    try std.testing.expectEqual(expected.len, diagnostics.items.len);
}

/// Checks `body` as the body of a function that takes some variables.
fn expectBodyError(comptime body: []const u8, at: []const u8, message: []const u8) !void {
    try expectErrors("const main = fn() void { }; const f = fn(a: i32, b: u8, c: bool, d: f64) i32 { " ++ body ++ " };", &.{.{ at, message }});
}

/// Checks `body` with a few types to use.
fn expectDataError(comptime body: []const u8, at: []const u8, message: []const u8) !void {
    try expectErrors(
        \\const P = struct {
        \\    x: i32,
        \\    y: i32 = 2,
        \\    const get = fn(self: P) i32 { return self.x; };
        \\    const set = fn(self: *P) void { self.x = 1; };
        \\    const free = fn() void { };
        \\};
        \\const E = enum { a, b, c };
        \\const U = union(enum) { n: i32, e: E, p: P, none };
        \\const f = fn(p: P, e: E, u: U, i: usize, o: ?i32) void {
        \\
    ++ body ++ " }; const main = fn() void { };", &.{.{ at, message }});
}

fn expectOk(source: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(parser.Diagnostic) = .empty;
    const result = try compileToC(arena.allocator(), "test.lang", source, &diagnostics);
    for (diagnostics.items) |diagnostic| std.debug.print("{s}\n", .{diagnostic.message});
    try std.testing.expect(result != null);
}

test "names" {
    try expectBodyError("return x;", "x", "unknown name 'x'");
    try expectBodyError("a = 1; return a;", "a", "'a' can't be changed; only a 'var' can");
    try expectBodyError("const a = 1; const a = 2; return a;", "const a = 2;", "'a' is already declared here");
    try expectBodyError("const i32 = 1; return a;", "const i32 = 1;", "'i32' is the name of a built-in type");
    try expectBodyError("var x: i32 = 1; const g = fn() i32 { return x; }; return g();", "x", "'x' belongs to the function around this one; functions don't capture");
}

test "types" {
    try expectBodyError("return c;", "c", "expected i32, found bool");
    try expectBodyError("return d;", "d", "expected i32, found f64; use '@cast(i32, ...)' to convert it");
    try expectBodyError("const x: u32 = 1; var y = x; return a + y;", "a + y", "i32 and u32 don't mix; convert one with '@cast'");
    try expectBodyError("return a + c;", "c", "expected a number, found bool");
    try expectBodyError("if a { } return 1;", "a", "expected bool, found i32");
    try expectBodyError("return 1.5;", "1.5", "expected i32, found a decimal number; use '@cast(i32, ...)' to convert it");
    try expectBodyError("const x: a = 1; return x;", "a", "expected a type, found i32");
    try expectBodyError("return -b;", "-b", "u8 can't be negative; use a signed type");
    try expectBodyError("return d & 1.0;", "d & 1.0", "this operator only works on whole numbers, not f64");
}

test "constants" {
    try expectBodyError("const x: u8 = 256; return x;", "256", "256 doesn't fit in u8");
    try expectBodyError("const x: u8 = 200; return x + 100;", "x + 100", "300 doesn't fit in u8");
    try expectBodyError("return a / 0;", "0", "division by zero");
    try expectBodyError("return @cast(u8, -1);", "@cast(u8, -1)", "-1 doesn't fit in u8");
    try expectBodyError("return b << 8;", "8", "can't shift u8 by 8 bits");
    try expectBodyError("return 1 << a;", "1", "this number needs a type, as in '@cast(u32, 1)'");
}

test "literals need a type once they depend on something" {
    try expectBodyError("var x = 1; return x;", "1", "'x' needs a type, as in 'var x: i32 = ...'");
    try expectBodyError("const x = if c { 1 } else { 2 }; return x;", "if c { 1 } else { 2 }", "'x' needs a type, as in 'const x: i32 = ...'");
    try expectOk("const main = fn() void { }; const f = fn(c: bool) i32 { const x: u8 = if c { 1 } else { 2 }; return x + if c { 1 } else { 2 }; };");
}

test "every path returns" {
    try expectBodyError("if c { return 1; }", "}", "'f' can reach its end without returning i32");
    try expectBodyError("while true { if c { break; } }", "}", "'f' can reach its end without returning i32");
    try expectOk("const main = fn() void { }; const f = fn(c: bool) i32 { if c { return 1; } else { return 2; } };");
    try expectOk("const main = fn() void { }; const f = fn() i32 { while true { } };");
    try expectBodyError("return;", "return;", "'f' has to return i32");
}

test "a value after leaving is checked but never used" {
    try expectOk("const main = fn() void { if true { return; 1 } };");
    try expectOk("const main = fn() void { const x: i32 = b: { break :b 1; 2 }; @print(x); };");
    try expectBodyError("if c { return 1; x } return a;", "x", "unknown name 'x'");
}

test "statements" {
    try expectBodyError("a + 1; return a;", "a + 1", "this value isn't used; assign it to '_' to ignore it");
    try expectBodyError("break; return a;", "break;", "'break' only works inside a loop");
    try expectBodyError("while c { break :x; } return a;", "break :x;", "nothing around this is labeled 'x'");
    try expectBodyError("while c { break 1; } return a;", "1", "a loop has no value, so 'break' can't give it one");
    try expectBodyError("const x: i32 = x: { if c { break :x; } 1 }; return x;", "break :x;", "this 'break' needs a value of type i32");
    try expectBodyError("return f(1);", "f(1)", "'f' takes 4 argument(s), found 1");
    try expectBodyError("return a();", "a", "expected a function to call, found i32");
}

test "outside functions" {
    try expectErrors("const a = 1;", &.{.{ "", "the program needs a 'main' function" }});
    try expectErrors("const main = fn(a: i32) void { };", &.{.{ "const main = fn(a: i32) void { };", "'main' must be 'fn() void'" }});
    try expectErrors("const main = fn() void { }; const a = b; const b = a;", &.{.{ "a", "the value of 'a' depends on itself" }});
    try expectErrors(
        "const main = fn() void { }; const f = fn() i32 { return 1; }; const a = f();",
        &.{.{ "f()", "the value of 'a' has to be known while compiling, and calls can't run then yet" }},
    );
}

test "mistakes in separate functions are all reported" {
    try expectErrors(
        "const main = fn() void { x(); }; const f = fn() void { y(); }; const g = fn() z { };",
        &.{ .{ "x", "unknown name 'x'" }, .{ "y", "unknown name 'y'" }, .{ "z", "unknown name 'z'" } },
    );
}

test "later slices say so" {
    try expectBodyError("defer f(); return a;", "defer f();", "'defer' is not supported by the compiler yet");
    try expectErrors("const main = fn() void { }; const U = union { a: i32 };", &.{.{ "union { a: i32 }", "unions without '(enum)' are not supported by the compiler yet" }});
    try expectErrors("const main = fn() void { }; const f = fn(x: anytype) void { };", &.{.{ "anytype", "'anytype' is not supported by the compiler yet" }});
}

test "structs" {
    try expectDataError("_ = P.{ .y = 1 };", "P.{ .y = 1 }", "the field 'x' is missing");
    try expectDataError("_ = P.{ .x = 1, .z = 1 };", "1", "P has no field 'z'");
    try expectDataError("_ = P.{ .x = 1, .x = 2 };", "2", "'x' is given twice");
    try expectDataError("_ = P.{ 1, 2 };", "1", "the fields of P need names, as in '.x = 1'");
    try expectDataError("_ = p.q;", "p.q", "P has no field 'q'");
    try expectDataError("_ = p == p;", "p == p", "P can't be compared like this");
    try expectDataError("p.x = 2;", "p.x", "this can't be changed, because it is 'const'");
    try expectDataError("p.set();", "p", "'set' changes this, so it has to be a 'var'");
    try expectDataError("p.free();", "p.free()", "'free' doesn't take a P first, so it can't be called on one");
    try expectDataError("_ = p.get;", "p.get", "'get' belongs to the type, so call it or use 'P.get'");
    try expectDataError("const x = .{ 1, 2 };", ".{ 1, 2 }", "the type of this literal isn't known here");
}

test "declaring types" {
    const main = "const main = fn() void { }; ";
    try expectErrors(main ++ "const A = struct { b: B }; const B = struct { a: [2]A };", &.{.{ "struct { a: [2]A }", "'B' contains itself; use a pointer" }});
    try expectErrors(main ++ "const A = struct { a: ?A };", &.{.{ "struct { a: ?A }", "'A' contains itself; use a pointer" }});
    try expectOk(main ++ "const A = struct { a: ?*A, b: []B }; const B = struct { a: A };");
    try expectErrors(main ++ "const A = struct { x: i32 = A.{}.x };", &.{.{ "A.{}", "the fields of 'A' depend on themselves" }});
    try expectErrors(main ++ "const A = struct { x: i32, x: u8 };", &.{.{ "x: u8", "there is already a field named 'x'" }});
    try expectErrors(main ++ "const A = struct { x: i32, const x = 1; };", &.{.{ "x: i32", "'x' is both a field and a declaration" }});
    try expectErrors(main ++ "const A = enum { a = 1, b = 0, c };", &.{.{ "c", "'a' and 'c' are both 1" }});
    try expectErrors(main ++ "const A = enum(u8) { a = 256 };", &.{.{ "enum(u8) { a = 256 }", "256 doesn't fit in u8" }});
}

test "unions and enums" {
    try expectDataError("const x = .a;", ".a", "the type of '.a' isn't known here");
    try expectDataError("_ = E.z;", "E.z", "E has nothing named 'z'");
    try expectDataError("_ = e == .z;", ".z", "E has no variant '.z'");
    try expectDataError("_ = U.n;", "U.n", "'.n' needs a value of type i32");
    try expectDataError("_ = U.none(1);", "U.none(1)", "'.none' doesn't take a value");
    try expectDataError("_ = u.n;", "u.n", "use 'switch' or 'if const' to get at '.n'");
    try expectDataError("_ = u == .none;", "u == .none", "U can't be compared like this; use 'switch' or 'if const'");
    try expectDataError("const x: ?i32 = 5;", "5", "expected ?i32, found a whole number");
    try expectDataError("_ = o + 1;", "o", "expected a number, found ?i32");
}

test "arrays, slices and pointers" {
    try expectDataError("const a: [3]i32 = .{ 1, 2 };", ".{ 1, 2 }", "[3]i32 needs 3 item(s), found 2");
    try expectDataError("const a: [_]i32 = .{ 1, 2 }; _ = a[2];", "2", "there is no item 2, since the length is 2");
    try expectDataError("const a: [_]i32 = .{ 1, 2 }; for *x in a { x.* = 1; }", "x.*", "this can't be changed, because it is 'const'");
    try expectDataError("const a: []const i32 = .{ 1, 2 };", ".{ 1, 2 }", "a slice points to its items, so write '&.{ ... }'");
    try expectDataError("const a: []i32 = &.{ 1, 2 };", "&.{ 1, 2 }", "expected []i32, found *const [2]i32");
    try expectDataError("const s: []u8 = \"abc\";", "\"abc\"", "expected []u8, found []const u8");
    try expectDataError("_ = \"abc\"[1..9];", "\"abc\"[1..9]", "1..9 is outside a length of 3");
    try expectDataError("const x: i32 = 1; const q: *i32 = &x;", "&x", "expected *i32, found *const i32");
    try expectDataError("for n in 0.. { }", "for n in 0.. { }", "this loop has no end; give one of its ranges an end");
}

test "switch handles everything once" {
    try expectDataError("switch e { .a => {}, .b => {} }", "e", "this 'switch' doesn't handle '.c'");
    try expectDataError("switch e { .a | .b => {}, .c => {}, _ => {} }", "_", "this can never match, since the arms above handle it");
    try expectDataError("switch u { .n => {}, .e(.a) => {}, .p => {}, .none => {} }", "u", "this 'switch' doesn't handle '.e(.b)'");
    try expectDataError("switch @cast(u8, i) { 0..=9 => {}, 11..=255 => {} }", "@cast(u8, i)", "this 'switch' doesn't handle '10'");
    try expectDataError("switch @cast(u8, i) { 0..=9 => {}, 3..=8 => {}, _ => {} }", "3..=8", "this can never match, since the arms above handle it");
    try expectDataError("switch u { .n(x) | .n(3) => {}, _ => {} }", "x", "names can't be used inside 'a | b' yet");
    try expectDataError("s: switch e { .a => { continue :s; }, _ => {} }", "continue :s;", "this 'continue' needs the next value to switch on");
    try expectOk("const main = fn() void { }; const f = fn(b: bool, n: u8) i32 { switch b { true => return 1, false => switch n { 0..=99 => return 2, 100..=255 => return 3 } } };");
}
