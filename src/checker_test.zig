const std = @import("std");
const parser = @import("parser.zig");
const Files = @import("files.zig").Files;
const Target = @import("target.zig").Target;

/// What `@import` finds besides the program itself.
const other_files = std.StaticStringMap([]const u8).initComptime(.{
    .{ "dir/a.lang", "pub const one = 1; const hidden = 2; pub const b = @import(\"../b.lang\"); pub const P = struct { x: i32, const secret = fn() void { }; };" },
    .{ "b.lang", "pub const a = @import(\"dir/a.lang\"); pub const two = a.one + 1;" },
    .{ "broken.lang", "const x = ;" },
    .{ "wrong.lang", "pub const fine = 1; const x: i32 = true;" },
});

fn readOther(_: *const anyopaque, _: std.mem.Allocator, path: []const u8) ?[]const u8 {
    return other_files.get(path);
}

fn compileToC(
    arena: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    diagnostics: *std.ArrayList(parser.Diagnostic),
) !?[]const u8 {
    var files: Files = .{ .arena = arena, .context = undefined, .read_program = readOther };
    _ = try files.add(path, source);
    const generated = try @import("main.zig").compileToC(arena, &files, diagnostics) orelse return null;
    return generated.code;
}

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
    try expectBodyError("const E = enum { x, y }; return @cast(i32, @cast(E, 2));", "@cast(E, 2)", "no variant of E has the number 2");
    try expectBodyError("const E = enum { x = 300 }; return @cast(u8, E.x);", "@cast(u8, E.x)", "300 doesn't fit in u8");
    try expectBodyError("const E = enum { x }; return @cast(E, d);", "@cast(E, d)", "an enum converts to and from whole numbers, not from f64 to E");
    try expectBodyError("const E = enum { x }; return @cast(f32, E.x);", "@cast(f32, E.x)", "an enum converts to and from whole numbers, not from E to f32");
    try expectBodyError("const x = @splat(0);", "@splat(0)", "'@splat' needs to know what it fills, as in 'const a: [4]u8 = @splat(0)'");
    try expectBodyError("const x: []const u8 = @splat(0);", "@splat(0)", "'@splat' fills an array, but this should be []const u8");
    try expectBodyError("const x: [4]u8 = @splat(300);", "300", "300 doesn't fit in u8");
    try expectBodyError("const x = comptime { var y: [9000000]u8 = @splat(0); y[0] };", "@splat(0)", "this array is too large to change while compiling");
    try expectBodyError("var x: i32 = 1; return switch a { 1 => x = 2, _ => 3 };", "x = 2", "expected i32, but this has no value");
    try expectBodyError("return @cast(u8, -1);", "@cast(u8, -1)", "-1 doesn't fit in u8");
    try expectBodyError("const x: u128 = -1;", "-1", "-1 doesn't fit in u128");
    try expectBodyError("const x: i128 = 1 << 127;", "1 << 127", "170141183460469231731687303715884105728 doesn't fit in i128");
    try expectBodyError("const x: u128 = 340282366920938463463374607431768211456;", "340282366920938463463374607431768211456", "this number is too big");
    try expectBodyError("const x = 340282366920938463463374607431768211455 + 1;", "340282366920938463463374607431768211455 + 1", "this number is too big");
    try expectBodyError("return 1 << 128;", "128", "can't shift a whole number by 128 bits");
    try expectBodyError("return b << 8;", "8", "can't shift u8 by 8 bits");
    try expectBodyError("return 1 << a;", "1", "this number needs a type, as in '@cast(u32, 1)'");
}

test "literals need a type once they depend on something" {
    try expectBodyError("var x = 1; return x;", "1", "'x' needs a type, as in 'var x: i32 = ...'");
    try expectBodyError("const x = if c { 1 } else { 2 }; return x;", "if c { 1 } else { 2 }", "'x' needs a type, as in 'const x: i32 = ...'");
    try expectOk("const main = fn() void { }; const f = fn(c: bool) i32 { const x: u8 = if c { 1 } else { 2 }; return x + if c { 1 } else { 2 }; };");
}

test "numbers of different types" {
    const main = "const main = fn() void { }; ";
    try expectOk(main ++ "const f = fn(c: bool, a: i8, b: u8) i8 { return a << (if c { b } else { 1 }); };");
    try expectOk(main ++ "const f = fn(c: bool, a: i8, b: u8) i8 { var x = a; x <<= if c { b } else { 1 }; return x; };");
    try expectOk(main ++ "const f = fn(c: bool, a: i32, b: i64) bool { return a == if c { b } else { 1 }; };");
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
}

