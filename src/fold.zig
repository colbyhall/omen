//! Arithmetic on values that are known while compiling.

const std = @import("std");
const Type = @import("typed.zig").Type;
const Token = @import("tokenizer.zig").Token;

/// Whether `to` can hold every value of `from`.
pub fn widens(from: Type, to: Type) bool {
    switch (from) {
        .int => |a| switch (to) {
            .int => |b| return b.min() <= a.min() and b.max() >= a.max(),
            .float => |bits| return a.bits - @intFromBool(a.signed) <= @as(u16, if (bits == 32) 24 else 53),
            else => return false,
        },
        .float => |a| return to == .float and to.float >= a,
        else => return false,
    }
}

pub fn wrap(int: Type.Int, value: i128) i128 {
    const mask = (@as(u128, 1) << @intCast(int.bits)) - 1;
    const low: i128 = @intCast(@as(u128, @bitCast(value)) & mask);
    return if (low > int.max()) low - (@as(i128, 1) << @intCast(int.bits)) else low;
}

pub fn roundTo(t: Type, value: f64) f64 {
    return if (t == .float and t.float == 32) @as(f32, @floatCast(value)) else value;
}

pub fn foldFloat(op: Token.Tag, a: f64, b: f64) f64 {
    return switch (op) {
        .plus => a + b,
        .minus => a - b,
        .star => a * b,
        .slash => a / b,
        // Zig's `@rem` needs a positive divisor. The sign follows `a` anyway.
        .percent => if (b == 0) std.math.nan(f64) else @rem(a, @abs(b)),
        else => unreachable,
    };
}

pub fn foldFloatCompare(op: Token.Tag, a: f64, b: f64) bool {
    return switch (op) {
        .equal_equal => a == b,
        .bang_equal => a != b,
        .less => a < b,
        .less_equal => a <= b,
        .greater => a > b,
        .greater_equal => a >= b,
        else => unreachable,
    };
}

pub fn holds(op: Token.Tag, order: std.math.Order) bool {
    return switch (op) {
        .equal_equal => order == .eq,
        .bang_equal => order != .eq,
        .less => order == .lt,
        .less_equal => order != .gt,
        .greater => order == .gt,
        .greater_equal => order != .lt,
        else => unreachable,
    };
}

/// `+=` to `+`. Null for a plain `=`.
pub fn compoundOperator(op: Token.Tag) ?Token.Tag {
    return switch (op) {
        .equal => null,
        .plus_equal => .plus,
        .plus_percent_equal => .plus_percent,
        .plus_pipe_equal => .plus_pipe,
        .minus_equal => .minus,
        .minus_percent_equal => .minus_percent,
        .minus_pipe_equal => .minus_pipe,
        .star_equal => .star,
        .star_percent_equal => .star_percent,
        .star_pipe_equal => .star_pipe,
        .slash_equal => .slash,
        .percent_equal => .percent,
        .ampersand_equal => .ampersand,
        .pipe_equal => .pipe,
        .caret_equal => .caret,
        .less_less_equal => .less_less,
        .greater_greater_equal => .greater_greater,
        else => unreachable,
    };
}

/// Null unless the text is exactly one character or escape.
pub fn decodeChar(text: []const u8) ?u21 {
    if (text[0] == '\\') {
        const escape = decodeEscape(text) orelse return null;
        return if (escape.len == text.len) escape.value else null;
    }
    const len = std.unicode.utf8ByteSequenceLength(text[0]) catch return null;
    if (len != text.len) return null;
    return std.unicode.utf8Decode(text) catch null;
}

/// Reads the escape at the start of `text`, which starts with a backslash.
fn decodeEscape(text: []const u8) ?struct { value: u8, len: usize } {
    if (text.len < 2) return null;
    const value: u8 = switch (text[1]) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        '0' => 0,
        '\\', '\'', '"' => text[1],
        'x' => {
            if (text.len < 4) return null;
            return .{ .value = std.fmt.parseInt(u8, text[2..4], 16) catch return null, .len = 4 };
        },
        else => return null,
    };
    return .{ .value = value, .len = 2 };
}

/// Null if the text has an unknown escape.
pub fn decodeString(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!?[]const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '\\') {
            const escape = decodeEscape(text[i..]) orelse return null;
            try bytes.append(arena, escape.value);
            i += escape.len;
        } else {
            try bytes.append(arena, text[i]);
            i += 1;
        }
    }
    return bytes.items;
}
