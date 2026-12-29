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
        &.{ .{ "z", "unknown name 'z'" }, .{ "x", "unknown name 'x'" }, .{ "y", "unknown name 'y'" } },
    );
}

test "later slices say so" {
    try expectBodyError("defer f(); return a;", "defer f();", "'defer' is not supported by the compiler yet");
    try expectBodyError("const s = \"hi\"; return a;", "\"hi\"", "strings are not supported by the compiler yet");
    try expectErrors("const main = fn() void { }; const f = fn(x: anytype) void { };", &.{.{ "anytype", "'anytype' is not supported by the compiler yet" }});
}
