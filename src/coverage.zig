//! Works out whether the arms of a `switch` handle every value, and whether an
//! arm can run at all.

const std = @import("std");
const typed = @import("typed.zig");

const Allocator = std.mem.Allocator;
const Pattern = typed.Pattern;
const Type = typed.Type;
const Error = error{OutOfMemory};

/// Splits `a | b` into separate patterns.
pub fn flatten(arena: Allocator, list: *std.ArrayList(Pattern), pattern: Pattern) Error!void {
    if (pattern == .any_of) {
        for (pattern.any_of) |p| try flatten(arena, list, p);
    } else try list.append(arena, pattern);
}

fn matchesAll(pattern: Pattern) bool {
    return pattern == .any or pattern == .bind;
}

/// What the patterns say about the payload of one variant.
fn payloads(arena: Allocator, patterns: []const Pattern, index: u32) Error![]const Pattern {
    var list: std.ArrayList(Pattern) = .empty;
    for (patterns) |pattern| {
        if (pattern != .variant or pattern.variant.index != index) continue;
        try flatten(arena, &list, if (pattern.variant.payload) |p| p.* else .any);
    }
    return list.items;
}

/// Describes a value that no pattern matches, or null if there is none.
pub fn missing(arena: Allocator, t: Type, patterns: []const Pattern) Error!?[]const u8 {
    for (patterns) |pattern| if (matchesAll(pattern)) return null;
    if (t.variants()) |container| {
        for (container.fields, 0..) |field, i| {
            const inner = try payloads(arena, patterns, @intCast(i));
            if (inner.len == 0) return try std.fmt.allocPrint(arena, "'.{s}'", .{field.name});
            if (try missing(arena, field.type, inner)) |what| {
                return try std.fmt.allocPrint(arena, "'.{s}({s})'", .{ field.name, std.mem.trim(u8, what, "'") });
            }
        }
        return null;
    }
    switch (t) {
        .bool => {
            var seen = [2]bool{ false, false };
            for (patterns) |pattern| seen[@intFromBool(pattern.bool)] = true;
            if (!seen[1]) return "'true'";
            if (!seen[0]) return "'false'";
            return null;
        },
        .int => |int| {
            const value = try gap(arena, patterns, int.min(), int.max()) orelse return null;
            return try std.fmt.allocPrint(arena, "'{d}'", .{value});
        },
        .type => return "every type; add a '_' arm",
        else => return "'_'",
    }
}

/// The first number from `first` to `last` that is in none of the ranges.
fn gap(arena: Allocator, patterns: []const Pattern, first: typed.Whole, last: typed.Whole) Error!?typed.Whole {
    const sorted = try arena.dupe(Pattern, patterns);
    std.mem.sort(Pattern, sorted, {}, struct {
        fn lessThan(_: void, a: Pattern, b: Pattern) bool {
            return a.range.first < b.range.first;
        }
    }.lessThan);
    var next = first;
    for (sorted) |pattern| {
        if (pattern.range.first > next) break;
        next = @max(next, pattern.range.last + 1);
    }
    return if (next <= last) next else null;
}

/// Whether the earlier patterns already match everything that this one does.
pub fn covered(arena: Allocator, t: Type, earlier: []const Pattern, pattern: Pattern) Error!bool {
    for (earlier) |p| if (matchesAll(p)) return true;
    switch (pattern) {
        .any, .bind => return try missing(arena, t, earlier) == null,
        .variant => |variant| {
            const inner = try payloads(arena, earlier, variant.index);
            if (inner.len == 0) return false;
            const payload_type = t.container.fields[variant.index].type;
            return covered(arena, payload_type, inner, if (variant.payload) |p| p.* else .any);
        },
        .bool => |value| {
            for (earlier) |p| if (p.bool == value) return true;
            return false;
        },
        .range => |range| return try gap(arena, earlier, range.first, range.last) == null,
        .type => |value| {
            for (earlier) |p| if (p.type.eql(value)) return true;
            return false;
        },
        .any_of => |patterns| {
            for (patterns) |p| if (!try covered(arena, t, earlier, p)) return false;
            return true;
        },
    }
}
