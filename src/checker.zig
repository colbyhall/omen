//! Resolves names, works out types, and folds constants. Each function is
//! checked on its own, so one mistake doesn't hide mistakes elsewhere.
//!
//! An expression whose value is known has a `constant` node. Types are values
//! like any other, so `const Id = u32;` needs nothing special.

const std = @import("std");
const ast = @import("ast.zig");
const typed = @import("typed.zig");
const Diagnostic = @import("parser.zig").Diagnostic;
const Token = @import("tokenizer.zig").Token;

const Allocator = std.mem.Allocator;
const Span = ast.Span;
const Type = typed.Type;
const Value = typed.Value;
const Node = typed.Node;

pub const Error = error{ CheckFailed, OutOfMemory };

/// Returns null after adding to `diagnostics` if the program has mistakes.
pub fn check(arena: Allocator, file: ast.Container, diagnostics: *std.ArrayList(Diagnostic)) error{OutOfMemory}!?typed.Program {
    var checker: Checker = .{ .arena = arena, .diagnostics = diagnostics };
    return checker.program(file) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.CheckFailed => null,
    };
}

const Scope = struct {
    parent: ?*Scope,
    /// Null outside functions.
    function: ?*typed.Function,
    names: std.StringHashMapUnmanaged(Entry) = .empty,
};

const Entry = union(enum) {
    constant: struct { type: Type, value: Value },
    local: *typed.Local,
    global: *Declaration,
};

/// Something declared outside any function. Worked out when first used, so the
/// order in the file doesn't matter.
const Declaration = struct {
    source: ast.Declaration,
    name: []const u8,
    state: enum { waiting, working, done, failed } = .waiting,
    type: Type = .void,
    value: Value = .void,
    /// Set for a `var`.
    global: ?*typed.Global = null,
};

const Pending = struct { function: *typed.Function, body: *ast.Block, scope: *Scope };

/// Something a `break` or `continue` can refer to.
const Target = struct {
    parent: ?*Target,
    label: ?[]const u8,
    kind: typed.Target,
    /// For a labeled block: what its value should be, once known.
    type: ?Type = null,
};

