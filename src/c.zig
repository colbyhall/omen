//! Generates C from a checked program.
//!
//! In this language an expression can contain statements; in C it can't. So
//! `expr` writes any statements it needs to `out` first, and returns a C
//! expression for the value. C also leaves the order of operands open, so
//! `operands` saves earlier ones to a variable when a later one has effects.

const std = @import("std");
const typed = @import("typed.zig");
const Token = @import("tokenizer.zig").Token;

const Allocator = std.mem.Allocator;
const Node = typed.Node;
const Type = typed.Type;
const Error = error{OutOfMemory};

pub fn generate(arena: Allocator, program: typed.Program, path: []const u8, source: []const u8) Error![]const u8 {
    var g: Generator = .{ .arena = arena, .source = source };
    try g.out.print(arena, "static const char rt_file[] = {s};\n", .{try quoted(arena, path)});
    try g.out.appendSlice(arena, @embedFile("runtime.h"));
    try g.out.append(arena, '\n');

    for (program.globals) |global| {
        try g.out.print(arena, "static {s} {s} = {s};\n", .{
            cType(global.type), try g.name(global.name, global.id), try g.literal(global.type, global.value),
        });
    }
    for (program.functions) |function| try g.out.print(arena, "{s};\n", .{try g.signature(function)});
    for (program.functions) |function| {
        try g.out.print(arena, "\n{s} {{", .{try g.signature(function)});
        g.depth = 1;
        const value = try g.expr(function.body);
        std.debug.assert(function.body.type == .noreturn or value.len == 0);
        g.depth = 0;
        try g.line("}}\n", .{});
    }
    try g.out.print(arena, "\nint main(void) {{\n    {s}();\n    return 0;\n}}\n", .{
        try g.name(program.main.name, program.main.id),
    });
    return g.out.items;
}