test "mistakes in separate functions are all reported" {
    try expectErrors(
        "const main = fn() void { x(); }; const f = fn() void { y(); }; const g = fn() z { };",
        &.{ .{ "x", "unknown name 'x'" }, .{ "y", "unknown name 'y'" }, .{ "z", "unknown name 'z'" } },
    );
}

test "later slices say so" {
    try expectErrors("const main = fn() void { }; const U = union { a: i32 };", &.{.{ "union { a: i32 }", "unions without '(enum)' are not supported by the compiler yet" }});
    try expectBodyError("comptime var x: i32 = 1; return x;", "var x: i32 = 1;", "'comptime var' is not supported by the compiler yet");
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
    try expectDataError("const x = .{ .a = 1, .a = 2 };", "2", "'a' is given twice");
    try expectDataError("const x = .{ 1, 2 }; _ = x[2];", "2", "there is no item 2, since the length is 2");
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
    try expectErrors(main ++ "const A = enum { a = 340282366920938463463374607431768211455, b };", &.{.{ "b", "this number is too big" }});
    try expectErrors(main ++ "const A = enum(u8) { a = 256 };", &.{.{ "enum(u8) { a = 256 }", "256 doesn't fit in u8" }});
}

test "unions and enums" {
    try expectDataError("const x = .a;", ".a", "the type of '.a' isn't known here");
    try expectDataError("_ = E.z;", "E.z", "E has nothing named 'z'");
    try expectDataError("_ = e == .z;", ".z", "E has no variant '.z'");
    try expectDataError("_ = U.n;", "U.n", "'.n' needs a value of type i32");
    try expectDataError("_ = U.none(1);", "U.none(1)", "'.none' doesn't take a value");
    try expectDataError("_ = u.n;", "u.n", "use 'switch' or 'if const' to get at '.n'");
    const unions = "U can't be compared like this; use only the name of a variant, as in 'x == .n', or a pattern";
    try expectDataError("_ = u == u;", "u == u", unions);
    try expectDataError("_ = u == .n(3);", "u == .n(3)", unions);
    try expectDataError("_ = u == .x;", ".x", "U has no variant '.x'");
    try expectDataError("_ = .x != u;", ".x", "U has no variant '.x'");
    try expectDataError("_ = .none < u;", ".none < u", "U can't be compared like this");
    try expectDataError("_ = @tag(i);", "i", "'@tag' needs a union, found usize");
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

test "every part of a pattern needs the same name" {
    try expectDataError("switch u { .n(x) | .n(3) => {}, _ => {} }", ".n(3)", "every part of 'a | b' needs the same name, but this part doesn't have 'x'");
    try expectDataError("switch u { .n(x) | .n(y) => {}, _ => {} }", ".n(y)", "every part of 'a | b' needs the same name, but this part doesn't have 'x'");
    try expectDataError("switch u { .none | .n(x) => {}, _ => {} }", ".n(x)", "every part of 'a | b' needs the same name, but the first part doesn't have 'x'");
    try expectDataError("switch u { .n(x) | .e(x) => {}, _ => {} }", ".e(x)", "'x' is E here, but i32 in the first part of 'a | b'");
    try expectDataError("switch u { .n(3 | x) => {}, _ => {} }", "x", "every part of 'a | b' needs the same name, but the first part doesn't have 'x'");
}

test "switch handles everything once" {
    try expectDataError("switch e { .a => {}, .b => {} }", "e", "this 'switch' doesn't handle '.c'");
    try expectDataError("switch e { .a | .b => {}, .c => {}, _ => {} }", "_", "this can never match, since the arms above handle it");
    try expectDataError("switch u { .n => {}, .e(.a) => {}, .p => {}, .none => {} }", "u", "this 'switch' doesn't handle '.e(.b)'");
    try expectDataError("switch @cast(u8, i) { 0..=9 => {}, 11..=255 => {} }", "@cast(u8, i)", "this 'switch' doesn't handle '10'");
    try expectDataError("switch @cast(u8, i) { 0..=9 => {}, 3..=8 => {}, _ => {} }", "3..=8", "this can never match, since the arms above handle it");
    try expectDataError("s: switch e { .a => { continue :s; }, _ => {} }", "continue :s;", "this 'continue' needs the next value to switch on");
    try expectOk("const main = fn() void { }; const f = fn(b: bool, n: u8) i32 { switch b { true => return 1, false => switch n { 0..=99 => return 2, 100..=255 => return 3 } } };");
}

test "values that aren't known while compiling" {
    try expectBodyError("const x: [a]u8 = .{};", "a", "expected usize, found i32; use '@cast(usize, ...)' to convert it");
    try expectBodyError("const x = comptime a + 1; return x;", "a", "'a' isn't known while compiling");
    try expectBodyError("comptime { return 1; } return a;", "{ return 1; }", "this runs while compiling, so it can't leave the code around it");
    try expectBodyError("comptime @print(1); return a;", "@print(1)", "'@print' only works when the program runs");
    try expectErrors("var g: i32 = 4; const x = g; const main = fn() void { };", &.{.{ "g", "'g' is a 'var', so its value isn't known while compiling" }});
    try expectErrors(
        "const x: *i32 = { var n: i32 = 1; &n }; const main = fn() void { };",
        &.{.{ "{ var n: i32 = 1; &n }", "what this points to can't change after compiling, so it has to be '*const' instead of *i32" }},
    );
}

test "mistakes while running at compile time" {
    const main = "const main = fn() void { }; ";
    try expectErrors(main ++ "const x: u8 = { var a: u8 = 250; for _ in 0..9 { a += 1; } a };", &.{.{ "a += 1;", "256 doesn't fit in u8" }});
    try expectErrors(main ++ "const x = { var a: i32 = 0; 5 / a };", &.{.{ "a", "division by zero" }});
    try expectErrors(main ++ "const x = { while true { } };", &.{.{ "while true { }", "this takes too long to run while compiling" }});
    try expectErrors(main ++ "const f = fn(n: u32) u32 { return f(n); }; const x = f(1);", &.{.{ "f(n)", "this keeps calling itself while compiling" }});
    try expectErrors(main ++ "comptime { if 1 + 1 == 2 { @compileError(\"a\" ++ \"b\"); } }", &.{.{ "@compileError(\"a\" ++ \"b\")", "ab" }});
    try expectOk(main ++ "const f = fn(n: u32) u32 { if n == 0 { return 0; } return 1 + f(n - 1); }; const x = f(900);");
}

test "generic functions" {
    const main = "const main = fn() void { _ = f(1); }; ";
    try expectErrors("const main = fn() void { }; const f = fn(T: type) void { };", &.{.{ "type", "a parameter that takes a type has to be 'comptime'" }});
    try expectErrors(main ++ "const f = fn(comptime n: u32, x: u8) u32 { return n; };", &.{.{ "f(1)", "'f' takes 2 argument(s), found 1" }});
    try expectErrors(main ++ "const f = fn(comptime n: u32) u32 { return f(n + 1); };", &.{.{ "f(n + 1)", "this keeps calling itself while compiling" }});
    // Only checked for the arguments it is used with.
    try expectOk("const main = fn() void { }; const f = fn(x: anytype) void { x.missing(); };");
    // The same mistake is only reported once.
    try expectErrors(
        "const main = fn() void { f(1); f(true); }; const f = fn(x: anytype) void { nope(x); };",
        &.{.{ "nope", "unknown name 'nope'" }},
    );
    try expectErrors(
        "const main = fn() void { const L = fn(comptime T: type) type { return struct { x: T }; }; var a = L(u8).{ .x = 1 }; a = L(i8).{ .x = 1 }; };",
        &.{.{ "L(i8).{ .x = 1 }", "expected L(u8), found L(i8)" }},
    );
}

test "mistakes in generic code say where it was used" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source = "const f = fn(x: anytype) void { g(x); }; const g = fn(x: anytype) void { x.y(); }; const main = fn() void { f(true); };";
    var diagnostics: std.ArrayList(parser.Diagnostic) = .empty;
    try std.testing.expectEqual(null, try compileToC(arena.allocator(), "test.lang", source, &diagnostics));
    try std.testing.expectEqual(1, diagnostics.items.len);
    const trace = diagnostics.items[0].trace;
    try std.testing.expectEqual(2, trace.len);
    try std.testing.expectEqualStrings("g(x)", source[trace[0].start..trace[0].end]);
    try std.testing.expectEqualStrings("f(true)", source[trace[1].start..trace[1].end]);
}