const Checker = struct {
    arena: Allocator,
    diagnostics: *std.ArrayList(Diagnostic),
    pending: std.ArrayList(Pending) = .empty,
    functions: std.ArrayList(*typed.Function) = .empty,
    globals: std.ArrayList(*typed.Global) = .empty,
    next_id: u32 = 1,

    scope: *Scope = undefined,
    function: ?*typed.Function = null,
    target: ?*Target = null,

    // ---- Helpers ----

    fn fail(self: *Checker, span: Span, comptime format: []const u8, args: anytype) Error {
        try self.diagnostics.append(self.arena, .{
            .span = span,
            .message = try std.fmt.allocPrint(self.arena, format, args),
        });
        return error.CheckFailed;
    }

    fn unsupported(self: *Checker, span: Span, what: []const u8) Error {
        return self.fail(span, "{s} not supported by the compiler yet", .{what});
    }

    fn newId(self: *Checker) u32 {
        defer self.next_id += 1;
        return self.next_id;
    }

    fn create(self: *Checker, value: anytype) Error!*@TypeOf(value) {
        const pointer = try self.arena.create(@TypeOf(value));
        pointer.* = value;
        return pointer;
    }

    fn node(self: *Checker, span: Span, t: Type, kind: Node.Kind) Error!*Node {
        return self.create(Node{ .span = span, .type = t, .kind = kind });
    }

    fn constant(self: *Checker, span: Span, t: Type, value: Value) Error!*Node {
        return self.node(span, t, .{ .constant = value });
    }

    // ---- Names ----

    fn pushScope(self: *Checker) Error!void {
        self.scope = try self.create(Scope{ .parent = self.scope, .function = self.function });
    }

    fn popScope(self: *Checker) void {
        self.scope = self.scope.parent.?;
    }

    fn declare(self: *Checker, span: Span, name: []const u8, entry: Entry) Error!void {
        if (std.mem.eql(u8, name, "_")) return self.fail(span, "'_' can't be used as a name", .{});
        if (Type.named(name) != null) return self.fail(span, "'{s}' is the name of a built-in type", .{name});
        const result = try self.scope.names.getOrPut(self.arena, name);
        if (result.found_existing) return self.fail(span, "'{s}' is already declared here", .{name});
        result.value_ptr.* = entry;
    }

    fn checkName(self: *Checker, span: Span, name: []const u8) Error!*Node {
        if (Type.named(name)) |t| return self.constant(span, .type, .{ .type = t });
        var scope: ?*Scope = self.scope;
        while (scope) |s| : (scope = s.parent) {
            const entry = s.names.get(name) orelse continue;
            switch (entry) {
                .constant => |c| return self.constant(span, c.type, c.value),
                .local => |local| {
                    if (local.function != self.function) {
                        return self.fail(span, "'{s}' belongs to the function around this one; functions don't capture", .{name});
                    }
                    return self.node(span, local.type, .{ .local = local });
                },
                .global => |declaration| {
                    try self.resolve(declaration, span);
                    if (declaration.global) |global| return self.node(span, global.type, .{ .global = global });
                    return self.constant(span, declaration.type, declaration.value);
                },
            }
        }
        if (std.mem.eql(u8, name, "_")) return self.fail(span, "'_' can only be assigned to", .{});
        return self.fail(span, "unknown name '{s}'", .{name});
    }

    // ---- Outside functions ----

    fn program(self: *Checker, file: ast.Container) Error!typed.Program {
        const file_scope = try self.create(Scope{ .parent = null, .function = null });
        self.scope = file_scope;

        var declarations: std.ArrayList(*Declaration) = .empty;
        for (file.members) |member| switch (member) {
            .declaration => |d| {
                const declaration = try self.create(Declaration{
                    .source = d.declaration,
                    .name = d.declaration.target.name,
                });
                self.declare(d.declaration.span, declaration.name, .{ .global = declaration }) catch |e| {
                    if (e == error.OutOfMemory) return e;
                    continue;
                };
                try declarations.append(self.arena, declaration);
            },
            .field => |f| {
                const e = self.unsupported(f.span, "fields of a file are");
                if (e == error.OutOfMemory) return e;
            },
            .comptime_ => |b| {
                const e = self.unsupported(b.span, "comptime blocks are");
                if (e == error.OutOfMemory) return e;
            },
        };

        for (declarations.items) |declaration| {
            self.resolve(declaration, declaration.source.span) catch |e| {
                if (e == error.OutOfMemory) return e;
            };
        }

        // Checking a body can add more functions to the end of the list.
        var i: usize = 0;
        while (i < self.pending.items.len) : (i += 1) {
            self.checkBody(self.pending.items[i]) catch |e| {
                if (e == error.OutOfMemory) return e;
            };
        }

        if (self.diagnostics.items.len > 0) return error.CheckFailed;
        self.scope = file_scope;
        self.function = null;
        const main = file_scope.names.get("main") orelse
            return self.fail(.{ .start = 0, .end = 0 }, "the program needs a 'main' function", .{});
        const declaration = main.global;
        if (declaration.value != .function) return self.fail(declaration.source.span, "'main' must be a function", .{});
        const function = declaration.value.function;
        if (function.params.len != 0 or function.return_type != .void) {
            return self.fail(declaration.source.span, "'main' must be 'fn() void'", .{});
        }
        return .{ .globals = self.globals.items, .functions = self.functions.items, .main = function };
    }

    fn resolve(self: *Checker, declaration: *Declaration, used_at: Span) Error!void {
        switch (declaration.state) {
            .done => return,
            .failed => return error.CheckFailed, // Already reported.
            .working => return self.fail(used_at, "the value of '{s}' depends on itself", .{declaration.name}),
            .waiting => {},
        }
        declaration.state = .working;
        errdefer declaration.state = .failed;

        const saved = .{ self.scope, self.function, self.target };
        defer self.scope, self.function, self.target = saved;
        while (self.scope.parent) |parent| self.scope = parent;
        self.function = null;
        self.target = null;

        const source = declaration.source;
        const value = try self.declaredValue(source, declaration.name);
        const known = value.constant() orelse {
            return self.fail(value.span, "the value of '{s}' has to be known while compiling, and calls can't run then yet", .{declaration.name});
        };
        declaration.type = value.type;
        declaration.value = known;
        if (source.is_var) {
            const global = try self.create(typed.Global{
                .id = self.newId(),
                .name = declaration.name,
                .type = value.type,
                .value = known,
            });
            try self.globals.append(self.arena, global);
            declaration.global = global;
        }
        declaration.state = .done;
    }

    /// The value of `const name: T = value` as a `T`.
    fn declaredValue(self: *Checker, source: ast.Declaration, name: []const u8) Error!*Node {
        if (source.is_comptime) return self.unsupported(source.span, "comptime variables are");
        const value = if (source.type) |t| value: {
            const wanted = try self.runtimeType(t);
            break :value try self.checkAs(source.value, wanted);
        } else if (source.value.kind == .function)
            try self.checkFunction(source.value, name)
        else
            try self.checkExpr(source.value, null);

        const needs_type = value.type.isComptimeOnly() and (source.is_var or value.constant() == null);
        if (needs_type and value.type.isNumber()) {
            const keyword = if (source.is_var) "var" else "const";
            return self.fail(source.value.span, "'{s}' needs a type, as in '{s} {s}: i32 = ...'", .{ name, keyword, name });
        }
        if (needs_type) return self.fail(source.value.span, "a variable can't hold {f}; use 'const'", .{value.type});
        if (value.type == .void) return self.fail(source.value.span, "this has no value to give '{s}'", .{name});
        return value;
    }

    // ---- Functions ----

    fn checkFunction(self: *Checker, expr: *const ast.Expr, name: []const u8) Error!*Node {
        const source = expr.kind.function;
        const body = source.body orelse return self.unsupported(expr.span, "function types are");
        const function = try self.create(typed.Function{
            .id = self.newId(),
            .name = name,
            .params = &.{},
            .return_type = .void,
        });
        const scope = try self.create(Scope{ .parent = self.scope, .function = function });

        const params = try self.arena.alloc(*typed.Local, source.params.len);
        for (source.params, params) |param, *slot| {
            if (param.is_comptime) return self.unsupported(param.type.span, "comptime parameters are");
            if (param.type.kind == .identifier and std.mem.eql(u8, param.type.kind.identifier, "anytype")) {
                return self.unsupported(param.type.span, "'anytype' is");
            }
            const t = try self.runtimeType(param.type);
            if (t == .void) return self.fail(param.type.span, "a parameter can't be 'void'", .{});
            slot.* = try self.create(typed.Local{
                .id = self.newId(),
                .name = param.name.?,
                .type = t,
                .is_var = false,
                .function = function,
            });
        }
        function.params = params;
        function.return_type = try self.runtimeType(source.return_type);

        const saved = self.scope;
        defer self.scope = saved;
        self.scope = scope;
        for (source.params, params) |param, local| try self.declare(param.type.span, local.name, .{ .local = local });

        try self.functions.append(self.arena, function);
        try self.pending.append(self.arena, .{ .function = function, .body = body, .scope = scope });
        return self.constant(expr.span, .function, .{ .function = function });
    }

    fn checkBody(self: *Checker, pending: Pending) Error!void {
        const function = pending.function;
        self.function = function;
        self.scope = pending.scope;
        self.target = null;
        const body = try self.checkBlock(pending.body, .void);
        if (body.type != .noreturn and function.return_type != .void) {
            const end = pending.body.span.end;
            return self.fail(.{ .start = end - 1, .end = end }, "'{s}' can reach its end without returning {f}", .{
                function.name, function.return_type,
            });
        }
        function.body = body;
    }

    // ---- Statements ----

    fn checkBlock(self: *Checker, source: *const ast.Block, expected: ?Type) Error!*Node {
        try self.pushScope();
        defer self.popScope();
        const block = try self.create(typed.Block{ .id = self.newId(), .statements = &.{}, .value = null });
        var target: Target = .{
            .parent = self.target,
            .label = source.label,
            .kind = .{ .block = block },
            .type = expected,
        };
        if (source.label != null) self.target = &target;
        defer self.target = target.parent;

        var statements: std.ArrayList(typed.Statement) = .empty;
        var leaves = false;
        for (source.statements) |statement| {
            if (try self.checkStatement(statement, &statements)) leaves = true;
        }
        block.statements = statements.items;

        var t: Type = if (leaves) .noreturn else .void;
        if (source.value) |value| {
            block.value = try self.checkExpr(value, target.type);
            if (block.has_break) block.value = try self.breakValue(&target, block.value.?);
            if (statements.items.len == 0 and !block.has_break) return block.value.?;
            // After something like `return`, the value can't be reached.
            if (leaves) block.value = null else t = block.value.?.type;
        } else if (block.has_break and !leaves and target.type != null and target.type.? != .void) {
            return self.fail(source.span, "this block can reach its end without a value", .{});
        }
        if (block.has_break) t = target.type orelse .void;
        return self.node(source.span, t, .{ .block = block });
    }

    /// Every value a labeled block can have must be of one type.
    fn breakValue(self: *Checker, target: *Target, value: *Node) Error!*Node {
        if (value.type == .noreturn) return value;
        if (target.type) |t| return self.coerce(value, t);
        if (value.type.isComptimeOnly()) {
            return self.fail(value.span, "give the result of this block a type, as in 'const x: i32 = ...'", .{});
        }
        target.type = value.type;
        return value;
    }

    /// Returns whether the code after the statement can't be reached.
    fn checkStatement(self: *Checker, statement: ast.Statement, out: *std.ArrayList(typed.Statement)) Error!bool {
        switch (statement.kind) {
            .declaration => |source| {
                const name = switch (source.target) {
                    .name => |name| name,
                    .pattern => |p| return self.unsupported(p.span, "patterns are"),
                };
                const value = try self.declaredValue(source, name);
                if (!source.is_var) if (value.constant()) |known| {
                    try self.declare(source.span, name, .{ .constant = .{ .type = value.type, .value = known } });
                    return false;
                };
                const function = self.function orelse return self.fail(statement.span, "this only works inside a function", .{});
                const local = try self.create(typed.Local{
                    .id = self.newId(),
                    .name = name,
                    .type = value.type,
                    .is_var = source.is_var,
                    .function = function,
                });
                if (value.type == .noreturn) {
                    try out.append(self.arena, .{ .expression = value });
                    return true;
                }
                try self.declare(source.span, name, .{ .local = local });
                try out.append(self.arena, .{ .declare = .{ .local = local, .value = value } });
                return false;
            },
            .assign => |source| return self.checkAssign(statement.span, source.op, source.target, source.value, out),
            .defer_ => return self.unsupported(statement.span, "'defer' is"),
            .return_ => |source| {
                const function = self.function orelse return self.fail(statement.span, "'return' only works inside a function", .{});
                var value: ?*Node = null;
                if (source) |expr| {
                    if (function.return_type == .void) {
                        return self.fail(expr.span, "'{s}' returns nothing, so 'return' can't have a value", .{function.name});
                    }
                    value = try self.checkAs(expr, function.return_type);
                } else if (function.return_type != .void) {
                    return self.fail(statement.span, "'{s}' has to return {f}", .{ function.name, function.return_type });
                }
                try out.append(self.arena, .{ .return_ = value });
                return true;
            },
            .break_ => |jump| {
                const target = try self.findTarget(statement.span, "break", jump.label);
                switch (target.kind) {
                    .loop => |loop| {
                        if (jump.value) |value| return self.fail(value.span, "a loop has no value, so 'break' can't give it one", .{});
                        loop.has_break = true;
                        try out.append(self.arena, .{ .break_ = .{ .target = target.kind, .value = null } });
                    },
                    .block => |block| {
                        var value: ?*Node = null;
                        if (jump.value) |source| {
                            value = try self.breakValue(target, try self.checkExpr(source, target.type));
                        } else if (target.type != null and target.type.? != .void) {
                            return self.fail(statement.span, "this 'break' needs a value of type {f}", .{target.type.?});
                        } else {
                            target.type = .void;
                        }
                        block.has_break = true;
                        try out.append(self.arena, .{ .break_ = .{ .target = target.kind, .value = value } });
                    },
                }
                return true;
            },
            .continue_ => |jump| {
                if (jump.value) |value| return self.unsupported(value.span, "'continue' with a value is");
                const target = try self.findTarget(statement.span, "continue", jump.label);
                switch (target.kind) {
                    .loop => |loop| try out.append(self.arena, .{ .continue_ = loop }),
                    .block => return self.fail(statement.span, "'continue' needs a loop, and '{s}' is a block", .{jump.label.?}),
                }
                return true;
            },
            .expression => |source| {
                const value = try self.checkAs(source, .void);
                try out.append(self.arena, .{ .expression = value });
                return value.type == .noreturn;
            },
        }
    }

    fn findTarget(self: *Checker, span: Span, what: []const u8, label: ?[]const u8) Error!*Target {
        var next = self.target;
        while (next) |target| : (next = target.parent) {
            if (label) |wanted| {
                if (target.label != null and std.mem.eql(u8, target.label.?, wanted)) return target;
            } else if (target.kind == .loop) return target;
        }
        if (label) |wanted| return self.fail(span, "nothing around this is labeled '{s}'", .{wanted});
        return self.fail(span, "'{s}' only works inside a loop", .{what});
    }

    fn checkAssign(
        self: *Checker,
        span: Span,
        op: Token.Tag,
        target_source: *const ast.Expr,
        value_source: *const ast.Expr,
        out: *std.ArrayList(typed.Statement),
    ) Error!bool {
        if (target_source.kind == .identifier and std.mem.eql(u8, target_source.kind.identifier, "_")) {
            if (op != .equal) return self.fail(target_source.span, "'_' only works with '='", .{});
            const value = try self.checkExpr(value_source, null);
            if (value.type == .void) return self.fail(value.span, "this has no value to ignore", .{});
            if (value.constant() == null) try out.append(self.arena, .{ .expression = try self.withDefaultType(value) });
            return value.type == .noreturn;
        }
        const target = try self.checkExpr(target_source, null);
        const is_var = switch (target.kind) {
            .local => |local| local.is_var,
            .global => true,
            else => false,
        };
        if (!is_var) {
            if (target_source.kind != .identifier) return self.fail(target.span, "this can't be assigned to", .{});
            return self.fail(target.span, "'{s}' can't be changed; only a 'var' can", .{target_source.kind.identifier});
        }
        const value = if (compoundOperator(op)) |plain| value: {
            const right = try self.checkExpr(value_source, target.type);
            const current = try self.node(target.span, target.type, target.kind);
            break :value try self.coerce(try self.arithmetic(span, plain, current, right), target.type);
        } else try self.checkAs(value_source, target.type);
        if (value.type == .noreturn) {
            try out.append(self.arena, .{ .expression = value });
            return true;
        }
        try out.append(self.arena, .{ .assign = .{ .target = target, .value = value } });
        return false;
    }

    // ---- Expressions ----

    fn checkAs(self: *Checker, expr: *const ast.Expr, t: Type) Error!*Node {
        return self.coerce(try self.checkExpr(expr, t), t);
    }

    fn typeValue(self: *Checker, expr: *const ast.Expr) Error!Type {
        const value = try self.checkExpr(expr, .type);
        if (value.type != .type) return self.fail(expr.span, "expected a type, found {f}", .{value.type});
        const known = value.constant() orelse return self.fail(expr.span, "this type has to be known while compiling", .{});
        return known.type;
    }

    /// A type that a value can have while the program runs.
    fn runtimeType(self: *Checker, expr: *const ast.Expr) Error!Type {
        const t = try self.typeValue(expr);
        if (t == .type) return self.unsupported(expr.span, "values of type 'type' are");
        return t;
    }

    /// `expected` is only a hint; the result can have another type.
    fn checkExpr(self: *Checker, expr: *const ast.Expr, expected: ?Type) Error!*Node {
        const span = expr.span;
        switch (expr.kind) {
            .identifier => |name| return self.checkName(span, name),
            .number => |text| {
                const is_hex = std.mem.startsWith(u8, text, "0x");
                if (!is_hex and std.mem.indexOfAny(u8, text, ".eE") != null) {
                    const value = std.fmt.parseFloat(f64, text) catch return self.fail(span, "'{s}' is not a valid number", .{text});
                    return self.constant(span, .comptime_float, .{ .float = value });
                }
                const value = std.fmt.parseInt(i128, text, 0) catch return self.fail(span, "this number is too big", .{});
                return self.constant(span, .comptime_int, .{ .int = value });
            },
            .char => |text| {
                const value = decodeChar(text[1 .. text.len - 1]) orelse
                    return self.fail(span, "this has to be a single character", .{});
                return self.constant(span, .comptime_int, .{ .int = value });
            },
            .bool => |value| return self.constant(span, .bool, .{ .bool = value }),
            .unary => |unary| return self.checkUnary(span, unary.op, unary.operand, expected),
            .binary => |binary| switch (binary.op) {
                .ampersand_ampersand, .pipe_pipe => {
                    const left = try self.checkAs(binary.left, .bool);
                    const right = try self.checkAs(binary.right, .bool);
                    const is_and = binary.op == .ampersand_ampersand;
                    if (left.constant()) |known| {
                        if (known.bool == is_and) return right;
                        return self.constant(span, .bool, known);
                    }
                    return self.node(span, .bool, .{ .logical = .{ .op = binary.op, .left = left, .right = right } });
                },
                .equal_equal, .bang_equal, .less, .less_equal, .greater, .greater_equal => {
                    const left = try self.checkExpr(binary.left, null);
                    const right = try self.checkExpr(binary.right, left.type);
                    return self.compare(span, binary.op, left, right);
                },
                .plus_plus => return self.unsupported(span, "'++' is"),
                else => {
                    const hint = if (expected != null and expected.?.isNumber()) expected else null;
                    const left = try self.checkExpr(binary.left, hint);
                    const right = try self.checkExpr(binary.right, hint);
                    return self.arithmetic(span, binary.op, left, right);
                },
            },
            .call => |call| return self.checkCall(span, call.callee, call.args),
            .function => return self.checkFunction(expr, "anonymous"),
            .block => |block| return self.checkBlock(block, expected),
            .if_ => |source| {
                const condition = switch (source.condition) {
                    .value => |value| try self.checkAs(value, .bool),
                    .binding => |b| return self.unsupported(b.pattern.span, "patterns are"),
                };
                var then = try self.checkBlock(source.then, if (source.else_ == null) .void else expected);
                const else_source = source.else_ orelse {
                    then = try self.coerce(then, .void);
                    return self.node(span, .void, .{ .if_ = .{ .condition = condition, .then = then, .else_ = null } });
                };
                var else_ = try self.checkExpr(else_source, expected);
                const t = expected orelse try self.commonType(span, then, else_);
                // A mismatch with `expected` is reported by whoever expected it,
                // except that the branch is a better place to point.
                then = try self.coerce(then, t);
                else_ = try self.coerce(else_, t);
                if (condition.constant()) |known| {
                    const taken = if (known.bool) then else else_;
                    if (taken.kind == .constant) return taken;
                }
                const both_leave = then.type == .noreturn and else_.type == .noreturn;
                return self.node(span, if (both_leave) .noreturn else t, .{
                    .if_ = .{ .condition = condition, .then = then, .else_ = else_ },
                });
            },
            .while_ => |source| {
                const condition = switch (source.condition) {
                    .value => |value| try self.checkAs(value, .bool),
                    .binding => |b| return self.unsupported(b.pattern.span, "patterns are"),
                };
                const loop = try self.create(typed.Loop{ .id = self.newId(), .condition = condition, .body = undefined });
                var target: Target = .{ .parent = self.target, .label = source.label, .kind = .{ .loop = loop } };
                self.target = &target;
                defer self.target = target.parent;
                loop.body = try self.coerce(try self.checkBlock(source.body, .void), .void);
                const forever = condition.constant() != null and condition.constant().?.bool and !loop.has_break;
                return self.node(span, if (forever) .noreturn else .void, .{ .loop = loop });
            },
            .builtin => |name| return self.fail(span, "'@{s}' has to be called", .{name}),
            .string => return self.unsupported(span, "strings are"),
            .variant, .literal, .field => return self.unsupported(span, "structs, enums and unions are"),
            .try_ => return self.unsupported(span, "'try' is"),
            .comptime_ => return self.unsupported(span, "'comptime' is"),
            .deref, .pointer_type => return self.unsupported(span, "pointers are"),
            .index, .slice, .slice_type, .array_type => return self.unsupported(span, "arrays and slices are"),
            .optional_type => return self.unsupported(span, "optionals are"),
            .container => return self.unsupported(span, "structs, enums and unions are"),
            .for_ => return self.unsupported(span, "'for' loops are"),
            .switch_ => return self.unsupported(span, "'switch' is"),
        }
    }

    fn checkUnary(self: *Checker, span: Span, op: Token.Tag, source: *const ast.Expr, expected: ?Type) Error!*Node {
        if (op == .ampersand) return self.unsupported(span, "pointers are");
        if (op == .bang) {
            const operand = try self.checkAs(source, .bool);
            if (operand.constant()) |known| return self.constant(span, .bool, .{ .bool = !known.bool });
            return self.node(span, .bool, .{ .not = operand });
        }
        const operand = try self.checkExpr(source, expected);
        const t = operand.type;
        if (t == .noreturn) return operand;
        if (op == .minus) {
            if (!t.isNumber()) return self.fail(operand.span, "'-' needs a number, found {f}", .{t});
            if (t == .int and !t.int.signed) return self.fail(span, "{f} can't be negative; use a signed type", .{t});
            if (operand.constant()) |known| switch (known) {
                .float => |value| return self.constant(span, t, .{ .float = -value }),
                .int => |value| {
                    const result = std.math.negate(value) catch return self.fail(span, "this number is too big", .{});
                    return self.intConstant(span, t, result);
                },
                else => unreachable,
            };
            try self.needsRuntimeType(operand);
            return self.node(span, t, .{ .negate = operand });
        }
        if (t != .int) return self.fail(operand.span, "'~' needs an integer with a type, found {f}", .{t});
        if (operand.constant()) |known| {
            const result = if (t.int.signed) -known.int - 1 else t.int.max() - known.int;
            return self.constant(span, t, .{ .int = result });
        }
        return self.node(span, t, .{ .bit_not = operand });
    }

    fn checkCall(self: *Checker, span: Span, callee_source: *const ast.Expr, args: []const *ast.Expr) Error!*Node {
        if (callee_source.kind == .builtin) return self.checkBuiltin(span, callee_source.kind.builtin, args);
        const callee = try self.checkExpr(callee_source, null);
        const known = callee.constant();
        if (known == null or known.? != .function) {
            return self.fail(callee.span, "expected a function to call, found {f}", .{callee.type});
        }
        const function = known.?.function;
        if (args.len != function.params.len) {
            return self.fail(span, "'{s}' takes {d} argument(s), found {d}", .{ function.name, function.params.len, args.len });
        }
        const values = try self.arena.alloc(*Node, args.len);
        for (args, function.params, values) |arg, param, *value| value.* = try self.checkAs(arg, param.type);
        return self.node(span, function.return_type, .{ .call = .{ .function = function, .args = values } });
    }

    fn checkBuiltin(self: *Checker, span: Span, name: []const u8, args: []const *ast.Expr) Error!*Node {
        const Builtin = enum { cast, truncate, print };
        const builtin = std.meta.stringToEnum(Builtin, name) orelse
            return self.fail(span, "'@{s}' is unknown or not supported by the compiler yet", .{name});
        const count: usize = if (builtin == .print) 1 else 2;
        if (args.len != count) return self.fail(span, "'@{s}' takes {d} argument(s), found {d}", .{ name, count, args.len });

        if (builtin == .print) {
            const value = try self.withDefaultType(try self.checkExpr(args[0], null));
            if (!value.type.isNumber() and value.type != .bool and value.type != .noreturn) {
                return self.fail(value.span, "'@print' only takes a number or a bool for now, found {f}", .{value.type});
            }
            return self.node(span, .void, .{ .print = value });
        }

        const to = try self.typeValue(args[0]);
        const value = try self.checkExpr(args[1], null);
        if (value.type == .noreturn) return value;
        if (builtin == .truncate) {
            if (to != .int or value.type != .int or to.int.bits > value.type.int.bits) {
                return self.fail(span, "'@truncate' goes from an integer to a smaller one, not from {f} to {f}", .{ value.type, to });
            }
            if (value.constant()) |known| return self.constant(span, to, .{ .int = wrap(to.int, known.int) });
            return self.node(span, to, .{ .truncate = value });
        }
        if (!to.isNumber() or !value.type.isNumber()) {
            return self.fail(span, "'@cast' converts between numbers, not from {f} to {f}", .{ value.type, to });
        }
        if (value.constant()) |known| switch (known) {
            .int => |int| {
                if (to == .int) return self.intConstant(span, to, int);
                return self.constant(span, to, .{ .float = roundTo(to, @floatFromInt(int)) });
            },
            .float => |float| {
                if (to == .float) return self.constant(span, to, .{ .float = roundTo(to, float) });
                const whole = @trunc(float);
                if (!(@abs(whole) < 0x1p100)) return self.fail(span, "this doesn't fit in {f}", .{to});
                return self.intConstant(span, to, @intFromFloat(whole));
            },
            else => unreachable,
        };
        if (value.type.isComptimeOnly()) return self.coerce(value, to);
        if (value.type.eql(to)) return value;
        return self.node(span, to, .{ .cast = value });
    }

    // ---- Operators ----

    fn arithmetic(self: *Checker, span: Span, op: Token.Tag, left_: *Node, right_: *Node) Error!*Node {
        var left = left_;
        var right = right_;
        for ([_]*Node{ left, right }) |operand| {
            if (operand.type != .noreturn and !operand.type.isNumber()) {
                return self.fail(operand.span, "expected a number, found {f}", .{operand.type});
            }
        }
        const is_shift = op == .less_less or op == .greater_greater;
        var t: Type = undefined;
        if (is_shift) {
            t = left.type;
            // The amount doesn't have to be the same type as the number.
            if (right.type == .comptime_int) right = try self.coerce(right, Type.named("u64").?);
            if (right.type != .int and right.type != .noreturn) {
                return self.fail(right.span, "expected a whole number of bits, found {f}", .{right.type});
            }
            if (t == .comptime_int and right.constant() == null) {
                return self.fail(left.span, "this number needs a type, as in '@cast(u32, 1)'", .{});
            }
        } else {
            t = try self.commonType(span, left, right);
            left = try self.coerce(left, t);
            right = try self.coerce(right, t);
        }
        const ints_only = switch (op) {
            .plus, .minus, .star, .slash, .percent => false,
            else => true,
        };
        if (ints_only and (t == .float or t == .comptime_float)) {
            return self.fail(span, "this operator only works on whole numbers, not {f}", .{t});
        }

        const divides = op == .slash or op == .percent;
        if (right.constant()) |b| {
            if (divides and b == .int and b.int == 0) return self.fail(right.span, "division by zero", .{});
            if (divides and t == .comptime_float and b.float == 0) return self.fail(right.span, "division by zero", .{});
            if (is_shift) {
                const limit: i128 = if (t == .int) t.int.bits else 127;
                if (b.int < 0 or b.int >= limit) return self.fail(right.span, "can't shift {f} by {d} bits", .{ t, b.int });
            }
            if (left.constant()) |a| {
                if (a == .float) return self.constant(span, t, .{ .float = roundTo(t, foldFloat(op, a.float, b.float)) });
                return self.foldInt(span, op, t, a.int, b.int);
            }
        }
        if (t == .noreturn) return self.sequence(span, left, right);
        try self.needsRuntimeType(left);
        try self.needsRuntimeType(right);
        return self.node(span, t, .{ .arithmetic = .{ .op = op, .left = left, .right = right } });
    }

    /// For operands that never finish: runs them in order, with no operator.
    fn sequence(self: *Checker, span: Span, left: *Node, right: *Node) Error!*Node {
        const statements = try self.arena.dupe(typed.Statement, &.{ .{ .expression = left }, .{ .expression = right } });
        const block = try self.create(typed.Block{ .id = self.newId(), .statements = statements, .value = null });
        return self.node(span, .noreturn, .{ .block = block });
    }

    fn foldInt(self: *Checker, span: Span, op: Token.Tag, t: Type, a: i128, b: i128) Error!*Node {
        const wrapped: ?i128 = switch (op) {
            .plus_percent => a +% b,
            .minus_percent => a -% b,
            .star_percent => a *% b,
            .less_less => if (t == .int) a << @intCast(b) else null,
            else => null,
        };
        if (t == .int) {
            if (wrapped) |value| return self.constant(span, t, .{ .int = wrap(t.int, value) });
            const saturated: ?i128 = switch (op) {
                .plus_pipe => a +| b,
                .minus_pipe => a -| b,
                .star_pipe => a *| b,
                else => null,
            };
            if (saturated) |value| return self.constant(span, t, .{ .int = std.math.clamp(value, t.int.min(), t.int.max()) });
        }
        const result: error{ Overflow, DivisionByZero }!i128 = switch (op) {
            .plus, .plus_percent, .plus_pipe => std.math.add(i128, a, b),
            .minus, .minus_percent, .minus_pipe => std.math.sub(i128, a, b),
            .star, .star_percent, .star_pipe => std.math.mul(i128, a, b),
            .slash => std.math.divTrunc(i128, a, b),
            .percent => if (b == -1) 0 else @rem(a, b),
            .ampersand => a & b,
            .pipe => a | b,
            .caret => a ^ b,
            .less_less => if (b < 127) std.math.mul(i128, a, @as(i128, 1) << @intCast(b)) else error.Overflow,
            .greater_greater => a >> @intCast(b),
            else => unreachable,
        };
        return self.intConstant(span, t, result catch return self.fail(span, "this number is too big", .{}));
    }

    fn compare(self: *Checker, span: Span, op: Token.Tag, left_: *Node, right_: *Node) Error!*Node {
        const is_equality = op == .equal_equal or op == .bang_equal;
        const t = try self.commonType(span, left_, right_);
        const left = try self.coerce(left_, t);
        const right = try self.coerce(right_, t);
        if (t == .noreturn) return self.sequence(span, left, right);
        if (!t.isNumber() and !(is_equality and (t == .bool or t == .type))) {
            return self.fail(span, "{f} can't be compared with this operator", .{t});
        }
        if (left.constant()) |a| if (right.constant()) |b| {
            const result = switch (a) {
                .int => |value| holds(op, std.math.order(value, b.int)),
                .float => |value| foldFloatCompare(op, value, b.float),
                .bool => |value| (value == b.bool) == (op == .equal_equal),
                .type => |value| value.eql(b.type) == (op == .equal_equal),
                else => unreachable,
            };
            return self.constant(span, .bool, .{ .bool = result });
        };
        try self.needsRuntimeType(left);
        try self.needsRuntimeType(right);
        return self.node(span, .bool, .{ .compare = .{ .op = op, .left = left, .right = right } });
    }

    // ---- Conversions ----

    /// The type both sides can become without losing anything.
    fn commonType(self: *Checker, span: Span, a: *const Node, b: *const Node) Error!Type {
        if (a.type.eql(b.type)) return a.type;
        if (a.type == .noreturn) return b.type;
        if (b.type == .noreturn) return a.type;
        if (a.type == .comptime_int and b.type.isNumber()) return b.type;
        if (b.type == .comptime_int and a.type.isNumber()) return a.type;
        if (a.type == .comptime_float and b.type.isNumber()) return b.type;
        if (b.type == .comptime_float and a.type.isNumber()) return a.type;
        if (widens(a.type, b.type)) return b.type;
        if (widens(b.type, a.type)) return a.type;
        const hint = if (a.type.isNumber() and b.type.isNumber()) "; convert one with '@cast'" else "";
        return self.fail(span, "{f} and {f} don't mix{s}", .{ a.type, b.type, hint });
    }

    fn coerce(self: *Checker, value: *Node, to: Type) Error!*Node {
        const from = value.type;
        if (from.eql(to) or from == .noreturn) return value;
        if (to == .void) return self.fail(value.span, "this value isn't used; assign it to '_' to ignore it", .{});

        if (value.constant()) |known| {
            if (known == .int and to == .int and (from == .comptime_int or widens(from, to))) {
                return self.intConstant(value.span, to, known.int);
            }
            if (known == .int and (to == .float or to == .comptime_float) and (from == .comptime_int or widens(from, to))) {
                return self.constant(value.span, to, .{ .float = roundTo(to, @floatFromInt(known.int)) });
            }
            if (known == .float and to == .float and (from == .comptime_float or widens(from, to))) {
                return self.constant(value.span, to, .{ .float = roundTo(to, known.float) });
            }
        } else if (from == .comptime_int or from == .comptime_float) {
            // The literals are inside a block or an `if`.
            switch (value.kind) {
                .block => |block| {
                    block.value = try self.coerce(block.value.?, to);
                    value.type = to;
                    return value;
                },
                .if_ => |*branches| {
                    branches.then = try self.coerce(branches.then, to);
                    branches.else_ = try self.coerce(branches.else_.?, to);
                    value.type = to;
                    return value;
                },
                else => {},
            }
        } else if (widens(from, to)) {
            return self.node(value.span, to, .{ .widen = value });
        }
        if (from == .void) return self.fail(value.span, "expected {f}, but this has no value", .{to});
        if (from.isNumber() and (to == .int or to == .float)) {
            return self.fail(value.span, "expected {f}, found {f}; use '@cast({f}, ...)' to convert it", .{ to, from, to });
        }
        return self.fail(value.span, "expected {f}, found {f}", .{ to, from });
    }

    /// Literals inside a block or an `if` only get a type from their
    /// surroundings, and an operator between two of them doesn't give one.
    fn needsRuntimeType(self: *Checker, value: *const Node) Error!void {
        if (value.type != .comptime_int and value.type != .comptime_float) return;
        return self.fail(value.span, "this number needs a type, since it's only known when the program runs", .{});
    }

    /// For `@print` and `_ =`, which accept any number.
    fn withDefaultType(self: *Checker, value: *Node) Error!*Node {
        const default: Type = switch (value.type) {
            .comptime_float => Type.named("f64").?,
            .comptime_int => if (value.constant() != null and value.constant().?.int > std.math.maxInt(i64))
                Type.named("u64").?
            else
                Type.named("i64").?,
            else => return value,
        };
        return self.coerce(value, default);
    }

    fn intConstant(self: *Checker, span: Span, t: Type, value: i128) Error!*Node {
        if (t == .int and !t.int.fits(value)) return self.fail(span, "{d} doesn't fit in {f}", .{ value, t });
        return self.constant(span, t, .{ .int = value });
    }
};

