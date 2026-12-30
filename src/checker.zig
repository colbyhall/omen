//! Resolves names, works out types, and folds constants. Each function is
//! checked on its own, so one mistake doesn't hide mistakes elsewhere.
//!
//! An expression whose value is known has a `constant` node. Types are values
//! like any other, so `const Id = u32;` needs nothing special.

const std = @import("std");
const ast = @import("ast.zig");
const typed = @import("typed.zig");
const fold = @import("fold.zig");
const coverage = @import("coverage.zig");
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
    const program = checker.program(file) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.CheckFailed => null,
    };
    // Things are checked as they are needed, but mistakes read best in order.
    std.mem.sort(Diagnostic, diagnostics.items, {}, struct {
        fn lessThan(_: void, a: Diagnostic, b: Diagnostic) bool {
            return a.span.start < b.span.start;
        }
    }.lessThan);
    return program;
}

const Scope = struct {
    parent: ?*Scope,
    /// Set for the scope of a struct, enum or union itself.
    container: ?*typed.Container = null,
    names: std.StringHashMapUnmanaged(Entry) = .empty,
};

const Entry = union(enum) {
    constant: struct { type: Type, value: Value },
    local: *typed.Local,
    global: *Declaration,
};

const State = enum { waiting, working, done, failed };

/// Something declared in a file or a type. Worked out when first used, so the
/// order doesn't matter.
const Declaration = struct {
    source: ast.Declaration,
    name: []const u8,
    scope: *Scope,
    state: State = .waiting,
    type: Type = .void,
    value: Value = .void,
    /// Set for a `var`.
    global: ?*typed.Global = null,
};

/// What is needed to work out the fields of a container.
const ContainerSource = struct {
    container: *typed.Container,
    source: ast.Container,
    span: Span,
    scope: *Scope,
    state: State = .waiting,
};

const Pending = struct { function: *typed.Function, body: *ast.Block, scope: *Scope };

/// Something a `break` or `continue` can refer to.
const Target = struct {
    parent: ?*Target,
    label: ?[]const u8,
    kind: typed.Target,
    /// For a labeled block or `switch`: what its value should be, once known.
    type: ?Type = null,
};

/// Whether something has an address, and whether it can be changed there.
const Place = enum { none, fixed, variable };

fn placeOf(node: *const Node) Place {
    return switch (node.kind) {
        .local => |local| if (local.is_var) .variable else .fixed,
        .global => .variable,
        .constant => .fixed,
        .field => |f| placeOf(f.base),
        .len => |base| placeOf(base),
        .index => |i| switch (i.base.type) {
            .slice => |s| if (s.is_const) .fixed else .variable,
            else => placeOf(i.base),
        },
        .deref => |base| if (base.type == .pointer and !base.type.pointer.is_const) .variable else .fixed,
        else => .none,
    };
}

const Conversion = enum { widen, to_const, array_to_slice };

/// How to turn one type into another without losing anything.
fn conversion(from: Type, to: Type) ?Conversion {
    switch (from) {
        .int, .float => return if (fold.widens(from, to)) .widen else null,
        .pointer => |a| switch (to) {
            .pointer => |b| return if (b.is_const and a.child.eql(b.child)) .to_const else null,
            .slice => |b| {
                if (a.child != .array or !a.child.array.child.eql(b.child)) return null;
                // Nothing can be changed through an empty slice.
                return if (b.is_const or !a.is_const or a.child.array.len == 0) .array_to_slice else null;
            },
            else => return null,
        },
        .slice => |a| return if (to == .slice and to.slice.is_const and a.child.eql(to.slice.child)) .to_const else null,
        else => return null,
    }
}

