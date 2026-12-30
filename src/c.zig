//! Generates C from a checked program.
//!
//! In this language an expression can contain statements; in C it can't. So
//! `expr` writes any statements it needs to `out` first, and returns a C
//! expression for the value. C also leaves the order of operands open, so
//! `operands` saves earlier ones to a variable when a later one has effects.

const std = @import("std");
const fold = @import("fold.zig");
const typed = @import("typed.zig");
const Token = @import("tokenizer.zig").Token;
const Files = @import("files.zig").Files;

const Allocator = std.mem.Allocator;
const Node = typed.Node;
const Type = typed.Type;
const Error = error{OutOfMemory};

pub fn generate(arena: Allocator, program: typed.Program, files: *const Files) Error![]const u8 {
    var g: Generator = .{ .arena = arena, .files = files };

    // Types and constants are collected while the functions are written, and
    // then go before them.
    for (program.globals) |global| {
        try g.out.print(arena, "static {s} {s} = {s};\n", .{
            try g.cType(global.type), try g.name(global.name, global.id), try g.initializer(global.type, global.value),
        });
    }
    // Constants can point to functions.
    var prototypes: std.ArrayList(u8) = .empty;
    for (program.functions) |function| {
        try prototypes.appendSlice(arena, try g.signature(function));
        // Renaming it like this can't clash with what the C headers say.
        if (function.extern_name) |symbol| try prototypes.print(arena, " RT_SYMBOL(\"{s}\")", .{symbol});
        try prototypes.appendSlice(arena, ";\n");
    }
    for (program.functions) |function| {
        if (function.extern_name != null) continue;
        try g.out.print(arena, "\n{s} {{", .{try g.signature(function)});
        const before = g.out;
        g.out = .empty;
        g.hoisted = .empty;
        std.debug.assert(g.defers.items.len == 0);
        g.depth = 1;
        const value = try g.expr(function.body);
        std.debug.assert(function.body.type == .noreturn or value.len == 0);
        g.depth = 0;
        try g.line("}}\n", .{});
        const body = g.out;
        g.out = before;
        try g.out.appendSlice(arena, g.hoisted.items);
        try g.out.appendSlice(arena, body.items);
    }
    // What the runtime calls when a check fails.
    if (program.panics) |panics| {
        inline for (.{
            .{ "text", "const uint8_t *text, uint64_t length", "text, length" },
            .{ "index", "uint64_t index, uint64_t length", "index, length" },
            .{ "part", "uint64_t start, uint64_t end, uint64_t length", "start, end, length" },
        }, .{ panics.message, panics.index, panics.part }) |kind, function| {
            try g.out.print(arena, "\nstatic _Noreturn void rt_panic_{s}({s}, rt_at at) {{\n    {s}({s}, RT_PLACE(at));\n    __builtin_unreachable();\n}}\n", .{
                kind[0], kind[1], try g.name(function.name, function.id), kind[2],
            });
        }
    } else try g.out.appendSlice(arena,
        \\
        \\static _Noreturn void rt_panic_text(const uint8_t *text, uint64_t length, rt_at at) { __builtin_trap(); }
        \\static _Noreturn void rt_panic_index(uint64_t index, uint64_t length, rt_at at) { __builtin_trap(); }
        \\static _Noreturn void rt_panic_part(uint64_t start, uint64_t end, uint64_t length, rt_at at) { __builtin_trap(); }
        \\
    );
    try g.out.appendSlice(arena, "\nint main(int count, char **arguments) {\n");
    if (program.start) |start| try g.out.print(arena, "    {s}(count, (void *)arguments);\n", .{try g.name(start.name, start.id)});
    if (program.main) |main| try g.out.print(arena, "    {s}();\n", .{try g.name(main.name, main.id)});
    if (program.testing) |testing| {
        try g.out.print(arena, "    switch ({s}()) {{\n", .{try g.name(testing.chosen.name, testing.chosen.id)});
        for (program.tests, 0..) |t, i| {
            try g.out.print(arena, "    case {d}: {s}(); break;\n", .{ i, try g.name(t.function.name, t.function.id) });
        }
        try g.out.print(arena, "    }}\n    {s}();\n", .{try g.name(testing.finish.name, testing.finish.id)});
    }
    try g.out.appendSlice(arena, "    return 0;\n}\n");

    // A type may only be used for its size.
    var layouts: std.ArrayList(u8) = .empty;
    for (program.layouts) |l| try layouts.print(arena, "_Static_assert(sizeof({0s}) == {1d} && _Alignof({0s}) == {2d}, \"layout\");\n", .{
        try g.cType(l.type), l.size, l.alignment,
    });

    // Defining a type can bring in more types.
    var i: usize = 0;
    while (i < g.types.count()) : (i += 1) try g.define(g.types.values()[i].type);

    var file: std.ArrayList(u8) = .empty;
    try file.appendSlice(arena, "static const char *const rt_files[] = {\n");
    for (files.list.items) |f| try file.print(arena, "    {s},\n", .{try quoted(arena, f.path)});
    try file.appendSlice(arena, "};\n");
    try file.appendSlice(arena, try files.target.guard(arena));
    try file.appendSlice(arena, @embedFile("runtime.h"));
    try file.append(arena, '\n');
    for ([_][]const u8{ g.forward.items, g.definitions.items, layouts.items, g.helpers.items, prototypes.items, g.declarations.items, g.statics.items, g.out.items }) |part| {
        try file.appendSlice(arena, part);
        if (part.len > 0) try file.append(arena, '\n');
    }
    return file.items;
}