test "types only exist while compiling" {
    try expectBodyError("const T = if c { i32 } else { u8 }; return a;", "if c { i32 } else { u8 }", "a variable can't hold a type, which only exists while compiling");
    try expectBodyError("switch i32 { i32 => {}, u8 => {} } return a;", "i32", "this 'switch' doesn't handle every type; add a '_' arm");
    try expectErrors(
        \\const P = struct { x: i32 };
        \\const main = fn() void {
        \\    if const .@"struct"(info) = @typeInfo(P) { for field in info.fields { @print(field.name); } }
        \\};
    , &.{.{ "info.fields", "these items only exist while compiling, so use 'comptime for'" }});
    try expectBodyError("comptime for x in \"ab\", \"abc\" { } return a;", "\"ab\", \"abc\"", "this loop has 1 name(s) but 2 input(s)");
}

test "defer" {
    try expectBodyError("defer { return 1; } return a;", "return 1;", "'return' can't leave a 'defer'");
    try expectBodyError("while true { defer { break; } } return a;", "break;", "'break' can't leave a 'defer'");
    try expectBodyError("x: while true { defer { continue :x; } } return a;", "continue :x;", "'continue' can't leave a 'defer'");
    try expectBodyError("defer a; return a;", "a", "this value isn't used; assign it to '_' to ignore it");
    try expectBodyError("defer(.none) { } return a;", ".none", "'.none' can't match i32");
    try expectOk("const main = fn() void { defer { while true { break; } const f = fn() i32 { return 1; }; _ = f(); } };");
    try expectErrors(
        "const main = fn() void { defer(.none) { } };",
        &.{.{ ".none", "'main' returns nothing, so there is nothing to match" }},
    );
    try expectErrors(
        "const main = fn() void { }; const x = { defer(.none) { } 5 };",
        &.{.{ ".none", "'defer' with a pattern only works inside a function" }},
    );
    // What it matches is a copy of what is returned.
    try expectErrors(
        "const main = fn() void { }; const f = fn() ?i32 { defer(.some(*p)) p.* = 1; return .none; };",
        &.{.{ "p.*", "this can't be changed, because it is 'const'" }},
    );
}

