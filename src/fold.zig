//! Arithmetic on values that are known while compiling.

const std = @import("std");
const typed = @import("typed.zig");
const Type = typed.Type;
const Value = typed.Value;
const Whole = typed.Whole;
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

pub fn wrap(int: Type.Int, value: Whole) Whole {
    const mask = (@as(u256, 1) << @intCast(int.bits)) - 1;
    const low: Whole = @intCast(@as(u256, @bitCast(value)) & mask);
    return if (low > int.max()) low - (@as(Whole, 1) << @intCast(int.bits)) else low;
}

/// The bits of a value, as a number that isn't negative.
pub fn toBits(t: Type, value: Value) Whole {
    const number: Whole = switch (value) {
        .bool => |b| return @intFromBool(b),
        .int => |int| int,
        .float => |float| return if (t.float == 32) @as(u32, @bitCast(float.narrow)) else @as(u64, @bitCast(float.value)),
        .variant => |v| t.container.fields[v.index].tag_value,
        else => unreachable,
    };
    return wrap(.{ .signed = false, .bits = t.bitCount().? }, number);
}

/// The bits of one field, moved to the start.
pub fn fieldBits(field: typed.Container.Field, whole: Whole) Whole {
    return wrap(.{ .signed = false, .bits = field.type.bitCount().? }, whole >> @intCast(field.bit));
}

/// Where a field is in the whole.
pub fn fieldMask(field: typed.Container.Field) Whole {
    return ((@as(Whole, 1) << @intCast(field.type.bitCount().?)) - 1) << @intCast(field.bit);
}

pub fn withBits(field: typed.Container.Field, whole: Whole, value: Value) Whole {
    return whole & ~fieldMask(field) | toBits(field.type, value) << @intCast(field.bit);
}

/// The closest number of type `t`.
pub fn floatOf(t: Type, value: Whole) typed.Float {
    const size: u128 = @intCast(@abs(value));
    const narrow: f32 = @floatFromInt(size);
    const float: typed.Float = .{ .value = if (t == .float and t.float == 32) narrow else @floatFromInt(size), .narrow = narrow };
    return if (value < 0) float.negate() else float;
}

/// The whole number without what comes after the point. Null if it is too large.
pub fn wholeOf(value: f64) ?Whole {
    const whole = @trunc(value);
    if (!(@abs(whole) < 0x1p128)) return null;
    const size: Whole = @as(u128, @intFromFloat(@abs(whole)));
    return if (whole < 0) -size else size;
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

pub fn bitNot(int: Type.Int, value: Whole) Whole {
    return if (int.signed) -value - 1 else int.max() - value;
}

/// Null for pointers, which are up to the caller.
pub fn compareValues(op: Token.Tag, a: Value, b: Value) ?bool {
    return switch (a) {
        .int => |value| holds(op, std.math.order(value, b.int)),
        .float => |value| foldFloatCompare(op, value.value, b.float.value),
        .bool => |value| (value == b.bool) == (op == .equal_equal),
        .type => |value| value.eql(b.type) == (op == .equal_equal),
        .variant => |value| (value.index == b.variant.index) == (op == .equal_equal),
        .function => |value| (value == b.function) == (op == .equal_equal),
        .pointer, .global => null,
        else => unreachable,
    };
}

/// Whether two known pointers point to the same thing.
pub fn samePointer(a: Value, b: Value) bool {
    if (a == .global and b == .global) return a.global == b.global;
    return a == .pointer and b == .pointer and a.pointer == b.pointer;
}

/// Whether two values of the same type are the same all the way down.
pub fn same(a: Value, b: Value) bool {
    switch (a) {
        // NaN has to equal itself here, and 0 and -0 differ.
        .float => |x| return @as(u64, @bitCast(x.value)) == @as(u64, @bitCast(b.float.value)) and
            @as(u32, @bitCast(x.narrow)) == @as(u32, @bitCast(b.float.narrow)),
        .aggregate, .bytes, .repeat => {
            const len = a.len();
            if (len != b.len()) return false;
            if (a == .repeat and b == .repeat) return len == 0 or same(a.repeat.item.*, b.repeat.item.*);
            for (0..len) |i| if (!same(a.item(i), b.item(i))) return false;
            return true;
        },
        .variant => |v| {
            if (v.index != b.variant.index) return false;
            return v.payload == null or same(v.payload.?.*, b.variant.payload.?.*);
        },
        .pointer => |target| return samePointer(a, b) or b == .pointer and same(target.*, b.pointer.*),
        .global => return samePointer(a, b),
        .slice => |x| {
            const y = b.slice;
            if (x.len != y.len) return false;
            for (0..@intCast(x.len)) |i| {
                if (!same(x.array.value.item(@intCast(x.start + i)), y.array.value.item(@intCast(y.start + i)))) return false;
            }
            return true;
        },
        .any => |x| return x.type.eql(b.any.type) and same(x.value, b.any.value),
        .int, .bool, .void, .type, .function => return std.meta.eql(a, b),
    }
}

/// A copy that shares nothing that can be changed, except through pointers.
pub fn clone(arena: std.mem.Allocator, value: Value) error{OutOfMemory}!Value {
    switch (value) {
        .aggregate => |items| {
            const copies = try arena.alloc(Value, items.len);
            for (items, copies) |item, *slot| slot.* = try clone(arena, item);
            return .{ .aggregate = copies };
        },
        .variant => |v| {
            const payload = try arena.create(Value);
            payload.* = try clone(arena, (v.payload orelse return value).*);
            return .{ .variant = .{ .index = v.index, .payload = payload } };
        },
        else => return value,
    }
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