const Generator = struct {
    arena: Allocator,
    source: []const u8,
    out: std.ArrayList(u8) = .empty,
    depth: usize = 0,
    next_temporary: u32 = 1,
    /// The loop that a plain C `break` or `continue` would act on.
    loop: ?*typed.Loop = null,
    /// Where the value of each block with a `break` goes.
    results: std.AutoHashMapUnmanaged(*typed.Block, []const u8) = .empty,
    /// Loops that need a label because something jumps out of an inner loop.
    break_labels: std.AutoHashMapUnmanaged(*typed.Loop, void) = .empty,
    continue_labels: std.AutoHashMapUnmanaged(*typed.Loop, void) = .empty,

    fn format(self: *Generator, comptime fmt: []const u8, args: anytype) Error![]const u8 {
        return std.fmt.allocPrint(self.arena, fmt, args);
    }

    fn line(self: *Generator, comptime fmt: []const u8, args: anytype) Error!void {
        try self.out.append(self.arena, '\n');
        try self.out.appendNTimes(self.arena, ' ', self.depth * 4);
        try self.out.print(self.arena, fmt, args);
    }

    /// The id keeps names apart from each other and from C's own.
    fn name(self: *Generator, text: []const u8, id: u32) Error![]const u8 {
        const clean = try self.arena.dupe(u8, text);
        for (clean) |*c| if (!std.ascii.isAlphanumeric(c.*)) {
            c.* = '_';
        };
        const prefix = if (clean.len == 0 or std.ascii.isDigit(clean[0])) "_" else "";
        return self.format("{s}{s}_{d}", .{ prefix, clean, id });
    }

    fn temporary(self: *Generator) Error![]const u8 {
        defer self.next_temporary += 1;
        return self.format("t{d}", .{self.next_temporary});
    }

    fn signature(self: *Generator, function: *const typed.Function) Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        try text.print(self.arena, "static {s} {s}(", .{ cType(function.return_type), try self.name(function.name, function.id) });
        for (function.params, 0..) |param, i| {
            if (i > 0) try text.appendSlice(self.arena, ", ");
            try text.print(self.arena, "{s} {s}", .{ cType(param.type), try self.name(param.name, param.id) });
        }
        if (function.params.len == 0) try text.appendSlice(self.arena, "void");
        try text.append(self.arena, ')');
        return text.items;
    }

    /// The line and column to report if this node panics.
    fn position(self: *Generator, node: *const Node) Error![]const u8 {
        const before = self.source[0..node.span.start];
        const line_start = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |i| i + 1 else 0;
        return self.format("{d}, {d}", .{ std.mem.count(u8, before, "\n") + 1, before.len - line_start + 1 });
    }

    fn literal(self: *Generator, t: Type, value: typed.Value) Error![]const u8 {
        switch (value) {
            .bool => |b| return if (b) "true" else "false",
            .int => |int| {
                const info = t.int;
                if (!info.signed) {
                    if (info.bits == 64) return self.format("UINT64_C({d})", .{int});
                    return self.format("(({s}){d}u)", .{ cType(t), int });
                }
                // `-9223372036854775808` is out of range in C before the minus.
                if (int == info.min()) return self.format("INT{d}_MIN", .{info.bits});
                if (info.bits == 32) return if (int < 0) self.format("({d})", .{int}) else self.format("{d}", .{int});
                return self.format("(({s}){d})", .{ cType(t), int });
            },
            .float => |float| {
                const text = if (std.math.isNan(float))
                    "__builtin_nan(\"\")"
                else if (std.math.isInf(float))
                    @as([]const u8, if (float > 0) "__builtin_inf()" else "-__builtin_inf()")
                else
                    try self.format("{e}", .{float});
                return self.format("(({s}){s})", .{ cType(t), text });
            },
            .void, .type, .function => unreachable,
        }
    }

    // ---- Expressions ----

    /// Writes the statements for `node` and returns its value, or an empty
    /// string if it has none.
    fn expr(self: *Generator, node: *const Node) Error![]const u8 {
        const text = try self.exprInner(node);
        // Never read, but whatever is around it still has to be valid C.
        return if (node.type == .noreturn and text.len == 0) "0" else text;
    }

    fn exprInner(self: *Generator, node: *const Node) Error![]const u8 {
        const t = cType(node.type);
        switch (node.kind) {
            .constant => |value| return self.literal(node.type, value),
            .local => |local| return self.name(local.name, local.id),
            .global => |global| return self.name(global.name, global.id),
            .widen => |operand| return self.format("(({s}){s})", .{ t, try self.expr(operand) }),
            .truncate => |operand| return self.format("(({s}){s})", .{ t, try self.expr(operand) }),
            .cast => |operand| {
                const value = try self.expr(operand);
                if (node.type == .float) return self.format("(({s}){s})", .{ t, value });
                const from = switch (operand.type) {
                    .float => "float",
                    .int => |int| if (int.signed) "signed" else "unsigned",
                    else => unreachable,
                };
                return self.format("rt_from_{s}_{f}({s}, {s})", .{ from, node.type, value, try self.position(node) });
            },
            .negate => |operand| {
                const value = try self.expr(operand);
                if (node.type == .float) return self.format("(-{s})", .{value});
                return self.format("rt_sub_{f}(0, {s}, {s})", .{ node.type, value, try self.position(node) });
            },
            .not => |operand| return self.format("(!{s})", .{try self.expr(operand)}),
            .bit_not => |operand| return self.format("(({s})~{s})", .{ t, try self.expr(operand) }),
            .arithmetic => |binary| return self.arithmetic(node, binary),
            .compare => |binary| {
                const sides = try self.operands(&.{ binary.left, binary.right });
                return self.format("({s} {s} {s})", .{ sides[0], cOperator(binary.op), sides[1] });
            },
            .logical => |binary| {
                const left = try self.expr(binary.left);
                self.depth += 1;
                const right = try self.capture(binary.right);
                self.depth -= 1;
                if (right.statements.len == 0) {
                    return self.format("({s} {s} {s})", .{ left, cOperator(binary.op), right.value });
                }
                const result = try self.temporary();
                try self.line("bool {s} = {s};", .{ result, left });
                try self.line("if ({s}{s}) {{", .{ if (binary.op == .pipe_pipe) "!" else "", result });
                try self.out.appendSlice(self.arena, right.statements);
                self.depth += 1;
                if (binary.right.type != .noreturn) try self.line("{s} = {s};", .{ result, right.value });
                self.depth -= 1;
                try self.line("}}", .{});
                return result;
            },
            .call => |call| {
                const args = try self.operands(call.args);
                const text = try self.format("{s}({s})", .{
                    try self.name(call.function.name, call.function.id),
                    try std.mem.join(self.arena, ", ", args),
                });
                if (node.type != .void) return text;
                try self.line("{s};", .{text});
                return "";
            },
            .print => |operand| {
                const value = try self.expr(operand);
                const kind = switch (operand.type) {
                    .int => |int| if (int.signed) "signed" else "unsigned",
                    .float => |bits| if (bits == 32) "f32" else "f64",
                    .bool, .noreturn => "bool",
                    else => unreachable,
                };
                try self.line("rt_print_{s}({s});", .{ kind, value });
                return "";
            },
            .if_ => |if_| {
                const condition = try self.expr(if_.condition);
                self.depth += 1;
                const then = try self.capture(if_.then);
                const else_: ?Captured = if (if_.else_) |e| try self.capture(e) else null;
                self.depth -= 1;
                const has_value = node.type != .void and node.type != .noreturn;
                if (has_value and then.statements.len == 0 and else_.?.statements.len == 0) {
                    return self.format("({s} ? {s} : {s})", .{ condition, then.value, else_.?.value });
                }
                const result = if (has_value) try self.temporary() else "";
                if (has_value) try self.line("{s} {s};", .{ t, result });
                try self.line("if ({s}) {{", .{condition});
                try self.branch(then, if_.then, result);
                if (else_) |captured| {
                    try self.line("}} else {{", .{});
                    try self.branch(captured, if_.else_.?, result);
                }
                try self.line("}}", .{});
                return result;
            },
            .block => |block| return self.blockExpr(node, block),
            .loop => |loop| {
                try self.loopStatement(loop);
                return "";
            },
        }
    }

    fn arithmetic(self: *Generator, node: *const Node, binary: Node.Binary) Error![]const u8 {
        const t = cType(node.type);
        const sides = try self.operands(&.{ binary.left, binary.right });
        if (node.type == .float) {
            if (binary.op == .percent) return self.format("(({s})__builtin_fmod({s}, {s}))", .{ t, sides[0], sides[1] });
            return self.format("(({s})({s} {s} {s}))", .{ t, sides[0], cOperator(binary.op), sides[1] });
        }
        const helper, const can_panic = switch (binary.op) {
            .ampersand, .pipe, .caret => {
                return self.format("(({s})({s} {s} {s}))", .{ t, sides[0], cOperator(binary.op), sides[1] });
            },
            .plus => .{ "add", true },
            .minus => .{ "sub", true },
            .star => .{ "mul", true },
            .slash => .{ "div", true },
            .percent => .{ "rem", true },
            .less_less => .{ "shl", true },
            .greater_greater => .{ "shr", true },
            .plus_percent => .{ "addwrap", false },
            .minus_percent => .{ "subwrap", false },
            .star_percent => .{ "mulwrap", false },
            .plus_pipe => .{ "addsat", false },
            .minus_pipe => .{ "subsat", false },
            .star_pipe => .{ "mulsat", false },
            else => unreachable,
        };
        if (!can_panic) return self.format("rt_{s}_{f}({s}, {s})", .{ helper, node.type, sides[0], sides[1] });
        return self.format("rt_{s}_{f}({s}, {s}, {s})", .{
            helper, node.type, sides[0], sides[1], try self.position(node),
        });
    }

    fn operands(self: *Generator, nodes: []const *Node) Error![]const []const u8 {
        const values = try self.arena.alloc([]const u8, nodes.len);
        for (nodes, values, 0..) |node, *value, i| {
            value.* = try self.expr(node);
            if (node.kind == .constant or node.type == .noreturn) continue;
            if (node.kind == .local and !node.kind.local.is_var) continue;
            for (nodes[i + 1 ..]) |later| {
                if (!hasEffects(later)) continue;
                const saved = try self.temporary();
                try self.line("{s} {s} = {s};", .{ cType(node.type), saved, value.* });
                value.* = saved;
                break;
            }
        }
        return values;
    }

    const Captured = struct { statements: []const u8, value: []const u8 };

    /// Like `expr`, but keeps the statements apart so they can go in braces.
    fn capture(self: *Generator, node: *const Node) Error!Captured {
        const saved = self.out;
        self.out = .empty;
        const value = try self.expr(node);
        const statements = self.out.items;
        self.out = saved;
        return .{ .statements = statements, .value = value };
    }

    fn branch(self: *Generator, captured: Captured, node: *const Node, result: []const u8) Error!void {
        try self.out.appendSlice(self.arena, captured.statements);
        self.depth += 1;
        defer self.depth -= 1;
        if (result.len > 0 and node.type != .noreturn) try self.line("{s} = {s};", .{ result, captured.value });
    }

    fn blockExpr(self: *Generator, node: *const Node, block: *typed.Block) Error![]const u8 {
        const has_value = node.type != .void and node.type != .noreturn;
        if (!block.has_break) {
            for (block.statements) |s| try self.statement(s);
            if (block.value) |value| {
                const text = try self.expr(value);
                if (has_value) return text;
            }
            return "";
        }
        const result = if (has_value) try self.temporary() else "";
        if (has_value) try self.line("{s} {s};", .{ cType(node.type), result });
        try self.results.put(self.arena, block, result);
        for (block.statements) |s| try self.statement(s);
        if (block.value) |value| {
            const text = try self.expr(value);
            if (has_value and value.type != .noreturn) try self.line("{s} = {s};", .{ result, text });
        }
        try self.line("end_{d}:;", .{block.id});
        return result;
    }

    fn loopStatement(self: *Generator, loop: *typed.Loop) Error!void {
        const outer = self.loop;
        self.loop = loop;
        defer self.loop = outer;

        self.depth += 1;
        const condition = try self.capture(loop.condition);
        const body = try self.capture(loop.body);
        self.depth -= 1;

        if (condition.statements.len == 0) {
            try self.line("while ({s}) {{", .{condition.value});
        } else {
            // The statements have to run again before each check.
            try self.line("while (true) {{", .{});
            try self.out.appendSlice(self.arena, condition.statements);
            self.depth += 1;
            try self.line("if (!{s}) break;", .{condition.value});
            self.depth -= 1;
        }
        try self.out.appendSlice(self.arena, body.statements);
        if (self.continue_labels.contains(loop)) try self.line("next_{d}:;", .{loop.id});
        try self.line("}}", .{});
        if (self.break_labels.contains(loop)) try self.line("end_{d}:;", .{loop.id});
    }

    // ---- Statements ----

    fn statement(self: *Generator, s: typed.Statement) Error!void {
        switch (s) {
            .declare => |d| {
                const value = try self.expr(d.value);
                try self.line("{s} {s} = {s};", .{ cType(d.local.type), try self.name(d.local.name, d.local.id), value });
            },
            .assign => |a| {
                const value = try self.expr(a.value);
                try self.line("{s} = {s};", .{ try self.expr(a.target), value });
            },
            .expression => |node| {
                const value = try self.expr(node);
                if (value.len > 0 and node.type != .noreturn) try self.line("(void){s};", .{value});
            },
            .return_ => |node| {
                const value = if (node) |n| try self.expr(n) else "";
                if (value.len > 0) try self.line("return {s};", .{value}) else try self.line("return;", .{});
            },
            .break_ => |b| switch (b.target) {
                .loop => |loop| {
                    if (loop == self.loop) return self.line("break;", .{});
                    try self.break_labels.put(self.arena, loop, {});
                    try self.line("goto end_{d};", .{loop.id});
                },
                .block => |block| {
                    if (b.value) |node| {
                        const value = try self.expr(node);
                        const result = self.results.get(block).?;
                        if (result.len > 0 and node.type != .noreturn) try self.line("{s} = {s};", .{ result, value });
                    }
                    try self.line("goto end_{d};", .{block.id});
                },
            },
            .continue_ => |loop| {
                if (loop == self.loop) return self.line("continue;", .{});
                try self.continue_labels.put(self.arena, loop, {});
                try self.line("goto next_{d};", .{loop.id});
            },
        }
    }
};