test "try" {
    const main = "const main = fn() void { }; const f = fn() ?i32 { return .some(1); }; ";
    try expectOk(main ++ "const g = fn() ?bool { return .some(try(.some) f() == 1); };");
    try expectErrors(main ++ "const g = fn() ?i32 { try(.some) f(); return .none; };", &.{.{ "try(.some) f()", "this value isn't used; assign it to '_' to ignore it" }});
    try expectErrors(main ++ "const g = fn() i32 { return try(.some) f(); };", &.{.{ "try(.some) f()", "'try' passes on '.none' by returning it, but 'g' returns i32" }});
    try expectErrors(main ++ "const g = fn() ?i32 { return .some(try(.some) 5); };", &.{.{ "5", "'try' needs a union, found a whole number" }});
    try expectErrors(main ++ "const g = fn() ?i32 { return .some(try(.ok) f()); };", &.{.{ ".ok", "?i32 has no variant '.ok'" }});
    try expectErrors(main ++ "const g = fn() ?i32 { defer { _ = try(.some) f(); } return .none; };", &.{.{ "try(.some) f()", "'try' can't leave a 'defer'" }});
    try expectErrors(main ++ "const x = try(.some) f();", &.{.{ "try(.some) f()", "'try' only works inside a function" }});

    const unions = main ++ "const A = union(enum) { ok: i32, err: u8 }; const B = union(enum) { ok: i32, err: i8 }; const a = fn() A { return .ok(1); }; ";
    try expectErrors(unions ++ "const g = fn() ?i32 { return .some(try(.ok) a()); };", &.{.{ "try(.ok) a()", "'try' can't pass on '.err', since ?i32 has no variant with that name" }});
    try expectErrors(unions ++ "const g = fn() B { return .ok(try(.ok) a()); };", &.{.{ "try(.ok) a()", "'try' can't pass on '.err': it holds u8, but in B it holds i8" }});
}

test "const with a pattern and else" {
    const data = "const main = fn() void { }; const U = union(enum) { n: i32, b: bool, none }; const One = union(enum) { a: i32 }; const f = fn(u: U, one: One) i32 { ";
    const Case = struct { []const u8, []const u8, []const u8 };
    const cases = [_]Case{
        .{ "const .n(x) = u else { }; return x;", "}", "this 'else' has to leave, for example with 'return'" },
        .{ "const .n(x) = u else { return x; }; return x;", "x", "unknown name 'x'" },
        .{ "const .n(x) = u else .none { return 0; }; return x;", ".none", "this 'else' doesn't handle '.b'" },
        .{ "const .n(x) = u else .n(1) { return 0; }; return x;", ".n(1)", "this can never match, since the pattern before it handles it" },
        .{ "const .a(x) = one else { return 0; }; return x;", ".a(x)", "this always matches, so 'else' would never run" },
        .{ "const x = 1; const .n(x) = u else { return 0; }; return x;", ".n(x)", "'x' is already declared here" },
        .{ "const .n(x) = u else { return 0; }; x = 1; return x;", "x", "'x' can't be changed; only a 'var' can" },
    };
    inline for (cases) |case| try expectErrors(data ++ case[0] ++ " };", &.{.{ case[1], case[2] }});
    try expectOk(data ++ "var .n(x) = u else .none | .b(_) { return 0; }; x += 1; return x; };");
}