const Checker = struct {
    arena: Allocator,
    diagnostics: *std.ArrayList(Diagnostic),
    pending: std.ArrayList(Pending) = .empty,
    functions: std.ArrayList(*typed.Function) = .empty,
    globals: std.ArrayList(*typed.Global) = .empty,
    declarations: std.ArrayList(*Declaration) = .empty,
    containers: std.ArrayList(*ContainerSource) = .empty,
    sources: std.AutoHashMapUnmanaged(*const typed.Container, *ContainerSource) = .empty,
    derived: std.AutoHashMapUnmanaged(Derived, Type) = .empty,
    next_id: u32 = 1,

    scope: *Scope = undefined,
    function: ?*typed.Function = null,
    target: ?*Target = null,

    const Derived = union(enum) {
        pointer: typed.Type.Pointer,
        slice: typed.Type.Pointer,
        array: typed.Type.Array,
        optional: Type,
    };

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

    /// Creates each pointer, slice, array and optional type only once.
    fn derive(self: *Checker, key: Derived) Error!Type {
        const result = try self.derived.getOrPut(self.arena, key);
        if (!result.found_existing) result.value_ptr.* = switch (key) {
            .pointer => |p| .{ .pointer = try self.create(p) },
            .slice => |p| .{ .slice = try self.create(p) },
            .array => |a| .{ .array = try self.create(a) },
            .optional => |child| .{ .container = try self.create(typed.Container{
                .id = self.newId(),
                .name = "Option",
                .kind = .@"union",
                .fields = try self.arena.dupe(typed.Container.Field, &.{
                    .{ .name = "some", .type = child },
                    .{ .name = "none", .type = .void, .tag_value = 1 },
                }),
                .optional_child = child,
            }) },
        };
        return result.value_ptr.*;
    }

    const Context = struct { scope: *Scope, function: ?*typed.Function, target: ?*Target };

    /// Switches to checking something outside any function. Pass the result
    /// to `leave`.
    fn enter(self: *Checker, scope: *Scope) Context {
        const saved: Context = .{ .scope = self.scope, .function = self.function, .target = self.target };
        self.scope = scope;
        self.function = null;
        self.target = null;
        return saved;
    }

    fn leave(self: *Checker, saved: Context) void {
        self.scope = saved.scope;
        self.function = saved.function;
        self.target = saved.target;
    }

    // ---- Names ----

    fn pushScope(self: *Checker) Error!void {
        self.scope = try self.create(Scope{ .parent = self.scope });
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
            return self.useEntry(span, name, entry);
        }
        if (std.mem.eql(u8, name, "_")) return self.fail(span, "'_' can only be assigned to", .{});
        return self.fail(span, "unknown name '{s}'", .{name});
    }

    fn useEntry(self: *Checker, span: Span, name: []const u8, entry: Entry) Error!*Node {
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

    // ---- Outside functions ----

    fn program(self: *Checker, file: ast.Container) Error!typed.Program {
        var root: Scope = .{ .parent = null };
        self.scope = &root;
        // A file is a struct.
        const file_type = try self.newContainer(file, "file", .{ .start = 0, .end = 0 });
        const file_scope = self.sources.get(file_type.container).?.scope;

        // Checking one thing can add more to any of these lists.
        var declarations: usize = 0;
        var containers: usize = 0;
        var bodies: usize = 0;
        while (true) {
            const result = if (declarations < self.declarations.items.len) result: {
                const declaration = self.declarations.items[declarations];
                declarations += 1;
                break :result self.resolve(declaration, declaration.source.span);
            } else if (containers < self.containers.items.len) result: {
                const source = self.containers.items[containers];
                containers += 1;
                break :result self.resolveFields(source.container, source.span);
            } else if (bodies < self.pending.items.len) result: {
                bodies += 1;
                break :result self.checkBody(self.pending.items[bodies - 1]);
            } else break;
            // Mistakes are already in the list, so look for more.
            result catch |e| if (e == error.OutOfMemory) return e;
        }

        if (self.diagnostics.items.len > 0) return error.CheckFailed;
        var finite: std.AutoHashMapUnmanaged(*const typed.Container, bool) = .empty;
        for (self.containers.items) |source| try self.checkFinite(&finite, source, .{ .container = source.container });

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

    /// Creates the type and its scope. The fields are worked out later.
    fn newContainer(self: *Checker, source: ast.Container, name: []const u8, span: Span) Error!Type {
        const container = try self.create(typed.Container{
            .id = self.newId(),
            .name = name,
            .kind = switch (source.kind) {
                .@"struct" => .@"struct",
                .@"enum" => .@"enum",
                .tagged_union => .@"union",
                .@"union" => return self.unsupported(span, "unions without '(enum)' are"),
            },
        });
        const scope = try self.create(Scope{ .parent = self.scope, .container = container });
        const saved = self.enter(scope);
        defer self.leave(saved);

        for (source.members) |member| switch (member) {
            .declaration => |d| {
                const declaration = try self.create(Declaration{
                    .source = d.declaration,
                    .name = d.declaration.target.name,
                    .scope = scope,
                });
                self.declare(d.declaration.span, declaration.name, .{ .global = declaration }) catch |e| {
                    if (e == error.OutOfMemory) return e;
                    continue;
                };
                try self.declarations.append(self.arena, declaration);
            },
            .field => {},
            .comptime_ => |b| {
                const e = self.unsupported(b.span, "comptime blocks are");
                if (e == error.OutOfMemory) return e;
            },
        };
        const info = try self.create(ContainerSource{
            .container = container,
            .source = source,
            .span = span,
            .scope = scope,
        });
        try self.containers.append(self.arena, info);
        try self.sources.put(self.arena, container, info);
        return .{ .container = container };
    }

    fn resolveFields(self: *Checker, container: *typed.Container, used_at: Span) Error!void {
        const info = self.sources.get(container) orelse return; // `?T`
        switch (info.state) {
            .done => return,
            .failed => return error.CheckFailed,
            .working => return self.fail(used_at, "the fields of '{s}' depend on themselves", .{container.name}),
            .waiting => {},
        }
        info.state = .working;
        errdefer info.state = .failed;
        const saved = self.enter(info.scope);
        defer self.leave(saved);

        var fields: std.ArrayList(typed.Container.Field) = .empty;
        var next_value: i128 = 0;
        for (info.source.members) |member| {
            if (member != .field) continue;
            const source = member.field;
            for (fields.items) |field| if (std.mem.eql(u8, field.name, source.name)) {
                return self.fail(source.span, "there is already a field named '{s}'", .{source.name});
            };
            if (info.scope.names.contains(source.name)) {
                return self.fail(source.span, "'{s}' is both a field and a declaration", .{source.name});
            }
            var field: typed.Container.Field = .{ .name = source.name, .type = .void };
            if (source.type) |t| {
                field.type = try self.runtimeType(t);
                if (field.type == .void) return self.fail(t.span, "a field can't be 'void'", .{});
            }
            switch (container.kind) {
                .@"struct" => if (source.default) |default| {
                    const value = try self.checkAs(default, field.type);
                    field.default = value.constant() orelse
                        return self.fail(value.span, "a default has to be known while compiling", .{});
                },
                .@"union" => if (source.default) |default| {
                    return self.fail(default.span, "a union's field can't have a value", .{});
                },
                .@"enum" => if (source.default) |default| {
                    const value = try self.checkExpr(default, null);
                    if (value.constant() == null or value.constant().? != .int) {
                        return self.fail(value.span, "expected a known whole number", .{});
                    }
                    next_value = value.constant().?.int;
                },
            }
            if (container.kind != .@"struct") {
                field.tag_value = next_value;
                for (fields.items) |other| if (other.tag_value == next_value) {
                    return self.fail(source.span, "'{s}' and '{s}' are both {d}", .{ other.name, field.name, next_value });
                };
                next_value += 1;
            }
            try fields.append(self.arena, field);
        }

        if (info.source.tag_type) |tag| {
            const t = try self.typeValue(tag);
            if (t != .int) return self.fail(tag.span, "an enum is stored as an integer, not as {f}", .{t});
            container.tag = t.int;
        } else {
            // The smallest type that has room for every value.
            for ([_][]const u8{ "u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64" }) |name| {
                container.tag = Type.named(name).?.int;
                const fits = for (fields.items) |field| {
                    if (!container.tag.fits(field.tag_value)) break false;
                } else true;
                if (fits) break;
            }
        }
        if (container.kind != .@"struct") for (fields.items) |field| {
            if (!container.tag.fits(field.tag_value)) {
                return self.fail(info.span, "{d} doesn't fit in {f}", .{ field.tag_value, Type{ .int = container.tag } });
            }
        };
        container.fields = fields.items;
        info.state = .done;
    }

    /// Reports types that contain themselves, which would never end.
    fn checkFinite(
        self: *Checker,
        /// False while a type is being looked at, true once it is fine.
        seen: *std.AutoHashMapUnmanaged(*const typed.Container, bool),
        from: *const ContainerSource,
        t: Type,
    ) Error!void {
        switch (t) {
            .array => |array| return self.checkFinite(seen, from, array.child),
            .container => |container| {
                if (seen.get(container)) |fine| {
                    if (fine) return;
                    return self.fail(from.span, "'{s}' contains itself; use a pointer", .{from.container.name});
                }
                try seen.put(self.arena, container, false);
                for (container.fields) |field| {
                    try self.checkFinite(seen, self.sources.get(container) orelse from, field.type);
                }
                try seen.put(self.arena, container, true);
            },
            else => {},
        }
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

        const saved = self.enter(declaration.scope);
        defer self.leave(saved);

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
        const value = if (source.type) |t|
            try self.checkAs(source.value, try self.declaredType(t, source.value))
        else switch (source.value.kind) {
            // These take the name of what they are assigned to.
            .function => try self.checkFunction(source.value, name),
            .container => |c| try self.constant(source.value.span, .type, .{
                .type = try self.newContainer(c, name, source.value.span),
            }),
            else => try self.checkExpr(source.value, null),
        };

        const needs_type = value.type.isComptimeOnly() and (source.is_var or value.constant() == null);
        if (needs_type and value.type.isNumber()) {
            const keyword = if (source.is_var) "var" else "const";
            return self.fail(source.value.span, "'{s}' needs a type, as in '{s} {s}: i32 = ...'", .{ name, keyword, name });
        }
        if (needs_type) return self.fail(source.value.span, "a variable can't hold {f}; use 'const'", .{value.type});
        if (value.type == .void) return self.fail(source.value.span, "this has no value to give '{s}'", .{name});
        return value;
    }

    /// Like `runtimeType`, but fills in the length of `[_]T`.
    fn declaredType(self: *Checker, source: *const ast.Expr, value: *const ast.Expr) Error!Type {
        if (source.kind != .array_type or source.kind.array_type.len != null) return self.runtimeType(source);
        if (value.kind != .literal or value.kind.literal.type != null) {
            return self.fail(source.span, "'[_]' needs a literal to count, as in '.{{ 1, 2 }}'", .{});
        }
        const child = try self.itemType(source.kind.array_type.child);
        return self.derive(.{ .array = .{ .len = value.kind.literal.elements.len, .child = child } });
    }

    /// The `T` in `*T`, `[]T`, `[n]T` and `?T`.
    fn itemType(self: *Checker, source: *const ast.Expr) Error!Type {
        const t = try self.runtimeType(source);
        if (t == .void) return self.fail(source.span, "'void' has no values, so it can't be used here", .{});
        return t;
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
        const scope = try self.create(Scope{ .parent = self.scope });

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
                    .pattern => |p| return self.unsupported(p.span, "'const' with a pattern and 'else' is"),
                };
                const value = try self.declaredValue(source, name);
                if (!source.is_var) if (value.constant()) |known| {
                    try self.declare(source.span, name, .{ .constant = .{ .type = value.type, .value = known } });
                    return false;
                };
                if (value.type == .noreturn) {
                    try out.append(self.arena, .{ .expression = value });
                    return true;
                }
                const local = try self.newLocal(name, value.type, source.is_var);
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
                    .block, .switch_ => {
                        var value: ?*Node = null;
                        if (jump.value) |source| {
                            value = try self.breakValue(target, try self.checkExpr(source, target.type));
                        } else if (target.type != null and target.type.? != .void) {
                            return self.fail(statement.span, "this 'break' needs a value of type {f}", .{target.type.?});
                        } else {
                            target.type = .void;
                        }
                        switch (target.kind) {
                            .block => |block| block.has_break = true,
                            .switch_ => |switch_| switch_.has_break = true,
                            .loop => unreachable,
                        }
                        try out.append(self.arena, .{ .break_ = .{ .target = target.kind, .value = value } });
                    },
                }
                return true;
            },
            .continue_ => |jump| {
                const target = try self.findTarget(statement.span, "continue", jump.label);
                var value: ?*Node = null;
                switch (target.kind) {
                    .loop => if (jump.value) |source| {
                        return self.fail(source.span, "'continue' only takes a value for a labeled 'switch'", .{});
                    },
                    .block => return self.fail(statement.span, "'continue' needs a loop or a 'switch', and '{s}' is a block", .{jump.label.?}),
                    .switch_ => |switch_| {
                        const source = jump.value orelse
                            return self.fail(statement.span, "this 'continue' needs the next value to switch on", .{});
                        value = try self.checkAs(source, switch_.operand.type);
                        switch_.has_continue = true;
                    },
                }
                try out.append(self.arena, .{ .continue_ = .{ .target = target.kind, .value = value } });
                return true;
            },
            .expression => |source| {
                const value = try self.checkAs(source, .void);
                try out.append(self.arena, .{ .expression = value });
                return value.type == .noreturn;
            },
        }
    }

    fn newLocal(self: *Checker, name: []const u8, t: Type, is_var: bool) Error!*typed.Local {
        return self.create(typed.Local{
            .id = self.newId(),
            .name = name,
            .type = t,
            .is_var = is_var,
            // Outside functions the result is never used, only reported.
            .function = self.function orelse undefined,
        });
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
        var target = try self.checkExpr(target_source, null);
        if (target.type == .noreturn) {
            try out.append(self.arena, .{ .expression = target });
            return true;
        }
        switch (placeOf(target)) {
            .variable => {},
            .none => return self.fail(target.span, "this can't be assigned to", .{}),
            .fixed => {
                if (target_source.kind != .identifier) return self.fail(target.span, "this can't be changed, because it is 'const'", .{});
                return self.fail(target.span, "'{s}' can't be changed; only a 'var' can", .{target_source.kind.identifier});
            },
        }
        const value = if (fold.compoundOperator(op)) |plain| value: {
            const right = try self.checkExpr(value_source, target.type);
            if (target.kind != .local and target.kind != .global) {
                // Work out where the target is only once.
                const pointer = try self.addressOf(target.span, target);
                const local = try self.newLocal("target", pointer.type, false);
                try out.append(self.arena, .{ .declare = .{ .local = local, .value = pointer } });
                const read = try self.node(target.span, pointer.type, .{ .local = local });
                target = try self.node(target.span, target.type, .{ .deref = read });
            }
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
                const value = fold.decodeChar(text[1 .. text.len - 1]) orelse
                    return self.fail(span, "this has to be a single character", .{});
                return self.constant(span, .comptime_int, .{ .int = value });
            },
            .bool => |value| return self.constant(span, .bool, .{ .bool = value }),
            .string => |text| {
                const bytes = try fold.decodeString(self.arena, text[1 .. text.len - 1]) orelse
                    return self.fail(span, "this string has an unknown escape", .{});
                const array = try self.create(typed.Constant{
                    .type = try self.derive(.{ .array = .{ .len = bytes.len, .child = Type.byte } }),
                    .value = .{ .bytes = bytes },
                });
                const t = try self.derive(.{ .slice = .{ .is_const = true, .child = Type.byte } });
                return self.constant(span, t, .{ .slice = .{ .array = array, .start = 0, .len = bytes.len } });
            },
            .variant => |name| {
                const t = expected orelse return self.fail(span, "the type of '.{s}' isn't known here", .{name});
                return self.checkVariant(span, t, name, null);
            },
            .literal => |literal| {
                const t = if (literal.type) |t| try self.runtimeType(t) else expected orelse
                    return self.fail(span, "the type of this literal isn't known here", .{});
                return self.checkLiteral(span, t, literal.elements);
            },
            .field => |field| return self.checkField(span, field.base, field.name),
            .deref => |base| {
                const pointer = try self.checkExpr(base, null);
                if (pointer.type == .noreturn) return pointer;
                if (pointer.type != .pointer) return self.fail(pointer.span, "'.*' needs a pointer, found {f}", .{pointer.type});
                return self.deref(span, pointer);
            },
            .index => |index| return self.checkIndex(span, index.base, index.index),
            .slice => |slice| return self.checkSlice(span, slice.base, slice.start, slice.end),
            .pointer_type => |p| return self.constant(span, .type, .{
                .type = try self.derive(.{ .pointer = .{ .is_const = p.is_const, .child = try self.itemType(p.child) } }),
            }),
            .slice_type => |p| return self.constant(span, .type, .{
                .type = try self.derive(.{ .slice = .{ .is_const = p.is_const, .child = try self.itemType(p.child) } }),
            }),
            .array_type => |a| {
                const source = a.len orelse return self.fail(span, "'[_]' only works as the type of a declaration", .{});
                const len = try self.checkAs(source, Type.usize_);
                const known = len.constant() orelse return self.fail(len.span, "the length has to be known while compiling", .{});
                const child = try self.itemType(a.child);
                return self.constant(span, .type, .{
                    .type = try self.derive(.{ .array = .{ .len = @intCast(known.int), .child = child } }),
                });
            },
            .optional_type => |child| return self.constant(span, .type, .{
                .type = try self.derive(.{ .optional = try self.itemType(child) }),
            }),
            .container => |c| return self.constant(span, .type, .{ .type = try self.newContainer(c, "anonymous", span) }),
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
                    // In `.add == op`, the right side says what `.add` is.
                    if (binary.left.kind == .variant and binary.right.kind != .variant) {
                        const right = try self.checkExpr(binary.right, null);
                        const left = try self.checkExpr(binary.left, right.type);
                        return self.compare(span, binary.op, left, right);
                    }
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
            .call => |call| return self.checkCall(span, call.callee, call.args, expected),
            .function => return self.checkFunction(expr, "anonymous"),
            .block => |block| return self.checkBlock(block, expected),
            .if_ => |source| {
                try self.pushScope();
                const condition = try self.checkCondition(source.condition);
                var then = try self.checkBlock(source.then, if (source.else_ == null) .void else expected);
                self.popScope();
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
                try self.pushScope();
                defer self.popScope();
                const condition = try self.checkCondition(source.condition);
                const loop = try self.create(typed.Loop{
                    .id = self.newId(),
                    .kind = .{ .while_ = condition },
                    .body = undefined,
                });
                var target: Target = .{ .parent = self.target, .label = source.label, .kind = .{ .loop = loop } };
                self.target = &target;
                defer self.target = target.parent;
                loop.body = try self.coerce(try self.checkBlock(source.body, .void), .void);
                const forever = condition.constant() != null and condition.constant().?.bool and !loop.has_break;
                return self.node(span, if (forever) .noreturn else .void, .{ .loop = loop });
            },
            .builtin => |name| return self.fail(span, "'@{s}' has to be called", .{name}),
            .for_ => |source| return self.checkFor(span, source.label, source.names, source.inputs, source.body),
            .switch_ => |source| return self.checkSwitch(span, source.label, source.operand, source.arms, expected),
            .try_ => return self.unsupported(span, "'try' is"),
            .comptime_ => return self.unsupported(span, "'comptime' is"),
        }
    }

    fn checkUnary(self: *Checker, span: Span, op: Token.Tag, source: *const ast.Expr, expected: ?Type) Error!*Node {
        if (op == .ampersand) {
            // In `&.{ ... }` the literal is what will be pointed to.
            const inner: ?Type = if (expected == null) null else switch (expected.?) {
                .pointer => |p| p.child,
                .slice => |p| if (source.kind == .literal and source.kind.literal.type == null)
                    try self.derive(.{ .array = .{ .len = source.kind.literal.elements.len, .child = p.child } })
                else
                    null,
                else => null,
            };
            return self.addressOf(span, try self.checkExpr(source, inner));
        }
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

    fn checkCall(
        self: *Checker,
        span: Span,
        callee_source: *const ast.Expr,
        args: []const *ast.Expr,
        expected: ?Type,
    ) Error!*Node {
        if (callee_source.kind == .builtin) return self.checkBuiltin(span, callee_source.kind.builtin, args);
        switch (callee_source.kind) {
            .variant => |name| {
                const t = expected orelse return self.fail(callee_source.span, "the type of '.{s}' isn't known here", .{name});
                return self.checkVariant(span, t, name, args);
            },
            .field => |field| {
                const base = try self.checkExpr(field.base, null);
                if (base.type == .noreturn) return base;
                if (base.type != .type) return self.checkMethod(span, base, field.name, args);
                const t = try self.knownType(base);
                if (t.variants()) |container| {
                    try self.resolveFields(container, span);
                    if (container.find(field.name) != null) return self.checkVariant(span, t, field.name, args);
                }
                const callee = try self.namespaceMember(callee_source.span, t, field.name);
                return self.callFunction(span, callee, null, args);
            },
            else => return self.callFunction(span, try self.checkExpr(callee_source, null), null, args),
        }
    }

    /// `receiver` is what comes before the dot in `a.f()`. It is passed first.
    fn callFunction(self: *Checker, span: Span, callee: *Node, receiver: ?*Node, args: []const *ast.Expr) Error!*Node {
        const known = callee.constant();
        if (known == null or known.? != .function) {
            return self.fail(callee.span, "expected a function to call, found {f}", .{callee.type});
        }
        const function = known.?.function;
        const implied = @intFromBool(receiver != null);
        if (args.len + implied != function.params.len) {
            return self.fail(span, "'{s}' takes {d} argument(s), found {d}", .{ function.name, function.params.len - implied, args.len });
        }
        const values = try self.arena.alloc(*Node, function.params.len);
        if (receiver) |first| values[0] = first;
        for (args, function.params[implied..], values[implied..]) |arg, param, *value| {
            value.* = try self.checkAs(arg, param.type);
        }
        return self.node(span, function.return_type, .{ .call = .{ .function = function, .args = values } });
    }

    /// `base.name(args)`, where `base` is a value or a pointer to one.
    fn checkMethod(self: *Checker, span: Span, base: *Node, name: []const u8, args: []const *ast.Expr) Error!*Node {
        const t = if (base.type == .pointer) base.type.pointer.child else base.type;
        const name_span: Span = .{ .start = base.span.start, .end = span.end };
        if (t != .container) return self.fail(name_span, "{f} has no functions, so there is no '{s}'", .{ t, name });
        try self.resolveFields(t.container, span);
        if (t.container.kind == .@"struct" and t.container.find(name) != null) {
            return self.fail(name_span, "'{s}' is a field, not a function", .{name});
        }
        const callee = try self.namespaceMember(name_span, t, name);
        if (callee.type != .function) return self.fail(name_span, "'{s}' is {f}, not a function", .{ name, callee.type });
        const params = callee.constant().?.function.params;
        const first: Type = if (params.len == 0) .void else params[0].type;

        // The first parameter can be the value or a pointer to it.
        var receiver = base;
        if (first.eql(t)) {
            if (base.type == .pointer) receiver = try self.deref(base.span, base);
        } else if (first == .pointer and first.pointer.child.eql(t)) {
            if (base.type != .pointer) {
                if (!first.pointer.is_const and placeOf(base) != .variable) {
                    return self.fail(base.span, "'{s}' changes this, so it has to be a 'var'", .{name});
                }
                receiver = try self.addressOf(base.span, base);
            }
            receiver = try self.coerce(receiver, first);
        } else {
            return self.fail(name_span, "'{s}' doesn't take a {f} first, so it can't be called on one", .{ name, t });
        }
        return self.callFunction(span, callee, receiver, args);
    }

    // ---- Data ----

    fn knownType(self: *Checker, value: *const Node) Error!Type {
        const known = value.constant() orelse return self.fail(value.span, "this type has to be known while compiling", .{});
        return known.type;
    }

    /// Something declared inside a type, such as `Point.origin`.
    fn namespaceMember(self: *Checker, span: Span, t: Type, name: []const u8) Error!*Node {
        if (t == .container) if (self.sources.get(t.container)) |source| {
            if (source.scope.names.get(name)) |entry| return self.useEntry(span, name, entry);
        };
        return self.fail(span, "{f} has nothing named '{s}'", .{ t, name });
    }

    /// `.name` or `.name(payload)`
    fn checkVariant(self: *Checker, span: Span, t: Type, name: []const u8, args: ?[]const *ast.Expr) Error!*Node {
        const container = t.variants() orelse {
            return self.fail(span, "expected {f}, found the variant '.{s}'", .{ t, name });
        };
        try self.resolveFields(container, span);
        const index = container.find(name) orelse return self.fail(span, "{f} has no variant '.{s}'", .{ t, name });
        const payload = container.fields[index].type;
        const list = args orelse {
            if (payload != .void) return self.fail(span, "'.{s}' needs a value of type {f}", .{ name, payload });
            return self.constant(span, t, .{ .variant = .{ .index = index } });
        };
        if (payload == .void) return self.fail(span, "'.{s}' doesn't take a value", .{name});
        if (list.len != 1) return self.fail(span, "'.{s}' takes 1 value, found {d}", .{ name, list.len });
        const value = try self.checkAs(list[0], payload);
        if (value.type == .noreturn) return value;
        if (value.constant()) |known| {
            return self.constant(span, t, .{ .variant = .{ .index = index, .payload = try self.create(known) } });
        }
        return self.node(span, t, .{ .variant = .{ .index = index, .payload = value } });
    }

    fn checkLiteral(self: *Checker, span: Span, t: Type, source: []const ast.Element) Error!*Node {
        var elements: std.ArrayList(Node.Element) = .empty;
        var total: usize = undefined;
        switch (t) {
            .array => |array| {
                total = @intCast(array.len);
                if (source.len != array.len) {
                    return self.fail(span, "{f} needs {d} item(s), found {d}", .{ t, array.len, source.len });
                }
                for (source, 0..) |element, i| {
                    if (element.name != null) return self.fail(element.value.span, "the items of an array don't have names", .{});
                    const value = try self.checkAs(element.value, array.child);
                    try elements.append(self.arena, .{ .index = @intCast(i), .value = value });
                }
            },
            .container => |container| {
                if (container.kind != .@"struct") {
                    return self.fail(span, "{f} is made with one of its variants, as in '.name'", .{t});
                }
                try self.resolveFields(container, span);
                total = container.fields.len;
                const given = try self.arena.alloc(bool, total);
                @memset(given, false);
                for (source) |element| {
                    const name = element.name orelse
                        return self.fail(element.value.span, "the fields of {f} need names, as in '.x = 1'", .{t});
                    const index = container.find(name) orelse
                        return self.fail(element.value.span, "{f} has no field '{s}'", .{ t, name });
                    if (given[index]) return self.fail(element.value.span, "'{s}' is given twice", .{name});
                    given[index] = true;
                    const value = try self.checkAs(element.value, container.fields[index].type);
                    try elements.append(self.arena, .{ .index = index, .value = value });
                }
                for (container.fields, given, 0..) |field, was_given, i| {
                    if (was_given) continue;
                    const default = field.default orelse return self.fail(span, "the field '{s}' is missing", .{field.name});
                    const value = try self.constant(span, field.type, default);
                    try elements.append(self.arena, .{ .index = @intCast(i), .value = value });
                }
            },
            .slice => return self.fail(span, "a slice points to its items, so write '&.{{ ... }}'", .{}),
            else => return self.fail(span, "expected {f}, found a literal with fields or items", .{t}),
        }

        const values = try self.arena.alloc(Value, total);
        for (elements.items) |element| {
            values[element.index] = element.value.constant() orelse break;
        } else return self.constant(span, t, .{ .aggregate = values });
        return self.node(span, t, .{ .aggregate = elements.items });
    }

    fn checkField(self: *Checker, span: Span, base_source: *const ast.Expr, name: []const u8) Error!*Node {
        var base = try self.checkExpr(base_source, null);
        if (base.type == .noreturn) return base;
        if (base.type == .type) {
            const t = try self.knownType(base);
            if (t.variants()) |container| {
                try self.resolveFields(container, span);
                if (container.find(name) != null) return self.checkVariant(span, t, name, null);
            }
            return self.namespaceMember(span, t, name);
        }
        if (base.type == .pointer) base = try self.deref(base.span, base);
        const is_len = std.mem.eql(u8, name, "len");
        switch (base.type) {
            .container => |container| {
                try self.resolveFields(container, span);
                if (container.kind == .@"struct") if (container.find(name)) |index| {
                    const t = container.fields[index].type;
                    if (base.constant()) |known| return self.constant(span, t, known.item(index));
                    return self.node(span, t, .{ .field = .{ .base = base, .index = index } });
                };
                if (self.sources.get(container)) |source| if (source.scope.names.contains(name)) {
                    return self.fail(span, "'{s}' belongs to the type, so call it or use '{f}.{s}'", .{ name, base.type, name });
                };
                if (container.find(name) != null) {
                    return self.fail(span, "use 'switch' or 'if const' to get at '.{s}'", .{name});
                }
            },
            .array => |array| if (is_len) return self.constant(span, Type.usize_, .{ .int = array.len }),
            .slice => if (is_len) {
                if (base.constant()) |known| return self.constant(span, Type.usize_, .{ .int = known.slice.len });
                return self.node(span, Type.usize_, .{ .len = base });
            },
            else => {},
        }
        return self.fail(span, "{f} has no field '{s}'", .{ base.type, name });
    }

    fn deref(self: *Checker, span: Span, pointer: *Node) Error!*Node {
        const t = pointer.type.pointer.child;
        if (pointer.constant()) |known| return self.constant(span, t, known.pointer.value);
        return self.node(span, t, .{ .deref = pointer });
    }

    fn addressOf(self: *Checker, span: Span, value: *Node) Error!*Node {
        if (value.type == .noreturn) return value;
        if (value.type.isComptimeOnly()) return self.fail(value.span, "this needs a type before anything can point to it", .{});
        if (value.type == .void) return self.fail(value.span, "this has no value to point to", .{});
        const t = try self.derive(.{ .pointer = .{ .is_const = placeOf(value) != .variable, .child = value.type } });
        if (value.constant()) |known| {
            const target = try self.create(typed.Constant{ .type = value.type, .value = known });
            return self.constant(span, t, .{ .pointer = target });
        }
        return self.node(span, t, .{ .address = value });
    }

    /// Checks something with items: a slice, an array, or a pointer to an array.
    fn checkItems(self: *Checker, source: *const ast.Expr) Error!*Node {
        const base = try self.checkExpr(source, null);
        const t = if (base.type == .pointer) base.type.pointer.child else base.type;
        if (t == .slice or t == .array) return if (base.type == .pointer) self.deref(base.span, base) else base;
        if (t == .noreturn) return base;
        return self.fail(base.span, "expected an array or a slice, found {f}", .{base.type});
    }

    fn checkIndex(self: *Checker, span: Span, base_source: *const ast.Expr, index_source: *const ast.Expr) Error!*Node {
        const base = try self.checkItems(base_source);
        const index = try self.checkAs(index_source, Type.usize_);
        if (base.type == .noreturn or index.type == .noreturn) return self.sequence(span, base, index);
        const child = if (base.type == .array) base.type.array.child else base.type.slice.child;
        const len: ?i128 = if (base.type == .array) base.type.array.len else if (base.constant()) |known| known.slice.len else null;
        if (index.constant()) |known| if (len) |limit| {
            if (known.int >= limit) return self.fail(index.span, "there is no item {d}, since the length is {d}", .{ known.int, limit });
            const i: usize = @intCast(known.int);
            if (base.constant()) |items| return self.constant(span, child, switch (items) {
                .slice => |slice| slice.array.value.item(@as(usize, @intCast(slice.start)) + i),
                else => items.item(i),
            });
        };
        return self.node(span, child, .{ .index = .{ .base = base, .index = index } });
    }

    fn checkSlice(
        self: *Checker,
        span: Span,
        base_source: *const ast.Expr,
        start_source: *const ast.Expr,
        end_source: ?*const ast.Expr,
    ) Error!*Node {
        const items = try self.checkItems(base_source);
        const start = try self.checkAs(start_source, Type.usize_);
        const end = if (end_source) |source| try self.checkAs(source, Type.usize_) else null;
        if (items.type == .noreturn or start.type == .noreturn) return self.sequence(span, items, start);
        if (end != null and end.?.type == .noreturn) return self.sequence(span, start, end.?);
        const base = try self.asSlice(items);
        if (base.constant()) |known| if (start.constant()) |first| {
            const last: ?i128 = if (end) |e| (if (e.constant()) |v| v.int else null) else known.slice.len;
            if (last) |after| {
                if (first.int > after or after > known.slice.len) {
                    return self.fail(span, "{d}..{d} is outside a length of {d}", .{ first.int, after, known.slice.len });
                }
                return self.constant(span, base.type, .{ .slice = .{
                    .array = known.slice.array,
                    .start = known.slice.start + @as(u64, @intCast(first.int)),
                    .len = @intCast(after - first.int),
                } });
            }
        };
        return self.node(span, base.type, .{ .slice = .{ .base = base, .start = start, .end = end } });
    }

    /// Turns an array into a slice of all of it.
    fn asSlice(self: *Checker, items: *Node) Error!*Node {
        if (items.type != .array) return items;
        const pointer = try self.addressOf(items.span, items);
        const t = try self.derive(.{ .slice = .{ .is_const = pointer.type.pointer.is_const, .child = items.type.array.child } });
        return self.coerce(pointer, t);
    }

    // ---- Patterns ----

    fn checkCondition(self: *Checker, source: ast.Condition) Error!*Node {
        const binding = switch (source) {
            .value => |value| return self.checkAs(value, .bool),
            .binding => |b| b,
        };
        const operand = try self.checkExpr(binding.value, null);
        if (operand.type == .noreturn) return operand;
        const pattern = try self.checkPattern(binding.pattern, operand.type, .{
            .place = placeOf(operand),
            .is_var = binding.is_var,
        });
        return self.node(binding.value.span, .bool, .{ .matches = .{ .operand = operand, .pattern = try self.create(pattern) } });
    }

    const PatternContext = struct {
        /// Of the value being matched.
        place: Place,
        /// Whether new names can be changed.
        is_var: bool = false,
        /// Why there can't be new names here, if there can't.
        no_names: ?[]const u8 = null,
        no_pointers: bool = false,
    };

    /// Declares the names in the pattern in the current scope.
    fn checkPattern(self: *Checker, source: *const ast.Pattern, t: Type, context: PatternContext) Error!typed.Pattern {
        const span = source.span;
        switch (source.kind) {
            .wildcard => return .any,
            .name => |name| {
                if (context.no_names) |why| return self.fail(span, "{s}", .{why});
                if (name.by_pointer and context.no_pointers) {
                    return self.unsupported(span, "pointers into the value of a labeled 'switch' are");
                }
                const local_type = if (name.by_pointer)
                    try self.derive(.{ .pointer = .{ .is_const = context.place != .variable, .child = t } })
                else
                    t;
                const local = try self.newLocal(name.name, local_type, context.is_var);
                try self.declare(span, name.name, .{ .local = local });
                return .{ .bind = .{ .local = local, .by_pointer = name.by_pointer } };
            },
            .variant => |variant| {
                const container = t.variants() orelse {
                    const hint = if (t == .pointer) "; use '.*' to look at what it points to" else "";
                    return self.fail(span, "'.{s}' can't match {f}{s}", .{ variant.name, t, hint });
                };
                try self.resolveFields(container, span);
                const index = container.find(variant.name) orelse
                    return self.fail(span, "{f} has no variant '.{s}'", .{ t, variant.name });
                const inner = variant.payload orelse return .{ .variant = .{ .index = index, .payload = null } };
                const payload = container.fields[index].type;
                if (payload == .void) return self.fail(span, "'.{s}' has no value to match", .{variant.name});
                const pattern = try self.create(try self.checkPattern(inner, payload, context));
                return .{ .variant = .{ .index = index, .payload = pattern } };
            },
            .value => |value| return self.valuePattern(value, t),
            .range => |range| {
                const first = try self.valuePattern(range.first, t);
                const last = try self.valuePattern(range.last, t);
                if (first != .range or last != .range) return self.fail(span, "a range only matches whole numbers", .{});
                if (first.range.first > last.range.last) return self.fail(span, "this range is backwards, so it matches nothing", .{});
                return .{ .range = .{ .first = first.range.first, .last = last.range.last } };
            },
            .any_of => |sources| {
                var inner = context;
                inner.no_names = "names can't be used inside 'a | b' yet";
                const patterns = try self.arena.alloc(typed.Pattern, sources.len);
                for (sources, patterns) |s, *pattern| pattern.* = try self.checkPattern(s, t, inner);
                return .{ .any_of = patterns };
            },
        }
    }

    fn valuePattern(self: *Checker, source: *const ast.Expr, t: Type) Error!typed.Pattern {
        const is_enum = t == .container and t.container.kind == .@"enum";
        if (t != .int and t != .bool and !is_enum) return self.fail(source.span, "{f} can't be matched against a value", .{t});
        const value = try self.checkAs(source, t);
        const known = value.constant() orelse
            return self.fail(value.span, "a pattern has to be known while compiling; use '_' to match anything", .{});
        return switch (known) {
            .int => |int| .{ .range = .{ .first = int, .last = int } },
            .bool => |b| .{ .bool = b },
            .variant => |v| .{ .variant = .{ .index = v.index, .payload = null } },
            else => unreachable,
        };
    }

    fn checkSwitch(
        self: *Checker,
        span: Span,
        label: ?[]const u8,
        operand_source: *const ast.Expr,
        sources: []const ast.Arm,
        expected: ?Type,
    ) Error!*Node {
        const operand = try self.withDefaultType(try self.checkExpr(operand_source, null));
        const t = operand.type;
        if (t == .noreturn) return operand;
        if (t != .int and t != .bool and t.variants() == null) {
            if (t == .type) return self.unsupported(operand.span, "'switch' on a type is");
            const hint = if (t == .pointer) "; use '.*' to look at what it points to" else "";
            return self.fail(operand.span, "'switch' doesn't work on {f}{s}", .{ t, hint });
        }
        if (t.variants()) |container| try self.resolveFields(container, span);

        const arms = try self.arena.alloc(typed.Switch.Arm, sources.len);
        const switch_ = try self.create(typed.Switch{ .id = self.newId(), .operand = operand, .arms = arms });
        var target: Target = .{
            .parent = self.target,
            .label = label,
            .kind = .{ .switch_ = switch_ },
            .type = expected,
        };
        if (label != null) self.target = &target;
        defer self.target = target.parent;

        var earlier: std.ArrayList(typed.Pattern) = .empty;
        for (sources, arms) |source, *arm| {
            try self.pushScope();
            defer self.popScope();
            const pattern = try self.checkPattern(source.pattern, t, .{
                .place = placeOf(operand),
                .no_pointers = label != null,
            });
            if (try coverage.covered(self.arena, t, earlier.items, pattern)) {
                return self.fail(source.pattern.span, "this can never match, since the arms above handle it", .{});
            }
            try coverage.flatten(self.arena, &earlier, pattern);
            arm.* = .{ .pattern = pattern, .body = try self.checkExpr(source.body, target.type) };
        }
        if (try coverage.missing(self.arena, t, earlier.items)) |what| {
            return self.fail(operand.span, "this 'switch' doesn't handle {s}", .{what});
        }

        // `expected` or a `break` decides the type. Otherwise the arms agree.
        var result = target.type;
        if (result == null) for (arms) |arm| {
            if (result) |so_far| {
                var other = arm.body.*;
                other.type = so_far;
                result = try self.commonType(arm.body.span, &other, arm.body);
            } else result = arm.body.type;
        };
        var leaves = !switch_.has_break;
        for (arms) |*arm| {
            arm.body = try self.coerce(arm.body, result orelse .void);
            if (arm.body.type != .noreturn) leaves = false;
        }
        return self.node(span, if (leaves) .noreturn else result orelse .void, .{ .switch_ = switch_ });
    }

    fn checkFor(
        self: *Checker,
        span: Span,
        label: ?[]const u8,
        names: []const ast.Name,
        sources: []const ast.Input,
        body: *const ast.Block,
    ) Error!*Node {
        try self.pushScope();
        defer self.popScope();
        const inputs = try self.arena.alloc(typed.Loop.Input, sources.len);
        var has_length = false;
        for (sources, names, inputs) |source, name, *input| {
            var t: Type = undefined;
            switch (source) {
                .range => |range| {
                    if (name.by_pointer) return self.fail(range.start.span, "the numbers in a range have no address, so remove the '*'", .{});
                    var start = try self.checkExpr(range.start, null);
                    var end = if (range.end) |e| try self.checkExpr(e, null) else null;
                    t = if (end) |e| try self.commonType(e.span, start, e) else start.type;
                    if (t == .comptime_int) t = Type.usize_;
                    if (t == .noreturn) return start;
                    if (t != .int) return self.fail(range.start.span, "a range needs whole numbers, found {f}", .{t});
                    start = try self.coerce(start, t);
                    if (end) |e| end = try self.coerce(e, t);
                    if (end != null) has_length = true;
                    input.kind = .{ .range = .{ .start = start, .end = end } };
                },
                .value => |value| {
                    const items = try self.checkItems(value);
                    if (items.type == .noreturn) return items;
                    const slice = try self.asSlice(items);
                    const p = slice.type.slice.*;
                    t = if (name.by_pointer) try self.derive(.{ .pointer = p }) else p.child;
                    has_length = true;
                    input.kind = .{ .items = .{ .slice = slice, .by_pointer = name.by_pointer } };
                },
            }
            input.local = try self.newLocal(name.name, t, false);
        }
        if (!has_length) return self.fail(span, "this loop has no end; give one of its ranges an end", .{});
        for (names, inputs) |name, input| {
            if (std.mem.eql(u8, name.name, "_")) continue;
            try self.declare(span, name.name, .{ .local = input.local });
        }

        const loop = try self.create(typed.Loop{ .id = self.newId(), .kind = .{ .for_ = inputs }, .body = undefined });
        var target: Target = .{ .parent = self.target, .label = label, .kind = .{ .loop = loop } };
        self.target = &target;
        defer self.target = target.parent;
        loop.body = try self.coerce(try self.checkBlock(body, .void), .void);
        return self.node(span, .void, .{ .loop = loop });
    }

    fn checkBuiltin(self: *Checker, span: Span, name: []const u8, args: []const *ast.Expr) Error!*Node {
        if (std.mem.eql(u8, name, "This")) {
            if (args.len != 0) return self.fail(span, "'@This' takes no arguments", .{});
            var scope: ?*Scope = self.scope;
            while (scope) |s| : (scope = s.parent) if (s.container) |container| {
                return self.constant(span, .type, .{ .type = .{ .container = container } });
            };
            unreachable; // A file is a struct too.
        }
        const Builtin = enum { cast, truncate, print };
        const builtin = std.meta.stringToEnum(Builtin, name) orelse
            return self.fail(span, "'@{s}' is unknown or not supported by the compiler yet", .{name});
        const count: usize = if (builtin == .print) 1 else 2;
        if (args.len != count) return self.fail(span, "'@{s}' takes {d} argument(s), found {d}", .{ name, count, args.len });

        if (builtin == .print) {
            const value = try self.withDefaultType(try self.checkExpr(args[0], null));
            const fine = switch (value.type) {
                .int, .float, .bool, .noreturn => true,
                .slice => |s| s.child.eql(Type.byte),
                .container => |c| c.kind == .@"enum",
                else => false,
            };
            if (!fine) {
                return self.fail(value.span, "'@print' only takes a number, bool, string or enum for now, found {f}", .{value.type});
            }
            if (value.type == .container) try self.resolveFields(value.type.container, span);
            return self.node(span, .void, .{ .print = value });
        }

        const to = try self.typeValue(args[0]);
        const value = try self.checkExpr(args[1], null);
        if (value.type == .noreturn) return value;
        if (builtin == .truncate) {
            if (to != .int or value.type != .int or to.int.bits > value.type.int.bits) {
                return self.fail(span, "'@truncate' goes from an integer to a smaller one, not from {f} to {f}", .{ value.type, to });
            }
            if (value.constant()) |known| return self.constant(span, to, .{ .int = fold.wrap(to.int, known.int) });
            return self.node(span, to, .{ .truncate = value });
        }
        if (!to.isNumber() or !value.type.isNumber()) {
            return self.fail(span, "'@cast' converts between numbers, not from {f} to {f}", .{ value.type, to });
        }
        if (value.constant()) |known| switch (known) {
            .int => |int| {
                if (to == .int) return self.intConstant(span, to, int);
                return self.constant(span, to, .{ .float = fold.roundTo(to, @floatFromInt(int)) });
            },
            .float => |float| {
                if (to == .float) return self.constant(span, to, .{ .float = fold.roundTo(to, float) });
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
                if (a == .float) return self.constant(span, t, .{ .float = fold.roundTo(t, fold.foldFloat(op, a.float, b.float)) });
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
            if (wrapped) |value| return self.constant(span, t, .{ .int = fold.wrap(t.int, value) });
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
        const has_equality = switch (t) {
            .bool, .type, .pointer => true,
            .container => |c| c.kind == .@"enum",
            else => false,
        };
        if (!t.isNumber() and !(is_equality and has_equality)) {
            const hint = if (t.variants() != null and is_equality) "; use 'switch' or 'if const'" else "";
            return self.fail(span, "{f} can't be compared like this{s}", .{ t, hint });
        }
        if (left.constant()) |a| if (right.constant()) |b| {
            const result = switch (a) {
                .int => |value| fold.holds(op, std.math.order(value, b.int)),
                .float => |value| fold.foldFloatCompare(op, value, b.float),
                .bool => |value| (value == b.bool) == (op == .equal_equal),
                .type => |value| value.eql(b.type) == (op == .equal_equal),
                .variant => |value| (value.index == b.variant.index) == (op == .equal_equal),
                // Whether equal constants share an address is up to C.
                .pointer => return self.node(span, .bool, .{ .compare = .{ .op = op, .left = left, .right = right } }),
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
        if (conversion(a.type, b.type) != null) return b.type;
        if (conversion(b.type, a.type) != null) return a.type;
        const hint = if (a.type.isNumber() and b.type.isNumber()) "; convert one with '@cast'" else "";
        return self.fail(span, "{f} and {f} don't mix{s}", .{ a.type, b.type, hint });
    }

    fn coerce(self: *Checker, value: *Node, to: Type) Error!*Node {
        const from = value.type;
        if (from.eql(to) or from == .noreturn) return value;
        if (to == .void) return self.fail(value.span, "this value isn't used; assign it to '_' to ignore it", .{});

        if (value.constant()) |known| {
            if (known == .int and to == .int and (from == .comptime_int or fold.widens(from, to))) {
                return self.intConstant(value.span, to, known.int);
            }
            if (known == .int and (to == .float or to == .comptime_float) and (from == .comptime_int or fold.widens(from, to))) {
                return self.constant(value.span, to, .{ .float = fold.roundTo(to, @floatFromInt(known.int)) });
            }
            if (known == .float and to == .float and (from == .comptime_float or fold.widens(from, to))) {
                return self.constant(value.span, to, .{ .float = fold.roundTo(to, known.float) });
            }
            if (conversion(from, to)) |kind| switch (kind) {
                .widen => {},
                .to_const => return self.constant(value.span, to, known),
                .array_to_slice => return self.constant(value.span, to, .{ .slice = .{
                    .array = known.pointer,
                    .start = 0,
                    .len = from.pointer.child.array.len,
                } }),
            };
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
                .switch_ => |switch_| {
                    for (switch_.arms) |*arm| arm.body = try self.coerce(arm.body, to);
                    value.type = to;
                    return value;
                },
                else => {},
            }
        } else if (conversion(from, to)) |kind| {
            return self.node(value.span, to, switch (kind) {
                .widen => .{ .widen = value },
                .to_const => .{ .to_const = value },
                .array_to_slice => .{ .array_to_slice = value },
            });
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
