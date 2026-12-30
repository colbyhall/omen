//! Runs checked code while compiling. It works on the same tree that C is
//! generated from, so code means the same thing in both places.
//!
//! Every variable is a `Value` in memory that is changed in place, so a pointer
//! is simply the address of a `Value`. Constants are shared and never changed;
//! they are copied before going into a variable.

const std = @import("std");
const typed = @import("typed.zig");
const fold = @import("fold.zig");
const Checker = @import("checker.zig").Checker;
const Span = @import("ast.zig").Span;

const Node = typed.Node;
const Type = typed.Type;
const Value = typed.Value;

pub const Error = error{ CheckFailed, OutOfMemory };
/// `Jump` means that `jump` says where to go on.
const JumpError = Error || error{Jump};

/// Calls and rounds of loops. Stops code that would never end.
const max_steps = 2_000_000;

/// The value of an expression. It is an error if that depends on something
/// that is only known once the program runs.
pub fn run(checker: *Checker, node: *const Node) Error!Value {
    var interpreter: Interpreter = .{ .checker = checker, .at = node.span };
    const value = interpreter.eval(node) catch |e| switch (e) {
        error.Jump => return checker.fail(node.span, "this runs while compiling, so it can't leave the code around it", .{}),
        else => |other| return other,
    };
    try checkResult(checker, node.span, node.type, value, 0);
    return value;
}

/// Memory from here is gone when the program runs, so nothing may expect to
/// change it.
pub fn checkResult(checker: *Checker, span: Span, t: Type, value: Value, depth: u32) Error!void {
    if (depth > 500) return checker.fail(span, "this value is nested too deeply, or points back to itself", .{});
    switch (t) {
        .pointer => |p| {
            if (value == .global) return;
            if (!p.is_const) return checker.fail(span, "what this points to can't change after compiling, so it has to be '*const' instead of {f}", .{t});
            try checkResult(checker, span, p.child, value.pointer.*, depth + 1);
        },
        .slice, .many_pointer => |p| {
            var slice = value.slice;
            if (t == .many_pointer) slice.len = slice.array.type.array.len - slice.start;
            if (slice.len == 0) return;
            if (!p.is_const) {
                const wanted = if (t == .slice) "[]const" else "[*]const";
                return checker.fail(span, "what this points to can't change after compiling, so it has to be '{s}' instead of {f}", .{ wanted, t });
            }
            if (slice.array.value == .bytes) return;
            if (slice.array.value == .repeat) return checkResult(checker, span, p.child, slice.array.value.repeat.item.*, depth + 1);
            const start: usize = @intCast(slice.start);
            for (slice.array.value.aggregate[start..][0..@intCast(slice.len)]) |item| {
                try checkResult(checker, span, p.child, item, depth + 1);
            }
        },
        .any => try checkResult(checker, span, value.any.type, value.any.value, depth + 1),
        .array => |a| switch (value) {
            .aggregate => |items| for (items) |item| try checkResult(checker, span, a.child, item, depth + 1),
            .repeat => |r| if (r.count > 0) try checkResult(checker, span, a.child, r.item.*, depth + 1),
            else => {},
        },
        .container => |c| switch (value) {
            .aggregate => |items| for (c.fields, items) |field, item| {
                try checkResult(checker, span, field.type, item, depth + 1);
            },
            .variant => |v| if (v.payload) |payload| {
                try checkResult(checker, span, c.fields[v.index].type, payload.*, depth + 1);
            },
            else => {},
        },
        else => {},
    }
}