/// Whether `to` can hold every value of `from`.
fn widens(from: Type, to: Type) bool {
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

fn wrap(int: Type.Int, value: i128) i128 {
    const mask = (@as(u128, 1) << @intCast(int.bits)) - 1;
    const low: i128 = @intCast(@as(u128, @bitCast(value)) & mask);
    return if (low > int.max()) low - (@as(i128, 1) << @intCast(int.bits)) else low;
}

fn roundTo(t: Type, value: f64) f64 {
    return if (t == .float and t.float == 32) @as(f32, @floatCast(value)) else value;
}

fn foldFloat(op: Token.Tag, a: f64, b: f64) f64 {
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

fn foldFloatCompare(op: Token.Tag, a: f64, b: f64) bool {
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

fn holds(op: Token.Tag, order: std.math.Order) bool {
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
fn compoundOperator(op: Token.Tag) ?Token.Tag {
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
fn decodeChar(text: []const u8) ?u21 {
    if (text[0] != '\\') {
        const len = std.unicode.utf8ByteSequenceLength(text[0]) catch return null;
        if (len != text.len) return null;
        return std.unicode.utf8Decode(text) catch null;
    }
    if (text.len == 4 and text[1] == 'x') return std.fmt.parseInt(u8, text[2..], 16) catch null;
    if (text.len != 2) return null;
    return switch (text[1]) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        '0' => 0,
        '\\', '\'', '"' => text[1],
        else => null,
    };
}