test "code after something that always leaves" {
    try expectBodyError("return a; nope();", "nope", "unknown name 'nope'");
    try expectOk("const main = fn() void { }; const f = fn(x: anytype) i32 { if @TypeOf(x) == bool { return 0; } return x.y; }; const a = f(true);");
    try expectOk("const main = fn() void { }; const f = fn(comptime T: type) usize { const .@\"struct\"(s) = @typeInfo(T) else { return 0; }; return s.fields.len; }; const a = f(i32);");
}

test "variants without a value" {
    try expectOk("const main = fn() void { }; const U = union(enum) { a: void, b }; const f = fn() U { return .a; };");
    try expectErrors("const main = fn() void { }; const S = struct { a: void };", &.{.{ "void", "a field can't be 'void'" }});
}

test "imports" {
    const a = "const a = @import(\"dir/a.lang\"); ";
    const main = a ++ "const main = fn() void { }; ";
    // Files can import each other, and a file is only ever loaded once.
    try expectOk(main ++ "const x: i32 = a.one + a.b.two; const same = a.b.a == a; comptime { if !same { @compileError(\"no\"); } }");
    try expectErrors(main ++ "const x = a.hidden;", &.{.{ "a.hidden", "'hidden' is private to dir/a.lang, because it isn't 'pub'" }});
    try expectErrors(main ++ "const x = a.P.{ .x = 1 }; const y = x.secret();", &.{.{ "x.secret()", "'secret' is private to dir/a.lang, because it isn't 'pub'" }});
    try expectErrors(main ++ "const x = a.nope;", &.{.{ "a.nope", "a has nothing named 'nope'" }});
    try expectErrors(main ++ "const x = @import(\"nope.lang\");", &.{.{ "@import(\"nope.lang\")", "can't read 'nope.lang'" }});
    try expectErrors(main ++ "const x = @embedFile(\"dir/nope.txt\");", &.{.{ "@embedFile(\"dir/nope.txt\")", "can't read 'dir/nope.txt'" }});
}

test "builtin" {
    const main = "const main = fn() void { }; ";
    const source = "const b = @import(\"builtin\"); const main = fn() void { go(); }; " ++
        "const f = switch b.os { .macos => extern(\"on_macos\") fn() void, .linux => extern(\"on_linux\") fn() void }; " ++
        "const go = fn() void { f(); if b.arch != .x86_64 { @compileError(\"no\"); } };";
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][3][]const u8{
        .{ "x86_64-linux", "on_linux", "defined(__linux__)" },
        .{ "x86_64-macos", "on_macos", "defined(__APPLE__)" },
    }, [_][]const u8{ "on_macos", "on_linux" }) |case, other| {
        var diagnostics: std.ArrayList(parser.Diagnostic) = .empty;
        var files: Files = .{ .arena = arena.allocator(), .context = undefined, .read_program = readOther, .target = Target.parse(case[0]).? };
        _ = try files.add("test.lang", source);
        const generated = (try @import("main.zig").compileToC(arena.allocator(), &files, &diagnostics)).?.code;
        for (case[1..]) |text| try std.testing.expect(std.mem.indexOf(u8, generated, text) != null);
        try std.testing.expect(std.mem.indexOf(u8, generated, other) == null);
    }
    try std.testing.expectEqual(null, Target.parse("linux"));
    try std.testing.expectEqual(null, Target.parse("x86_64-mars"));
    try expectErrors("const b = @import(\"builtin\"); " ++ main ++ "const x = b.os == .windows;", &.{.{ ".windows", "Os has no variant '.windows'" }});
}