const Generator = struct {
    arena: Allocator,
    files: *const Files,
    out: std.ArrayList(u8) = .empty,
    depth: usize = 0,
    next_temporary: u32 = 1,

    /// Every struct in the output, by its C name.
    types: std.StringArrayHashMapUnmanaged(struct { type: Type, defined: bool }) = .empty,
    /// Names of slice types, by the C name of their items.
    slices: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Names of function types.
    signatures: std.AutoHashMapUnmanaged(*const Type.Signature, []const u8) = .empty,
    /// Names of constants, by their type and value.
    constants: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Globals that a constant points to, so they have to be declared before it.
    pointed: std.AutoHashMapUnmanaged(*const typed.Global, void) = .empty,
    declarations: std.ArrayList(u8) = .empty,
    /// The functions that check numbers from outside.
    enum_checks: std.StringHashMapUnmanaged(void) = .empty,
    enum_names: std.AutoHashMapUnmanaged(*const typed.Container, void) = .empty,
    forward: std.ArrayList(u8) = .empty,
    definitions: std.ArrayList(u8) = .empty,
    helpers: std.ArrayList(u8) = .empty,
    statics: std.ArrayList(u8) = .empty,
    /// Variables of the current function that something might point to for
    /// longer than the C block they are used in.
    hoisted: std.ArrayList(u8) = .empty,

    /// The loop that a plain C `break` or `continue` would act on.
    loop: ?*typed.Loop = null,
    /// Where the value of each block or `switch` with a `break` goes, by id.
    results: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    /// Loops that need a label because something jumps out of an inner loop.
    break_labels: std.AutoHashMapUnmanaged(*typed.Loop, void) = .empty,
    continue_labels: std.AutoHashMapUnmanaged(*typed.Loop, void) = .empty,

    /// Every `defer` that has to run if the function returned here.
    defers: std.ArrayList(typed.Defer) = .empty,
    /// How many of those came before each block, loop and `switch`, by id. A
    /// jump there runs the others.
    outer_defers: std.AutoHashMapUnmanaged(u32, usize) = .empty,
    /// The code of a `defer` is repeated everywhere it runs. This tells the
    /// labels in one copy from those in another; 0 is outside any `defer`.
    copy: u32 = 0,
    next_copy: u32 = 1,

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
        const clean = try self.arena.dupe(u8, text[0..@min(text.len, 40)]);
        for (clean) |*c| if (!std.ascii.isAlphanumeric(c.*)) {
            c.* = '_';
        };
        const prefix = if (clean.len == 0 or std.ascii.isDigit(clean[0])) "_" else "";
        return self.format("{s}{s}_{d}", .{ prefix, clean, id });
    }

    fn label(self: *Generator, kind: []const u8, id: u32) Error![]const u8 {
        if (self.copy == 0) return self.format("{s}_{d}", .{ kind, id });
        return self.format("{s}_{d}_{d}", .{ kind, id, self.copy });
    }

    fn temporary(self: *Generator) Error![]const u8 {
        defer self.next_temporary += 1;
        return self.format("t{d}", .{self.next_temporary});
    }

    fn signature(self: *Generator, function: *const typed.Function) Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        const linkage = if (function.extern_name == null) "static" else "extern";
        try text.print(self.arena, "{s} {s} {s}(", .{ linkage, try self.cType(function.return_type), try self.name(function.name, function.id) });
        for (function.params, 0..) |param, i| {
            if (i > 0) try text.appendSlice(self.arena, ", ");
            try text.print(self.arena, "{s} {s}", .{ try self.cType(param.type), try self.name(param.name, param.id) });
        }
        if (function.params.len == 0) try text.appendSlice(self.arena, "void");
        try text.append(self.arena, ')');
        return text.items;
    }

    /// A call without a value.
    fn callStatement(self: *Generator, t: Type, call: []const u8) Error![]const u8 {
        try self.line("{s};", .{call});
        // Nothing checks whether a function in C keeps this promise.
        if (t == .noreturn) try self.line("__builtin_trap();", .{});
        return "";
    }

    /// What to report if this node panics.
    fn position(self: *Generator, node: *const Node) Error![]const u8 {
        const at = self.files.locate(node.span.start);
        return self.format("RT_AT({d}, {d}, {d})", .{ at.index, at.line, @min(at.column, 0xfffff) });
    }

    // ---- Types ----

    fn cType(self: *Generator, t: Type) Error![]const u8 {
        switch (t) {
            .int => |int| return switch (int.bits) {
                8 => if (int.signed) "int8_t" else "uint8_t",
                16 => if (int.signed) "int16_t" else "uint16_t",
                32 => if (int.signed) "int32_t" else "uint32_t",
                64 => if (int.signed) "int64_t" else "uint64_t",
                128 => if (int.signed) "rt_i128" else "rt_u128",
                else => unreachable,
            },
            .float => |bits| return if (bits == 32) "float" else "double",
            .bool => return "bool",
            .void, .noreturn => return "void",
            .comptime_int, .comptime_float, .type, .any, .generic_function => unreachable,
            .function => |f| {
                if (self.signatures.get(f)) |known| return known;
                var params: std.ArrayList(u8) = .empty;
                for (f.params, 0..) |param, i| {
                    try params.print(self.arena, "{s}{s}", .{ if (i > 0) ", " else "", try self.cType(param) });
                }
                const result = try self.cType(f.return_type);
                const text = try self.format("fn{d}", .{self.signatures.count() + 1});
                try self.signatures.put(self.arena, f, text);
                try self.forward.print(self.arena, "typedef {s} (*{s})({s});\n", .{
                    result, text, if (params.items.len == 0) "void" else params.items,
                });
                return text;
            },
            .pointer, .many_pointer => |p| {
                const child = try self.cType(p.child);
                return self.format("{s}{s}*", .{ child, if (child[child.len - 1] == '*') "" else " " });
            },
            .slice => |p| {
                // `const` makes no difference here, so both kinds share a type.
                const child = try self.cType(p.child);
                const entry = try self.slices.getOrPut(self.arena, child);
                if (!entry.found_existing) {
                    // Names from the source end in `_<id>`, so this can't clash.
                    entry.value_ptr.* = try self.format("slice{d}", .{self.slices.count()});
                    try self.addType(entry.value_ptr.*, t);
                }
                return entry.value_ptr.*;
            },
            .array => |a| {
                const child = try self.cType(a.child);
                const text = try self.format("array{d}_{s}", .{ a.len, try self.identifier(child) });
                try self.addType(text, t);
                return text;
            },
            .container => |c| {
                if (c.kind == .@"enum") return self.cType(.{ .int = c.tag });
                if (t.backing()) |int| return self.cType(int);
                if (t.isNullable()) return self.cType(c.optional_child.?);
                const text = try self.name(c.name, c.id);
                try self.addType(text, t);
                return text;
            },
        }
    }

    fn identifier(self: *Generator, text: []const u8) Error![]const u8 {
        const clean = try self.arena.dupe(u8, text);
        for (clean) |*c| switch (c.*) {
            '*' => c.* = 'p',
            ' ' => c.* = '_',
            else => {},
        };
        return clean;
    }

    fn addType(self: *Generator, text: []const u8, t: Type) Error!void {
        const entry = try self.types.getOrPut(self.arena, text);
        if (entry.found_existing) return;
        entry.value_ptr.* = .{ .type = t, .defined = false };
        try self.forward.print(self.arena, "typedef struct {s} {s};\n", .{ text, text });
    }

    /// Writes the struct for a type, after the ones it contains.
    fn define(self: *Generator, t: Type) Error!void {
        switch (t) {
            .slice, .array => {},
            .container => |c| if (c.kind == .@"enum" or c.backing != null or t.isNullable()) return,
            else => return,
        }
        const text = try self.cType(t);
        const entry = self.types.getPtr(text).?;
        if (entry.defined) return;
        entry.defined = true;

        var body: std.ArrayList(u8) = .empty;
        switch (t) {
            .slice => |p| {
                const child = try self.cType(p.child);
                try body.print(self.arena, "    {s} *ptr;\n    uint64_t len;\n", .{child});
                try self.helpers.print(self.arena,
                    \\static inline {1s} *{0s}_at({0s} s, uint64_t i, rt_at at) {{
                    \\    return &s.ptr[rt_index(i, s.len, at)];
                    \\}}
                    \\static inline {0s} {0s}_part({0s} s, uint64_t start, uint64_t end, rt_at at) {{
                    \\    rt_check_part(start, end, s.len, at);
                    \\    return ({0s}){{ start ? s.ptr + start : s.ptr, end - start }};
                    \\}}
                    \\static inline {0s} {0s}_from({0s} s, uint64_t start, rt_at at) {{
                    \\    return {0s}_part(s, start, s.len, at);
                    \\}}
                    \\static inline {0s} {0s}_many({1s} *p, uint64_t start, uint64_t end, rt_at at) {{
                    \\    rt_check_part(start, end, end, at);
                    \\    return ({0s}){{ start ? p + start : p, end - start }};
                    \\}}
                    \\
                , .{ text, child });
            },
            .array => |a| {
                try self.define(a.child);
                // C has no arrays of length 0.
                try body.print(self.arena, "    {s} items[{d}];\n", .{ try self.cType(a.child), @max(a.len, 1) });
            },
            .container => |c| {
                if (c.kind == .@"union") {
                    try body.print(self.arena, "    {s} tag;\n    union {{\n", .{try self.cType(.{ .int = c.tag })});
                }
                const indent = if (c.kind == .@"union") "        " else "    ";
                var count: usize = 0;
                for (c.fields, 0..) |field, i| {
                    if (field.type == .void) continue;
                    try self.define(field.type);
                    try body.print(self.arena, "{s}{s} {s};\n", .{ indent, try self.cType(field.type), try self.fieldName(c, i) });
                    count += 1;
                }
                // C has no empty structs either.
                if (count == 0) try body.print(self.arena, "{s}char unused;\n", .{indent});
                if (c.kind == .@"union") try body.appendSlice(self.arena, "    } as;\n");
            },
            else => unreachable,
        }
        try self.definitions.print(self.arena, "struct {s} {{\n{s}}};\n", .{ text, body.items });
    }

    fn fieldName(self: *Generator, container: *const typed.Container, index: usize) Error![]const u8 {
        return self.name(container.fields[index].name, @intCast(index));
    }

    // ---- Constants ----

    /// The name of a constant with this value.
    fn static(self: *Generator, t: Type, value: typed.Value) Error![]const u8 {
        const text = try self.format("{s} = {s}", .{ try self.cType(t), try self.initializer(t, value) });
        const entry = try self.constants.getOrPut(self.arena, text);
        if (!entry.found_existing) {
            const constant_name = try self.format("c{d}", .{self.constants.count()});
            entry.value_ptr.* = constant_name;
            try self.statics.print(self.arena, "static const {s} {s} = {s};\n", .{
                try self.cType(t), constant_name, try self.initializer(t, value),
            });
        }
        return entry.value_ptr.*;
    }

    /// The value as C wants it after `=`.
    fn initializer(self: *Generator, t: Type, value: typed.Value) Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        const a = self.arena;
        if (t.backing()) |int| return self.scalar(int, value);
        switch (t) {
            .int, .float, .bool => return self.scalar(t, value),
            .function => return self.name(value.function.name, value.function.id),
            .pointer => |p| {
                if (value == .pointer) return self.format("({s})&{s}", .{ try self.cType(t), try self.static(p.child, value.pointer.*) });
                const global = value.global;
                const target = try self.name(global.name, global.id);
                if (!(try self.pointed.getOrPut(a, global)).found_existing) {
                    try self.declarations.print(a, "static {s} {s};\n", .{ try self.cType(global.type), target });
                }
                return self.format("({s})&{s}", .{ try self.cType(t), target });
            },
            .slice => |p| {
                const slice = value.slice;
                if (slice.len == 0) return "{ 0, 0 }";
                const child = try self.cType(p.child);
                if (slice.array.value == .bytes) {
                    const bytes = slice.array.value.bytes[@intCast(slice.start)..][0..@intCast(slice.len)];
                    return self.format("{{ ({s} *){s}, {d} }}", .{ child, try quoted(a, bytes), slice.len });
                }
                const array = try self.static(slice.array.type, slice.array.value);
                return self.format("{{ ({s} *){s}.items + {d}, {d} }}", .{ child, array, slice.start, slice.len });
            },
            .many_pointer => |p| {
                const slice = value.slice;
                const array = try self.static(slice.array.type, slice.array.value);
                return self.format("({s} *){s}.items + {d}", .{ try self.cType(p.child), array, slice.start });
            },
            .array => |array| {
                if (array.len == 0) return "{ 0 }";
                if (value == .bytes) return self.format("{{ {s} }}", .{try quoted(a, value.bytes)});
                if (value == .repeat) {
                    if (isZero(value)) return "{ 0 }";
                    const item = try self.initializer(array.child, value.repeat.item.*);
                    return self.format("{{ {{ [0 ... {d}] = {s} }} }}", .{ array.len - 1, item });
                }
                try text.appendSlice(a, "{ { ");
                for (value.aggregate) |item| try text.print(a, "{s}, ", .{try self.initializer(array.child, item)});
                try text.appendSlice(a, "} }");
                return text.items;
            },
            .container => |c| switch (c.kind) {
                .@"struct" => {
                    if (c.fields.len == 0) return "{ 0 }";
                    try text.appendSlice(a, "{ ");
                    for (c.fields, value.aggregate, 0..) |field, item, i| {
                        try text.print(a, ".{s} = {s}, ", .{ try self.fieldName(c, i), try self.initializer(field.type, item) });
                    }
                    try text.append(a, '}');
                    return text.items;
                },
                .@"enum" => return self.tag(c, value.variant.index),
                .@"union" => {
                    const index = value.variant.index;
                    const payload = value.variant.payload orelse {
                        return if (t.isNullable()) "0" else self.format("{{ .tag = {s} }}", .{try self.tag(c, index)});
                    };
                    const inner = try self.initializer(c.fields[index].type, payload.*);
                    if (t.isNullable()) return inner;
                    return self.format("{{ .tag = {s}, .as.{s} = {s} }}", .{ try self.tag(c, index), try self.fieldName(c, index), inner });
                },
            },
            else => unreachable,
        }
    }

    /// The value as an expression.
    fn literal(self: *Generator, t: Type, value: typed.Value) Error![]const u8 {
        if (t.backing()) |int| return self.scalar(int, value);
        const text = switch (t) {
            .array => return self.static(t, value),
            .function => return self.initializer(t, value),
            .slice => try self.initializer(t, value),
            .container => |c| if (c.kind == .@"enum") return self.tag(c, value.variant.index) else if (t.isNullable())
                return self.format("(({s}){s})", .{ try self.cType(t), try self.initializer(t, value) })
            else
                try self.initializer(t, value),
            .pointer, .many_pointer => return self.format("({s})", .{try self.initializer(t, value)}),
            else => return self.scalar(t, value),
        };
        return self.format("(({s}){s})", .{ try self.cType(t), text });
    }

    /// The value of a packed struct's field, moved to where it belongs.
    fn moveBits(self: *Generator, t: Type, index: u32, value: []const u8) Error![]const u8 {
        const field = t.container.fields[index];
        const count = field.type.bitCount().?;
        // Without a sign first, since that would fill the rest.
        const bits = if (count == 1) value else try self.format("({s}){s}", .{
            try self.cType(.{ .int = .{ .signed = false, .bits = count } }), value,
        });
        return self.format("(({s}){s} << {d})", .{ try self.cType(t), bits, field.bit });
    }

    /// The number that a variant is stored as.
    fn tag(self: *Generator, container: *const typed.Container, index: u32) Error![]const u8 {
        return self.scalar(.{ .int = container.tag }, .{ .int = container.fields[index].tag_value });
    }

    fn scalar(self: *Generator, t: Type, value: typed.Value) Error![]const u8 {
        switch (value) {
            .bool => |b| return if (b) "true" else "false",
            .int => |int| {
                const info = t.int;
                if (info.bits == 128) {
                    // C has no way to write these down.
                    const bits: u128 = @truncate(@as(u256, @bitCast(int)));
                    return self.format("(({s})RT_U128({d}, {d}))", .{ try self.cType(t), bits >> 64, @as(u64, @truncate(bits)) });
                }
                if (!info.signed) {
                    if (info.bits == 64) return self.format("UINT64_C({d})", .{int});
                    return self.format("(({s}){d}u)", .{ try self.cType(t), int });
                }
                // `-9223372036854775808` is out of range in C before the minus.
                if (int == info.min()) return self.format("INT{d}_MIN", .{info.bits});
                if (info.bits == 32) return if (int < 0) self.format("({d})", .{int}) else self.format("{d}", .{int});
                return self.format("(({s}){d})", .{ try self.cType(t), int });
            },
            .float => |float| {
                const text = if (std.math.isNan(float))
                    "__builtin_nan(\"\")"
                else if (std.math.isInf(float))
                    @as([]const u8, if (float > 0) "__builtin_inf()" else "-__builtin_inf()")
                else
                    try self.format("{e}", .{float});
                return self.format("(({s}){s})", .{ try self.cType(t), text });
            },
            else => unreachable,
        }
    }

    // ---- Places ----

    /// Writes the statements for `node` and returns C that can be assigned to
    /// or pointed to, if `node` is a place at all.
    fn place(self: *Generator, node: *const Node) Error![]const u8 {
        switch (node.kind) {
            .constant => |value| return self.static(node.type, value),
            .local => |local| return self.name(local.name, local.id),
            .global => |global| return self.name(global.name, global.id),
            .field => |f| return self.format("{s}.{s}", .{
                try self.place(f.base), try self.fieldName(f.base.type.container, f.index),
            }),
            .len => |base| return self.format("{s}.len", .{try self.place(base)}),
            .deref => |base| return self.format("(*{s})", .{try self.expr(base)}),
            .index => |i| {
                if (i.base.type == .slice) {
                    const sides = try self.operands(&.{ i.base, i.index });
                    return self.format("(*{s}_at({s}, {s}, {s}))", .{
                        try self.cType(i.base.type), sides[0], sides[1], try self.position(i.index),
                    });
                }
                if (i.base.type == .many_pointer) {
                    const sides = try self.operands(&.{ i.base, i.index });
                    return self.format("({s})[{s}]", .{ sides[0], sides[1] });
                }
                var base = try self.place(i.base);
                if (hasEffects(i.index)) base = try self.subject(i.base);
                return self.format("{s}.items[rt_index({s}, {d}, {s})]", .{
                    base, try self.expr(i.index), i.base.type.array.len, try self.position(i.index),
                });
            },
            else => return self.expr(node),
        }
    }

    /// Something to look at several times, without running `node` again. It
    /// is the original if that has an address, not a copy.
    fn subject(self: *Generator, node: *const Node) Error![]const u8 {
        if (!hasAddress(node)) return self.save(node.type, try self.expr(node));
        const text = try self.place(node);
        if (node.kind == .local or node.kind == .global or node.kind == .constant) return text;
        const saved = try self.temporary();
        try self.line("{s} *{s} = &{s};", .{ try self.cType(node.type), saved, text });
        return self.format("(*{s})", .{saved});
    }

    fn save(self: *Generator, t: Type, value: []const u8) Error![]const u8 {
        const saved = try self.temporary();
        if (t == .noreturn) return "0";
        try self.line("{s} {s} = {s};", .{ try self.cType(t), saved, value });
        return saved;
    }

    // ---- Patterns ----

    /// C that is true if the pattern matches, or null if it always does.
    fn patternTest(self: *Generator, pattern: typed.Pattern, t: Type, path: []const u8) Error!?[]const u8 {
        switch (pattern) {
            .any, .bind => return null,
            .bool => |value| return if (value) path else try self.format("(!{s})", .{path}),
            .range => |range| {
                const first = try self.scalar(t, .{ .int = range.first });
                if (range.first == range.last) return try self.format("({s} == {s})", .{ path, first });
                return try self.format("({0s} >= {1s} && {0s} <= {2s})", .{
                    path, first, try self.scalar(t, .{ .int = range.last }),
                });
            },
            .type => unreachable, // Always known while compiling.
            .variant => |variant| {
                const container = t.container;
                const matches = if (t.isNullable())
                    try self.format("({s} {s} 0)", .{ path, if (variant.index == 0) "!=" else "==" })
                else
                    try self.format("({s}{s} == {s})", .{
                        path, if (container.kind == .@"enum") "" else ".tag", try self.tag(container, variant.index),
                    });
                const payload = variant.payload orelse return matches;
                const inner = try self.patternTest(
                    payload.*,
                    container.fields[variant.index].type,
                    try self.payloadPath(t, variant.index, path),
                ) orelse return matches;
                return try self.format("({s} && {s})", .{ matches, inner });
            },
            .any_of => |patterns| {
                const tests = try self.arena.alloc([]const u8, patterns.len);
                for (patterns, tests) |p, *text| text.* = try self.patternTest(p, t, path) orelse return null;
                return try self.format("({s})", .{try std.mem.join(self.arena, " || ", tests)});
            },
        }
    }

    fn payloadPath(self: *Generator, t: Type, index: u32, path: []const u8) Error![]const u8 {
        if (t.isNullable()) return path;
        return self.format("{s}.as.{s}", .{ path, try self.fieldName(t.container, index) });
    }

    /// Declares the names in a pattern that has matched.
    fn bindNames(self: *Generator, pattern: typed.Pattern, t: Type, path: []const u8) Error!void {
        const bind = pattern.name() orelse return;
        try self.line("{s} {s} = {s}{s};", .{
            try self.cType(bind.local.type),  try self.name(bind.local.name, bind.local.id),
            if (bind.by_pointer) "&" else "", try self.namePath(pattern, t, path),
        });
    }

    /// Where the value of the name in the pattern is, as something that has an address.
    fn namePath(self: *Generator, pattern: typed.Pattern, t: Type, path: []const u8) Error![]const u8 {
        switch (pattern) {
            .bind => return path,
            .variant => |variant| return self.namePath(
                variant.payload.?.*,
                t.container.fields[variant.index].type,
                try self.payloadPath(t, variant.index, path),
            ),
            .any_of => |patterns| {
                // The first part that matches counts.
                var places: std.ArrayList(u8) = .empty;
                for (patterns, 0..) |p, i| {
                    const place_ = try self.namePath(p, t, path);
                    const matches = if (i + 1 < patterns.len) try self.patternTest(p, t, path) else null;
                    const text = matches orelse {
                        try places.print(self.arena, "&{s}", .{place_});
                        break;
                    };
                    try places.print(self.arena, "{s} ? &{s} : ", .{ text, place_ });
                }
                return self.format("(*({s}))", .{places.items});
            },
            .any, .bool, .range, .type => unreachable, // These have no name.
        }
    }

    const Match = struct { pattern: typed.Pattern, type: Type, path: []const u8 };
    const Condition = struct { value: []const u8, match: ?Match };

    /// The condition of an `if` or `while`. If it has a pattern, the names in
    /// it still have to be declared where they are used.
    fn condition(self: *Generator, node: *const Node) Error!Condition {
        if (node.kind != .matches) return .{ .value = try self.expr(node), .match = null };
        const matches = node.kind.matches;
        const t = matches.operand.type;
        const path = try self.subject(matches.operand);
        return .{
            .value = try self.patternTest(matches.pattern.*, t, path) orelse "true",
            .match = .{ .pattern = matches.pattern.*, .type = t, .path = path },
        };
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
        const t = if (node.type == .type) unreachable else try self.cType(node.type);
        switch (node.kind) {
            .constant => |value| return self.literal(node.type, value),
            .local, .global, .field, .len, .index, .deref => return self.place(node),
            .address => |operand| {
                if (hasAddress(operand)) return self.format("(&{s})", .{try self.place(operand)});
                const value = try self.expr(operand);
                const saved = try self.temporary();
                try self.hoisted.print(self.arena, "\n    {s} {s};", .{ try self.cType(operand.type), saved });
                try self.line("{s} = {s};", .{ saved, value });
                return self.format("(&{s})", .{saved});
            },
            .to_const => |operand| return self.expr(operand),
            .ptr => |base| return self.format("{s}.ptr", .{try self.place(base)}),
            .ptr_cast => |c| {
                const value = try self.expr(c.operand);
                if (c.alignment == 1) return self.format("(({s}){s})", .{ t, value });
                return self.format("(({s})rt_aligned({s}, {d}, {s}))", .{ t, value, c.alignment, try self.position(node) });
            },
            .panic => |operand| {
                try self.line("rt_panic_text({s}, {s});", .{
                    try self.spread(operand.type, try self.expr(operand)), try self.position(node),
                });
                return "";
            },
            .array_to_slice => |operand| return self.format("(({s}){{ {s}->items, {d} }})", .{
                t, try self.expr(operand), operand.type.pointer.child.array.len,
            }),
            .slice => |slice| {
                const at = try self.position(node);
                if (slice.base.type == .many_pointer) {
                    const sides = try self.operands(&.{ slice.base, slice.start, slice.end.? });
                    return self.format("{s}_many({s}, {s}, {s}, {s})", .{ t, sides[0], sides[1], sides[2], at });
                }
                if (slice.end) |end| {
                    const sides = try self.operands(&.{ slice.base, slice.start, end });
                    return self.format("{s}_part({s}, {s}, {s}, {s})", .{ t, sides[0], sides[1], sides[2], at });
                }
                const sides = try self.operands(&.{ slice.base, slice.start });
                return self.format("{s}_from({s}, {s}, {s})", .{ t, sides[0], sides[1], at });
            },
            .aggregate => |elements| {
                if (node.type.backing() != null) {
                    const nodes = try self.arena.alloc(*Node, elements.len);
                    for (elements, nodes) |element, *n| n.* = element.value;
                    var text: std.ArrayList(u8) = .empty;
                    for (elements, try self.operands(nodes)) |element, value| {
                        const moved = try self.moveBits(node.type, element.index, value);
                        try text.print(self.arena, "{s}{s}", .{ if (text.items.len > 0) " | " else "", moved });
                    }
                    return self.format("(({s})({s}))", .{ t, text.items });
                }
                if (elements.len == 0) return self.format("(({s}){{ 0 }})", .{t});
                const nodes = try self.arena.alloc(*Node, elements.len);
                for (elements, nodes) |element, *n| n.* = element.value;
                const values = try self.operands(nodes);
                const is_array = node.type == .array;
                var text: std.ArrayList(u8) = .empty;
                try text.print(self.arena, "(({s}){{ {s}", .{ t, if (is_array) "{ " else "" });
                for (elements, values) |element, value| {
                    if (is_array) {
                        try text.print(self.arena, "[{d}] = {s}, ", .{ element.index, value });
                    } else {
                        try text.print(self.arena, ".{s} = {s}, ", .{ try self.fieldName(node.type.container, element.index), value });
                    }
                }
                try text.appendSlice(self.arena, if (is_array) "} })" else "})");
                return text.items;
            },
            .variant => |variant| {
                const value = try self.expr(variant.payload.?);
                if (node.type.isNullable()) return value;
                const container = node.type.container;
                return self.format("(({s}){{ .tag = {s}, .as.{s} = {s} }})", .{
                    t, try self.tag(container, variant.index), try self.fieldName(container, variant.index), value,
                });
            },
            .splat => |operand| {
                const value = try self.save(operand.type, try self.expr(operand));
                const saved = try self.temporary();
                try self.line("{s} {s};", .{ t, saved });
                try self.line("for (uint64_t i = 0; i < {d}; i++) {s}.items[i] = {s};", .{ node.type.array.len, saved, value });
                return saved;
            },
            .matches => unreachable, // Only used as a condition.
            .concat, .compile_error, .box, .make_type => unreachable, // Only while compiling.
            .switch_ => |switch_| return self.switchExpr(node, switch_),
            .widen => |operand| return self.format("(({s}){s})", .{ t, try self.expr(operand) }),
            .bits => |b| {
                const field = b.base.type.container.fields[b.index];
                const moved = try self.format("({s} >> {d})", .{ try self.expr(b.base), field.bit });
                switch (field.type) {
                    .bool => return self.format("((bool)({s} & 1))", .{moved}),
                    .container => |c| if (c.kind == .@"enum") {
                        const number = try self.format("({s}){s}", .{ t, moved });
                        return self.enumFrom(field.type, c.tag, number, try self.position(node));
                    },
                    else => {},
                }
                return self.format("(({s}){s})", .{ t, moved });
            },
            // The value is always known or a variable, so the order makes no difference.
            .with_bits => |b| {
                const int = node.type.backing().?;
                const rest = fold.wrap(int.int, ~fold.fieldMask(node.type.container.fields[b.index]));
                return self.format("(({s})(({s} & {s}) | {s}))", .{
                    t,                                                             try self.expr(b.base), try self.scalar(int, .{ .int = rest }),
                    try self.moveBits(node.type, b.index, try self.expr(b.value)),
                });
            },
            .bit_cast => |operand| {
                var value = try self.expr(operand);
                if (operand.type == .float) value = try self.format("rt_bits_{f}({s})", .{ operand.type, value });
                if (node.type == .float) return self.format("rt_{f}_from_bits({s})", .{ node.type, value });
                return self.format("(({s}){s})", .{ t, value });
            },
            .truncate => |operand| return self.format("(({s}){s})", .{ t, try self.expr(operand) }),
            // `.some` is 0 and `.none` is 1.
            .tag => |operand| return if (operand.type.isNullable())
                self.format("(({s})({s} == 0))", .{ t, try self.expr(operand) })
            else
                self.format("{s}.tag", .{try self.expr(operand)}),
            .cast => |operand| {
                const value = try self.expr(operand);
                if (node.type == .float) return self.format("(({s}){s})", .{ t, value });
                if (node.type.enumContainer() != null) {
                    return self.enumFrom(node.type, operand.type.int, value, try self.position(node));
                }
                const from = switch (operand.type) {
                    .float => "float",
                    .int => |int| if (int.signed) "signed" else "unsigned",
                    .container => |c| if (c.tag.signed) "signed" else "unsigned",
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
                if (node.type != .void and node.type != .noreturn) {
                    if (call.function.extern_name == null) return text;
                    return self.checkedEnums(node.type, text, try self.position(node));
                }
                return self.callStatement(node.type, text);
            },
            .call_value => |call| {
                const nodes = try self.arena.alloc(*Node, call.args.len + 1);
                nodes[0] = call.callee;
                @memcpy(nodes[1..], call.args);
                const values = try self.operands(nodes);
                const text = try self.format("{s}({s})", .{ values[0], try std.mem.join(self.arena, ", ", values[1..]) });
                // It could be a function in C.
                if (node.type != .void and node.type != .noreturn) return self.checkedEnums(node.type, text, try self.position(node));
                return self.callStatement(node.type, text);
            },
            .print, .unexpected => |call| return self.expr(call),
            .if_ => |if_| {
                const test_ = try self.condition(if_.condition);
                self.depth += 1;
                const then = try self.captureAfter(test_.match, if_.then);
                const else_: ?Captured = if (if_.else_) |e| try self.capture(e) else null;
                self.depth -= 1;
                const has_value = node.type != .void and node.type != .noreturn;
                if (has_value and then.statements.len == 0 and else_.?.statements.len == 0) {
                    return self.format("({s} ? {s} : {s})", .{ test_.value, then.value, else_.?.value });
                }
                const result = if (has_value) try self.temporary() else "";
                if (has_value) try self.line("{s} {s};", .{ t, result });
                try self.line("if ({s}) {{", .{test_.value});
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
        const t = try self.cType(node.type);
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
                try self.line("{s} {s} = {s};", .{ try self.cType(node.type), saved, value.* });
                value.* = saved;
                break;
            }
        }
        return values;
    }

    const Captured = struct { statements: []const u8, value: []const u8 };

    /// Like `expr`, but keeps the statements apart so they can go in braces.
    fn capture(self: *Generator, node: *const Node) Error!Captured {
        return self.captureAfter(null, node);
    }

    /// Declares the names of a match first.
    fn captureAfter(self: *Generator, match: ?Match, node: *const Node) Error!Captured {
        const saved = self.out;
        self.out = .empty;
        if (match) |m| try self.bindNames(m.pattern, m.type, m.path);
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
        const first_defer = self.defers.items.len;
        defer self.defers.shrinkRetainingCapacity(first_defer);
        if (!block.has_break) {
            for (block.statements) |s| try self.statement(s);
            var text: []const u8 = "";
            if (block.value) |value| text = try self.expr(value);
            if (!has_value) text = "";
            if (node.type != .noreturn and self.defers.items.len > first_defer) {
                // The value is from before any `defer` changes something.
                if (has_value) text = try self.save(node.type, text);
                try self.runDefers(first_defer, null);
            }
            return text;
        }
        try self.outer_defers.put(self.arena, block.id, first_defer);
        const result = if (has_value) try self.temporary() else "";
        if (has_value) try self.line("{s} {s};", .{ try self.cType(node.type), result });
        try self.results.put(self.arena, block.id, result);
        for (block.statements) |s| try self.statement(s);
        if (block.value) |value| {
            const text = try self.expr(value);
            if (has_value and value.type != .noreturn) try self.line("{s} = {s};", .{ result, text });
        }
        try self.runDefers(first_defer, null);
        try self.line("{s}:;", .{try self.label("end", block.id)});
        return result;
    }

    const Returned = struct { type: Type, path: []const u8 };

    /// Writes the code of every `defer` from `first` on, the last one first.
    /// `returned` is what the function returns, if that is why.
    fn runDefers(self: *Generator, first: usize, returned: ?Returned) Error!void {
        const copy = self.copy;
        defer self.copy = copy;
        var i = self.defers.items.len;
        while (i > first) {
            i -= 1;
            const deferred = self.defers.items[i];
            self.copy = self.next_copy;
            self.next_copy += 1;

            var match: ?Match = null;
            var matches: ?[]const u8 = null;
            if (deferred.pattern) |pattern| {
                const value = returned orelse continue;
                match = .{ .pattern = pattern, .type = value.type, .path = value.path };
                matches = try self.patternTest(pattern, value.type, value.path);
            }
            if (matches) |text| try self.line("if ({s}) {{", .{text}) else try self.line("{{", .{});
            self.depth += 1;
            const body = try self.captureAfter(match, deferred.body);
            self.depth -= 1;
            try self.out.appendSlice(self.arena, body.statements);
            try self.line("}}", .{});
        }
    }

    fn switchExpr(self: *Generator, node: *const Node, switch_: *typed.Switch) Error![]const u8 {
        const t = switch_.operand.type;
        const has_value = node.type != .void and node.type != .noreturn;
        var path: []const u8 = undefined;
        if (switch_.has_continue) {
            // A `continue` changes this and jumps back.
            path = try self.format("s{d}", .{switch_.id});
            try self.line("{s} {s} = {s};", .{ try self.cType(t), path, try self.expr(switch_.operand) });
        } else path = try self.subject(switch_.operand);

        const result = if (has_value) try self.temporary() else "";
        if (has_value) try self.line("{s} {s};", .{ try self.cType(node.type), result });
        if (switch_.has_break) try self.results.put(self.arena, switch_.id, result);
        if (switch_.has_continue) try self.line("{s}:;", .{try self.label("top", switch_.id)});
        try self.outer_defers.put(self.arena, switch_.id, self.defers.items.len);

        for (switch_.arms, 0..) |arm, i| {
            const matches = try self.patternTest(arm.pattern, t, path);
            const otherwise = if (i == 0) "" else "} else ";
            if (matches) |text| try self.line("{s}if ({s}) {{", .{ otherwise, text }) else try self.line("{s}{{", .{otherwise});
            self.depth += 1;
            const captured = try self.captureAfter(.{ .pattern = arm.pattern, .type = t, .path = path }, arm.body);
            self.depth -= 1;
            try self.branch(captured, arm.body, result);
            // The checker made sure that nothing comes after this one.
            if (matches == null) break;
        } else if (switch_.arms.len > 0) try self.line("}} else {{ __builtin_unreachable();", .{});
        if (switch_.arms.len > 0) try self.line("}}", .{});
        if (switch_.has_break) try self.line("{s}:;", .{try self.label("end", switch_.id)});
        return result;
    }

    fn loopStatement(self: *Generator, loop: *typed.Loop) Error!void {
        const outer = self.loop;
        self.loop = loop;
        defer self.loop = outer;
        try self.outer_defers.put(self.arena, loop.id, self.defers.items.len);

        switch (loop.kind) {
            .while_ => |source| {
                self.depth += 1;
                const saved = self.out;
                self.out = .empty;
                const test_ = try self.condition(source);
                const statements = self.out.items;
                self.out = saved;
                const body = try self.captureAfter(test_.match, loop.body);
                self.depth -= 1;

                if (statements.len == 0) {
                    try self.line("while ({s}) {{", .{test_.value});
                } else {
                    // The statements have to run again before each check.
                    try self.line("while (true) {{", .{});
                    try self.out.appendSlice(self.arena, statements);
                    self.depth += 1;
                    try self.line("if (!({s})) break;", .{test_.value});
                    self.depth -= 1;
                }
                try self.out.appendSlice(self.arena, body.statements);
            },
            .for_ => |inputs| try self.forStatement(loop, inputs),
        }
        if (self.continue_labels.contains(loop)) try self.line("{s}:;", .{try self.label("next", loop.id)});
        try self.line("}}", .{});
        if (self.break_labels.contains(loop)) try self.line("{s}:;", .{try self.label("end", loop.id)});
    }

    fn forStatement(self: *Generator, loop: *typed.Loop, inputs: []const typed.Loop.Input) Error!void {
        const starts = try self.arena.alloc([]const u8, inputs.len);
        const at = try self.position(loop.body);
        var length: ?[]const u8 = null;
        for (inputs, starts) |input, *start| {
            var this_length: []const u8 = undefined;
            switch (input.kind) {
                .items => |items| {
                    start.* = try self.save(items.slice.type, try self.expr(items.slice));
                    this_length = try self.format("{s}.len", .{start.*});
                },
                .range => |range| {
                    start.* = try self.save(range.start.type, try self.expr(range.start));
                    const end_node = range.end orelse continue;
                    const end = try self.save(end_node.type, try self.expr(end_node));
                    const is_wide = range.start.type.int.bits == 128;
                    const unsigned = if (is_wide) "rt_u128" else "uint64_t";
                    this_length = try self.format("rt_range_length{s}({s} <= {s}, ({s}){s} - ({s}){s}, {s})", .{
                        if (is_wide) "_128" else "",    start.*, end, unsigned, end, unsigned, start.*,
                        try self.position(range.start),
                    });
                },
            }
            if (length) |first| {
                try self.line("if ({s} != {s}) rt_panic(\"the inputs of this loop have different lengths\", {s});", .{ first, this_length, at });
            } else length = try self.save(Type.usize_, this_length);
        }
        try self.line("for (uint64_t i{0d} = 0; i{0d} < {1s}; i{0d}++) {{", .{ loop.id, length.? });
        self.depth += 1;
        for (inputs, starts) |input, start| {
            const t = try self.cType(input.local.type);
            const local = try self.name(input.local.name, input.local.id);
            switch (input.kind) {
                .items => |items| try self.line("{s} {s} = {s}{s}.ptr[i{d}];", .{
                    t, local, if (items.by_pointer) "&" else "", start, loop.id,
                }),
                .range => try self.line("{s} {s} = ({s})({s} + i{d});", .{ t, local, t, start, loop.id }),
            }
        }
        const body = try self.capture(loop.body);
        self.depth -= 1;
        try self.out.appendSlice(self.arena, body.statements);
    }

    /// The pointer and length of a slice, as two arguments.
    fn spread(self: *Generator, t: Type, value: []const u8) Error![]const u8 {
        const saved = try self.save(t, value);
        return self.format("{0s}.ptr, {0s}.len", .{saved});
    }

    /// The variant of an enum with the number `value`. Stops if there is none.
    fn enumFrom(self: *Generator, t: Type, stored: Type.Int, value: []const u8, at: []const u8) Error![]const u8 {
        const container = t.container;
        const from: Type = .{ .int = .{ .bits = @max(stored.bits, 64), .signed = stored.signed } };
        const text = try self.format("{s}_from_{f}", .{ try self.name(container.name, container.id), from });
        const call = try self.format("{s}({s}, {s})", .{ text, value, at });
        if ((try self.enum_checks.getOrPut(self.arena, text)).found_existing) return call;
        const c_type = try self.cType(t);
        try self.helpers.print(self.arena, "static {s} {s}({s} value, rt_at at) {{\n    switch (value) {{\n", .{
            c_type, text, try self.cType(from),
        });
        for (container.fields) |field| {
            if (!from.int.fits(field.tag_value)) continue;
            try self.helpers.print(self.arena, "    case {s}: return ({s})value;\n", .{
                try self.scalar(from, .{ .int = field.tag_value }), c_type,
            });
        }
        const message = try self.format("no variant of {f} has this number", .{t});
        try self.helpers.print(self.arena, "    default: rt_panic({s}, at);\n    }}\n}}\n", .{try quoted(self.arena, message)});
        return call;
    }

    /// `value`, which can come from C, after checking the enums in it.
    fn checkedEnums(self: *Generator, t: Type, value: []const u8, at: []const u8) Error![]const u8 {
        if (!hasEnum(t)) return value;
        const container = t.container;
        if (container.kind == .@"enum") return self.enumFrom(t, container.tag, value, at);
        const text = try self.format("{s}_checked", .{try self.name(container.name, container.id)});
        const call = try self.format("{s}({s}, {s})", .{ text, value, at });
        if ((try self.enum_checks.getOrPut(self.arena, text)).found_existing) return call;
        var body: std.ArrayList(u8) = .empty;
        try self.checkFields(&body, t, "value", 0);
        try self.helpers.print(self.arena, "static {0s} {1s}({0s} value, rt_at at) {{\n{2s}    return value;\n}}\n", .{
            try self.cType(t), text, body.items,
        });
        return call;
    }

    fn checkFields(self: *Generator, body: *std.ArrayList(u8), t: Type, path: []const u8, depth: usize) Error!void {
        if (!hasEnum(t)) return;
        switch (t) {
            .array => |a| {
                try body.print(self.arena, "    for (uint64_t i{0d} = 0; i{0d} < {1d}; i{0d}++) {{\n", .{ depth, a.len });
                try self.checkFields(body, a.child, try self.format("{s}.items[i{d}]", .{ path, depth }), depth + 1);
                try body.appendSlice(self.arena, "    }\n");
            },
            .container => |c| if (c.kind == .@"enum") {
                try body.print(self.arena, "    {s};\n", .{try self.enumFrom(t, c.tag, path, "at")});
            } else for (c.fields, 0..) |field, i| {
                try self.checkFields(body, field.type, try self.format("{s}.{s}", .{ path, try self.fieldName(c, i) }), depth);
            },
            else => unreachable,
        }
    }

    /// A C function that returns the name of a variant.
    fn enumNames(self: *Generator, container: *const typed.Container) Error![]const u8 {
        const text = try self.format("{s}_text", .{try self.name(container.name, container.id)});
        if ((try self.enum_names.getOrPut(self.arena, container)).found_existing) return text;
        try self.helpers.print(self.arena, "static const char *{s}({s} value) {{\n    switch (value) {{\n", .{
            text, try self.cType(.{ .container = @constCast(container) }),
        });
        for (container.fields, 0..) |field, i| {
            try self.helpers.print(self.arena, "    case {s}: return {s};\n", .{
                try self.tag(container, @intCast(i)), try quoted(self.arena, try self.format(".{s}", .{field.name})),
            });
        }
        try self.helpers.appendSlice(self.arena, "    }\n    __builtin_unreachable();\n}\n");
        return text;
    }

    // ---- Statements ----

    fn statement(self: *Generator, s: typed.Statement) Error!void {
        switch (s) {
            .declare => |d| {
                const value = try self.expr(d.value);
                try self.line("{s} {s} = {s};", .{ try self.cType(d.local.type), try self.name(d.local.name, d.local.id), value });
            },
            .unwrap => |u| {
                const t = u.operand.type;
                const path = try self.subject(u.operand);
                const matches = (try self.patternTest(u.pattern, t, path)).?;
                try self.line("if (!{s}) {{", .{matches});
                self.depth += 1;
                const else_ = try self.captureAfter(.{ .pattern = u.else_pattern, .type = t, .path = path }, u.else_);
                self.depth -= 1;
                try self.out.appendSlice(self.arena, else_.statements);
                try self.line("}}", .{});
                try self.bindNames(u.pattern, t, path);
            },
            .defer_ => |d| try self.defers.append(self.arena, d),
            .assign => |a| {
                // The target is worked out first, like the left side of any
                // other operator.
                const simple = a.target.kind == .local or a.target.kind == .global;
                const target = if (!simple and hasEffects(a.value)) try self.subject(a.target) else try self.place(a.target);
                const value = try self.expr(a.value);
                try self.line("{s} = {s};", .{ target, value });
            },
            .expression => |node| {
                const value = try self.expr(node);
                if (value.len > 0 and node.type != .noreturn) try self.line("(void){s};", .{value});
            },
            .return_ => |node| {
                const n = node orelse {
                    try self.runDefers(0, null);
                    return self.line("return;", .{});
                };
                var value = try self.expr(n);
                if (n.type == .noreturn) return;
                if (self.defers.items.len > 0) {
                    value = try self.save(n.type, value);
                    try self.runDefers(0, .{ .type = n.type, .path = value });
                }
                try self.line("return {s};", .{value});
            },
            .break_ => |b| switch (b.target) {
                .loop => |loop| {
                    try self.runDefers(self.outer_defers.get(loop.id).?, null);
                    if (loop == self.loop) return self.line("break;", .{});
                    try self.break_labels.put(self.arena, loop, {});
                    try self.line("goto {s};", .{try self.label("end", loop.id)});
                },
                .block => |block| try self.breakWith(block.id, b.value),
                .switch_ => |switch_| try self.breakWith(switch_.id, b.value),
            },
            .continue_ => |c| switch (c.target) {
                .loop => |loop| {
                    try self.runDefers(self.outer_defers.get(loop.id).?, null);
                    if (loop == self.loop) return self.line("continue;", .{});
                    try self.continue_labels.put(self.arena, loop, {});
                    try self.line("goto {s};", .{try self.label("next", loop.id)});
                },
                .switch_ => |switch_| {
                    const value = try self.expr(c.value.?);
                    if (c.value.?.type == .noreturn) return;
                    try self.line("s{d} = {s};", .{ switch_.id, value });
                    try self.runDefers(self.outer_defers.get(switch_.id).?, null);
                    try self.line("goto {s};", .{try self.label("top", switch_.id)});
                },
                .block => unreachable,
            },
        }
    }

    fn breakWith(self: *Generator, id: u32, value: ?*const Node) Error!void {
        if (value) |node| {
            const text = try self.expr(node);
            if (node.type == .noreturn) return;
            const result = self.results.get(id).?;
            if (result.len > 0) try self.line("{s} = {s};", .{ result, text });
        }
        try self.runDefers(self.outer_defers.get(id).?, null);
        try self.line("goto {s};", .{try self.label("end", id)});
    }
};

