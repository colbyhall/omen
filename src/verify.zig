//! The last look at code that ends up in the program: nothing in it may depend
//! on something that only exists while compiling, such as a type.

const std = @import("std");
const typed = @import("typed.zig");
const checker_ = @import("checker.zig");

const Checker = checker_.Checker;
const Error = checker_.Error;
const Node = typed.Node;
const Functions = std.AutoArrayHashMapUnmanaged(*typed.Function, void);

/// Adds every function that this one calls to `functions`.
pub fn function(checker: *Checker, f: *const typed.Function, functions: *Functions) Error!void {
    return check(checker, f.body, functions);
}

/// Adds every function in a known value.
pub fn addValue(checker: *Checker, value: typed.Value, functions: *Functions) Error!void {
    switch (value) {
        .function => |f| try functions.put(checker.arena, f, {}),
        .aggregate => |items| for (items) |item| try addValue(checker, item, functions),
        .repeat => |r| try addValue(checker, r.item.*, functions),
        .variant => |v| if (v.payload) |payload| try addValue(checker, payload.*, functions),
        .pointer => |target| try addValue(checker, target.*, functions),
        .slice => |s| try addValue(checker, s.array.value, functions),
        .any => |any| try addValue(checker, any.value, functions),
        // Globals are looked at on their own.
        .int, .float, .bool, .void, .type, .bytes, .global => {},
    }
}

fn check(checker: *Checker, node: *const Node, functions: *Functions) Error!void {
    if (try checker.isComptimeOnly(node.type)) {
        if (node.type.isLiteral()) {
            return checker.fail(node.span, "this number needs a type, since it's only known when the program runs", .{});
        }
        return checker.fail(node.span, "{f} only exists while compiling, so this has to be known then", .{node.type});
    }
    switch (node.kind) {
        .constant => |value| try addValue(checker, value, functions),
        .local, .global => {},
        .field => |f| try check(checker, f.base, functions),
        .bits => |b| try check(checker, b.base, functions),
        .with_bits => |b| {
            try check(checker, b.base, functions);
            try check(checker, b.value, functions);
        },
        .len,
        .ptr,
        .deref,
        .address,
        .widen,
        .array_to_slice,
        .to_const,
        .splat,
        .cast,
        .truncate,
        .bit_cast,
        .negate,
        .not,
        .bit_not,
        .print,
        .panic,
        => |operand| try check(checker, operand, functions),
        .ptr_cast => |c| try check(checker, c.operand, functions),
        .runtime => |r| for (r.args) |arg| try check(checker, arg, functions),
        .index => |i| {
            try check(checker, i.base, functions);
            try check(checker, i.index, functions);
        },
        .slice => |s| {
            try check(checker, s.base, functions);
            try check(checker, s.start, functions);
            if (s.end) |end| try check(checker, end, functions);
        },
        .aggregate => |elements| for (elements) |element| try check(checker, element.value, functions),
        .variant => |v| if (v.payload) |payload| try check(checker, payload, functions),
        .arithmetic, .compare, .logical => |binary| {
            try check(checker, binary.left, functions);
            try check(checker, binary.right, functions);
        },
        .concat => return checker.fail(node.span, "'++' only works on values that are known while compiling", .{}),
        .box, .make_type => unreachable, // Their types only exist while compiling.
        .compile_error => |message| return checker.fail(message.span, "this text has to be known while compiling", .{}),
        .call => |call| {
            try functions.put(checker.arena, call.function, {});
            for (call.args) |arg| try check(checker, arg, functions);
        },
        .call_value => |call| {
            try check(checker, call.callee, functions);
            for (call.args) |arg| try check(checker, arg, functions);
        },
        .matches => |m| try check(checker, m.operand, functions),
        .if_ => |if_| {
            try check(checker, if_.condition, functions);
            try check(checker, if_.then, functions);
            if (if_.else_) |else_| try check(checker, else_, functions);
        },
        .block => |block| {
            for (block.statements) |statement| try checkStatement(checker, statement, functions);
            if (block.value) |value| try check(checker, value, functions);
        },
        .loop => |loop| {
            switch (loop.kind) {
                .while_ => |condition| try check(checker, condition, functions),
                .for_ => |inputs| for (inputs) |input| switch (input.kind) {
                    .range => |range| {
                        try check(checker, range.start, functions);
                        if (range.end) |end| try check(checker, end, functions);
                    },
                    .items => |items| {
                        if (try checker.isComptimeOnly(items.slice.type)) {
                            return checker.fail(items.slice.span, "these items only exist while compiling, so use 'comptime for'", .{});
                        }
                        try check(checker, items.slice, functions);
                    },
                },
            }
            try check(checker, loop.body, functions);
        },
        .switch_ => |switch_| {
            try check(checker, switch_.operand, functions);
            for (switch_.arms) |arm| try check(checker, arm.body, functions);
        },
    }
}

fn checkStatement(checker: *Checker, statement: typed.Statement, functions: *Functions) Error!void {
    switch (statement) {
        .declare => |d| try check(checker, d.value, functions),
        .unwrap => |u| {
            try check(checker, u.operand, functions);
            try check(checker, u.else_, functions);
        },
        .defer_ => |d| try check(checker, d.body, functions),
        .assign => |a| {
            try check(checker, a.target, functions);
            try check(checker, a.value, functions);
        },
        .expression => |node| try check(checker, node, functions),
        .return_ => |value| if (value) |node| try check(checker, node, functions),
        .break_ => |b| if (b.value) |node| try check(checker, node, functions),
        .continue_ => |c| if (c.value) |node| try check(checker, node, functions),
    }
}
