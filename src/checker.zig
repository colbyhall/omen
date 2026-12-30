//! Resolves names, works out types, and folds constants. Each function is
//! checked on its own, so one mistake doesn't hide mistakes elsewhere.
//!
//! An expression whose value is known has a `constant` node. Types are values
//! like any other, so `const Id = u32;` needs nothing special. Where a value has
//! to be known, `valueOf` runs whatever is needed to work it out.
//!
//! A function with `comptime` or `anytype` parameters is checked once for each
//! set of types and known values it is called with, as if those were constants.

const std = @import("std");
const ast = @import("ast.zig");
const typed = @import("typed.zig");
const fold = @import("fold.zig");
const coverage = @import("coverage.zig");
const interpreter = @import("interpreter.zig");
const verify = @import("verify.zig");
const parser = @import("parser.zig");
const Diagnostic = @import("parser.zig").Diagnostic;
const Token = @import("tokenizer.zig").Token;
const files_ = @import("files.zig");

const Allocator = std.mem.Allocator;
const Span = ast.Span;
const Type = typed.Type;
const Whole = typed.Whole;
const Value = typed.Value;
const Node = typed.Node;
const File = files_.File;
const Files = files_.Files;

pub const Error = error{ CheckFailed, OutOfMemory };

/// Checks the first file and whatever it imports. Returns null after adding to
/// `diagnostics` if the program has mistakes.
pub fn check(arena: Allocator, files: *Files, diagnostics: *std.ArrayList(Diagnostic)) error{OutOfMemory}!?typed.Program {
    var checker: Checker = .{ .arena = arena, .files = files, .diagnostics = diagnostics };
    const program = checker.program() catch |e| switch (e) {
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
    /// Set for the scope around a file.
    file: ?*const File = null,
    /// Declarations inside are only checked when used. Set for the known
    /// arguments of a generic function, and for the standard library.
    is_lazy: bool = false,
    /// Whether names may be missing, because of a mistake that was already
    /// reported.
    is_broken: bool = false,
    names: std.StringHashMapUnmanaged(Entry) = .empty,

    fn findFile(scope: *const Scope) *const File {
        var next = scope;
        while (true) : (next = next.parent.?) if (next.file) |file| return file;
    }
};

const Entry = union(enum) {
    constant: struct { type: Type, value: Value },
    local: *typed.Local,
    global: *Declaration,
    /// It has a mistake that was already reported.
    broken,
};

/// How the code being checked came to be needed, innermost first. Mistakes in
/// generic code only make sense together with who called it.
pub const Trace = struct { parent: ?*const Trace, span: Span, depth: u32 };

/// Deep enough for real programs, but stops ones that never end.
const max_depth = 1000;
/// How often `comptime for` can repeat its body.
const max_unrolled = 10_000;

const State = enum { waiting, working, done, failed };

/// Something declared in a file or a type. Worked out when first used, so the
/// order doesn't matter.
const Declaration = struct {
    source: ast.Declaration,
    is_pub: bool,
    name: []const u8,
    scope: *Scope,
    trace: ?*const Trace,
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
    trace: ?*const Trace,
    state: State = .waiting,
};

/// The body of a function that has to be checked at some point.
const Pending = struct {
    function: *typed.Function,
    body: *ast.Block,
    scope: *Scope,
    trace: ?*const Trace,
    state: State = .waiting,
};

/// A function with parameters that are only known at each call.
const Generic = struct {
    name: []const u8,
    span: Span,
    params: []const ast.Param,
    return_type: *ast.Expr,
    body: *ast.Block,
    scope: *Scope,
    instances: std.ArrayList(Instance) = .empty,

    const Instance = struct { key: []const Value, function: *typed.Function };
};

/// `comptime { }` in a type or a file.
const ComptimeBlock = struct { source: *const ast.Block, scope: *Scope, trace: ?*const Trace };

fn isAnytype(source: *const ast.Expr) bool {
    return source.kind == .identifier and std.mem.eql(u8, source.kind.identifier, "anytype");
}

/// Something a `break` or `continue` can refer to.
const Target = struct {
    parent: ?*Target,
    label: ?[]const u8,
    kind: typed.Target,
    /// For a labeled block or `switch`: what its value should be, once known.
    type: ?Type = null,
    /// Set for `comptime for`, which `kind` is the block around. This is the
    /// block for one round.
    round: ?*typed.Block = null,
};

/// Whether something has an address, and whether it can be changed there.
const Place = enum { none, fixed, variable };

/// Null for types that '@bitCast' doesn't work with.
fn bitCastSize(t: Type) ?u16 {
    return switch (t) {
        .int => |int| int.bits,
        .float => |bits| bits,
        else => if (t.backing()) |int| int.int.bits else null,
    };
}

fn placeOf(node: *const Node) Place {
    return switch (node.kind) {
        .local => |local| if (local.is_var) .variable else .fixed,
        .global => .variable,
        .constant => .fixed,
        .field => |f| placeOf(f.base),
        .bits => |b| placeOf(b.base),
        .len => |base| placeOf(base),
        .index => |i| switch (i.base.type) {
            .slice, .many_pointer => |s| if (s.is_const) .fixed else .variable,
            else => placeOf(i.base),
        },
        .deref => |base| if (base.type == .pointer and !base.type.pointer.is_const) .variable else .fixed,
        else => .none,
    };
}

/// Function types hold a list, which the automatic way doesn't look into.
const SignatureContext = struct {
    pub fn hash(_: SignatureContext, key: Type.Signature) u64 {
        var hasher = std.hash.Wyhash.init(0);
        for (key.params) |param| std.hash.autoHash(&hasher, param);
        std.hash.autoHash(&hasher, key.return_type);
        return hasher.final();
    }

    pub fn eql(_: SignatureContext, a: Type.Signature, b: Type.Signature) bool {
        if (a.params.len != b.params.len or !a.return_type.eql(b.return_type)) return false;
        for (a.params, b.params) |x, y| if (!x.eql(y)) return false;
        return true;
    }
};

const Conversion = enum { widen, to_const, array_to_slice, to_void };

/// How to turn one type into another without losing anything.
fn conversion(from: Type, to: Type) ?Conversion {
    switch (from) {
        .int, .float => return if (fold.widens(from, to)) .widen else null,
        .pointer => |a| switch (to) {
            .pointer => |b| {
                if (a.is_const and !b.is_const) return null;
                if (b.child == .void and a.child != .void) return .to_void;
                return if (b.is_const and a.child.eql(b.child)) .to_const else null;
            },
            .slice => |b| {
                if (a.child != .array or !a.child.array.child.eql(b.child)) return null;
                // Nothing can be changed through an empty slice.
                return if (b.is_const or !a.is_const or a.child.array.len == 0) .array_to_slice else null;
            },
            else => return null,
        },
        .slice => |a| return if (to == .slice and to.slice.is_const and a.child.eql(to.slice.child)) .to_const else null,
        .many_pointer => |a| {
            if (to == .pointer and to.pointer.child == .void) return if (a.is_const and !to.pointer.is_const) null else .to_void;
            return if (to == .many_pointer and to.many_pointer.is_const and a.child.eql(to.many_pointer.child)) .to_const else null;
        },
        else => return null,
    }
}

pub const Checker = struct {
    arena: Allocator,
    files: *Files,
    /// The struct that each file is, by path. Null if it has mistakes.
    imported: std.StringHashMapUnmanaged(?Type) = .empty,
    /// Around every file.
    root: Scope = .{ .parent = null },
    diagnostics: *std.ArrayList(Diagnostic),
    pending: std.ArrayList(*Pending) = .empty,
    bodies: std.AutoHashMapUnmanaged(*const typed.Function, *Pending) = .empty,
    generics: std.AutoHashMapUnmanaged(*const typed.Function, *Generic) = .empty,
    comptime_blocks: std.ArrayList(ComptimeBlock) = .empty,
    tests: std.ArrayList(typed.Test) = .empty,
    /// Where each of them is.
    test_files: std.ArrayList(*const File) = .empty,
    globals: std.ArrayList(*typed.Global) = .empty,
    declarations: std.ArrayList(*Declaration) = .empty,
    containers: std.ArrayList(*ContainerSource) = .empty,
    sources: std.AutoHashMapUnmanaged(*const typed.Container, *ContainerSource) = .empty,
    derived: std.AutoHashMapUnmanaged(Derived, Type) = .empty,
    signatures: std.HashMapUnmanaged(Type.Signature, Type, SignatureContext, 80) = .empty,
    /// The types of literals like `.{ 1, 2 }`. Each is created only once.
    anonymous: std.ArrayList(*typed.Container) = .empty,
    /// The types from `@Struct` and the like, and those without a name so far.
    made: std.ArrayList(*typed.Container) = .empty,
    unnamed: std.AutoHashMapUnmanaged(*const typed.Container, void) = .empty,
    /// Null while it is being worked out.
    layouts: std.AutoHashMapUnmanaged(*const typed.Container, ?Layout) = .empty,
    used_layouts: std.ArrayList(typed.Layout) = .empty,
    /// The type of what `@typeInfo` returns.
    /// Null for a bare program.
    type_info: ?*typed.Container = null,
    next_id: u32 = 1,

    scope: *Scope = undefined,
    function: ?*typed.Function = null,
    target: ?*Target = null,
    /// Whether this is the code of a `defer`, which nothing can jump out of.
    in_defer: bool = false,
    trace: ?*const Trace = null,
    /// Whether the code being checked only runs while compiling.
    in_comptime: bool = true,

    const Layout = struct { size: u64, alignment: u64 };

    const Derived = union(enum) {
        pointer: typed.Type.Pointer,
        slice: typed.Type.Pointer,
        many_pointer: typed.Type.Pointer,
        array: typed.Type.Array,
        optional: Type,
    };

    // ---- Helpers ----

    pub fn fail(self: *Checker, span: Span, comptime format: []const u8, args: anytype) Error {
        const message = try std.fmt.allocPrint(self.arena, format, args);
        // Generic code can have the same mistake every time it is used.
        for (self.diagnostics.items) |other| {
            if (std.meta.eql(other.span, span) and std.mem.eql(u8, other.message, message)) return error.CheckFailed;
        }
        var trace: std.ArrayList(Span) = .empty;
        var next = self.trace;
        while (next) |t| : (next = t.parent) {
            if (trace.items.len == 5) break;
            // Recursion would only repeat the same place.
            if (trace.items.len > 0 and std.meta.eql(trace.items[trace.items.len - 1], t.span)) continue;
            try trace.append(self.arena, t.span);
        }
        try self.diagnostics.append(self.arena, .{ .span = span, .message = message, .trace = trace.items });
        return error.CheckFailed;
    }

    /// For code that is needed because of what is at `span`.
    pub fn pushTrace(self: *Checker, span: Span) Error!*const Trace {
        const depth = if (self.trace) |trace| trace.depth + 1 else 1;
        if (depth > max_depth) return self.fail(span, "this keeps calling itself while compiling", .{});
        return self.create(Trace{ .parent = self.trace, .span = span, .depth = depth });
    }

    fn unsupported(self: *Checker, span: Span, what: []const u8) Error {
        return self.fail(span, "{s} not supported by the compiler yet", .{what});
    }

    fn newId(self: *Checker) u32 {
        defer self.next_id += 1;
        return self.next_id;
    }

    pub fn create(self: *Checker, value: anytype) Error!*@TypeOf(value) {
        const pointer = try self.arena.create(@TypeOf(value));
        pointer.* = value;
        return pointer;
    }

    fn node(self: *Checker, span: Span, t: Type, kind: Node.Kind) Error!*Node {
        return self.create(Node{ .span = span, .type = t, .kind = kind });
    }

    fn constant(self: *Checker, span: Span, t: Type, value: Value) Error!*Node {
        // What is in an `anytype` is known here, so use that. `box` keeps it.
        if (t == .any) return self.constant(span, value.any.type, value.any.value);
        return self.node(span, t, .{ .constant = value });
    }

    /// Creates each pointer, slice, array and optional type only once.
    fn derive(self: *Checker, key: Derived) Error!Type {
        const result = try self.derived.getOrPut(self.arena, key);
        if (!result.found_existing) result.value_ptr.* = switch (key) {
            .pointer => |p| .{ .pointer = try self.create(p) },
            .slice => |p| .{ .slice = try self.create(p) },
            .many_pointer => |p| .{ .many_pointer = try self.create(p) },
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

    /// The type of a function, also created only once.
    fn functionType(self: *Checker, params: []const Type, return_type: Type) Error!Type {
        const signature: Type.Signature = .{ .params = params, .return_type = return_type };
        const result = try self.signatures.getOrPut(self.arena, signature);
        if (!result.found_existing) result.value_ptr.* = .{ .function = try self.create(signature) };
        return result.value_ptr.*;
    }

    /// Whether values of this type only exist while compiling.
    pub fn isComptimeOnly(self: *Checker, t: Type) Error!bool {
        var seen: std.AutoHashMapUnmanaged(*const typed.Container, void) = .empty;
        return self.findComptimeOnly(&seen, t);
    }

    fn findComptimeOnly(self: *Checker, seen: *std.AutoHashMapUnmanaged(*const typed.Container, void), t: Type) Error!bool {
        switch (t) {
            .comptime_int, .comptime_float, .type, .any, .generic_function => return true,
            .function => |f| {
                for (f.params) |param| if (try self.findComptimeOnly(seen, param)) return true;
                return self.findComptimeOnly(seen, f.return_type);
            },
            .pointer, .slice, .many_pointer => |p| return self.findComptimeOnly(seen, p.child),
            .array => |a| return self.findComptimeOnly(seen, a.child),
            .container => |container| {
                if ((try seen.getOrPut(self.arena, container)).found_existing) return false;
                if (self.sources.get(container)) |source| {
                    // While its own fields are being worked out, assume not.
                    // `verify` looks at everything again later.
                    if (source.state == .working) return false;
                    try self.resolveFields(container, source.span);
                }
                for (container.fields) |field| if (try self.findComptimeOnly(seen, field.type)) return true;
                return false;
            },
            .int, .float, .bool, .void, .noreturn => return false,
        }
    }

    /// Whether every call has to run while compiling, because a parameter or
    /// the result only exists then.
    pub fn isComptimeFunction(self: *Checker, function: *const typed.Function) Error!bool {
        for (function.params) |param| if (try self.isComptimeOnly(param.type)) return true;
        return self.isComptimeOnly(function.return_type);
    }

    const Context = struct {
        scope: *Scope,
        function: ?*typed.Function,
        target: ?*Target,
        in_defer: bool,
        trace: ?*const Trace,
        in_comptime: bool,
    };

    /// Switches to checking something outside any function. Pass the result
    /// to `leave`.
    fn enter(self: *Checker, scope: *Scope, trace: ?*const Trace) Context {
        const saved: Context = .{
            .scope = self.scope,
            .function = self.function,
            .target = self.target,
            .in_defer = self.in_defer,
            .trace = self.trace,
            .in_comptime = self.in_comptime,
        };
        self.scope = scope;
        self.function = null;
        self.target = null;
        self.in_defer = false;
        self.trace = trace;
        self.in_comptime = true;
        return saved;
    }

    fn leave(self: *Checker, saved: Context) void {
        self.scope = saved.scope;
        self.function = saved.function;
        self.target = saved.target;
        self.in_defer = saved.in_defer;
        self.trace = saved.trace;
        self.in_comptime = saved.in_comptime;
    }

    // ---- Known values ----

    /// The value of an expression, which may have to run now to find out.
    fn valueOf(self: *Checker, value: *const Node) Error!Value {
        return value.constant() orelse interpreter.run(self, value);
    }

    /// Replaces an expression by its value.
    fn evaluate(self: *Checker, value: *Node) Error!*Node {
        if (value.kind == .constant) return value;
        const result = try self.valueOf(value);
        return if (value.type == .void) self.nothing(value.span) else self.constant(value.span, value.type, result);
    }

    /// An expression that does nothing and has no value.
    fn nothing(self: *Checker, span: Span) Error!*Node {
        const block = try self.create(typed.Block{ .id = self.newId(), .statements = &.{}, .value = null });
        return self.node(span, .void, .{ .block = block });
    }

    fn string(self: *Checker, bytes: []const u8) Error!Value {
        const array = try self.create(typed.Constant{
            .type = try self.derive(.{ .array = .{ .len = bytes.len, .child = Type.byte } }),
            .value = .{ .bytes = bytes },
        });
        return .{ .slice = .{ .array = array, .start = 0, .len = bytes.len } };
    }

    fn stringType(self: *Checker) Error!Type {
        return self.derive(.{ .slice = .{ .is_const = true, .child = Type.byte } });
    }

    /// The bytes of a string, once its value is known.
    pub fn stringBytes(self: *Checker, value: Value) Error![]const u8 {
        const slice = value.slice;
        const bytes = try self.arena.alloc(u8, @intCast(slice.len));
        for (bytes, @as(usize, @intCast(slice.start))..) |*byte, i| byte.* = @intCast(slice.array.value.item(i).int);
        return bytes;
    }

    fn knownString(self: *Checker, source: *const ast.Expr) Error![]const u8 {
        return self.stringBytes(try self.valueOf(try self.checkAs(source, try self.stringType())));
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
        var is_broken = false;
        while (scope) |s| : (scope = s.parent) {
            if (s.is_broken) is_broken = true;
            const entry = s.names.get(name) orelse continue;
            return self.useEntry(span, name, entry);
        }
        if (std.mem.eql(u8, name, "_")) return self.fail(span, "'_' can only be assigned to", .{});
        if (is_broken) return error.CheckFailed;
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
                if (declaration.state != .working or declaration.global == null) try self.resolve(declaration, span);
                if (declaration.global) |global| return self.node(span, global.type, .{ .global = global });
                return self.constant(span, declaration.type, declaration.value);
            },
            .broken => return error.CheckFailed,
        }
    }

    // ---- Outside functions ----

    /// Makes the struct that a file is.
    fn newFile(self: *Checker, file: *const File) Error!Type {
        const path = try self.files.resolve(file, std.fs.path.basenamePosix(file.path));
        try self.imported.put(self.arena, path, null);
        const tree = try parser.parse(self.arena, file.source, file.base);
        try self.diagnostics.appendSlice(self.arena, tree.mistakes);
        const scope = try self.create(Scope{ .parent = &self.root, .file = file, .is_lazy = file.isStd() });
        const saved = self.enter(scope, null);
        defer self.leave(saved);
        const t = try self.newContainer(tree.file, file.name(), .{ .start = file.base, .end = file.base });
        try self.imported.put(self.arena, path, t);
        return t;
    }

    fn import(self: *Checker, span: Span, name: []const u8) Error!Type {
        const path = try self.files.resolve(self.scope.findFile(), name);
        if (self.imported.get(path)) |known| return known orelse error.CheckFailed;
        const file = try self.files.load(path) orelse return self.fail(span, "can't read '{s}'", .{path});
        return self.newFile(file);
    }

    /// Something in the standard library that the compiler itself uses.
    fn stdMember(self: *Checker, file_name: []const u8, name: []const u8) Error!*Node {
        const nowhere: Span = .{ .start = 0, .end = 0 };
        const saved = self.enter(&self.root, null);
        defer self.leave(saved);
        const path = try std.fmt.allocPrint(self.arena, "<std>/{s}", .{file_name});
        return self.namespaceMember(nowhere, try self.stdFile(path), name);
    }

    fn stdFile(self: *Checker, path: []const u8) Error!Type {
        if (self.imported.get(path)) |known| return known orelse error.CheckFailed;
        return self.newFile((try self.files.load(path)).?);
    }

    fn typeInfoType(self: *Checker, span: Span) Error!*typed.Container {
        return self.type_info orelse self.fail(span, "a program compiled with '--bare' can't look into types", .{});
    }

    /// Whether this is `omen test std`. Otherwise its tests don't run.
    fn testsStd(self: *const Checker) bool {
        return self.files.for_tests and self.files.list.items[0].isStd();
    }

    fn program(self: *Checker) Error!typed.Program {
        const file = self.files.list.items[0];
        self.scope = &self.root;
        var panics: ?typed.Panics = null;
        var start: ?*typed.Function = null;
        if (!self.files.is_bare) {
            const builtins = try self.newFile((try self.files.add("<std>/builtin.omen", @embedFile("builtin.omen"))).?);
            self.scope = self.sources.get(builtins.container).?.scope;
            self.type_info = (try self.namespaceMember(.{ .start = 0, .end = 0 }, builtins, "TypeInfo")).constant().?.type.container;
            panics = @as(typed.Panics, undefined);
            inline for (@typeInfo(typed.Panics).@"struct".fields) |field| {
                @field(panics.?, field.name) = (try self.stdMember("panic.omen", field.name)).constant().?.function;
            }
            start = (try self.stdMember("os.omen", "start")).constant().?.function;
        }
        const testing: ?typed.Testing = if (!self.files.for_tests) null else .{
            .chosen = (try self.stdMember("testing.omen", "chosen")).constant().?.function,
            .finish = (try self.stdMember("testing.omen", "finish")).constant().?.function,
        };

        self.scope = &self.root;
        const file_type = try self.newFile(file);
        const file_scope = self.sources.get(file_type.container).?.scope;
        // Not all of them import each other.
        if (self.testsStd()) for (files_.std_files) |one| {
            _ = try self.stdFile(one.path);
        };

        // Checking one thing can add more to any of these lists.
        var declarations: usize = 0;
        var containers: usize = 0;
        var blocks: usize = 0;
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
            } else if (blocks < self.comptime_blocks.items.len) result: {
                blocks += 1;
                break :result self.runComptimeBlock(self.comptime_blocks.items[blocks - 1]);
            } else if (bodies < self.pending.items.len) result: {
                bodies += 1;
                const function = self.pending.items[bodies - 1].function;
                break :result self.needBody(function, self.pending.items[bodies - 1].body.span);
            } else break;
            // Mistakes are already in the list, so look for more.
            result catch |e| if (e == error.OutOfMemory) return e;
        }

        if (self.diagnostics.items.len > 0) return error.CheckFailed;
        var finite: std.AutoHashMapUnmanaged(*const typed.Container, bool) = .empty;
        for (self.containers.items) |source| try self.checkFinite(&finite, source, .{ .container = source.container });

        const main = if (testing == null) try self.findMain(file_scope) else null;
        // Only what `main` ends up using is part of the program. The rest may
        // be for use while compiling.
        var functions: std.AutoArrayHashMapUnmanaged(*typed.Function, void) = .empty;
        if (main) |function| try functions.put(self.arena, function, {});
        if (start) |function| try functions.put(self.arena, function, {});
        if (testing) |t| {
            try functions.put(self.arena, t.chosen, {});
            try functions.put(self.arena, t.finish, {});
            for (self.tests.items) |t_| try functions.put(self.arena, t_.function, {});
        }
        if (panics) |p| inline for (@typeInfo(typed.Panics).@"struct".fields) |field| try functions.put(self.arena, @field(p, field.name), {});
        for (self.globals.items) |global| try verify.addValue(self, global.value, &functions);
        var next: usize = 0;
        while (next < functions.count()) : (next += 1) {
            const f = functions.keys()[next];
            if (f.extern_name != null) continue;
            self.trace = self.bodies.get(f).?.trace;
            verify.function(self, f, &functions) catch |e| if (e == error.OutOfMemory) return e;
        }
        if (self.diagnostics.items.len > 0) return error.CheckFailed;
        return .{
            .globals = self.globals.items,
            .functions = functions.keys(),
            .main = main,
            .tests = self.tests.items,
            .testing = testing,
            .start = start,
            .layouts = self.used_layouts.items,
            .panics = panics,
        };
    }

    fn findMain(self: *Checker, file_scope: *Scope) Error!*typed.Function {
        const main = file_scope.names.get("main") orelse
            return self.fail(.{ .start = 0, .end = 0 }, "the program needs a 'main' function", .{});
        const declaration = main.global;
        if (declaration.value != .function) return self.fail(declaration.source.span, "'main' must be a function", .{});
        const function = declaration.value.function;
        if (!declaration.type.eql(try self.functionType(&.{}, .void))) {
            return self.fail(declaration.source.span, "'main' must be 'fn() void'", .{});
        }
        if (function.extern_name != null) return self.fail(declaration.source.span, "'main' can't be a C function", .{});
        return function;
    }

    fn runComptimeBlock(self: *Checker, block: ComptimeBlock) Error!void {
        const saved = self.enter(block.scope, block.trace);
        defer self.leave(saved);
        _ = try self.valueOf(try self.coerce(try self.checkBlock(block.source, .void), .void));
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
        const scope = try self.create(Scope{ .parent = self.scope, .container = container, .is_broken = source.is_broken });
        const trace = self.trace;
        const saved = self.enter(scope, trace);
        defer self.leave(saved);

        // What a generic type declares may only make sense for some of the
        // types it is used with, so it is only checked when used.
        var outer: ?*const Scope = scope;
        const is_lazy = while (outer) |s| : (outer = s.parent) {
            if (s.is_lazy) break true;
        } else false;

        for (source.members) |member| switch (member) {
            .declaration => |d| {
                const declaration = try self.create(Declaration{
                    .source = d.declaration,
                    .is_pub = d.is_pub,
                    .name = d.declaration.target.name,
                    .scope = scope,
                    .trace = trace,
                });
                self.declare(d.declaration.span, declaration.name, .{ .global = declaration }) catch |e| {
                    if (e == error.OutOfMemory) return e;
                    continue;
                };
                if (!is_lazy) try self.declarations.append(self.arena, declaration);
            },
            .field => {},
            .broken => |b| self.declare(b.span, b.name, .broken) catch |e| {
                if (e == error.OutOfMemory) return e;
            },
            .test_ => |t| if (self.files.for_tests and (!scope.findFile().isStd() or self.testsStd())) try self.addTest(t.name, t.body, scope),
            .comptime_ => |b| try self.comptime_blocks.append(self.arena, .{ .source = b, .scope = scope, .trace = trace }),
        };
        const info = try self.create(ContainerSource{
            .container = container,
            .source = source,
            .span = span,
            .scope = scope,
            .trace = trace,
        });
        try self.containers.append(self.arena, info);
        try self.sources.put(self.arena, container, info);
        return .{ .container = container };
    }

    fn addTest(self: *Checker, name: *const ast.Expr, body: *ast.Block, scope: *Scope) Error!void {
        const text = try self.knownString(name);
        const file = scope.findFile();
        for (self.tests.items, self.test_files.items) |other, other_file| {
            if (other_file == file and std.mem.eql(u8, other.name, text)) {
                // The rest of the file is still worth checking.
                switch (self.fail(name.span, "this file already has a test with this name", .{})) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.CheckFailed => {},
                }
            }
        }
        const function = try self.create(typed.Function{
            .id = self.newId(),
            .name = "test",
            .params = &.{},
            .return_type = .void,
            .is_test = true,
        });
        try self.addBody(function, body, scope);
        try self.tests.append(self.arena, .{ .name = text, .function = function });
        try self.test_files.append(self.arena, file);
    }

    fn resolveFields(self: *Checker, container: *typed.Container, used_at: Span) Error!void {
        const info = self.sources.get(container) orelse return; // Already known.
        switch (info.state) {
            .done => return,
            .failed => return error.CheckFailed,
            .working => return self.fail(used_at, "the fields of '{s}' depend on themselves", .{container.name}),
            .waiting => {},
        }
        info.state = .working;
        errdefer info.state = .failed;
        // Already reported.
        if (info.source.is_broken) return error.CheckFailed;
        const saved = self.enter(info.scope, info.trace);
        defer self.leave(saved);

        if (container.kind == .@"struct") if (info.source.tag_type) |source| {
            const t = try self.typeValue(source);
            if (t != .int or t.int.signed) return self.fail(source.span, "a packed struct is stored as an unsigned integer, not as {f}", .{t});
            container.backing = t.int;
        };

        var fields: std.ArrayList(typed.Container.Field) = .empty;
        var next_value: Whole = 0;
        var next_bit: u16 = 0;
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
                field.type = try self.typeValue(t);
                // `Result(void, E)` has an `.ok` without a value.
                if (field.type == .void and container.kind != .@"union") return self.fail(t.span, "a field can't be 'void'", .{});
                if (container.backing) |backing| {
                    if (field.type == .container) try self.resolveFields(field.type.container, t.span);
                    const count = field.type.bitCount() orelse return self.fail(
                        t.span,
                        "a packed struct can't hold {f}, only 'bool', integers, enums and packed structs",
                        .{field.type},
                    );
                    field.bit = next_bit;
                    next_bit += count;
                    if (next_bit > backing.bits) return self.fail(source.span, "'{s}' doesn't fit: this needs {d} bits, but {f} has {d}", .{
                        source.name, next_bit, Type{ .int = backing }, backing.bits,
                    });
                }
            }
            switch (container.kind) {
                .@"struct" => if (source.default) |default| {
                    field.default = try self.valueOf(try self.checkAs(default, field.type));
                },
                .@"union" => if (source.default) |default| {
                    return self.fail(default.span, "a union's field can't have a value", .{});
                },
                .@"enum" => if (source.default) |default| {
                    const value = try self.checkExpr(default, null);
                    if (value.type != .int and value.type != .comptime_int) {
                        return self.fail(value.span, "expected a whole number, found {f}", .{value.type});
                    }
                    next_value = (try self.valueOf(value)).int;
                },
            }
            if (container.kind != .@"struct") {
                if (next_value > typed.max_whole) return self.fail(source.span, "this number is too big", .{});
                field.tag_value = next_value;
                for (fields.items) |other| if (other.tag_value == next_value) {
                    return self.fail(source.span, "'{s}' and '{s}' are both {d}", .{ other.name, field.name, next_value });
                };
                next_value += 1;
            }
            try fields.append(self.arena, field);
        }

        if (container.kind == .@"struct") {
            // Only a packed one has a type to store it as.
        } else if (info.source.tag_type) |tag| {
            const t = try self.typeValue(tag);
            if (t != .int) return self.fail(tag.span, "an enum is stored as an integer, not as {f}", .{t});
            container.tag = t.int;
        } else {
            // The smallest type that has room for every value.
            for ([_][]const u8{ "u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "u128", "i128" }) |name| {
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

        const saved = self.enter(declaration.scope, declaration.trace);
        defer self.leave(saved);

        const source = declaration.source;
        const t = if (source.type) |t| try self.declaredType(t, source.value) else null;
        if (source.is_var and t != null) {
            // Its address is known before its value is.
            declaration.global = try self.create(typed.Global{ .id = self.newId(), .name = declaration.name, .type = t.?, .value = .void });
        }
        const value = try self.evaluate(try self.declaredValue(source, t, declaration.name, .outside));
        const result = value.constant() orelse return self.fail(source.value.span, "this has no value to give '{s}'", .{declaration.name});
        declaration.type = value.type;
        declaration.value = result;
        if (source.is_var) {
            const global = declaration.global orelse try self.create(typed.Global{
                .id = self.newId(),
                .name = declaration.name,
                .type = value.type,
                .value = undefined,
            });
            global.value = result;
            try self.globals.append(self.arena, global);
            declaration.global = global;
        }
        declaration.state = .done;
    }

    /// The value of `const name: T = value` as a `T`, if it has one.
    fn declaredValue(self: *Checker, source: ast.Declaration, type_: ?Type, name: []const u8, where: enum { outside, inside }) Error!*Node {
        if (source.is_comptime and !self.in_comptime) {
            if (source.is_var) return self.unsupported(source.span, "'comptime var' is");
            // As if it was `const name = comptime value`.
            const in_comptime = self.in_comptime;
            defer self.in_comptime = in_comptime;
            self.in_comptime = true;
            return self.evaluate(try self.declaredValue(source, type_, name, where));
        }
        const value = if (type_) |t|
            try self.checkAs(source.value, t)
        else switch (source.value.kind) {
            // These take the name of what they are assigned to.
            .function => try self.checkFunction(source.value, name),
            .extern_ => try self.checkExtern(source.value, name),
            .container => |c| try self.constant(source.value.span, .type, .{
                .type = try self.newContainer(c, name, source.value.span),
            }),
            else => try self.checkExpr(source.value, null),
        };

        self.nameMade(value, name);

        // Outside functions, a constant always gets a known value in the end.
        const may_vary = source.is_var or (value.constant() == null and where == .inside);
        if (may_vary and try self.isComptimeOnly(value.type)) {
            const keyword = if (source.is_var) "var" else "const";
            if (value.type.isNumber()) {
                return self.fail(source.value.span, "'{s}' needs a type, as in '{s} {s}: i32 = ...'", .{ name, keyword, name });
            }
            if (where == .outside or !self.in_comptime) {
                return self.fail(source.value.span, "a variable can't hold {f}, which only exists while compiling", .{value.type});
            }
        }
        if (value.type == .void) return self.fail(source.value.span, "this has no value to give '{s}'", .{name});
        return value;
    }

    /// Like `runtimeType`, but fills in the length of `[_]T`.
    fn declaredType(self: *Checker, source: *const ast.Expr, value: *const ast.Expr) Error!Type {
        if (source.kind != .array_type or source.kind.array_type.len != null) return self.typeValue(source);
        if (value.kind != .literal or value.kind.literal.type != null) {
            return self.fail(source.span, "'[_]' needs a literal to count, as in '.{{ 1, 2 }}'", .{});
        }
        const child = try self.itemType(source.kind.array_type.child);
        return self.derive(.{ .array = .{ .len = value.kind.literal.elements.len, .child = child } });
    }

    /// The `T` in `[*]T`, `[]T`, `[n]T` and `?T`.
    fn itemType(self: *Checker, source: *const ast.Expr) Error!Type {
        const t = try self.typeValue(source);
        if (t == .void) return self.fail(source.span, "'void' has no values, so it can't be used here", .{});
        return t;
    }

    // ---- Functions ----

    fn checkFunction(self: *Checker, expr: *const ast.Expr, name: []const u8) Error!*Node {
        const source = expr.kind.function;
        const body = source.body orelse return self.checkFunctionType(expr.span, source.params, source.return_type);
        const function = try self.create(typed.Function{
            .id = self.newId(),
            .name = name,
            .params = &.{},
            .return_type = .void,
        });
        for (source.params) |param| if (param.is_comptime or isAnytype(param.type)) {
            try self.generics.put(self.arena, function, try self.create(Generic{
                .name = name,
                .span = expr.span,
                .params = source.params,
                .return_type = source.return_type,
                .body = body,
                .scope = self.scope,
            }));
            return self.constant(expr.span, .generic_function, .{ .function = function });
        };

        const scope = try self.create(Scope{ .parent = self.scope });
        const saved = self.enter(scope, self.trace);
        defer self.leave(saved);
        self.function = function;

        const params = try self.arena.alloc(*typed.Local, source.params.len);
        const types = try self.arena.alloc(Type, source.params.len);
        for (source.params, params, types) |param, *slot, *t| {
            t.* = try self.paramType(param);
            slot.* = try self.declareParam(function, param, t.*);
        }
        function.params = params;
        function.return_type = try self.returnType(source.return_type);
        try self.addBody(function, body, scope);
        return self.constant(expr.span, try self.functionType(types, function.return_type), .{ .function = function });
    }

    /// `extern fn(A, B) C`. `name` is what it is assigned to.
    fn checkExtern(self: *Checker, expr: *const ast.Expr, name: ?[]const u8) Error!*Node {
        const source = expr.kind.extern_;
        const symbol = if (source.name) |given| try self.knownString(given) else name orelse
            return self.fail(expr.span, "this needs its name in C, as in 'extern(\"puts\") fn'", .{});
        // C compilers allow '$', and Apple uses it.
        const is_valid = for (symbol, 0..) |char, i| {
            if (!std.ascii.isAlphanumeric(char) and char != '_' and char != '$' or i == 0 and std.ascii.isDigit(char)) break false;
        } else symbol.len > 0;
        if (!is_valid) return self.fail(if (source.name) |given| given.span else expr.span, "'{s}' can't be a name in C", .{symbol});

        const parts = source.function.kind.function;
        const t = (try self.checkFunctionType(source.function.span, parts.params, parts.return_type)).constant().?.type;
        const function = try self.create(typed.Function{
            .id = self.newId(),
            .name = symbol,
            .params = &.{},
            .return_type = t.function.return_type,
            .extern_name = symbol,
        });
        const params = try self.arena.alloc(*typed.Local, parts.params.len);
        for (parts.params, t.function.params, params) |param, param_type, *slot| {
            try self.needsCType(param.type.span, param_type);
            slot.* = try self.create(typed.Local{
                .id = self.newId(),
                .name = param.name orelse "",
                .type = param_type,
                .is_var = false,
                .function = function,
            });
        }
        try self.needsCType(parts.return_type.span, function.return_type);
        function.params = params;
        return self.constant(expr.span, t, .{ .function = function });
    }

    /// Fails for types that a C function can't take or return.
    fn needsCType(self: *Checker, span: Span, t: Type) Error!void {
        if (try self.isComptimeOnly(t)) return self.fail(span, "{f} only exists while compiling, so C can't use it", .{t});
        switch (t) {
            .slice => return self.fail(span, "C has no slices; pass '.ptr' and '.len' instead of {f}", .{t}),
            .array => return self.fail(span, "C can't take an array itself; pass a pointer instead of {f}", .{t}),
            .container => |c| if (c.kind == .@"union" and !t.isNullable()) {
                return self.fail(span, "C doesn't know {f}; only an optional pointer or function works", .{t});
            },
            .function => |f| {
                for (f.params) |param| try self.needsCType(span, param);
                try self.needsCType(span, f.return_type);
            },
            else => {},
        }
    }

    /// `fn(A, B) C`, without a body.
    fn checkFunctionType(self: *Checker, span: Span, params: []const ast.Param, return_type: *const ast.Expr) Error!*Node {
        const types = try self.arena.alloc(Type, params.len);
        for (params, types) |param, *t| {
            const is_generic = param.is_comptime or isAnytype(param.type);
            if (!is_generic) t.* = try self.typeValue(param.type);
            if (is_generic or t.* == .type) {
                return self.fail(param.type.span, "a function that takes this is generic, so it has no type of its own", .{});
            }
            if (t.* == .void) return self.fail(param.type.span, "a parameter can't be 'void'", .{});
        }
        return self.constant(span, .type, .{ .type = try self.functionType(types, try self.returnType(return_type)) });
    }

    fn paramType(self: *Checker, param: ast.Param) Error!Type {
        const t = try self.typeValue(param.type);
        if (t == .void) return self.fail(param.type.span, "a parameter can't be 'void'", .{});
        if (t == .type and !param.is_comptime and param.type.kind == .identifier) {
            return self.fail(param.type.span, "a parameter that takes a type has to be 'comptime'", .{});
        }
        return t;
    }

    fn declareParam(self: *Checker, function: *typed.Function, param: ast.Param, t: Type) Error!*typed.Local {
        const local = try self.create(typed.Local{
            .id = self.newId(),
            .name = param.name.?,
            .type = t,
            .is_var = false,
            .function = function,
        });
        try self.declare(param.type.span, local.name, .{ .local = local });
        return local;
    }

    fn addBody(self: *Checker, function: *typed.Function, body: *ast.Block, scope: *Scope) Error!void {
        const pending = try self.create(Pending{ .function = function, .body = body, .scope = scope, .trace = self.trace });
        try self.pending.append(self.arena, pending);
        try self.bodies.put(self.arena, function, pending);
    }

    /// Checks the body of a function unless that already happened.
    pub fn needBody(self: *Checker, function: *typed.Function, used_at: Span) Error!void {
        const pending = self.bodies.get(function) orelse
            return self.fail(used_at, "'{s}' is a C function, so it only works when the program runs", .{function.name});
        switch (pending.state) {
            .done => return,
            .failed => return error.CheckFailed,
            .working => return self.fail(used_at, "'{s}' has to run while it is still being compiled", .{function.name}),
            .waiting => {},
        }
        pending.state = .working;
        errdefer pending.state = .failed;

        // Already reported.
        if (pending.body.is_broken) return error.CheckFailed;
        const saved = self.enter(pending.scope, pending.trace);
        defer self.leave(saved);
        self.function = function;
        self.in_comptime = try self.isComptimeFunction(function);
        const body = try self.checkBlock(pending.body, .void);
        if (body.type != .noreturn and function.return_type != .void) {
            const end = pending.body.span.end;
            if (function.return_type == .noreturn) {
                return self.fail(.{ .start = end - 1, .end = end }, "'{s}' can reach its end, but it is 'noreturn'", .{function.name});
            }
            return self.fail(.{ .start = end - 1, .end = end }, "'{s}' can reach its end without returning {f}", .{
                function.name, function.return_type,
            });
        }
        function.body = body;
        pending.state = .done;
    }

    /// Calls a generic function, after finding or creating the version of it
    /// for these arguments.
    fn callGeneric(self: *Checker, span: Span, generic: *Generic, receiver: ?*Node, args: []const *ast.Expr) Error!*Node {
        const implied = @intFromBool(receiver != null);
        if (args.len + implied != generic.params.len) {
            return self.fail(span, "'{s}' takes {d} argument(s), found {d}", .{ generic.name, generic.params.len - implied, args.len });
        }
        const trace = try self.pushTrace(span);
        const scope = try self.create(Scope{ .parent = generic.scope, .is_lazy = true });
        const function = try self.create(typed.Function{
            .id = self.newId(),
            .name = generic.name,
            .params = &.{},
            .return_type = .void,
        });

        // What tells versions apart: the type of every argument, and the value
        // of those that are known.
        var key: std.ArrayList(Value) = .empty;
        var params: std.ArrayList(*typed.Local) = .empty;
        var values: std.ArrayList(*Node) = .empty;
        var known_args: std.ArrayList([]const u8) = .empty;
        for (generic.params, 0..) |param, i| {
            const value = if (isAnytype(param.type))
                if (i < implied) receiver.? else try self.checkExpr(args[i - implied], null)
            else value: {
                const saved = self.enter(scope, trace);
                self.function = function;
                const t = self.paramType(param);
                self.leave(saved);
                break :value if (i < implied) try self.coerce(receiver.?, try t) else try self.checkAs(args[i - implied], try t);
            };
            if (value.type == .void) return self.fail(value.span, "this has no value to pass", .{});
            if (value.type == .noreturn) {
                var result = value;
                while (values.pop()) |earlier| result = try self.sequence(span, earlier, result);
                return result;
            }

            try key.append(self.arena, .{ .type = value.type });
            const saved = self.enter(scope, trace);
            defer self.leave(saved);
            // Knowing which function it is saves looking it up at every call.
            const is_known_function = isAnytype(param.type) and value.type == .function and value.constant() != null;
            if (param.is_comptime or is_known_function or try self.isComptimeOnly(value.type)) {
                self.leave(saved);
                const result = try self.valueOf(value);
                self.scope = scope;
                try key.append(self.arena, result);
                try self.declare(param.type.span, param.name.?, .{ .constant = .{ .type = value.type, .value = result } });
                if (param.is_comptime) try known_args.append(self.arena, try self.describe(value.type, result));
            } else {
                try params.append(self.arena, try self.declareParam(function, param, value.type));
                try values.append(self.arena, value);
            }
        }

        next: for (generic.instances.items) |instance| {
            if (instance.key.len != key.items.len) continue;
            for (instance.key, key.items) |a, b| {
                if (std.meta.activeTag(a) != std.meta.activeTag(b) and !(a.isArray() and b.isArray())) continue :next;
                if (!fold.same(a, b)) continue :next;
            }
            return self.callNode(span, instance.function, values.items);
        }

        if (known_args.items.len > 0) {
            function.name = try std.fmt.allocPrint(self.arena, "{s}({s})", .{
                generic.name, try std.mem.join(self.arena, ", ", known_args.items),
            });
        }
        function.params = params.items;
        {
            const saved = self.enter(scope, trace);
            defer self.leave(saved);
            self.function = function;
            function.return_type = try self.returnType(generic.return_type);
            try self.addBody(function, generic.body, scope);
        }
        try generic.instances.append(self.arena, .{ .key = key.items, .function = function });
        return self.callNode(span, function, values.items);
    }

    /// A short form of a known value, for the names of generic types.
    fn describe(self: *Checker, t: Type, value: Value) Error![]const u8 {
        return switch (value) {
            .type => |inner| std.fmt.allocPrint(self.arena, "{f}", .{inner}),
            .int => |int| std.fmt.allocPrint(self.arena, "{d}", .{int}),
            .float => |float| std.fmt.allocPrint(self.arena, "{d}", .{float.value}),
            .bool => |b| if (b) "true" else "false",
            .function => |f| f.name,
            .variant => |v| std.fmt.allocPrint(self.arena, ".{s}", .{t.container.fields[v.index].name}),
            .slice => if (t.eql(try self.stringType()))
                std.fmt.allocPrint(self.arena, "\"{s}\"", .{try self.stringBytes(value)})
            else
                "...",
            else => "...",
        };
    }

    /// Calls that only make sense while compiling run right away, if they can.
    fn callNode(self: *Checker, span: Span, function: *typed.Function, args: []const *Node) Error!*Node {
        if (try self.unfinished(span, args)) |node_| return node_;
        const call = try self.node(span, function.return_type, .{ .call = .{ .function = function, .args = args } });
        if (!try self.isComptimeFunction(function)) return call;
        if (self.in_comptime) {
            // This is part of something that runs as a whole later.
            for (args) |arg| if (arg.constant() == null) return call;
            if (self.bodies.get(function).?.state == .working) return call;
        }
        const result = try self.evaluate(call);
        self.nameMade(result, function.name);
        return result;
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
        // What comes after something that always leaves never runs, so it doesn't
        // have to make sense. Generic code relies on this, as in
        // `if @typeInfo(T) != .int { return; }`. After a plain `return` it can
        // only be a mistake, so that is still checked.
        var is_skipped = false;
        for (source.statements) |statement| {
            if (!try self.checkStatement(statement, &statements)) continue;
            leaves = true;
            is_skipped = switch (statement.kind) {
                .return_, .break_, .continue_ => false,
                else => true,
            };
            if (is_skipped) break;
        }
        block.statements = statements.items;

        var t: Type = if (leaves) .noreturn else .void;
        if (is_skipped) {
            // The value never exists either.
        } else if (source.value) |value| {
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
        if (value.type.isLiteral()) {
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
                    .pattern => |pattern| return self.checkUnwrap(source, pattern, out),
                };
                const t = if (source.type) |t| try self.declaredType(t, source.value) else null;
                const value = try self.declaredValue(source, t, name, .inside);
                if (!source.is_var) if (value.constant()) |result| {
                    try self.declare(source.span, name, .{ .constant = .{ .type = value.type, .value = result } });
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
            .defer_ => |source| {
                try self.pushScope();
                defer self.popScope();
                const pattern = if (source.pattern) |p| pattern: {
                    const function = self.function orelse
                        return self.fail(p.span, "'defer' with a pattern only works inside a function", .{});
                    const t = function.return_type;
                    if (t == .noreturn) return self.fail(p.span, "'{s}' never returns, so there is nothing to match", .{function.name});
                    if (t == .void) {
                        return self.fail(p.span, "'{s}' returns nothing, so there is nothing to match", .{function.name});
                    }
                    break :pattern try self.checkPattern(p, t, .{ .place = .none });
                } else null;

                const target = self.target;
                const in_defer = self.in_defer;
                defer {
                    self.target = target;
                    self.in_defer = in_defer;
                }
                self.target = null;
                self.in_defer = true;
                const body = try self.checkAs(source.body, .void);
                try out.append(self.arena, .{ .defer_ = .{ .pattern = pattern, .body = body } });
                return false;
            },
            .return_ => |source| {
                const function = try self.returningFunction(statement.span, "return");
                if (function.return_type == .noreturn) {
                    return self.fail(statement.span, "'{s}' is 'noreturn', so it can't return", .{function.name});
                }
                var value: ?*Node = null;
                if (source) |expr| {
                    if (function.return_type == .void) {
                        return self.fail(expr.span, "'{s}' returns nothing, so 'return' can't have a value", .{function.name});
                    }
                    value = if (expr.kind == .container and function.return_type == .type)
                        // `List(i32)` is a better name than none.
                        try self.constant(expr.span, .type, .{
                            .type = try self.newContainer(expr.kind.container, function.name, expr.span),
                        })
                    else
                        try self.checkAs(expr, function.return_type);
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
                        if (target.round != null) if (jump.value) |value| {
                            return self.fail(value.span, "a loop has no value, so 'break' can't give it one", .{});
                        };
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
                    .block => if (target.round) |round| {
                        if (jump.value) |source| {
                            return self.fail(source.span, "'continue' only takes a value for a labeled 'switch'", .{});
                        }
                        // The rounds follow each other, so leaving one is enough.
                        round.has_break = true;
                        try out.append(self.arena, .{ .break_ = .{ .target = .{ .block = round }, .value = null } });
                        return true;
                    } else return self.fail(statement.span, "'continue' needs a loop or a 'switch', and '{s}' is a block", .{jump.label.?}),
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

    /// The function that something here would return from.
    fn returningFunction(self: *Checker, span: Span, what: []const u8) Error!*typed.Function {
        const function = self.function orelse return self.fail(span, "'{s}' only works inside a function", .{what});
        if (self.in_defer) return self.fail(span, "'{s}' can't leave a 'defer'", .{what});
        return function;
    }

    /// `const .ok(x) = value else .err(e) { ... };`. Returns whether the code
    /// after it can't be reached.
    fn checkUnwrap(
        self: *Checker,
        source: ast.Declaration,
        pattern_source: *const ast.Pattern,
        out: *std.ArrayList(typed.Statement),
    ) Error!bool {
        const else_source = source.else_.?;
        const operand = if (source.is_comptime and !self.in_comptime) operand: {
            if (source.is_var) return self.unsupported(source.span, "'comptime var' is");
            break :operand try self.checkComptime(source.value, null);
        } else try self.checkExpr(source.value, null);
        const t = operand.type;
        if (t == .noreturn) {
            try out.append(self.arena, .{ .expression = operand });
            return true;
        }
        const known_operand = if (source.is_var) null else operand.constant();

        // The names only exist after this, not inside `else`.
        try self.pushScope();
        const names = self.scope;
        const pattern = pattern: {
            defer self.popScope();
            const pattern = try self.checkPattern(pattern_source, t, .{
                .place = placeOf(operand),
                .is_var = source.is_var,
            });
            if (known_operand) |value| if (pattern.matches(value)) {
                try self.bindKnown(pattern, try self.create(value));
            };
            break :pattern pattern;
        };
        var patterns: std.ArrayList(typed.Pattern) = .empty;
        try coverage.flatten(self.arena, &patterns, pattern);
        if (try coverage.missing(self.arena, t, patterns.items) == null) {
            return self.fail(pattern_source.span, "this always matches, so 'else' would never run", .{});
        }

        if (known_operand == null or !pattern.matches(known_operand.?)) {
            try self.pushScope();
            defer self.popScope();
            const else_pattern: typed.Pattern = if (else_source.pattern) |p| else_pattern: {
                const else_pattern = try self.checkPattern(p, t, .{ .place = placeOf(operand) });
                if (try coverage.covered(self.arena, t, patterns.items, else_pattern)) {
                    return self.fail(p.span, "this can never match, since the pattern before it handles it", .{});
                }
                try coverage.flatten(self.arena, &patterns, else_pattern);
                if (try coverage.missing(self.arena, t, patterns.items)) |what| {
                    return self.fail(p.span, "this 'else' doesn't handle {s}", .{what});
                }
                if (known_operand) |value| try self.bindKnown(else_pattern, try self.create(value));
                break :else_pattern else_pattern;
            } else .any;

            const body = try self.checkBlock(else_source.body, .void);
            if (body.type != .noreturn) {
                const end = else_source.body.span.end;
                return self.fail(.{ .start = end - 1, .end = end }, "this 'else' has to leave, for example with 'return'", .{});
            }
            if (known_operand != null) {
                try out.append(self.arena, .{ .expression = body });
                return true;
            }
            try out.append(self.arena, .{ .unwrap = .{
                .operand = operand,
                .pattern = pattern,
                .else_pattern = else_pattern,
                .else_ = body,
            } });
        }
        var entries = names.names.iterator();
        while (entries.next()) |entry| try self.declare(pattern_source.span, entry.key_ptr.*, entry.value_ptr.*);
        return false;
    }

    /// `try(.ok) value`. This is a `switch` that returns every other variant.
    fn checkTry(self: *Checker, span: Span, wanted: *const ast.Pattern, operand_source: *const ast.Expr) Error!*Node {
        const function = try self.returningFunction(span, "try");
        const operand = try self.checkExpr(operand_source, null);
        const t = operand.type;
        if (t == .noreturn) return operand;
        const container = t.variants() orelse return self.fail(operand.span, "'try' needs a union, found {f}", .{t});
        const pattern = try self.checkPattern(wanted, t, .{ .place = .none });
        const index = pattern.variant.index;

        if (operand.constant()) |value| {
            const variant = value.variant;
            if (variant.index != index) return self.passOn(span, function, t, variant.index, .{ .known = variant.payload });
            const payload = variant.payload orelse return self.nothing(span);
            return self.constant(span, container.fields[index].type, payload.*);
        }

        const arms = try self.arena.alloc(typed.Switch.Arm, container.fields.len);
        for (container.fields, arms, 0..) |field, *arm, i| {
            const local = try self.newLocal(field.name, field.type, false);
            const payload: ?*const typed.Pattern = if (field.type == .void) null else try self.create(typed.Pattern{
                .bind = .{ .local = local, .by_pointer = false },
            });
            arm.pattern = .{ .variant = .{ .index = @intCast(i), .payload = payload } };
            arm.body = if (i != index)
                try self.passOn(span, function, t, @intCast(i), .{ .local = local })
            else if (field.type == .void)
                try self.nothing(span)
            else
                try self.node(span, field.type, .{ .local = local });
        }
        return self.switchOn(span, container.fields[index].type, operand, arms);
    }

    /// Returns the variant with the same name as this one of `t`.
    fn passOn(
        self: *Checker,
        span: Span,
        function: *typed.Function,
        t: Type,
        index: u32,
        payload: union(enum) { known: ?*Value, local: *typed.Local },
    ) Error!*Node {
        const field = t.container.fields[index];
        if (function.is_test) {
            const value = if (payload == .known)
                try self.constant(span, t, .{ .variant = .{ .index = index, .payload = payload.known } })
            else if (field.type == .void)
                try self.constant(span, t, .{ .variant = .{ .index = index } })
            else
                try self.node(span, t, .{ .variant = .{
                    .index = index,
                    .payload = try self.node(span, field.type, .{ .local = payload.local }),
                } });
            var statements: std.ArrayList(typed.Statement) = .empty;
            const held = try self.hold(value, &statements);
            const call = try self.callTesting(span, "try_failed", &.{ try self.placeOfFailure(span), held });
            return self.statementsNode(&statements, try self.node(span, .noreturn, .{ .unexpected = call }));
        }
        const to = function.return_type;
        const container = to.variants() orelse return self.fail(
            span,
            "'try' passes on '.{s}' by returning it, but '{s}' returns {f}",
            .{ field.name, function.name, to },
        );
        try self.resolveFields(container, span);
        const to_index = container.find(field.name) orelse
            return self.fail(span, "'try' can't pass on '.{s}', since {f} has no variant with that name", .{ field.name, to });
        const to_field = container.fields[to_index];
        if (!to_field.type.eql(field.type)) {
            return self.fail(span, "'try' can't pass on '.{s}': it holds {f}, but in {f} it holds {f}", .{
                field.name, field.type, to, to_field.type,
            });
        }

        const value = switch (payload) {
            .known => |known| try self.constant(span, to, .{ .variant = .{ .index = to_index, .payload = known } }),
            .local => |local| if (field.type == .void)
                try self.constant(span, to, .{ .variant = .{ .index = to_index } })
            else
                try self.node(span, to, .{ .variant = .{
                    .index = to_index,
                    .payload = try self.node(span, field.type, .{ .local = local }),
                } }),
        };
        const statements = try self.arena.dupe(typed.Statement, &.{.{ .return_ = value }});
        const block = try self.create(typed.Block{ .id = self.newId(), .statements = statements, .value = null });
        return self.node(span, .noreturn, .{ .block = block });
    }

    // ---- What tests expect ----

    /// `@expect(condition)`
    fn checkExpect(self: *Checker, span: Span, source: *const ast.Expr) Error!*Node {
        var condition = try self.checkAs(source, .bool);
        if (condition.type == .noreturn) return condition;
        if (condition.constant()) |known| if (known.bool) return self.nothing(span);
        const place = try self.placeOfFailure(span);
        const text = try self.sourceText(source);
        var statements: std.ArrayList(typed.Statement) = .empty;

        const call = if (condition.kind == .compare and source.kind == .binary) call: {
            // The message shows both sides, which should only run once.
            const compare_ = condition.kind.compare;
            const left = try self.hold(compare_.left, &statements);
            const right = try self.hold(compare_.right, &statements);
            condition = try self.node(condition.span, .bool, .{ .compare = .{ .op = compare_.op, .left = left, .right = right } });
            const sources = source.kind.binary;
            break :call try self.callTesting(span, "compare_failed", &.{
                place,
                text,
                try self.sourceText(sources.left),
                left,
                try self.constant(span, .bool, .{ .bool = !isLiteral(sources.left) }),
                try self.sourceText(sources.right),
                right,
                try self.constant(span, .bool, .{ .bool = !isLiteral(sources.right) }),
            });
        } else try self.callTesting(span, "failed", &.{ place, text });
        return self.unlessTrue(&statements, condition, call);
    }

    /// `@expectEqual(found, wanted)`, which also works for what has no `==`.
    fn checkExpectEqual(self: *Checker, span: Span, found_source: *const ast.Expr, wanted_source: *const ast.Expr) Error!*Node {
        var found = try self.checkExpr(found_source, null);
        if (found.type == .noreturn) return found;
        var wanted: *Node = undefined;
        if (found.type == .comptime_int or found.type == .comptime_float) {
            wanted = try self.checkExpr(wanted_source, null);
            const t = try self.commonType(span, found, wanted);
            found = try self.coerce(found, t);
            wanted = try self.coerce(wanted, t);
        } else {
            // So that a `[]u8` can be compared with a string.
            var t = found.type;
            if (t == .slice) t = try self.derive(.{ .slice = .{ .is_const = true, .child = t.slice.child } });
            found = try self.coerce(found, t);
            wanted = try self.checkAs(wanted_source, t);
        }
        if (wanted.type == .noreturn) return self.sequence(span, found, wanted);

        var statements: std.ArrayList(typed.Statement) = .empty;
        found = try self.hold(found, &statements);
        wanted = try self.hold(wanted, &statements);
        const condition = try self.callTesting(span, "is_equal", &.{ found, wanted });
        const call = try self.callTesting(span, "equal_failed", &.{ try self.placeOfFailure(span), found, wanted });
        return self.unlessTrue(&statements, condition, call);
    }

    /// Runs `call` unless the condition is true.
    fn unlessTrue(self: *Checker, statements: *std.ArrayList(typed.Statement), condition: *Node, call: *Node) Error!*Node {
        const failure = try self.node(call.span, .noreturn, .{ .unexpected = call });
        return self.statementsNode(statements, try self.node(call.span, .void, .{ .if_ = .{
            .condition = condition,
            .then = try self.nothing(call.span),
            .else_ = failure,
        } }));
    }

    /// A block that ends with `last`, which has no value.
    fn statementsNode(self: *Checker, statements: *std.ArrayList(typed.Statement), last: *Node) Error!*Node {
        try statements.append(self.arena, .{ .expression = last });
        const block = try self.create(typed.Block{ .id = self.newId(), .statements = statements.items, .value = null });
        return self.node(last.span, last.type, .{ .block = block });
    }

    /// Something that can be used more than once, although `value` only runs once.
    fn hold(self: *Checker, value: *Node, statements: *std.ArrayList(typed.Statement)) Error!*Node {
        if (value.constant() != null) return value;
        try self.needsRuntimeType(value);
        const local = try self.newLocal("value", value.type, false);
        try statements.append(self.arena, .{ .declare = .{ .local = local, .value = value } });
        return self.node(value.span, value.type, .{ .local = local });
    }

    /// Calls a function in std/testing.omen with constants and locals.
    fn callTesting(self: *Checker, span: Span, name: []const u8, values: []const *Node) Error!*Node {
        return self.callWith(span, try self.stdMember("testing.omen", name), values);
    }

    /// Calls a function with constants and locals.
    fn callWith(self: *Checker, span: Span, function: *Node, values: []const *Node) Error!*Node {
        try self.pushScope();
        defer self.popScope();
        const args = try self.arena.alloc(*ast.Expr, values.len);
        for (values, args, 0..) |value, *arg, i| {
            // No name in a program looks like this.
            const arg_name = try std.fmt.allocPrint(self.arena, "${d}", .{i});
            try self.declare(value.span, arg_name, switch (value.kind) {
                .constant => |known| .{ .constant = .{ .type = value.type, .value = known } },
                .local => |local| .{ .local = local },
                else => unreachable,
            });
            arg.* = try self.create(ast.Expr{ .span = value.span, .kind = .{ .identifier = arg_name } });
        }
        return self.callFunction(span, function, null, args);
    }

    /// What a message starts with, like `list.omen:12:5`.
    fn placeOfFailure(self: *Checker, span: Span) Error!*Node {
        const at = self.files.locate(span.start);
        const text = try std.fmt.allocPrint(self.arena, "{s}:{d}:{d}", .{ self.files.list.items[at.index].path, at.line, at.column });
        return self.constant(span, try self.stringType(), try self.string(text));
    }

    /// The code itself, on one line.
    fn sourceText(self: *Checker, source: *const ast.Expr) Error!*Node {
        const file = self.files.find(source.span.start);
        const code = file.source[source.span.start - file.base .. source.span.end - file.base];
        var text: std.ArrayList(u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, code, "\r\n");
        while (lines.next()) |line| {
            const part = std.mem.trim(u8, line, " \t");
            if (part.len == 0) continue;
            if (text.items.len > 0) try text.append(self.arena, ' ');
            try text.appendSlice(self.arena, part);
        }
        return self.constant(source.span, try self.stringType(), try self.string(text.items));
    }

    /// Whether the value of this is already clear from how it is written.
    fn isLiteral(source: *const ast.Expr) bool {
        return switch (source.kind) {
            .number, .string, .char, .bool, .variant => true,
            .unary => |unary| isLiteral(unary.operand),
            else => false,
        };
    }

    fn newLocal(self: *Checker, name: []const u8, t: Type, is_var: bool) Error!*typed.Local {
        return self.create(typed.Local{
            .id = self.newId(),
            .name = name,
            .type = t,
            .is_var = is_var,
            .function = self.function,
        });
    }

    fn findTarget(self: *Checker, span: Span, what: []const u8, label: ?[]const u8) Error!*Target {
        var next = self.target;
        while (next) |target| : (next = target.parent) {
            if (label) |wanted| {
                if (target.label != null and std.mem.eql(u8, target.label.?, wanted)) return target;
            } else if (target.kind == .loop or target.round != null) return target;
        }
        if (self.in_defer) return self.fail(span, "'{s}' can't leave a 'defer'", .{what});
        if (label) |wanted| return self.fail(span, "nothing around this is labeled '{s}'", .{wanted});
        return self.fail(span, "'{s}' only works inside a loop", .{what});
    }

    /// Assigning to a field of a packed struct gives all of the struct a new value.
    fn assignBits(
        self: *Checker,
        span: Span,
        op: Token.Tag,
        target: *Node,
        value_source: *const ast.Expr,
        out: *std.ArrayList(typed.Statement),
    ) Error!bool {
        // The fields to go through, from the inside out.
        var path: std.ArrayList(*Node) = .empty;
        var root = target;
        while (root.kind == .bits) : (root = root.kind.bits.base) try path.append(self.arena, root);
        if (root.kind != .local and root.kind != .global) {
            // Work out where it is only once.
            const pointer = try self.addressOf(root.span, root);
            const local = try self.newLocal("target", pointer.type, false);
            try out.append(self.arena, .{ .declare = .{ .local = local, .value = pointer } });
            const read = try self.node(root.span, pointer.type, .{ .local = local });
            root = try self.node(root.span, root.type, .{ .deref = read });
        }
        const wholes = try self.arena.alloc(*Node, path.items.len);
        var current = root;
        var i = path.items.len;
        while (i > 0) {
            i -= 1;
            wholes[i] = current;
            const field = path.items[i];
            current = try self.node(field.span, field.type, .{ .bits = .{ .base = current, .index = field.kind.bits.index } });
        }

        var value = if (fold.compoundOperator(op)) |plain| value: {
            const is_shift = plain == .less_less or plain == .greater_greater;
            const right = try self.checkExpr(value_source, if (is_shift) null else target.type);
            break :value try self.coerce(try self.arithmetic(span, plain, current, right), target.type);
        } else try self.checkAs(value_source, target.type);
        if (value.type == .noreturn) {
            try out.append(self.arena, .{ .expression = value });
            return true;
        }
        if (value.constant() == null) {
            // It could change the rest of the struct, so it has to come first.
            const local = try self.newLocal("value", value.type, false);
            try out.append(self.arena, .{ .declare = .{ .local = local, .value = value } });
            value = try self.node(value.span, value.type, .{ .local = local });
        }
        for (path.items, wholes) |field, whole| value = try self.node(field.span, whole.type, .{
            .with_bits = .{ .base = whole, .index = field.kind.bits.index, .value = value },
        });
        try out.append(self.arena, .{ .assign = .{ .target = root, .value = value } });
        return false;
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
            .variable => if (target.kind == .bits) return self.assignBits(span, op, target, value_source, out),
            .none => return self.fail(target.span, "this can't be assigned to", .{}),
            .fixed => {
                if (target_source.kind != .identifier) return self.fail(target.span, "this can't be changed, because it is 'const'", .{});
                return self.fail(target.span, "'{s}' can't be changed; only a 'var' can", .{target_source.kind.identifier});
            },
        }
        const value = if (fold.compoundOperator(op)) |plain| value: {
            const is_shift = plain == .less_less or plain == .greater_greater;
            const right = try self.checkExpr(value_source, if (is_shift) null else target.type);
            if (target.kind != .local and target.kind != .global) {
                // Work out where the target is only once. The length of a slice
                // is part of the slice, so that is what to point to.
                const is_len = target.kind == .len;
                const pointer = try self.addressOf(target.span, if (is_len) target.kind.len else target);
                const local = try self.newLocal("target", pointer.type, false);
                try out.append(self.arena, .{ .declare = .{ .local = local, .value = pointer } });
                const read = try self.node(target.span, pointer.type, .{ .local = local });
                const place = try self.node(target.span, pointer.type.pointer.child, .{ .deref = read });
                target = if (is_len) try self.node(target.span, target.type, .{ .len = place }) else place;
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
        const t = try self.returnType(expr);
        if (t == .noreturn) return self.fail(expr.span, "'noreturn' only works as what a function returns", .{});
        return t;
    }

    /// Like `typeValue`, but it can also be `noreturn`.
    fn returnType(self: *Checker, expr: *const ast.Expr) Error!Type {
        const value = try self.checkExpr(expr, .type);
        if (value.type != .type) return self.fail(expr.span, "expected a type, found {f}", .{value.type});
        return (try self.valueOf(value)).type;
    }

    /// `expected` is only a hint; the result can have another type.
    fn checkExpr(self: *Checker, expr: *const ast.Expr, hint: ?Type) Error!*Node {
        const span = expr.span;
        // `anytype` says nothing about what the value should be.
        const expected = if (hint != null and hint.? == .any) null else hint;
        switch (expr.kind) {
            .identifier => |name| return self.checkName(span, name),
            .number => |text| {
                const is_hex = std.mem.startsWith(u8, text, "0x");
                if (!is_hex and std.mem.indexOfAny(u8, text, ".eE") != null) {
                    const value = std.fmt.parseFloat(f64, text) catch return self.fail(span, "'{s}' is not a valid number", .{text});
                    const float: typed.Float = .{ .value = value, .narrow = std.fmt.parseFloat(f32, text) catch unreachable };
                    if (!float.isFinite()) return self.fail(span, "this number is too big", .{});
                    return self.constant(span, .comptime_float, .{ .float = float });
                }
                const value = std.fmt.parseInt(u128, text, 0) catch return self.fail(span, "this number is too big", .{});
                return self.constant(span, .comptime_int, .{ .int = value });
            },
            .char => |text| {
                const value = fold.decodeChar(text[1 .. text.len - 1]) orelse
                    return self.fail(span, "this has to be a single character", .{});
                return self.constant(span, .comptime_int, .{ .int = value });
            },
            .bool => |value| return self.constant(span, .bool, .{ .bool = value }),
            .string => |pieces| {
                var bytes: std.ArrayList(u8) = .empty;
                // One at a time, so that no escape goes on in the next one.
                for (pieces) |piece| {
                    const decoded = try fold.decodeString(self.arena, piece.text[1 .. piece.text.len - 1]) orelse
                        return self.fail(piece.span, "this string has an unknown escape", .{});
                    try bytes.appendSlice(self.arena, decoded);
                }
                return self.constant(span, try self.stringType(), try self.string(bytes.items));
            },
            .variant => |name| {
                const t = expected orelse return self.fail(span, "the type of '.{s}' isn't known here", .{name});
                return self.checkVariant(span, t, name, null);
            },
            .literal => |literal| {
                const t = if (literal.type) |t| try self.typeValue(t) else expected orelse
                    return self.checkAnonymous(span, literal.elements);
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
                // `*void` points to something unknown.
                .type = try self.derive(.{ .pointer = .{ .is_const = p.is_const, .child = try self.typeValue(p.child) } }),
            }),
            .slice_type => |p| return self.constant(span, .type, .{
                .type = try self.derive(.{ .slice = .{ .is_const = p.is_const, .child = try self.itemType(p.child) } }),
            }),
            .many_type => |p| return self.constant(span, .type, .{
                .type = try self.derive(.{ .many_pointer = .{ .is_const = p.is_const, .child = try self.itemType(p.child) } }),
            }),
            .array_type => |a| {
                const source = a.len orelse return self.fail(span, "'[_]' only works as the type of a declaration", .{});
                const len = try self.checkAs(source, Type.usize_);
                const count = (try self.valueOf(len)).int;
                const child = try self.itemType(a.child);
                return self.constant(span, .type, .{
                    .type = try self.derive(.{ .array = .{ .len = @intCast(count), .child = child } }),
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
                    // A right side that never runs may not even make sense.
                    if (left.constant()) |known_left| {
                        const is_and = binary.op == .ampersand_ampersand;
                        if (known_left.bool != is_and) return self.constant(span, .bool, known_left);
                        return self.checkAs(binary.right, .bool);
                    }
                    const right = try self.checkAs(binary.right, .bool);
                    return self.node(span, .bool, .{ .logical = .{ .op = binary.op, .left = left, .right = right } });
                },
                .equal_equal, .bang_equal, .less, .less_equal, .greater, .greater_equal => {
                    const is_equality = binary.op == .equal_equal or binary.op == .bang_equal;
                    // In `.add == op`, the right side says what `.add` is.
                    if (binary.left.kind == .variant and binary.right.kind != .variant) {
                        const right = try self.checkExpr(binary.right, null);
                        if (is_equality and isUnion(right.type)) {
                            const tag = try self.tagOf(right);
                            return self.compare(span, binary.op, try self.tagNamed(binary.left, right.type, tag.type), tag);
                        }
                        const left = try self.checkExpr(binary.left, right.type);
                        return self.compare(span, binary.op, left, right);
                    }
                    const left = try self.checkExpr(binary.left, null);
                    // `x == .some` asks which variant `x` has, whatever that holds.
                    if (binary.right.kind == .variant and is_equality and isUnion(left.type)) {
                        const tag = try self.tagOf(left);
                        return self.compare(span, binary.op, tag, try self.tagNamed(binary.right, left.type, tag.type));
                    }
                    // Numbers of different types can still be compared.
                    const right = try self.checkExpr(binary.right, if (left.type.isNumber()) null else left.type);
                    return self.compare(span, binary.op, left, right);
                },
                .plus_plus => return self.checkConcat(span, binary.left, binary.right),
                else => {
                    const number = if (expected != null and expected.?.isNumber()) expected else null;
                    const left = try self.checkExpr(binary.left, number);
                    // How far to shift has nothing to do with the result.
                    const is_shift = binary.op == .less_less or binary.op == .greater_greater;
                    const right = try self.checkExpr(binary.right, if (is_shift) null else number);
                    return self.arithmetic(span, binary.op, left, right);
                },
            },
            .call => |call| return self.checkCall(span, call.callee, call.args, expected),
            .function => return self.checkFunction(expr, "anonymous"),
            .extern_ => return self.checkExtern(expr, null),
            .block => |block| return self.checkBlock(block, expected),
            .if_ => |source| {
                try self.pushScope();
                const condition = try self.checkCondition(source.condition);
                const then_expected: ?Type = if (source.else_ == null) .void else expected;
                if (condition.constant()) |known_condition| {
                    // The other branch never runs, so it doesn't have to make
                    // sense. Generic code relies on this.
                    if (known_condition.bool) {
                        defer self.popScope();
                        const taken = try self.checkBlock(source.then, then_expected);
                        return if (source.else_ == null) self.coerce(taken, .void) else taken;
                    }
                    self.popScope();
                    return if (source.else_) |taken| self.checkExpr(taken, expected) else self.nothing(span);
                }
                var then = try self.checkBlock(source.then, then_expected);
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
                const both_leave = then.type == .noreturn and else_.type == .noreturn;
                return self.node(span, if (both_leave) .noreturn else t, .{
                    .if_ = .{ .condition = condition, .then = then, .else_ = else_ },
                });
            },
            .while_ => |source| {
                try self.pushScope();
                defer self.popScope();
                const condition = try self.checkCondition(source.condition);
                if (condition.constant()) |known_condition| if (!known_condition.bool) return self.nothing(span);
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
            .try_ => |source| return self.checkTry(span, source.pattern, source.operand),
            .comptime_ => |operand| {
                if (operand.kind == .for_) {
                    const source = operand.kind.for_;
                    return self.checkComptimeFor(span, source.label, source.names, source.inputs, source.body);
                }
                if (self.in_comptime) return self.checkExpr(operand, expected);
                return self.checkComptime(operand, expected);
            },
        }
    }

    /// `comptime expr`, in code that otherwise runs later.
    fn checkComptime(self: *Checker, expr: *const ast.Expr, expected: ?Type) Error!*Node {
        const target = self.target;
        defer {
            self.target = target;
            self.in_comptime = false;
        }
        self.target = null;
        self.in_comptime = true;
        return self.evaluate(try self.checkExpr(expr, expected));
    }

    /// `a ++ b`, for arrays and slices that are known while compiling.
    fn checkConcat(self: *Checker, span: Span, left_source: *const ast.Expr, right_source: *const ast.Expr) Error!*Node {
        var left = try self.checkExpr(left_source, null);
        if (left.type == .noreturn) return self.sequence(span, left, try self.checkExpr(right_source, null));
        const first = try self.joinedChild(left);
        var right = try self.checkExpr(right_source, try self.joinedHint(left.type, first, right_source));
        if (right.type == .noreturn) return self.sequence(span, left, right);
        const children = [2]Type{ first, try self.joinedChild(right) };
        if (!children[0].eql(children[1])) return self.fail(span, "{f} and {f} don't mix", .{ left.type, right.type });

        const t = if (left.type == .array and right.type == .array)
            try self.derive(.{ .array = .{ .len = left.type.array.len + right.type.array.len, .child = children[0] } })
        else t: {
            const slice = try self.derive(.{ .slice = .{ .is_const = true, .child = children[0] } });
            left = try self.coerce(try self.asSlice(left), slice);
            right = try self.coerce(try self.asSlice(right), slice);
            break :t slice;
        };
        if (left.constant()) |a| if (right.constant()) |b| return self.constant(span, t, try self.concatValue(t, a, b));
        return self.node(span, t, .{ .concat = .{ .left = left, .right = right } });
    }

    /// What the right side of `++` probably is. A literal can have another length than
    /// the left side.
    fn joinedHint(self: *Checker, left: Type, child: Type, right: *const ast.Expr) Error!Type {
        switch (right.kind) {
            .literal => |literal| if (left == .array and literal.type == null) {
                return self.derive(.{ .array = .{ .len = literal.elements.len, .child = child } });
            },
            .unary => |unary| if (unary.op == .ampersand and unary.operand.kind == .literal and unary.operand.kind.literal.type == null) {
                return self.derive(.{ .slice = .{ .is_const = true, .child = child } });
            },
            else => {},
        }
        return left;
    }

    fn joinedChild(self: *Checker, side: *const Node) Error!Type {
        const t = if (side.type == .pointer) side.type.pointer.child else side.type;
        if (t == .array) return t.array.child;
        if (side.type == .slice) return side.type.slice.child;
        return self.fail(side.span, "'++' joins arrays and slices, found {f}", .{side.type});
    }

    pub fn concatValue(self: *Checker, t: Type, a: Value, b: Value) Error!Value {
        if (t.eql(try self.stringType())) {
            return self.string(try std.mem.concat(self.arena, u8, &.{ try self.stringBytes(a), try self.stringBytes(b) }));
        }
        var items: std.ArrayList(Value) = .empty;
        for ([_]Value{ a, b }) |side| switch (side) {
            .slice => |slice| for (0..@intCast(slice.len)) |i| {
                try items.append(self.arena, slice.array.value.item(@as(usize, @intCast(slice.start)) + i));
            },
            else => for (0..side.len()) |i| try items.append(self.arena, side.item(i)),
        };
        const joined: Value = .{ .aggregate = items.items };
        if (t == .array) return joined;
        const array = try self.derive(.{ .array = .{ .len = items.items.len, .child = t.slice.child } });
        return .{ .slice = .{
            .array = try self.create(typed.Constant{ .type = array, .value = joined }),
            .start = 0,
            .len = items.items.len,
        } };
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
                .float => |value| return self.constant(span, t, .{ .float = value.negate() }),
                .int => |value| return self.intConstant(span, t, -value),
                else => unreachable,
            };
            try self.needsRuntimeType(operand);
            return self.node(span, t, .{ .negate = operand });
        }
        if (t != .int) return self.fail(operand.span, "'~' needs an integer with a type, found {f}", .{t});
        if (operand.constant()) |known| {
            return self.constant(span, t, .{ .int = fold.bitNot(t.int, known.int) });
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
        if (callee_source.kind == .builtin) return self.checkBuiltin(span, callee_source.kind.builtin, args, expected);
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
        if (callee.type == .generic_function) {
            const value = known orelse return self.fail(callee.span, "this function is generic, so it has to be known here", .{});
            return self.callGeneric(span, self.generics.get(value.function).?, receiver, args);
        }
        if (callee.type != .function) return self.fail(callee.span, "expected a function to call, found {f}", .{callee.type});
        const signature = callee.type.function;
        const implied = @intFromBool(receiver != null);
        if (args.len + implied != signature.params.len) {
            const name = if (known) |value| try std.fmt.allocPrint(self.arena, "'{s}'", .{value.function.name}) else "this function";
            return self.fail(span, "{s} takes {d} argument(s), found {d}", .{ name, signature.params.len - implied, args.len });
        }
        const values = try self.arena.alloc(*Node, signature.params.len);
        if (receiver) |first| values[0] = first;
        for (args, signature.params[implied..], values[implied..]) |arg, param, *value| value.* = try self.checkAs(arg, param);
        if (known) |value| return self.callNode(span, value.function, values);
        if (try self.unfinished(span, values)) |node_| return node_;
        return self.node(span, signature.return_type, .{ .call_value = .{ .callee = callee, .args = values } });
    }

    /// `base.name(args)`, where `base` is a value or a pointer to one.
    fn checkMethod(self: *Checker, span: Span, base: *Node, name: []const u8, args: []const *ast.Expr) Error!*Node {
        const t = if (base.type == .pointer) base.type.pointer.child else base.type;
        const name_span: Span = .{ .start = base.span.start, .end = span.end };
        if (t != .container) return self.fail(name_span, "{f} has no functions, so there is no '{s}'", .{ t, name });
        try self.resolveFields(t.container, span);
        if (t.container.kind == .@"struct") if (t.container.find(name)) |index| {
            // A function in a field doesn't know what it is a field of.
            const field = t.container.fields[index].type;
            if (field == .function or field == .generic_function) {
                return self.callFunction(span, try self.fieldOf(name_span, base, name), null, args);
            }
            return self.fail(name_span, "'{s}' is a field, not a function", .{name});
        };
        const callee = try self.namespaceMember(name_span, t, name);
        var first: Type = .void;
        if (callee.type == .function) {
            const params = callee.type.function.params;
            if (params.len > 0) first = params[0];
        } else if (callee.type != .generic_function) {
            return self.fail(name_span, "'{s}' is {f}, not a function", .{ name, callee.type });
        } else {
            const generic = self.generics.get(callee.constant().?.function).?;
            if (isAnytype(generic.params[0].type)) return self.callFunction(span, callee, base, args);
            const saved = self.enter(generic.scope, try self.pushTrace(span));
            defer self.leave(saved);
            first = try self.paramType(generic.params[0]);
        }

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
        return (try self.valueOf(value)).type;
    }

    /// Something declared inside a type, such as `Point.origin`.
    fn namespaceMember(self: *Checker, span: Span, t: Type, name: []const u8) Error!*Node {
        if (t == .container) if (self.sources.get(t.container)) |source| {
            if (source.scope.names.get(name)) |entry| {
                if (entry == .broken) return error.CheckFailed;
                const file = source.scope.findFile();
                if (!entry.global.is_pub and self.scope.findFile() != file) {
                    return self.fail(span, "'{s}' is private to {s}, because it isn't 'pub'", .{ name, file.path });
                }
                return self.useEntry(span, name, entry);
            }
            if (source.scope.is_broken) return error.CheckFailed;
        };
        return self.fail(span, "{f} has nothing named '{s}'", .{ t, name });
    }

    /// `.name` or `.name(args)` for something declared inside the struct `t` that
    /// gives a value of that struct.
    fn checkOwn(self: *Checker, span: Span, t: Type, name: []const u8, args: ?[]const *ast.Expr) Error!*Node {
        const member = try self.namespaceMember(span, t, name);
        if (member.constant() == null) return self.fail(span, "'{s}' is a 'var', so it needs its type in front, as in '{f}.{s}'", .{ name, t, name });
        const list = args orelse {
            if (!member.type.eql(t)) return self.fail(span, "'.{s}' has to be a {f} here, but it is {f}", .{ name, t, member.type });
            return member;
        };
        const result = try self.callFunction(span, member, null, list);
        if (result.type != .noreturn and !result.type.eql(t)) {
            return self.fail(span, "'.{s}(...)' has to return a {f} here, but it returns {f}", .{ name, t, result.type });
        }
        return result;
    }

    /// `.name` or `.name(payload)`
    fn checkVariant(self: *Checker, span: Span, t: Type, name: []const u8, args: ?[]const *ast.Expr) Error!*Node {
        const container = t.variants() orelse {
            if (t == .container) return self.checkOwn(span, t, name, args);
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

        return self.aggregate(span, t, total, elements.items);
    }

    fn aggregate(self: *Checker, span: Span, t: Type, total: usize, elements: []const Node.Element) Error!*Node {
        const nodes = try self.arena.alloc(*Node, elements.len);
        for (elements, nodes) |element, *node_| node_.* = element.value;
        if (try self.unfinished(span, nodes)) |node_| return node_;
        if (t.backing() != null) {
            var whole: Whole = 0;
            for (elements) |element| {
                whole = fold.withBits(t.container.fields[element.index], whole, element.value.constant() orelse break);
            } else return self.constant(span, t, .{ .int = whole });
            return self.node(span, t, .{ .aggregate = elements });
        }
        const values = try self.arena.alloc(Value, total);
        for (elements) |element| {
            values[element.index] = element.value.constant() orelse break;
        } else return self.constant(span, t, .{ .aggregate = values });
        return self.node(span, t, .{ .aggregate = elements });
    }

    /// `.{ ... }` where nothing says what type it should be. It gets a struct
    /// of its own, which has numbers for names if the literal has none.
    fn checkAnonymous(self: *Checker, span: Span, source: []const ast.Element) Error!*Node {
        // The parser made sure that either all of them have names or none.
        const is_tuple = source.len == 0 or source[0].name == null;
        const fields = try self.arena.alloc(typed.Container.Field, source.len);
        const elements = try self.arena.alloc(Node.Element, source.len);
        for (source, fields, elements, 0..) |element, *field, *result, i| {
            const value = try self.withDefaultType(try self.checkExpr(element.value, null));
            if (value.type == .void) return self.fail(value.span, "this has no value", .{});
            result.* = .{ .index = @intCast(i), .value = value };
            if (value.type == .noreturn) return self.aggregate(span, .noreturn, i + 1, elements[0 .. i + 1]);
            const name = element.name orelse try std.fmt.allocPrint(self.arena, "{d}", .{i});
            for (fields[0..i]) |other| if (std.mem.eql(u8, other.name, name)) {
                return self.fail(element.value.span, "'{s}' is given twice", .{name});
            };
            field.* = .{ .name = name, .type = value.type };
        }
        return self.aggregate(span, .{ .container = try self.anonymousType(is_tuple, fields) }, source.len, elements);
    }

    fn anonymousType(self: *Checker, is_tuple: bool, fields: []const typed.Container.Field) Error!*typed.Container {
        next: for (self.anonymous.items) |other| {
            if (other.is_tuple != is_tuple or other.fields.len != fields.len) continue;
            for (other.fields, fields) |a, b| {
                if (!a.type.eql(b.type) or !std.mem.eql(u8, a.name, b.name)) continue :next;
            }
            return other;
        }
        var name: std.ArrayList(u8) = .empty;
        try name.appendSlice(self.arena, ".{");
        for (fields, 0..) |field, i| {
            try name.appendSlice(self.arena, if (i > 0) ", " else " ");
            if (!is_tuple) try name.print(self.arena, ".{s}: ", .{field.name});
            try name.print(self.arena, "{f}", .{field.type});
        }
        try name.appendSlice(self.arena, if (fields.len > 0) " }" else "}");
        const container = try self.create(typed.Container{
            .id = self.newId(),
            .name = name.items,
            .kind = .@"struct",
            .fields = fields,
            .is_tuple = is_tuple,
        });
        try self.anonymous.append(self.arena, container);
        return container;
    }

    /// `@Struct(fields)` and the like.
    fn checkMakeType(
        self: *Checker,
        span: Span,
        kind: typed.ContainerKind,
        tag: ?Type.Int,
        source: *const ast.Expr,
    ) Error!*Node {
        const type_info = try self.typeInfoType(span);
        try self.resolveFields(type_info, span);
        const parts = type_info.fields[type_info.find(@tagName(kind)).?].type.container;
        try self.resolveFields(parts, span);
        const fields = try self.checkAs(source, parts.fields[parts.fields.len - 1].type);
        if (fields.type == .noreturn) return fields;
        if (self.in_comptime and fields.constant() == null) {
            return self.node(span, .type, .{ .make_type = .{ .kind = kind, .tag = tag, .fields = fields } });
        }
        return self.constant(span, .type, .{ .type = try self.makeType(span, kind, tag, try self.valueOf(fields)) });
    }

    /// The type that a list of fields describes, which follow builtin.omen. The
    /// same list always gives the same type.
    pub fn makeType(self: *Checker, span: Span, kind: typed.ContainerKind, tag: ?Type.Int, list: Value) Error!Type {
        const fields = try self.arena.alloc(typed.Container.Field, @intCast(list.slice.len));
        for (fields, 0..) |*field, i| {
            const parts = list.slice.array.value.item(@as(usize, @intCast(list.slice.start)) + i).aggregate;
            field.* = .{ .name = try self.stringBytes(parts[0]), .type = .void, .tag_value = i };
            if (field.name.len == 0) return self.fail(span, "field {d} has an empty name", .{i});
            for (fields[0..i]) |other| if (std.mem.eql(u8, other.name, field.name)) {
                return self.fail(span, "there are two fields named '{s}'", .{field.name});
            };
            switch (kind) {
                .@"struct" => {
                    field.type = parts[1].type;
                    if (field.type == .void) return self.fail(span, "the field '{s}' can't be 'void'", .{field.name});
                    if (parts[2].variant.payload) |default| {
                        field.default = try self.defaultValue(span, field.*, default.any.*);
                    }
                },
                .@"union" => field.type = parts[1].type,
                .@"enum" => {
                    field.tag_value = parts[1].int;
                    if (!tag.?.fits(field.tag_value)) {
                        return self.fail(span, "{d} doesn't fit in {f}", .{ field.tag_value, Type{ .int = tag.? } });
                    }
                    for (fields[0..i]) |other| if (other.tag_value == field.tag_value) {
                        return self.fail(span, "'{s}' and '{s}' are both {d}", .{ other.name, field.name, field.tag_value });
                    };
                },
            }
        }

        const stored = tag orelse for ([_][]const u8{ "u8", "u16", "u32" }) |name| {
            const int = Type.named(name).?.int;
            if (int.fits(fields.len)) break int;
        } else unreachable;
        next: for (self.made.items) |other| {
            if (other.kind != kind or !std.meta.eql(other.tag, stored) or other.fields.len != fields.len) continue;
            for (other.fields, fields) |a, b| {
                if (!std.mem.eql(u8, a.name, b.name) or !a.type.eql(b.type) or a.tag_value != b.tag_value) continue :next;
                if ((a.default == null) != (b.default == null)) continue :next;
                if (a.default) |default| if (!fold.same(default, b.default.?)) continue :next;
            }
            return .{ .container = other };
        }

        var name: std.ArrayList(u8) = .empty;
        try name.appendSlice(self.arena, if (kind == .@"union") "union(enum) {" else @tagName(kind));
        if (kind != .@"union") try name.appendSlice(self.arena, " {");
        for (fields, 0..) |field, i| {
            try name.appendSlice(self.arena, if (i > 0) ", " else " ");
            if (i == 4) {
                try name.appendSlice(self.arena, "...");
                break;
            }
            try name.appendSlice(self.arena, field.name);
            if (field.type != .void) try name.print(self.arena, ": {f}", .{field.type});
        }
        try name.appendSlice(self.arena, if (fields.len > 0) " }" else "}");
        const container = try self.create(typed.Container{
            .id = self.newId(),
            .name = name.items,
            .kind = kind,
            .fields = fields,
            .tag = stored,
        });
        try self.made.append(self.arena, container);
        try self.unnamed.put(self.arena, container, {});
        return .{ .container = container };
    }

    fn defaultValue(self: *Checker, span: Span, field: typed.Container.Field, given: typed.Constant) Error!Value {
        // The code that made it may still change its copy.
        const value = try self.constant(span, given.type, try fold.clone(self.arena, given.value));
        const before = self.diagnostics.items.len;
        errdefer if (self.diagnostics.items.len > before) {
            const diagnostic = &self.diagnostics.items[before];
            diagnostic.message = std.fmt.allocPrint(self.arena, "the default of '{s}': {s}", .{
                field.name, diagnostic.message,
            }) catch diagnostic.message;
        };
        return self.valueOf(try self.coerce(value, field.type));
    }

    /// Types made from a list take the name of the first thing that has them.
    fn nameMade(self: *Checker, value: *const Node, name: []const u8) void {
        if (value.type != .type) return;
        const t = (value.constant() orelse return).type;
        if (t == .container and self.unnamed.remove(t.container)) t.container.name = name;
    }

    /// C compilers have no types of this size.
    const too_big = 1 << 61;

    /// How C stores a type.
    fn layoutOf(self: *Checker, span: Span, t: Type) Error!Layout {
        switch (t) {
            .int => |int| return .{ .size = int.bits / 8, .alignment = int.bits / 8 },
            .float => |bits| return .{ .size = bits / 8, .alignment = bits / 8 },
            .bool => return .{ .size = 1, .alignment = 1 },
            .pointer, .many_pointer, .function => return .{ .size = 8, .alignment = 8 },
            .slice => return .{ .size = 16, .alignment = 8 },
            .array => |array| {
                const child = try self.layoutOf(span, array.child);
                // C has no arrays of length 0.
                const size = std.math.mul(u64, child.size, @max(array.len, 1)) catch too_big;
                if (size >= too_big) return self.fail(span, "{f} is too big", .{t});
                return .{ .size = size, .alignment = child.alignment };
            },
            .container => |container| {
                if (t.isNullable()) return .{ .size = 8, .alignment = 8 };
                try self.resolveFields(container, span);
                if (container.kind == .@"enum") return self.layoutOf(span, .{ .int = container.tag });
                if (t.backing()) |int| return self.layoutOf(span, int);
                if (self.layouts.get(container)) |known| {
                    return known orelse self.fail(span, "'{s}' contains itself; use a pointer", .{container.name});
                }
                try self.layouts.put(self.arena, container, null);
                errdefer _ = self.layouts.remove(container);

                const is_union = container.kind == .@"union";
                var size: u64 = 0;
                var alignment: u64 = 1;
                for (container.fields) |field| {
                    if (field.type == .void) continue;
                    const one = try self.layoutOf(span, field.type);
                    alignment = @max(alignment, one.alignment);
                    size = if (is_union) @max(size, one.size) else std.mem.alignForward(u64, size, one.alignment) + one.size;
                    if (size >= too_big) return self.fail(span, "{f} is too big", .{t});
                }
                size = std.mem.alignForward(u64, @max(size, 1), alignment);
                if (is_union) {
                    const tag = container.tag.bits / 8;
                    size += std.mem.alignForward(u64, tag, alignment);
                    alignment = @max(alignment, tag);
                    size = std.mem.alignForward(u64, size, alignment);
                }
                const result: Layout = .{ .size = size, .alignment = alignment };
                try self.layouts.put(self.arena, container, result);
                return result;
            },
            .void, .noreturn, .type, .any, .generic_function, .comptime_int, .comptime_float => {
                return self.fail(span, "{f} isn't stored anywhere, so it has no size", .{t});
            },
        }
    }

    /// Like `layoutOf`, but lets C confirm the result.
    fn usedLayout(self: *Checker, span: Span, t: Type) Error!Layout {
        if (try self.isComptimeOnly(t)) return self.fail(span, "{f} only exists while compiling, so it has no size", .{t});
        const layout = try self.layoutOf(span, t);
        try self.used_layouts.append(self.arena, .{ .type = t, .size = layout.size, .alignment = layout.alignment });
        return layout;
    }

    fn checkField(self: *Checker, span: Span, base_source: *const ast.Expr, name: []const u8) Error!*Node {
        return self.fieldOf(span, try self.checkExpr(base_source, null), name);
    }

    fn fieldOf(self: *Checker, span: Span, base_: *Node, name: []const u8) Error!*Node {
        var base = base_;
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
        const is_ptr = std.mem.eql(u8, name, "ptr");
        switch (base.type) {
            .container => |container| {
                try self.resolveFields(container, span);
                if (container.kind == .@"struct") if (container.find(name)) |index| {
                    const t = container.fields[index].type;
                    if (container.backing != null) {
                        if (base.constant()) |known| {
                            return self.constant(span, t, try self.fromBits(span, t, fold.fieldBits(container.fields[index], known.int)));
                        }
                        return self.node(span, t, .{ .bits = .{ .base = base, .index = index } });
                    }
                    if (base.constant()) |known| return self.constant(span, t, known.item(index));
                    return self.node(span, t, .{ .field = .{ .base = base, .index = index } });
                };
                if (self.sources.get(container)) |source| if (source.scope.names.contains(name)) {
                    return self.fail(span, "'{s}' belongs to the type, so call it or use '{f}.{s}'", .{ name, base.type, name });
                };
                if (container.is_tuple and is_len) {
                    return self.constant(span, Type.usize_, .{ .int = container.fields.len });
                }
                if (container.find(name) != null) {
                    return self.fail(span, "use 'switch' or 'if const' to get at '.{s}'", .{name});
                }
            },
            .array => |array| if (is_len) return self.constant(span, Type.usize_, .{ .int = array.len }),
            .slice => if (is_len) {
                if (base.constant()) |known| return self.constant(span, Type.usize_, .{ .int = known.slice.len });
                return self.node(span, Type.usize_, .{ .len = base });
            } else if (is_ptr) {
                const t = try self.derive(.{ .many_pointer = base.type.slice.* });
                if (base.constant()) |known| return self.constant(span, t, known);
                return self.node(span, t, .{ .ptr = base });
            },
            else => {},
        }
        return self.fail(span, "{f} has no field '{s}'", .{ base.type, name });
    }

    fn deref(self: *Checker, span: Span, pointer: *Node) Error!*Node {
        const t = pointer.type.pointer.child;
        if (t == .void) return self.fail(span, "what {f} points to isn't known; use '@ptrCast' first", .{pointer.type});
        if (pointer.constant()) |known| if (known == .pointer) return self.constant(span, t, known.pointer.*);
        return self.node(span, t, .{ .deref = pointer });
    }

    fn addressOf(self: *Checker, span: Span, value: *Node) Error!*Node {
        if (value.type == .noreturn) return value;
        if (value.type.isLiteral() or value.type == .generic_function) return self.fail(value.span, "this needs a type before anything can point to it", .{});
        if (value.type == .void) return self.fail(value.span, "this has no value to point to", .{});
        if (value.kind == .bits) return self.fail(value.span, "a field of a packed struct has no address", .{});
        const t = try self.derive(.{ .pointer = .{ .is_const = placeOf(value) != .variable, .child = value.type } });
        if (value.constant()) |known| {
            return self.constant(span, t, .{ .pointer = try self.create(known) });
        }
        return self.node(span, t, .{ .address = value });
    }

    /// Checks something with items: a slice, an array, or a pointer to an array.
    fn checkItems(self: *Checker, source: *const ast.Expr) Error!*Node {
        return self.itemsOf(try self.checkExpr(source, null));
    }

    fn itemsOf(self: *Checker, base: *Node) Error!*Node {
        const t = if (base.type == .pointer) base.type.pointer.child else base.type;
        if (t == .slice or t == .array) return if (base.type == .pointer) self.deref(base.span, base) else base;
        if (t == .noreturn) return base;
        return self.fail(base.span, "expected an array or a slice, found {f}", .{base.type});
    }

    fn checkIndex(self: *Checker, span: Span, base_source: *const ast.Expr, index_source: *const ast.Expr) Error!*Node {
        var base = try self.checkExpr(base_source, null);
        const through = if (base.type == .pointer) base.type.pointer.child else base.type;
        if (through == .container and through.container.is_tuple) {
            const i = (try self.valueOf(try self.checkAs(index_source, Type.usize_))).int;
            const count = through.container.fields.len;
            if (i >= count) return self.fail(index_source.span, "there is no item {d}, since the length is {d}", .{ i, count });
            return self.fieldOf(span, base, through.container.fields[@intCast(i)].name);
        }
        const is_many = base.type == .many_pointer;
        if (!is_many) base = try self.itemsOf(base);
        const index = try self.checkAs(index_source, Type.usize_);
        if (base.type == .noreturn or index.type == .noreturn) return self.sequence(span, base, index);
        if (is_many) return self.node(span, base.type.many_pointer.child, .{ .index = .{ .base = base, .index = index } });
        const child = if (base.type == .array) base.type.array.child else base.type.slice.child;
        const len: ?Whole = if (base.type == .array) base.type.array.len else if (base.constant()) |known| known.slice.len else null;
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
        const source_node = try self.checkExpr(base_source, null);
        const is_many = source_node.type == .many_pointer;
        if (is_many and end_source == null) {
            return self.fail(span, "{f} has no length, so this needs an end", .{source_node.type});
        }
        const items = if (is_many) source_node else try self.itemsOf(source_node);
        const start = try self.checkAs(start_source, Type.usize_);
        const end = if (end_source) |source| try self.checkAs(source, Type.usize_) else null;
        if (items.type == .noreturn or start.type == .noreturn) return self.sequence(span, items, start);
        if (end != null and end.?.type == .noreturn) return self.sequence(span, start, end.?);
        if (is_many) {
            const t = try self.derive(.{ .slice = items.type.many_pointer.* });
            return self.node(span, t, .{ .slice = .{ .base = items, .start = start, .end = end } });
        }
        const base = try self.asSlice(items);
        if (base.constant()) |known| if (start.constant()) |first| {
            const last: ?Whole = if (end) |e| (if (e.constant()) |v| v.int else null) else known.slice.len;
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
        if (operand.constant()) |value| if (!binding.is_var) {
            const matches = pattern.matches(value);
            if (matches) try self.bindKnown(pattern, try self.create(value));
            return self.constant(binding.value.span, .bool, .{ .bool = matches });
        };
        return self.node(binding.value.span, .bool, .{ .matches = .{ .operand = operand, .pattern = try self.create(pattern) } });
    }

    const PatternContext = struct {
        /// Of the value being matched.
        place: Place,
        /// Whether new names can be changed.
        is_var: bool = false,
        no_pointers: bool = false,
    };

    /// Makes the names in a pattern stand for what they matched, when that is
    /// already known.
    fn bindKnown(self: *Checker, pattern: typed.Pattern, value: *Value) Error!void {
        switch (pattern) {
            .bind => |bind| try self.scope.names.put(self.arena, bind.local.name, .{ .constant = .{
                .type = bind.local.type,
                .value = if (bind.by_pointer) .{ .pointer = value } else value.*,
            } }),
            .variant => |v| if (v.payload) |payload| try self.bindKnown(payload.*, value.variant.payload.?),
            .any_of => |patterns| for (patterns) |p| if (p.matches(value.*)) return self.bindKnown(p, value),
            else => {},
        }
    }

    /// Declares the names in the pattern in the current scope.
    fn checkPattern(self: *Checker, source: *const ast.Pattern, t: Type, context: PatternContext) Error!typed.Pattern {
        const span = source.span;
        switch (source.kind) {
            .wildcard => return .any,
            .name => |name| {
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
                const patterns = try self.arena.alloc(typed.Pattern, sources.len);
                patterns[0] = try self.checkPattern(sources[0], t, context);
                for (sources[1..], patterns[1..]) |s, *pattern| {
                    try self.pushScope();
                    const checked = checked: {
                        defer self.popScope();
                        break :checked try self.checkPattern(s, t, context);
                    };
                    pattern.* = try self.sameName(s.span, patterns[0].name(), checked);
                }
                return .{ .any_of = patterns };
            },
        }
    }

    /// Makes a later part of `a | b` use the local of the first part.
    fn sameName(self: *Checker, span: Span, first: ?typed.Pattern.Bind, pattern: typed.Pattern) Error!typed.Pattern {
        const found = pattern.name();
        const wanted = first orelse {
            const extra = found orelse return pattern;
            return self.fail(span, "every part of 'a | b' needs the same name, but the first part doesn't have '{s}'", .{extra.local.name});
        };
        const name = wanted.local.name;
        if (found == null or !std.mem.eql(u8, found.?.local.name, name)) {
            return self.fail(span, "every part of 'a | b' needs the same name, but this part doesn't have '{s}'", .{name});
        }
        if (!found.?.local.type.eql(wanted.local.type)) {
            return self.fail(span, "'{s}' is {f} here, but {f} in the first part of 'a | b'", .{ name, found.?.local.type, wanted.local.type });
        }
        return self.withLocal(pattern, wanted.local);
    }

    fn withLocal(self: *Checker, pattern: typed.Pattern, local: *typed.Local) Error!typed.Pattern {
        return switch (pattern) {
            .bind => |bind| .{ .bind = .{ .local = local, .by_pointer = bind.by_pointer } },
            .variant => |v| .{ .variant = .{
                .index = v.index,
                .payload = if (v.payload) |payload| try self.create(try self.withLocal(payload.*, local)) else null,
            } },
            .any_of => |patterns| any_of: {
                const changed = try self.arena.alloc(typed.Pattern, patterns.len);
                for (patterns, changed) |p, *to| to.* = try self.withLocal(p, local);
                break :any_of .{ .any_of = changed };
            },
            .any, .bool, .range, .type => pattern,
        };
    }

    fn valuePattern(self: *Checker, source: *const ast.Expr, t: Type) Error!typed.Pattern {
        const is_enum = t == .container and t.container.kind == .@"enum";
        if (t != .int and t != .bool and t != .type and !is_enum) return self.fail(source.span, "{f} can't be matched against a value", .{t});
        return switch (try self.valueOf(try self.checkAs(source, t))) {
            .int => |int| .{ .range = .{ .first = int, .last = int } },
            .bool => |b| .{ .bool = b },
            .variant => |v| .{ .variant = .{ .index = v.index, .payload = null } },
            .type => |inner| .{ .type = inner },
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
        var operand = try self.withDefaultType(try self.checkExpr(operand_source, null));
        const t = operand.type;
        if (t == .noreturn) return operand;
        if (t == .type) {
            if (label != null) return self.unsupported(operand.span, "a labeled 'switch' on a type is");
            operand = try self.evaluate(operand);
        } else if (t != .int and t != .bool and t.variants() == null) {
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

        // If the value is known, only one arm ever runs. The others don't have
        // to make sense then, which generic code relies on.
        const known_operand = if (label == null) operand.constant() else null;
        var taken: ?*Node = null;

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
            if (known_operand) |value| {
                if (taken != null or !pattern.matches(value)) continue;
                try self.bindKnown(pattern, try self.create(value));
                taken = try self.checkExpr(source.body, expected);
                continue;
            }
            arm.* = .{ .pattern = pattern, .body = try self.checkExpr(source.body, target.type) };
        }
        if (try coverage.missing(self.arena, t, earlier.items)) |what| {
            return self.fail(operand.span, "this 'switch' doesn't handle {s}", .{what});
        }

        if (known_operand != null) return taken.?;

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

    /// Repeats the body once for each item, with the item as a constant. So the
    /// items can be types, or have different types.
    fn checkComptimeFor(
        self: *Checker,
        span: Span,
        label: ?[]const u8,
        names: []const ast.Name,
        sources: []const ast.Input,
        body: *const ast.Block,
    ) Error!*Node {
        const Input = struct { type: Type, first: Whole = 0, items: ?Value = null };
        const inputs = try self.arena.alloc(Input, sources.len);
        var length: ?Whole = null;
        for (sources, names, inputs) |source, name, *input| {
            var this_length: Whole = undefined;
            switch (source) {
                .range => |range| {
                    if (name.by_pointer) return self.fail(range.start.span, "the numbers in a range have no address, so remove the '*'", .{});
                    var start = try self.checkExpr(range.start, null);
                    var end = if (range.end) |e| try self.checkExpr(e, null) else null;
                    var t = if (end) |e| try self.commonType(e.span, start, e) else start.type;
                    if (t == .comptime_int) t = Type.usize_;
                    if (t != .int) return self.fail(range.start.span, "a range needs whole numbers, found {f}", .{t});
                    start = try self.coerce(start, t);
                    input.* = .{ .type = t, .first = (try self.valueOf(start)).int };
                    if (end == null) continue;
                    end = try self.coerce(end.?, t);
                    this_length = (try self.valueOf(end.?)).int - input.first;
                    if (this_length < 0) return self.fail(range.start.span, "this range ends before it starts", .{});
                },
                .value => |value| {
                    if (name.by_pointer) return self.fail(value.span, "these items are constants, so remove the '*'", .{});
                    const items = try self.evaluate(try self.checkItems(value));
                    const result = items.constant() orelse return self.fail(value.span, "this has no items", .{});
                    input.* = .{ .type = if (items.type == .array) items.type.array.child else items.type.slice.child, .items = result };
                    this_length = if (result == .slice) result.slice.len else @intCast(result.len());
                },
            }
            if (length != null and length.? != this_length) {
                return self.fail(span, "the inputs of this loop have different lengths", .{});
            }
            length = this_length;
        }
        if (length == null) return self.fail(span, "this loop has no end; give one of its ranges an end", .{});
        if (length.? > max_unrolled) return self.fail(span, "{d} rounds are too many to unroll", .{length.?});

        const outer = try self.create(typed.Block{ .id = self.newId(), .statements = &.{}, .value = null });
        var rounds: std.ArrayList(typed.Statement) = .empty;
        var leaves = false;
        for (0..@intCast(length.?)) |i| {
            try self.pushScope();
            defer self.popScope();
            for (names, inputs) |name, input| {
                if (std.mem.eql(u8, name.name, "_")) continue;
                const value: Value = if (input.items) |items| switch (items) {
                    .slice => |slice| slice.array.value.item(@as(usize, @intCast(slice.start)) + i),
                    else => items.item(i),
                } else (try self.intConstant(span, input.type, input.first + i)).constant().?;
                try self.declare(span, name.name, .{ .constant = .{ .type = input.type, .value = value } });
            }

            const round = try self.create(typed.Block{ .id = self.newId(), .statements = &.{}, .value = null });
            var target: Target = .{ .parent = self.target, .label = label, .kind = .{ .block = outer }, .round = round };
            self.target = &target;
            defer self.target = target.parent;
            const checked = try self.coerce(try self.checkBlock(body, .void), .void);
            round.statements = try self.arena.dupe(typed.Statement, &.{.{ .expression = checked }});
            const ends = checked.type == .noreturn and !round.has_break;
            try rounds.append(self.arena, .{
                .expression = try self.node(body.span, if (ends) .noreturn else .void, .{ .block = round }),
            });
            // Nothing after this runs.
            if (ends) {
                leaves = !outer.has_break;
                break;
            }
        }
        outer.statements = rounds.items;
        return self.node(span, if (leaves) .noreturn else .void, .{ .block = outer });
    }

    /// What `@typeInfo` gives for a type. This follows builtin.omen.
    fn typeInfo(self: *Checker, span: Span, t: Type) Error!Value {
        const info = try self.typeInfoType(span);
        try self.resolveFields(info, span);
        const name, const payload: ?[]const Value = switch (t) {
            .int => |int| .{ "int", &.{ .{ .bool = int.signed }, .{ .int = int.bits } } },
            .float => |bits| .{ "float", &.{.{ .int = bits }} },
            .bool, .void, .noreturn, .type, .generic_function, .comptime_int, .comptime_float => .{ @tagName(t), null },
            .any => .{ "anytype", null },
            .function => |f| payload: {
                const params = try self.arena.alloc(Value, f.params.len);
                for (f.params, params) |param, *value| value.* = .{ .type = param };
                const array = try self.derive(.{ .array = .{ .len = params.len, .child = .type } });
                break :payload .{ "function", &.{
                    .{ .slice = .{
                        .array = try self.create(typed.Constant{ .type = array, .value = .{ .aggregate = params } }),
                        .start = 0,
                        .len = params.len,
                    } },
                    .{ .type = f.return_type },
                } };
            },
            .pointer, .slice, .many_pointer => |p| .{ @tagName(t), &.{ .{ .bool = p.is_const }, .{ .type = p.child } } },
            .array => |a| .{ "array", &.{ .{ .int = a.len }, .{ .type = a.child } } },
            .container => |c| payload: {
                if (c.optional_child) |child| break :payload .{ "optional", &.{.{ .type = child }} };
                try self.resolveFields(c, span);
                const index = info.find(@tagName(c.kind)).?;
                const parts = info.fields[index].type.container;
                try self.resolveFields(parts, span);
                const items = try self.arena.alloc(Value, c.fields.len);
                for (c.fields, items) |field, *item| {
                    if (c.kind == .@"struct") {
                        const default: Value = .{ .variant = if (field.default) |value| .{
                            .index = 0,
                            .payload = try self.create(Value{
                                .any = try self.create(typed.Constant{ .type = field.type, .value = value }),
                            }),
                        } else .{ .index = 1 } };
                        item.* = .{ .aggregate = try self.arena.dupe(Value, &.{
                            try self.string(field.name), .{ .type = field.type }, default,
                        }) };
                        continue;
                    }
                    const second: Value = if (c.kind == .@"union") .{ .type = field.type } else .{ .int = field.tag_value };
                    if (second == .int and std.math.cast(i128, second.int) == null) {
                        return self.unsupported(span, "information about enums with values this large is");
                    }
                    item.* = .{ .aggregate = try self.arena.dupe(Value, &.{ try self.string(field.name), second }) };
                }
                const list = parts.fields[parts.fields.len - 1].type;
                const array = try self.derive(.{ .array = .{ .len = items.len, .child = list.slice.child } });
                const fields: Value = .{ .slice = .{
                    .array = try self.create(typed.Constant{ .type = array, .value = .{ .aggregate = items } }),
                    .start = 0,
                    .len = items.len,
                } };
                break :payload .{ @tagName(c.kind), if (c.kind == .@"struct")
                    try self.arena.dupe(Value, &.{
                        .{ .bool = c.is_tuple },
                        .{ .variant = if (t.backing()) |int| .{ .index = 0, .payload = try self.create(Value{ .type = int }) } else .{ .index = 1 } },
                        fields,
                    })
                else
                    try self.arena.dupe(Value, &.{ .{ .type = .{ .int = c.tag } }, fields }) };
            },
        };
        return .{ .variant = .{
            .index = info.find(name).?,
            .payload = if (payload) |values| try self.create(Value{ .aggregate = try self.arena.dupe(Value, values) }) else null,
        } };
    }

    fn checkBuiltin(self: *Checker, span: Span, name: []const u8, args: []const *ast.Expr, expected: ?Type) Error!*Node {
        if (std.mem.eql(u8, name, "This")) {
            if (args.len != 0) return self.fail(span, "'@This' takes no arguments", .{});
            var scope: ?*Scope = self.scope;
            while (scope) |s| : (scope = s.parent) if (s.container) |container| {
                return self.constant(span, .type, .{ .type = .{ .container = container } });
            };
            unreachable; // A file is a struct too.
        }
        const Builtin = enum {
            import,
            cast,
            truncate,
            embedFile,
            bitCast,
            ptrCast,
            splat,
            Struct,
            Union,
            Enum,
            print,
            panic,
            TypeOf,
            typeName,
            typeInfo,
            sizeOf,
            alignOf,
            field,
            tag,
            tagName,
            variant,
            compileError,
            expect,
            expectEqual,
        };
        const builtin = std.meta.stringToEnum(Builtin, name) orelse
            return self.fail(span, "'@{s}' is unknown or not supported by the compiler yet", .{name});
        const count: usize = switch (builtin) {
            .cast, .truncate, .bitCast, .ptrCast, .field, .variant, .Enum, .expectEqual => 2,
            .import, .embedFile, .splat, .Struct, .Union, .print, .panic, .TypeOf, .typeName, .typeInfo, .sizeOf, .alignOf, .tag, .tagName, .compileError, .expect => 1,
        };
        if (args.len != count) return self.fail(span, "'@{s}' takes {d} argument(s), found {d}", .{ name, count, args.len });

        switch (builtin) {
            .import => return self.constant(span, .type, .{ .type = try self.import(span, try self.knownString(args[0])) }),
            .embedFile => {
                const path = try self.files.resolvePath(self.scope.findFile(), try self.knownString(args[0]));
                const text = try self.files.read(path) orelse return self.fail(span, "can't read '{s}'", .{path});
                return self.constant(span, try self.stringType(), try self.string(text));
            },
            .TypeOf => {
                const value = try self.checkExpr(args[0], null);
                if (value.type == .noreturn) return self.fail(value.span, "this never finishes, so it has no type", .{});
                return self.constant(span, .type, .{ .type = value.type });
            },
            .typeName => {
                const text = try std.fmt.allocPrint(self.arena, "{f}", .{try self.returnType(args[0])});
                return self.constant(span, try self.stringType(), try self.string(text));
            },
            .typeInfo => {
                const t = try self.returnType(args[0]);
                return self.constant(span, .{ .container = try self.typeInfoType(span) }, try self.typeInfo(span, t));
            },
            .field => {
                const base = try self.checkExpr(args[0], null);
                return self.fieldOf(span, base, try self.knownString(args[1]));
            },
            .compileError => {
                const message = try self.checkAs(args[0], try self.stringType());
                if (message.type == .noreturn) return message;
                if (!self.in_comptime) if (message.constant()) |known| {
                    return self.fail(span, "{s}", .{try self.stringBytes(known)});
                };
                // Whether it is reached turns out when this runs.
                return self.node(span, .noreturn, .{ .compile_error = message });
            },
            .panic => {
                const message = try self.checkAs(args[0], try self.stringType());
                if (message.type == .noreturn) return message;
                return self.node(span, .noreturn, .{ .panic = message });
            },
            .sizeOf, .alignOf => {
                const layout = try self.usedLayout(span, try self.typeValue(args[0]));
                return self.intConstant(span, Type.usize_, if (builtin == .sizeOf) layout.size else layout.alignment);
            },
            .bitCast => return self.checkBitCast(span, try self.typeValue(args[0]), try self.checkExpr(args[1], null)),
            .ptrCast => return self.checkPtrCast(span, try self.typeValue(args[0]), try self.checkExpr(args[1], null)),
            .splat => {
                const t = expected orelse
                    return self.fail(span, "'@splat' needs to know what it fills, as in 'const a: [4]u8 = @splat(0)'", .{});
                if (t != .array) return self.fail(span, "'@splat' fills an array, but this should be {f}", .{t});
                const value = try self.checkAs(args[0], t.array.child);
                if (value.type == .noreturn) return value;
                if (value.constant()) |known| {
                    return self.constant(span, t, .{ .repeat = .{ .item = try self.create(known), .count = t.array.len } });
                }
                return self.node(span, t, .{ .splat = value });
            },
            .Struct => return self.checkMakeType(span, .@"struct", null, args[0]),
            .Union => return self.checkMakeType(span, .@"union", null, args[0]),
            .Enum => {
                const tag = try self.typeValue(args[0]);
                if (tag != .int) return self.fail(args[0].span, "an enum is stored as an integer, not as {f}", .{tag});
                return self.checkMakeType(span, .@"enum", tag.int, args[1]);
            },
            .tag => {
                const value = try self.checkExpr(args[0], null);
                if (value.type == .noreturn) return value;
                const operand = if (value.type == .pointer) try self.deref(value.span, value) else value;
                if (!isUnion(operand.type)) return self.fail(value.span, "'@tag' needs a union, found {f}", .{value.type});
                return self.tagOf(operand);
            },
            .tagName => return self.checkTagName(span, try self.checkExpr(args[0], null)),
            .variant => return self.checkVariantOf(span, try self.checkExpr(args[0], null), try self.knownString(args[1])),
            .expect => return self.checkExpect(span, args[0]),
            .expectEqual => return self.checkExpectEqual(span, args[0], args[1]),
            .print, .cast, .truncate => {},
        }

        if (builtin == .print) {
            const call = try self.callFunction(span, try self.stdMember("io.omen", "print_value"), null, args);
            return self.node(span, call.type, .{ .print = call });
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
        const from_enum = value.type.enumContainer();
        const to_enum = to.enumContainer();
        if (from_enum != null or to_enum != null) {
            if (value.type.eql(to)) return value;
            const is_whole = if (to_enum == null) to == .int else value.type == .int or value.type == .comptime_int;
            if (!is_whole) {
                return self.fail(span, "an enum converts to and from whole numbers, not from {f} to {f}", .{ value.type, to });
            }
            try self.resolveFields(to_enum orelse from_enum.?, span);
            if (value.constant()) |known| return self.constant(span, to, try self.castValue(span, value.type, to, known));
            return self.node(span, to, .{ .cast = value });
        }
        if (!to.isNumber() or !value.type.isNumber()) {
            return self.fail(span, "'@cast' converts between numbers, not from {f} to {f}", .{ value.type, to });
        }
        if (value.constant()) |known_value| return self.constant(span, to, try self.castValue(span, value.type, to, known_value));
        if (value.type.isLiteral()) return self.coerceLiteral(value, to, true);
        if (value.type.eql(to)) return value;
        return self.node(span, to, .{ .cast = value });
    }

    fn checkPtrCast(self: *Checker, span: Span, to: Type, value: *Node) Error!*Node {
        if (value.type == .noreturn) return value;
        const from: typed.Type.Pointer = switch (value.type) {
            .pointer, .many_pointer => |p| p.*,
            else => return self.fail(value.span, "expected a pointer, found {f}", .{value.type}),
        };
        const target: typed.Type.Pointer = switch (to) {
            .pointer, .many_pointer => |p| p.*,
            else => return self.fail(span, "'@ptrCast' makes a pointer, not {f}", .{to}),
        };
        if (from.is_const and !target.is_const) {
            return self.fail(span, "{f} can't change what it points to, but {f} could", .{ value.type, to });
        }
        // Nothing is known about a `*void`.
        const before: Layout = if (from.child == .void) .{ .size = 0, .alignment = 1 } else try self.usedLayout(span, from.child);
        const after: Layout = if (target.child == .void) .{ .size = 0, .alignment = 1 } else try self.usedLayout(span, target.child);
        return self.node(span, to, .{
            .ptr_cast = .{
                .operand = value,
                // Only has to be checked if it isn't certain.
                .alignment = if (after.alignment > before.alignment) after.alignment else 1,
            },
        });
    }

    /// The enum or union that a value is or points to.
    fn variantsOf(self: *Checker, what: []const u8, value: *Node) Error!struct { *Node, *typed.Container } {
        const operand = if (value.type == .pointer) try self.deref(value.span, value) else value;
        const container = operand.type.variants() orelse
            return self.fail(value.span, "'@{s}' needs an enum or a union, found {f}", .{ what, value.type });
        try self.resolveFields(container, value.span);
        return .{ operand, container };
    }

    /// `@tagName(value)`: a `switch` with a string for each variant.
    fn checkTagName(self: *Checker, span: Span, value: *Node) Error!*Node {
        if (value.type == .noreturn) return value;
        const operand, const container = try self.variantsOf("tagName", value);
        const t = try self.stringType();
        if (operand.constant()) |known| return self.constant(span, t, try self.string(container.fields[known.variant.index].name));
        const arms = try self.arena.alloc(typed.Switch.Arm, container.fields.len);
        for (container.fields, arms, 0..) |field, *arm, i| arm.* = .{
            .pattern = .{ .variant = .{ .index = @intCast(i), .payload = null } },
            .body = try self.constant(span, t, try self.string(field.name)),
        };
        return self.switchOn(span, t, operand, arms);
    }

    fn isUnion(t: Type) bool {
        const container = t.variants() orelse return false;
        return container.kind == .@"union";
    }

    /// `@tag(union)`: which variant it has, as a `std.Tag`.
    fn tagOf(self: *Checker, operand: *Node) Error!*Node {
        const container = operand.type.container;
        const t = container.tag_enum orelse t: {
            const function = try self.stdMember("std.omen", "Tag");
            const argument = try self.constant(operand.span, .type, .{ .type = operand.type });
            const made = try self.callWith(operand.span, function, &.{argument});
            container.tag_enum = made.constant().?.type;
            break :t container.tag_enum.?;
        };
        try self.resolveFields(t.container, operand.span);
        // The variants of both are in the same order.
        if (operand.constant()) |known| return self.constant(operand.span, t, .{ .variant = .{ .index = known.variant.index } });
        return self.node(operand.span, t, .{ .tag = operand });
    }

    /// The `.name` that the tag of a `from` is compared with.
    fn tagNamed(self: *Checker, source: *const ast.Expr, from: Type, tag: Type) Error!*Node {
        const index = tag.container.find(source.kind.variant) orelse
            return self.fail(source.span, "{f} has no variant '.{s}'", .{ from, source.kind.variant });
        return self.constant(source.span, tag, .{ .variant = .{ .index = index } });
    }

    /// `@variant(value, "name")`: the payload if that is the variant it has.
    fn checkVariantOf(self: *Checker, span: Span, value: *Node, name: []const u8) Error!*Node {
        if (value.type == .noreturn) return value;
        const operand, const container = try self.variantsOf("variant", value);
        const index = container.find(name) orelse return self.fail(span, "{f} has no variant '.{s}'", .{ operand.type, name });
        const payload = container.fields[index].type;
        if (payload == .void) return self.fail(span, "'.{s}' has no value", .{name});
        const t = try self.derive(.{ .optional = payload });
        const none = try self.constant(span, t, .{ .variant = .{ .index = 1 } });
        if (operand.constant()) |known| {
            if (known.variant.index != index) return none;
            return self.constant(span, t, .{ .variant = .{ .index = 0, .payload = known.variant.payload } });
        }
        const local = try self.newLocal(name, payload, false);
        const bind = try self.create(typed.Pattern{ .bind = .{ .local = local, .by_pointer = false } });
        const arms = try self.arena.dupe(typed.Switch.Arm, &.{
            .{
                .pattern = .{ .variant = .{ .index = index, .payload = bind } },
                .body = try self.node(span, t, .{ .variant = .{ .index = 0, .payload = try self.node(span, payload, .{ .local = local }) } }),
            },
            .{ .pattern = .any, .body = none },
        });
        return self.switchOn(span, t, operand, if (container.fields.len == 1) arms[0..1] else arms);
    }

    fn switchOn(self: *Checker, span: Span, t: Type, operand: *Node, arms: []typed.Switch.Arm) Error!*Node {
        return self.node(span, t, .{
            .switch_ = try self.create(typed.Switch{ .id = self.newId(), .operand = operand, .arms = arms }),
        });
    }

    /// The value of type `t` with these bits, which aren't negative.
    pub fn fromBits(self: *Checker, span: Span, t: Type, bits: Whole) Error!Value {
        return switch (t) {
            .bool => .{ .bool = bits != 0 },
            .int => |int| .{ .int = fold.wrap(int, bits) },
            .float => |size| .{ .float = .of(if (size == 32)
                @as(f32, @bitCast(@as(u32, @intCast(bits))))
            else
                @as(f64, @bitCast(@as(u64, @intCast(bits))))) },
            .container => |c| if (c.backing != null) .{ .int = bits } else try self.castValue(
                span,
                .{ .int = c.tag },
                t,
                .{ .int = fold.wrap(c.tag, bits) },
            ),
            else => unreachable,
        };
    }

    /// `@bitCast(T, value)`
    fn checkBitCast(self: *Checker, span: Span, to: Type, value_: *Node) Error!*Node {
        var value = value_;
        if (value.type == .noreturn) return value;
        if (to == .container) try self.resolveFields(to.container, span);
        const size = bitCastSize(to) orelse return self.fail(span, "'@bitCast' makes numbers and packed structs, not {f}", .{to});
        if (value.type == .comptime_int) {
            // A literal gets the size that is needed.
            const known = value.constant() orelse
                return self.fail(value.span, "this number needs a type, since it's only known when the program runs", .{});
            value = try self.coerce(value, .{ .int = .{ .bits = size, .signed = known.int < 0 } });
        } else if (value.type == .comptime_float) {
            if (size != 32 and size != 64) return self.fail(value.span, "a decimal number has 32 or 64 bits, but {f} has {d}", .{ to, size });
            value = try self.coerce(value, .{ .float = size });
        }
        const from = bitCastSize(value.type) orelse
            return self.fail(value.span, "'@bitCast' takes numbers and packed structs, not {f}", .{value.type});
        if (from != size) return self.fail(span, "{f} has {d} bits, but {f} has {d}", .{ value.type, from, to, size });
        if (value.constant()) |known| return self.constant(span, to, try self.fromBits(span, to, fold.toBits(value.type, known)));
        return self.node(span, to, .{ .bit_cast = value });
    }

    pub fn castValue(self: *Checker, span: Span, from: Type, to: Type, value: Value) Error!Value {
        switch (value) {
            .variant => |v| return self.intValue(span, to, from.container.fields[v.index].tag_value),
            .int => |int| {
                if (to.enumContainer()) |container| {
                    for (container.fields, 0..) |field, i| {
                        if (field.tag_value == int) return .{ .variant = .{ .index = @intCast(i) } };
                    }
                    return self.fail(span, "no variant of {f} has the number {d}", .{ to, int });
                }
                if (to == .int) return self.intValue(span, to, int);
                return .{ .float = fold.floatOf(to, int) };
            },
            .float => |float| {
                if (to == .float) return .{ .float = float.round(to) };
                const whole = fold.wholeOf(float.value) orelse return self.fail(span, "this doesn't fit in {f}", .{to});
                return self.intValue(span, to, whole);
            },
            else => unreachable,
        }
    }

    // ---- Operators ----

    fn arithmetic(self: *Checker, span: Span, op: Token.Tag, left_: *Node, right_: *Node) Error!*Node {
        var left = left_;
        var right = right_;
        for ([_]*Node{ left, right }) |operand| {
            if (operand.type == .any) return self.unknownType(operand);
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
            if (t == .comptime_int and right.constant() == null and !self.in_comptime) {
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
            if (divides and t == .comptime_float and b.float.value == 0) return self.fail(right.span, "division by zero", .{});
            if (is_shift) {
                const limit: Whole = if (t == .int) t.int.bits else 128;
                if (b.int < 0 or b.int >= limit) return self.fail(right.span, "can't shift {f} by {d} bits", .{ t, b.int });
            }
            if (left.constant()) |a| {
                if (a == .float) return self.constant(span, t, try self.foldFloat(span, op, t, a.float, b.float));
                return self.constant(span, t, try self.foldInt(span, op, t, a.int, b.int));
            }
        }
        if (t == .noreturn) return self.sequence(span, left, right);
        try self.needsRuntimeType(left);
        try self.needsRuntimeType(right);
        return self.node(span, t, .{ .arithmetic = .{ .op = op, .left = left, .right = right } });
    }

    pub fn foldFloat(self: *Checker, span: Span, op: Token.Tag, t: Type, a: typed.Float, b: typed.Float) Error!Value {
        const result: typed.Float = .of(fold.foldFloat(op, a.value, b.value));
        if (t == .comptime_float and !result.isFinite()) return self.fail(span, "this number is too big", .{});
        return .{ .float = result.round(t) };
    }

    /// For operands that never finish: runs them in order, with no operator.
    fn sequence(self: *Checker, span: Span, left: *Node, right: *Node) Error!*Node {
        const statements = try self.arena.dupe(typed.Statement, &.{ .{ .expression = left }, .{ .expression = right } });
        const block = try self.create(typed.Block{ .id = self.newId(), .statements = statements, .value = null });
        return self.node(span, .noreturn, .{ .block = block });
    }

    /// If one of these never finishes, this runs the ones up to it, in order.
    fn unfinished(self: *Checker, span: Span, nodes: []const *Node) Error!?*Node {
        for (nodes, 1..) |last, count| if (last.type == .noreturn) {
            const statements = try self.arena.alloc(typed.Statement, count);
            for (nodes[0..count], statements) |one, *statement| statement.* = .{ .expression = one };
            const block = try self.create(typed.Block{ .id = self.newId(), .statements = statements, .value = null });
            return try self.node(span, .noreturn, .{ .block = block });
        };
        return null;
    }

    pub fn foldInt(self: *Checker, span: Span, op: Token.Tag, t: Type, a: Whole, b: Whole) Error!Value {
        const wrapped: ?Whole = switch (op) {
            .plus_percent => a +% b,
            .minus_percent => a -% b,
            .star_percent => a *% b,
            .less_less => if (t == .int) a << @intCast(b) else null,
            else => null,
        };
        if (t == .int) {
            if (wrapped) |value| return .{ .int = fold.wrap(t.int, value) };
            const saturated: ?Whole = switch (op) {
                .plus_pipe => a +| b,
                .minus_pipe => a -| b,
                .star_pipe => a *| b,
                else => null,
            };
            if (saturated) |value| return .{ .int = std.math.clamp(value, t.int.min(), t.int.max()) };
        }
        const result: error{ Overflow, DivisionByZero }!Whole = switch (op) {
            .plus, .plus_percent, .plus_pipe => std.math.add(Whole, a, b),
            .minus, .minus_percent, .minus_pipe => std.math.sub(Whole, a, b),
            .star, .star_percent, .star_pipe => std.math.mul(Whole, a, b),
            .slash => std.math.divTrunc(Whole, a, b),
            .percent => if (b == -1) 0 else @rem(a, b),
            .ampersand => a & b,
            .pipe => a | b,
            .caret => a ^ b,
            .less_less => std.math.mul(Whole, a, @as(Whole, 1) << @intCast(b)),
            .greater_greater => a >> @intCast(b),
            else => unreachable,
        };
        return self.intValue(span, t, result catch typed.max_whole + 1);
    }

    fn compare(self: *Checker, span: Span, op: Token.Tag, left_: *Node, right_: *Node) Error!*Node {
        const is_equality = op == .equal_equal or op == .bang_equal;
        const t = try self.commonType(span, left_, right_);
        const left = try self.coerce(left_, t);
        const right = try self.coerce(right_, t);
        if (t == .noreturn) return self.sequence(span, left, right);
        if (t == .container) try self.resolveFields(t.container, span);
        const has_equality = switch (t) {
            .bool, .type, .pointer, .function => true,
            .container => |c| c.kind == .@"enum" or c.backing != null,
            else => false,
        };
        if (!t.isNumber() and !(is_equality and has_equality)) {
            if (is_equality) if (t.variants()) |c| if (c.fields.len > 0) return self.fail(
                span,
                "{f} can't be compared like this; use only the name of a variant, as in 'x == .{s}', or a pattern",
                .{ t, c.fields[0].name },
            );
            return self.fail(span, "{f} can't be compared like this", .{t});
        }
        if (left.constant()) |a| if (right.constant()) |b| {
            // Whether equal constants share an address is up to C.
            if (fold.compareValues(op, a, b)) |result| return self.constant(span, .bool, .{ .bool = result });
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
        return self.coerceLiteral(value, to, false);
    }

    /// `is_cast` is for literals in a `@cast`, which may lose something.
    fn coerceLiteral(self: *Checker, value: *Node, to: Type, is_cast: bool) Error!*Node {
        const from = value.type;
        if (from.eql(to) or from == .noreturn) return value;
        if (to == .void) return self.fail(value.span, "this value isn't used; assign it to '_' to ignore it", .{});
        if (to == .any and from != .void) return self.box(value);

        if (value.constant()) |known| {
            if (is_cast or fold.widens(from, to)) {
                return self.constant(value.span, to, try self.castValue(value.span, from, to, known));
            }
            if (becomes(from, to)) return self.constant(value.span, to, try self.literalValue(value.span, to, known));
            if (conversion(from, to)) |kind| switch (kind) {
                .widen => {},
                .to_void => return if (known == .global) self.constant(value.span, to, known) else self.toVoid(value, to),
                .to_const => return self.constant(value.span, to, known),
                .array_to_slice => if (known == .global) return self.node(value.span, to, .{ .array_to_slice = value }) else return self.constant(value.span, to, .{ .slice = .{
                    .array = try self.create(typed.Constant{ .type = from.pointer.child, .value = known.pointer.* }),
                    .start = 0,
                    .len = from.pointer.child.array.len,
                } }),
            };
        } else if (from == .comptime_int or from == .comptime_float) {
            // The literals are inside a block or an `if`.
            switch (value.kind) {
                .block => |block| {
                    block.value = try self.coerceLiteral(block.value.?, to, is_cast);
                    value.type = to;
                    return value;
                },
                .if_ => |*branches| {
                    branches.then = try self.coerceLiteral(branches.then, to, is_cast);
                    branches.else_ = try self.coerceLiteral(branches.else_.?, to, is_cast);
                    value.type = to;
                    return value;
                },
                .switch_ => |switch_| {
                    for (switch_.arms) |*arm| arm.body = try self.coerceLiteral(arm.body, to, is_cast);
                    value.type = to;
                    return value;
                },
                else => {},
            }
            // Only allowed in code that runs while compiling, which can check
            // that the number fits.
            if (is_cast) return self.node(value.span, to, .{ .cast = value });
            if (becomes(from, to)) return self.node(value.span, to, .{ .widen = value });
        } else if (conversion(from, to)) |kind| {
            return self.node(value.span, to, switch (kind) {
                .widen => .{ .widen = value },
                .to_void => return self.toVoid(value, to),
                .to_const => .{ .to_const = value },
                .array_to_slice => .{ .array_to_slice = value },
            });
        }
        if (from == .void) return self.fail(value.span, "expected {f}, but this has no value", .{to});
        if (from == .any) return self.unknownType(value);
        if (from == .generic_function and to == .function) {
            return self.fail(value.span, "expected {f}, found a generic function; wrap it in one that isn't", .{to});
        }
        if (from.isNumber() and (to == .int or to == .float)) {
            return self.fail(value.span, "expected {f}, found {f}; use '@cast({f}, ...)' to convert it", .{ to, from, to });
        }
        return self.fail(value.span, "expected {f}, found {f}", .{ to, from });
    }

    /// Whether a number without a type can get this one.
    fn becomes(from: Type, to: Type) bool {
        return switch (from) {
            .comptime_int => to == .int or to == .float or to == .comptime_float,
            .comptime_float => to == .float,
            else => false,
        };
    }

    /// A number that had no type yet, as a `to`. Only a decimal number can be rounded,
    /// since few of them are exact anyway.
    pub fn literalValue(self: *Checker, span: Span, to: Type, value: Value) Error!Value {
        if (value == .float) {
            const rounded = value.float.round(to);
            if (!rounded.isFinite()) return self.fail(span, "this doesn't fit in {f}", .{to});
            return .{ .float = rounded };
        }
        if (to == .int) return self.intValue(span, to, value.int);
        const float = fold.floatOf(to, value.int);
        if (fold.wholeOf(float.value) == value.int) return .{ .float = float };
        if (to == .float) return self.fail(span, "{f} can't hold {d} exactly; use '@cast({f}, ...)' to round it", .{ to, value.int, to });
        return self.fail(span, "{f} can't hold {d} exactly", .{ to, value.int });
    }

    fn unknownType(self: *Checker, value: *const Node) Error {
        return self.fail(value.span, "the type of this isn't known here; use 'comptime for', or a 'comptime' parameter", .{});
    }

    /// Any value as an `anytype`.
    fn box(self: *Checker, value: *Node) Error!*Node {
        const known = value.constant() orelse return self.node(value.span, .any, .{ .box = value });
        return self.node(value.span, .any, .{
            .constant = .{ .any = try self.create(typed.Constant{ .type = value.type, .value = known }) },
        });
    }

    fn toVoid(self: *Checker, value: *Node, to: Type) Error!*Node {
        return self.node(value.span, to, .{ .ptr_cast = .{ .operand = value, .alignment = 1 } });
    }

    /// Literals inside a block or an `if` only get a type from their
    /// surroundings, and an operator between two of them doesn't give one.
    fn needsRuntimeType(self: *Checker, value: *const Node) Error!void {
        if (!value.type.isLiteral() or self.in_comptime) return;
        return self.fail(value.span, "this number needs a type, since it's only known when the program runs", .{});
    }

    /// For `@print` and `_ =`, which accept any number.
    fn withDefaultType(self: *Checker, value: *Node) Error!*Node {
        const default: Type = switch (value.type) {
            .comptime_float => Type.named("f64").?,
            .comptime_int => for ([_][]const u8{ "i64", "u64", "i128", "u128" }) |name| {
                const t = Type.named(name).?;
                if (t.int.fits((value.constant() orelse break t).int)) break t;
            } else Type.named("i128").?,
            else => return value,
        };
        return self.coerce(value, default);
    }

    fn intConstant(self: *Checker, span: Span, t: Type, value: Whole) Error!*Node {
        return self.constant(span, t, try self.intValue(span, t, value));
    }

    pub fn intValue(self: *Checker, span: Span, t: Type, value: Whole) Error!Value {
        if (@abs(value) > typed.max_whole) return self.fail(span, "this number is too big", .{});
        if (t == .int and !t.int.fits(value)) return self.fail(span, "{d} doesn't fit in {f}", .{ value, t });
        return .{ .int = value };
    }
};