/// The program, then what goes wrong in the file it imports.
fn expectErrorElsewhere(source: []const u8, path: []const u8, message: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(parser.Diagnostic) = .empty;
    var files: Files = .{ .arena = arena.allocator(), .context = undefined, .read_program = readOther };
    _ = try files.add("test.lang", source);
    try std.testing.expectEqual(null, try @import("main.zig").compileToC(arena.allocator(), &files, &diagnostics));
    try std.testing.expectEqual(1, diagnostics.items.len);
    try std.testing.expectEqualStrings(message, diagnostics.items[0].message);
    try std.testing.expectEqualStrings(path, files.find(diagnostics.items[0].span.start).path);
}

test "mistakes with functions as values" {
    const main = "const main = fn() void { }; const g = fn(x: anytype) void { }; const f = fn(x: i32) i32 { return x; }; ";
    try expectErrors("const main = fn(x: anytype) void { };", &.{.{ "const main = fn(x: anytype) void { };", "'main' must be 'fn() void'" }});
    try expectErrors(main ++ "const h: fn(i32) void = g;", &.{.{ "g", "expected fn(i32) void, found a generic function; wrap it in one that isn't" }});
    try expectErrors(main ++ "const h: fn(u32) i32 = f;", &.{.{ "f", "expected fn(u32) i32, found fn(i32) i32" }});
    try expectOk(main ++ "const stop = fn() noreturn { while true { } }; const T = fn(x: i32) noreturn; const abort = extern fn() noreturn;");
    try expectErrors(main ++ "const stop = fn(b: bool) noreturn { if b { @panic(\"\"); } };", &.{.{ "}", "'stop' can reach its end, but it is 'noreturn'" }});
    try expectErrors(main ++ "const stop = fn() noreturn { return; };", &.{.{ "return;", "'stop' is 'noreturn', so it can't return" }});
    try expectErrors(main ++ "const stop = fn(x: noreturn) void { };", &.{.{ "noreturn", "'noreturn' only works as what a function returns" }});
    try expectErrors(main ++ "const T = ?noreturn;", &.{.{ "noreturn", "'noreturn' only works as what a function returns" }});
    try expectErrors(main ++ "const T = fn(comptime T: type) void;", &.{.{ "type", "a function that takes this is generic, so it has no type of its own" }});
    try expectErrors(main ++ "const h = fn() void { var v = f; _ = v(1, 2); };", &.{.{ "v(1, 2)", "this function takes 1 argument(s), found 2" }});
    try expectErrors(main ++ "const h = fn() void { var v = g; };", &.{.{ "g", "a variable can't hold a generic function, which only exists while compiling" }});
    try expectErrors(main ++ "const t = fn() type { return i32; }; const h = fn() void { var v = t; };", &.{.{ "t", "a variable can't hold fn() type, which only exists while compiling" }});
}

test "mistakes with C functions" {
    const main = "const main = fn() void { }; ";
    try expectErrors(main ++ "const f = extern fn(x: []const u8) void;", &.{.{ "[]const u8", "C has no slices; pass '.ptr' and '.len' instead of []const u8" }});
    try expectErrors(main ++ "const f = extern fn(x: [4]u8) void;", &.{.{ "[4]u8", "C can't take an array itself; pass a pointer instead of [4]u8" }});
    try expectErrors(main ++ "const f = extern fn() ?i32;", &.{.{ "?i32", "C doesn't know ?i32; only an optional pointer or function works" }});
    try expectOk(main ++ "const f = extern(\"stat$INODE64\") fn() void;");
    try expectErrors(main ++ "const f = extern(\"a b\") fn() void;", &.{.{ "\"a b\"", "'a b' can't be a name in C" }});
    try expectErrors(main ++ "const s: struct { f: fn() void } = .{ .f = extern fn() void };", &.{.{ "extern fn() void", "this needs its name in C, as in 'extern(\"puts\") fn'" }});
    try expectErrors(main ++ "const f = extern fn() i32; const x = f();", &.{.{ "f()", "'f' is a C function, so it only works when the program runs" }});
    try expectErrors("const main = extern fn() void;", &.{.{ "const main = extern fn() void;", "'main' can't be a C function" }});
}

test "mistakes with void pointers" {
    try expectDataError("var n = i; const v: *void = &n; _ = v.*;", "v.*", "what *void points to isn't known; use '@ptrCast' first");
    try expectDataError("const v: *void = &i;", "&i", "expected *void, found *const usize");
    try expectDataError("const v: *const void = &i; const n: *const usize = v;", "v", "expected *const usize, found *const void");
    try expectDataError("const v: ?void = .none;", "void", "'void' has no values, so it can't be used here");
}