/// Whether this is somewhere in memory. Part of a value that a function just
/// returned is not.
fn hasAddress(node: *const Node) bool {
    return switch (node.kind) {
        .constant, .local, .global, .deref => true,
        .field => |f| hasAddress(f.base),
        .len => |base| hasAddress(base),
        .index => |i| i.base.type != .array or hasAddress(i.base),
        else => false,
    };
}

/// Whether C's `{ 0 }` makes this value. False if in doubt.
fn isZero(value: typed.Value) bool {
    return switch (value) {
        .int => |int| int == 0,
        .float => |float| @as(u64, @bitCast(float)) == 0,
        .bool => |b| !b,
        .repeat => |r| r.count == 0 or isZero(r.item.*),
        .aggregate => |items| for (items) |item| {
            if (!isZero(item)) break false;
        } else true,
        else => false,
    };
}

/// Whether there is an enum in a value of this type. Unions don't count, since
/// C has no way to make one.
fn hasEnum(t: Type) bool {
    return switch (t) {
        .array => |a| hasEnum(a.child),
        .container => |c| switch (c.kind) {
            .@"enum" => true,
            // Those in a packed one are checked when they are read.
            .@"struct" => if (c.backing != null) false else for (c.fields) |field| {
                if (hasEnum(field.type)) break true;
            } else false,
            .@"union" => false,
        },
        else => false,
    };
}