/// Whether evaluating this can change a variable, print, or jump elsewhere.
fn hasEffects(node: *const Node) bool {
    return switch (node.kind) {
        .constant, .local, .global => false,
        .widen, .cast, .truncate, .negate, .not, .bit_not => |operand| hasEffects(operand),
        .arithmetic, .compare, .logical => |binary| hasEffects(binary.left) or hasEffects(binary.right),
        .if_ => |if_| hasEffects(if_.condition) or hasEffects(if_.then) or
            (if_.else_ != null and hasEffects(if_.else_.?)),
        .call, .print, .block, .loop => true,
    };
}

fn cType(t: Type) []const u8 {
    return switch (t) {
        .int => |int| switch (int.bits) {
            8 => if (int.signed) "int8_t" else "uint8_t",
            16 => if (int.signed) "int16_t" else "uint16_t",
            32 => if (int.signed) "int32_t" else "uint32_t",
            64 => if (int.signed) "int64_t" else "uint64_t",
            else => unreachable,
        },
        .float => |bits| if (bits == 32) "float" else "double",
        .bool => "bool",
        .void, .noreturn => "void",
        .comptime_int, .comptime_float, .type, .function => unreachable,
    };
}

fn cOperator(op: Token.Tag) []const u8 {
    return switch (op) {
        .plus => "+",
        .minus => "-",
        .star => "*",
        .slash => "/",
        .ampersand => "&",
        .pipe => "|",
        .caret => "^",
        .ampersand_ampersand => "&&",
        .pipe_pipe => "||",
        .equal_equal => "==",
        .bang_equal => "!=",
        .less => "<",
        .less_equal => "<=",
        .greater => ">",
        .greater_equal => ">=",
        else => unreachable,
    };
}

fn quoted(arena: Allocator, text: []const u8) Error![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    try result.append(arena, '"');
    for (text) |c| {
        // Three octal digits can't run into the next character, unlike hex.
        if (std.ascii.isAlphanumeric(c) or c == '/' or c == '.' or c == '_' or c == '-' or c == ' ') {
            try result.append(arena, c);
        } else try result.print(arena, "\\{o:0>3}", .{c});
    }
    try result.append(arena, '"');
    return result.items;
}