test "mistakes with pointers and built-in functions" {
    try expectDataError("const p = @ptrCast(*u32, &p);", "@ptrCast(*u32, &p)", "*const P can't change what it points to, but *u32 could");
    try expectDataError("const s = \"abc\".ptr; _ = s[1..];", "s[1..]", "[*]const u8 has no length, so this needs an end");
    try expectDataError("for x in \"abc\".ptr { }", "\"abc\".ptr", "expected an array or a slice, found [*]const u8");
    try expectDataError("_ = @sizeOf(type);", "@sizeOf(type)", "a type only exists while compiling, so it has no size");
    try expectDataError("_ = @variant(u, \"none\");", "@variant(u, \"none\")", "'.none' has no value");
    try expectDataError("_ = @variant(u, \"zip\");", "@variant(u, \"zip\")", "U has no variant '.zip'");
    try expectDataError("_ = @tagName(i);", "i", "'@tagName' needs an enum or a union, found usize");
    try expectDataError("comptime { @panic(\"no\"); }", "@panic(\"no\")", "no");
    try expectDataError("@runtime(\"free\", 1);", "@runtime(\"free\", 1)", "'@runtime' is unknown or not supported by the compiler yet");
}

test "mistakes in imported files" {
    const main = " const main = fn() void { };";
    // Reported once, however often it is imported.
    try expectErrorElsewhere("const a = @import(\"broken.lang\"); const b = @import(\"./broken.lang\");" ++ main, "broken.lang", "expected an expression, found ';'");
    try expectErrorElsewhere("const a = @import(\"wrong.lang\"); const b = a.fine;" ++ main, "wrong.lang", "expected i32, found bool");
}

test "types from data" {
    const cases = [_][2][]const u8{
        .{ "@Struct(&.{.{ .name = \"x\", .type = i32, .default = .some(true) }})", "the default of 'x': expected i32, found bool" },
        .{ "@Struct(&.{.{ .name = \"x\", .type = u8, .default = .some(300) }})", "the default of 'x': 300 doesn't fit in u8" },
        .{ "@Struct(&.{ .{ .name = \"x\", .type = u8 }, .{ .name = \"x\", .type = i8 } })", "there are two fields named 'x'" },
        .{ "@Struct(&.{.{ .name = \"\", .type = u8 }})", "field 0 has an empty name" },
        .{ "@Struct(&.{.{ .name = \"x\", .type = void }})", "the field 'x' can't be 'void'" },
        .{ "@Enum(u8, &.{.{ .name = \"x\", .value = 300 }})", "300 doesn't fit in u8" },
        .{ "@Enum(u8, &.{ .{ .name = \"x\", .value = 3 }, .{ .name = \"y\", .value = 3 } })", "'x' and 'y' are both 3" },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "const main = fn() void {{ }}; const T = {s};", .{case[0]});
        defer std.testing.allocator.free(source);
        try expectErrors(source, &.{case});
    }
    try expectBodyError("const E = @Enum(f32, &.{}); return 1;", "f32", "an enum is stored as an integer, not as f32");
    try expectBodyError("const S = @Struct(3); return 1;", "3", "expected []const Field, found a whole number");
}

test "anytype values" {
    try expectBodyError("const x: anytype = a; return 1;", "a", "a variable can't hold anytype, which only exists while compiling");
    try expectBodyError("const x: anytype = .none; return 1;", ".none", "the type of '.none' isn't known here");
    try expectBodyError(
        "return comptime { var t: i32 = 0; const l: [_]anytype = .{ 1, 2 }; for n in l { t = n; } t };",
        "n",
        "the type of this isn't known here; use 'comptime for', or a 'comptime' parameter",
    );
}

test "pointers to globals" {
    const unknown = "'g' is a 'var', so its value isn't known while compiling";
    const cases = [_][3][]const u8{
        .{ "var g: i32 = 1; const p = &g; const x = p.*;", "p.*", unknown },
        .{ "var g: [2]i32 = .{ 1, 2 }; const s: []i32 = &g;", "&g", unknown },
        .{ "var g: i32 = g;", "g", unknown },
        .{ "var g = &g;", "g", "the value of 'g' depends on itself" },
        .{ "var g: i32 = 1; const p: *const i32 = &g; const q: *i32 = p;", "p", "expected *i32, found *const i32" },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "{s} const main = fn() void {{ }};", .{case[0]});
        defer std.testing.allocator.free(source);
        try expectErrors(source, &.{.{ case[1], case[2] }});
    }
}