/// Whether evaluating this can change a variable, print, or jump elsewhere.
fn hasEffects(node: *const Node) bool {
    return switch (node.kind) {
        .constant, .local, .global => false,
        .widen, .cast, .truncate, .bit_cast, .tag, .negate, .not, .bit_not, .splat => |operand| hasEffects(operand),
        .arithmetic, .compare, .logical => |binary| hasEffects(binary.left) or hasEffects(binary.right),
        .if_ => |if_| hasEffects(if_.condition) or hasEffects(if_.then) or
            (if_.else_ != null and hasEffects(if_.else_.?)),
        .field => |f| hasEffects(f.base),
        .bits => |b| hasEffects(b.base),
        .with_bits => |b| hasEffects(b.base) or hasEffects(b.value),
        .len, .ptr, .deref, .address, .to_const, .array_to_slice => |operand| hasEffects(operand),
        .index => |i| hasEffects(i.base) or hasEffects(i.index),
        .slice => |s| hasEffects(s.base) or hasEffects(s.start) or (s.end != null and hasEffects(s.end.?)),
        .aggregate => |elements| for (elements) |element| {
            if (hasEffects(element.value)) break true;
        } else false,
        .variant => |v| v.payload != null and hasEffects(v.payload.?),
        .matches => |m| hasEffects(m.operand),
        .ptr_cast => |c| hasEffects(c.operand),
        .call, .call_value, .print, .unexpected, .panic, .block, .loop, .switch_ => true,
        .concat, .compile_error, .box, .make_type => unreachable,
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