const Interpreter = struct {
    checker: *Checker,
    /// The variables of every function being run. Those of the current one
    /// start at `base`.
    variables: std.ArrayList(Variable) = .empty,
    base: usize = 0,
    /// What still has to run when the blocks being run are left.
    defers: std.ArrayList(typed.Defer) = .empty,
    steps: u64 = 0,
    /// What is running, for errors.
    at: Span,
    jump: Jump = undefined,

    const Variable = struct { local: *const typed.Local, value: *Value };

    const Jump = struct {
        /// The block, loop or `switch`. Null for `return`.
        target: ?*const anyopaque,
        is_continue: bool = false,
        value: Value = .void,
    };

    fn fail(self: *Interpreter, span: Span, comptime format: []const u8, args: anytype) Error {
        return self.checker.fail(span, format, args);
    }

    fn step(self: *Interpreter, span: Span) Error!void {
        self.at = span;
        self.steps += 1;
        if (self.steps > max_steps) return self.fail(span, "this takes too long to run while compiling", .{});
    }

    // ---- Memory ----

    fn create(self: *Interpreter, value: Value) Error!*Value {
        return self.checker.create(value);
    }

    /// Copies everything except what pointers and slices point to. Every item of
    /// an array gets a place of its own.
    fn copy(self: *Interpreter, value: Value) Error!Value {
        switch (value) {
            .aggregate => |items| {
                const copies = try self.checker.arena.alloc(Value, items.len);
                for (items, copies) |item, *slot| slot.* = try self.copy(item);
                return .{ .aggregate = copies };
            },
            .repeat => |r| {
                self.steps +|= r.count;
                if (self.steps > max_steps) return self.fail(self.at, "this array is too large to change while compiling", .{});
                const copies = try self.checker.arena.alloc(Value, @intCast(r.count));
                for (copies) |*slot| slot.* = try self.copy(r.item.*);
                return .{ .aggregate = copies };
            },
            .variant => |v| {
                const payload = v.payload orelse return value;
                return .{ .variant = .{ .index = v.index, .payload = try self.create(try self.copy(payload.*)) } };
            },
            else => return value,
        }
    }

    /// Changes `target` in place, so that pointers into it stay good. The value
    /// must not be shared.
    fn store(target: *Value, value: Value) void {
        if (target.* == .aggregate and value == .aggregate) {
            for (target.aggregate, value.aggregate) |*slot, item| store(slot, item);
            return;
        }
        if (target.* == .variant and value == .variant and target.variant.index == value.variant.index) {
            if (target.variant.payload) |payload| return store(payload, value.variant.payload.?.*);
        }
        target.* = value;
    }

    fn declare(self: *Interpreter, local: *const typed.Local, value: Value) Error!void {
        const cell = try self.create(try self.copy(value));
        for (self.variables.items[self.base..]) |*variable| if (variable.local == local) {
            variable.value = cell;
            return;
        };
        try self.variables.append(self.checker.arena, .{ .local = local, .value = cell });
    }

    /// Where the value of `node` is stored. Makes a place if there is none.
    fn place(self: *Interpreter, node: *const Node) JumpError!*Value {
        switch (node.kind) {
            .local => |local| {
                for (self.variables.items[self.base..]) |variable| {
                    if (variable.local == local) return variable.value;
                }
                return self.fail(node.span, "'{s}' isn't known while compiling", .{local.name});
            },
            .global => |global| return self.pointee(node.span, .{ .global = global }),
            .field => |f| return &(try self.place(f.base)).aggregate[f.index],
            .deref => |base| return self.pointee(node.span, try self.eval(base)),
            .index => |i| {
                var start: u64 = 0;
                var len: u64 = undefined;
                var array: Value = undefined;
                const base_place = try self.place(i.base);
                // Something could change through the result, unless this is a
                // known value that is only read.
                if (base_place.* == .repeat and i.base.kind != .constant) base_place.* = try self.copy(base_place.*);
                const base = base_place.*;
                if (i.base.type != .array) {
                    start = base.slice.start;
                    // A `[*]T` doesn't know, but going past the array is wrong.
                    len = if (i.base.type == .slice) base.slice.len else base.slice.array.type.array.len - start;
                    array = base.slice.array.value;
                } else {
                    len = i.base.type.array.len;
                    array = base;
                }
                const index = (try self.eval(i.index)).int;
                if (index >= len) return self.fail(i.index.span, "there is no item {d}, since the length is {d}", .{ index, len });
                return self.itemAt(array, start + @as(u64, @intCast(index)));
            },
            else => return self.create(try self.eval(node)),
        }
    }

    /// What a pointer points to.
    fn pointee(self: *Interpreter, span: Span, pointer: Value) Error!*Value {
        if (pointer == .pointer) return pointer.pointer;
        return self.fail(span, "'{s}' is a 'var', so its value isn't known while compiling", .{pointer.global.name});
    }

    fn itemAt(self: *Interpreter, array: Value, index: u64) Error!*Value {
        // A string never changes, so a copy is as good as the original.
        if (array == .bytes) return self.create(array.item(@intCast(index)));
        if (array == .repeat) return self.create(try self.copy(array.repeat.item.*));
        return &array.aggregate[@intCast(index)];
    }

    // ---- Expressions ----

    fn eval(self: *Interpreter, node: *const Node) JumpError!Value {
        const span = node.span;
        const t = node.type;
        switch (node.kind) {
            .constant => |value| return value,
            .local, .global, .field, .index, .deref => return self.copy((try self.place(node)).*),
            .len => |base| return .{ .int = (try self.place(base)).slice.len },
            .ptr => |base| return .{ .slice = (try self.place(base)).slice },
            .address => |operand| {
                if (operand.kind == .global) return .{ .global = operand.kind.global };
                return .{ .pointer = try self.place(operand) };
            },
            .slice => |slice| {
                var base = (try self.eval(slice.base)).slice;
                if (slice.base.type == .many_pointer) base.len = base.array.type.array.len - base.start;
                const start = (try self.eval(slice.start)).int;
                const end = if (slice.end) |end| (try self.eval(end)).int else base.len;
                if (start > end or end > base.len) {
                    return self.fail(span, "{d}..{d} is outside a length of {d}", .{ start, end, base.len });
                }
                return .{ .slice = .{
                    .array = base.array,
                    .start = base.start + @as(u64, @intCast(start)),
                    .len = @intCast(end - start),
                } };
            },
            .aggregate => |elements| {
                if (t.backing() != null) {
                    var whole: typed.Whole = 0;
                    for (elements) |element| {
                        whole = fold.withBits(t.container.fields[element.index], whole, try self.eval(element.value));
                    }
                    return .{ .int = whole };
                }
                const items = try self.checker.arena.alloc(Value, elements.len);
                for (elements) |element| items[element.index] = try self.eval(element.value);
                return .{ .aggregate = items };
            },
            .splat => |operand| return .{ .repeat = .{
                .item = try self.create(try self.eval(operand)),
                .count = t.array.len,
            } },
            .variant => |variant| return .{ .variant = .{
                .index = variant.index,
                .payload = if (variant.payload) |payload| try self.create(try self.eval(payload)) else null,
            } },
            .to_const => |operand| return self.eval(operand),
            .array_to_slice => |operand| {
                const array = try self.pointee(span, try self.eval(operand));
                const is_known = operand.kind == .constant or operand.kind == .address and operand.kind.address.kind == .constant;
                if (array.* == .repeat and !(is_known and operand.type.pointer.is_const)) array.* = try self.copy(array.*);
                const child = operand.type.pointer.child;
                return .{ .slice = .{
                    .array = try self.checker.create(typed.Constant{ .type = child, .value = array.* }),
                    .start = 0,
                    .len = child.array.len,
                } };
            },
            .widen => |operand| {
                const value = try self.eval(operand);
                if (operand.type == .comptime_int or operand.type == .comptime_float) return self.checker.literalValue(span, t, value);
                return if (value == .int and t == .float) .{ .float = fold.floatOf(t, value.int) } else value;
            },
            .cast => |operand| return self.checker.castValue(span, operand.type, t, try self.eval(operand)),
            .bit_cast => |operand| return self.checker.fromBits(span, t, fold.toBits(operand.type, try self.eval(operand))),
            .bits => |b| {
                const whole = (try self.eval(b.base)).int;
                return self.checker.fromBits(span, t, fold.fieldBits(b.base.type.container.fields[b.index], whole));
            },
            .with_bits => |b| {
                const value = try self.eval(b.value);
                return .{ .int = fold.withBits(t.container.fields[b.index], (try self.eval(b.base)).int, value) };
            },
            .truncate => |operand| return .{ .int = fold.wrap(t.int, (try self.eval(operand)).int) },
            .negate => |operand| switch (try self.eval(operand)) {
                .float => |value| return .{ .float = value.negate() },
                .int => |value| return self.checker.intValue(span, t, -value),
                else => unreachable,
            },
            .not => |operand| return .{ .bool = !(try self.eval(operand)).bool },
            .bit_not => |operand| return .{ .int = fold.bitNot(t.int, (try self.eval(operand)).int) },
            .arithmetic => |binary| {
                const a = try self.eval(binary.left);
                const b = try self.eval(binary.right);
                if (a == .float) {
                    if (binary.op == .slash and t == .comptime_float and b.float.value == 0) {
                        return self.fail(binary.right.span, "division by zero", .{});
                    }
                    return self.checker.foldFloat(span, binary.op, t, a.float, b.float);
                }
                switch (binary.op) {
                    .slash, .percent => if (b.int == 0) return self.fail(binary.right.span, "division by zero", .{}),
                    .less_less, .greater_greater => if (b.int < 0 or b.int >= @as(u16, if (t == .int) t.int.bits else 128)) {
                        return self.fail(binary.right.span, "can't shift {f} by {d} bits", .{ t, b.int });
                    },
                    else => {},
                }
                return self.checker.foldInt(span, binary.op, t, a.int, b.int);
            },
            .tag => |operand| return .{ .variant = .{ .index = (try self.eval(operand)).variant.index } },
            .compare => |binary| {
                const a = try self.eval(binary.left);
                const b = try self.eval(binary.right);
                if (fold.compareValues(binary.op, a, b)) |result| return .{ .bool = result };
                return .{ .bool = fold.samePointer(a, b) == (binary.op == .equal_equal) };
            },
            .logical => |binary| {
                const left = (try self.eval(binary.left)).bool;
                if (left == (binary.op == .pipe_pipe)) return .{ .bool = left };
                return self.eval(binary.right);
            },
            .concat => |sides| {
                const a = try self.eval(sides.left);
                const b = try self.eval(sides.right);
                return self.checker.concatValue(t, a, b);
            },
            .box => |operand| return .{ .any = try self.checker.create(typed.Constant{
                .type = operand.type,
                .value = try self.copy(try self.eval(operand)),
            }) },
            .make_type => |make| {
                const fields = try self.eval(make.fields);
                try checkResult(self.checker, span, make.fields.type, fields, 0);
                return .{ .type = try self.checker.makeType(span, make.kind, make.tag, fields) };
            },
            .compile_error => |operand| {
                const message = try self.eval(operand);
                return self.fail(span, "{s}", .{try self.checker.stringBytes(message)});
            },
            .call => |call| return self.callFunction(span, call.function, call.args),
            .call_value => |call| {
                const callee = try self.eval(call.callee);
                return self.callFunction(span, callee.function, call.args);
            },
            .unexpected => return self.fail(span, "this isn't what was expected", .{}),
            .print => return self.fail(span, "'@print' only works when the program runs", .{}),
            .ptr_cast => |c| {
                const value = try self.eval(c.operand);
                // Only the type is different.
                if (value == .global and t.pointer.child == .void) return value;
                return self.fail(span, "a pointer can only change its type when the program runs", .{});
            },
            .panic => |operand| {
                const message = try self.eval(operand);
                return self.fail(span, "{s}", .{try self.checker.stringBytes(message)});
            },
            .matches => return .{ .bool = try self.holds(node) },
            .if_ => |if_| {
                if (try self.holds(if_.condition)) return self.eval(if_.then);
                return if (if_.else_) |else_| self.eval(else_) else .void;
            },
            .block => |block| return self.runBlock(block) catch |e| {
                return if (self.arrived(e, block, false)) self.jump.value else e;
            },
            .loop => |loop| {
                self.runLoop(node.span, loop) catch |e| if (!self.arrived(e, loop, false)) return e;
                return .void;
            },
            .switch_ => |switch_| return self.runSwitch(span, switch_) catch |e| {
                return if (self.arrived(e, switch_, false)) self.jump.value else e;
            },
        }
    }

    /// Whether the error is a jump to here.
    fn arrived(self: *const Interpreter, e: JumpError, target: ?*const anyopaque, is_continue: bool) bool {
        return e == error.Jump and self.jump.target == target and self.jump.is_continue == is_continue;
    }

    fn callFunction(self: *Interpreter, span: Span, function: *typed.Function, args: []const *Node) JumpError!Value {
        try self.step(span);
        const values = try self.checker.arena.alloc(Value, args.len);
        for (args, values) |arg, *value| value.* = try self.eval(arg);

        const trace = self.checker.trace;
        self.checker.trace = try self.checker.pushTrace(span);
        defer self.checker.trace = trace;
        try self.checker.needBody(function, span);

        const base = self.base;
        self.base = self.variables.items.len;
        defer {
            self.variables.shrinkRetainingCapacity(self.base);
            self.base = base;
        }
        for (function.params, values) |param, value| try self.declare(param, value);
        _ = self.eval(function.body) catch |e| return if (self.arrived(e, null, false)) self.jump.value else e;
        return .void;
    }

    // ---- Patterns ----

    /// Whether a condition is true. If it has a pattern, this declares the names.
    fn holds(self: *Interpreter, node: *const Node) JumpError!bool {
        if (node.kind != .matches) return (try self.eval(node)).bool;
        const matches = node.kind.matches;
        return self.match(matches.pattern.*, try self.place(matches.operand));
    }

    fn match(self: *Interpreter, pattern: typed.Pattern, value: *Value) Error!bool {
        if (!pattern.matches(value.*)) return false;
        try self.bindNames(pattern, value);
        return true;
    }

    fn bindNames(self: *Interpreter, pattern: typed.Pattern, value: *Value) Error!void {
        switch (pattern) {
            .bind => |bind| try self.declare(bind.local, if (bind.by_pointer) .{ .pointer = value } else value.*),
            .variant => |v| if (v.payload) |payload| try self.bindNames(payload.*, value.variant.payload.?),
            .any_of => |patterns| for (patterns) |p| if (p.matches(value.*)) return self.bindNames(p, value),
            else => {},
        }
    }

    // ---- Statements ----

    fn runBlock(self: *Interpreter, block: *const typed.Block) JumpError!Value {
        const first = self.defers.items.len;
        const value = self.runStatements(block) catch |e| {
            if (e != error.Jump) return e;
            const jump = self.jump;
            try self.runDefers(first, if (jump.target == null) jump.value else null);
            return self.leave(jump);
        };
        try self.runDefers(first, null);
        return value;
    }

    fn runStatements(self: *Interpreter, block: *const typed.Block) JumpError!Value {
        for (block.statements) |statement| try self.runStatement(statement);
        return if (block.value) |value| self.eval(value) else .void;
    }

    /// Runs and removes every `defer` from `first` on, the last one first.
    /// `returned` is what the function returns, if that is why.
    fn runDefers(self: *Interpreter, first: usize, returned: ?Value) JumpError!void {
        while (self.defers.items.len > first) {
            const deferred = self.defers.pop().?;
            if (deferred.pattern) |pattern| {
                const value = returned orelse continue;
                if (!try self.match(pattern, try self.create(value))) continue;
            }
            _ = try self.eval(deferred.body);
        }
    }

    fn runStatement(self: *Interpreter, statement: typed.Statement) JumpError!void {
        switch (statement) {
            .declare => |d| {
                const value = try self.eval(d.value);
                self.at = d.value.span;
                try self.declare(d.local, value);
            },
            .unwrap => |u| {
                const value = try self.place(u.operand);
                if (try self.match(u.pattern, value)) return;
                try self.bindNames(u.else_pattern, value);
                _ = try self.eval(u.else_);
                unreachable; // The checker made sure that `else` leaves.
            },
            .defer_ => |d| try self.defers.append(self.checker.arena, d),
            .assign => |a| {
                if (a.target.kind == .len) {
                    const slice = &(try self.place(a.target.kind.len)).slice;
                    const len = (try self.eval(a.value)).int;
                    if (slice.start + len > slice.array.type.array.len) {
                        return self.fail(a.target.span, "this slice has no room for {d} item(s)", .{len});
                    }
                    slice.len = @intCast(len);
                    return;
                }
                const target = try self.place(a.target);
                const value = try self.eval(a.value);
                self.at = a.value.span;
                store(target, try self.copy(value));
            },
            .expression => |node| _ = try self.eval(node),
            .return_ => |node| return self.leave(.{ .target = null, .value = if (node) |n| try self.eval(n) else .void }),
            .break_ => |b| return self.leave(.{
                .target = targetAddress(b.target),
                .value = if (b.value) |value| try self.eval(value) else .void,
            }),
            .continue_ => |c| return self.leave(.{
                .target = targetAddress(c.target),
                .is_continue = true,
                .value = if (c.value) |value| try self.eval(value) else .void,
            }),
        }
    }

    fn targetAddress(target: typed.Target) *const anyopaque {
        return switch (target) {
            inline else => |address| address,
        };
    }

    fn leave(self: *Interpreter, jump: Jump) error{Jump} {
        self.jump = jump;
        return error.Jump;
    }

    fn runBody(self: *Interpreter, loop: *const typed.Loop) JumpError!void {
        _ = self.eval(loop.body) catch |e| if (!self.arrived(e, loop, true)) return e;
    }

    fn runLoop(self: *Interpreter, span: Span, loop: *const typed.Loop) JumpError!void {
        const inputs = switch (loop.kind) {
            .while_ => |condition| {
                while (try self.holds(condition)) {
                    try self.step(span);
                    try self.runBody(loop);
                }
                return;
            },
            .for_ => |inputs| inputs,
        };

        const starts = try self.checker.arena.alloc(Value, inputs.len);
        var length: ?typed.Whole = null;
        for (inputs, starts) |input, *start| {
            var this_length: typed.Whole = undefined;
            switch (input.kind) {
                .items => |items| {
                    start.* = try self.eval(items.slice);
                    this_length = start.slice.len;
                },
                .range => |range| {
                    start.* = try self.eval(range.start);
                    const end = (try self.eval(range.end orelse continue)).int;
                    if (end < start.int) return self.fail(range.start.span, "this range ends before it starts", .{});
                    this_length = end - start.int;
                },
            }
            if (length != null and length.? != this_length) {
                return self.fail(loop.body.span, "the inputs of this loop have different lengths", .{});
            }
            length = this_length;
        }

        var i: u64 = 0;
        while (i < length.?) : (i += 1) {
            try self.step(span);
            for (inputs, starts) |input, start| switch (input.kind) {
                .range => try self.declare(input.local, .{ .int = fold.wrap(input.local.type.int, start.int + i) }),
                .items => |items| {
                    const item = try self.itemAt(start.slice.array.value, start.slice.start + i);
                    try self.declare(input.local, if (items.by_pointer) .{ .pointer = item } else item.*);
                },
            };
            try self.runBody(loop);
        }
    }

    fn runSwitch(self: *Interpreter, span: Span, switch_: *const typed.Switch) JumpError!Value {
        var operand = if (switch_.has_continue)
            try self.create(try self.eval(switch_.operand))
        else
            try self.place(switch_.operand);
        next: while (true) {
            try self.step(span);
            for (switch_.arms) |arm| {
                if (!try self.match(arm.pattern, operand)) continue;
                return self.eval(arm.body) catch |e| {
                    if (!self.arrived(e, switch_, true)) return e;
                    operand = try self.create(self.jump.value);
                    continue :next;
                };
            }
            unreachable; // The checker made sure that an arm matches.
        }
    }
};