test "constants of a known struct" {
    const start =
        \\const S = struct {
        \\    x: i32,
        \\    pub const n: i32 = 1;
        \\    pub const a: S = .{ .x = 1 };
        \\    pub var v = S.{ .x = 2 };
        \\    pub const make = fn() S { return .a; };
        \\    pub const get = fn(s: S) i32 { return s.x; };
        \\};
        \\const main = fn() void { const s: S =
    ;
    inline for (.{
        .{ ".n", ".n", "'.n' has to be a S here, but it is i32" },
        .{ ".v", ".v", "'v' is a 'var', so it needs its type in front, as in 'S.v'" },
        .{ ".x", ".x", "S has nothing named 'x'" },
        .{ ".get(.a)", ".get(.a)", "'.get(...)' has to return a S here, but it returns i32" },
        .{ ".make", ".make", "'.make' has to be a S here, but it is fn() S" },
        .{ ".make(1)", ".make(1)", "'make' takes 0 argument(s), found 1" },
        .{ ".a()", ".a()", "expected a function to call, found S" },
    }) |case| try expectErrors(start ++ " " ++ case[0] ++ "; };", &.{.{ case[1], case[2] }});
    try expectOk(start ++ " .a; };");
    try expectOk(start ++ " .make(); };");
    try expectErrors(
        "const S = struct { x: i32, pub const a: S = .b; pub const b: S = .a; }; const main = fn() void { };",
        &.{.{ ".a", "the value of 'a' depends on itself" }},
    );
}

test "packed structs" {
    const cases = [_][3][]const u8{
        .{ "const T = packed struct(u8) { a: u8, b: bool };", "b: bool", "'b' doesn't fit: this needs 9 bits, but u8 has 8" },
        .{ "const T = packed struct(u64) { a: f32 };", "f32", "a packed struct can't hold f32, only 'bool', integers, enums and packed structs" },
        .{ "const T = packed struct(i8) { a: bool };", "i8", "a packed struct is stored as an unsigned integer, not as i8" },
        .{ "const T = packed struct(u8) { a: T };", "T", "the fields of 'T' depend on themselves" },
        .{ "const x = @bitCast(u32, @cast(u8, 1));", "@bitCast(u32, @cast(u8, 1))", "u8 has 8 bits, but u32 has 32" },
        .{ "const x = @bitCast(bool, 1);", "@bitCast(bool, 1)", "'@bitCast' makes numbers and packed structs, not bool" },
        .{ "const x = @bitCast(u8, true);", "true", "'@bitCast' takes numbers and packed structs, not bool" },
        .{ "const f = fn(a: bool) u8 { return @bitCast(u8, if a { 1 } else { 2 }); };", "if a { 1 } else { 2 }", "this number needs a type, since it's only known when the program runs" },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "{s} const main = fn() void {{ }};", .{case[0]});
        defer std.testing.allocator.free(source);
        try expectErrors(source, &.{.{ case[1], case[2] }});
    }
    const start = "const T = packed struct(u8) { a: bool = false, pub const c: T = .{}; }; const main = fn() void { var t: T = .c; ";
    try expectErrors(start ++ "const p = &t.a; };", &.{.{ "t.a", "a field of a packed struct has no address" }});
    try expectErrors(start ++ "t.a = 1; };", &.{.{ "1", "expected bool, found a whole number" }});
    try expectErrors(start ++ "T.c.a = true; };", &.{.{ "T.c.a", "this can't be changed, because it is 'const'" }});
    try expectOk(start ++ "t.a = true; };");
}

test "tests are skipped when they don't run" {
    try expectOk("const main = fn() void { }; const test = 1; test \"a\" { nothing(); }");
}

test "mistakes with what is expected" {
    const main = "const main = fn() void { ";
    try expectOk(main ++ "var x: i32 = 1; @expect(x == 1); @expectEqual(x, 1); };");
    try expectErrors(main ++ "@expect(1); };", &.{.{ "1", "expected bool, found a whole number" }});
    try expectErrors(main ++ "var x: i32 = 1; @expectEqual(x, true); };", &.{.{ "true", "expected i32, found bool" }});
    try expectErrors(main ++ "comptime { @expect(1 == 2); } };", &.{.{ "@expect(1 == 2)", "this isn't what was expected" }});
}

test "escapes in strings next to each other" {
    try expectBodyError("const s = \"a\" \"\\q\" \"b\"; return a;", "\"\\q\"", "this string has an unknown escape");
    // They can't go on in the next one.
    try expectBodyError("const s = \"\\x4\" \"1\"; return a;", "\"\\x4\"", "this string has an unknown escape");
}
