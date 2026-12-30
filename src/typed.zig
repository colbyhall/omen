//! The program after checking: every name resolved, every node with a type, and
//! every conversion spelled out. This is what C is generated from.

const std = @import("std");
const ast = @import("ast.zig");
const Token = @import("tokenizer.zig").Token;

/// Has room for every `i128` and `u128`, and for what most operators make of them.
pub const Whole = i256;
/// The largest number without a type, either way.
pub const max_whole = std.math.maxInt(u128);

/// Two equal types are always the same value: pointers, slices, arrays and
/// optionals are created once each, by the checker.
pub const Type = union(enum) {
    int: Int,
    /// 32 or 64 bits.
    float: u16,
    bool,
    void,
    /// The type of an expression that never finishes, such as a block that
    /// returns.
    noreturn,
    /// Number literals, until they are used as some other type.
    comptime_int,
    comptime_float,
    type,
    /// `anytype`: a value together with its type. Only while compiling. Once the
    /// value is known, using it gives the value itself.
    any,
    /// A function with `comptime` or `anytype` parameters. Each call picks a
    /// version of it, so there is nothing to point to.
    generic_function,

    /// `fn(A, B) C`. Stored as a pointer to the code.
    function: *const Signature,
    pointer: *const Pointer,
    slice: *const Pointer,
    /// `[*]T`: like a slice, but without a length.
    many_pointer: *const Pointer,
    array: *const Array,
    container: *Container,

    pub const Signature = struct { params: []const Type, return_type: Type };
    pub const Pointer = struct { is_const: bool, child: Type };
    pub const Array = struct { len: u64, child: Type };

    pub const Int = struct {
        signed: bool,
        bits: u16,
        /// `usize` and `isize`. Only 64-bit targets are supported.
        is_size: bool = false,

        pub fn min(int: Int) Whole {
            return if (int.signed) -(@as(Whole, 1) << @intCast(int.bits - 1)) else 0;
        }

        pub fn max(int: Int) Whole {
            return (@as(Whole, 1) << @intCast(int.bits - @intFromBool(int.signed))) - 1;
        }

        pub fn fits(int: Int, value: Whole) bool {
            return value >= int.min() and value <= int.max();
        }
    };

    pub const usize_: Type = .{ .int = .{ .signed = false, .bits = 64, .is_size = true } };
    pub const byte: Type = .{ .int = .{ .signed = false, .bits = 8 } };

    pub fn eql(a: Type, b: Type) bool {
        return std.meta.eql(a, b);
    }

    pub fn enumContainer(t: Type) ?*Container {
        return if (t == .container and t.container.kind == .@"enum") t.container else null;
    }

    /// The integer that a packed struct is stored as.
    pub fn backing(t: Type) ?Type {
        return if (t == .container and t.container.backing != null) .{ .int = t.container.backing.? } else null;
    }

    /// Null for types that can't be in a packed struct.
    pub fn bitCount(t: Type) ?u16 {
        return switch (t) {
            .bool => 1,
            .int => |int| int.bits,
            .container => |c| if (c.kind == .@"enum") c.tag.bits else if (c.backing) |int| int.bits else null,
            else => null,
        };
    }

    pub fn isNumber(t: Type) bool {
        return switch (t) {
            .int, .float, .comptime_int, .comptime_float => true,
            else => false,
        };
    }

    /// Of a number that has no other type yet.
    pub fn isLiteral(t: Type) bool {
        return t == .comptime_int or t == .comptime_float;
    }

    /// The enum or union, if this is one.
    pub fn variants(t: Type) ?*Container {
        return if (t == .container and t.container.kind != .@"struct") t.container else null;
    }

    /// An option of a pointer or a function is stored as a pointer that can be null.
    pub fn isNullable(t: Type) bool {
        const child = (t.variants() orelse return false).optional_child orelse return false;
        return child == .pointer or child == .many_pointer or child == .function;
    }

    pub fn named(name: []const u8) ?Type {
        const names = std.StaticStringMap(Type).initComptime(.{
            .{ "i8", Type{ .int = .{ .signed = true, .bits = 8 } } },
            .{ "i16", Type{ .int = .{ .signed = true, .bits = 16 } } },
            .{ "i32", Type{ .int = .{ .signed = true, .bits = 32 } } },
            .{ "i64", Type{ .int = .{ .signed = true, .bits = 64 } } },
            .{ "i128", Type{ .int = .{ .signed = true, .bits = 128 } } },
            .{ "isize", Type{ .int = .{ .signed = true, .bits = 64, .is_size = true } } },
            .{ "u8", byte },
            .{ "u16", Type{ .int = .{ .signed = false, .bits = 16 } } },
            .{ "u32", Type{ .int = .{ .signed = false, .bits = 32 } } },
            .{ "u64", Type{ .int = .{ .signed = false, .bits = 64 } } },
            .{ "u128", Type{ .int = .{ .signed = false, .bits = 128 } } },
            .{ "usize", usize_ },
            .{ "f32", Type{ .float = 32 } },
            .{ "f64", Type{ .float = 64 } },
            .{ "bool", Type.bool },
            .{ "void", Type.void },
            .{ "noreturn", Type.noreturn },
            .{ "type", Type.type },
            .{ "anytype", Type.any },
        });
        return names.get(name);
    }

    /// As a part of another type, where "a type" would read badly.
    fn inner(t: Type) Inner {
        return .{ .type = t };
    }

    const Inner = struct {
        type: Type,

        pub fn format(self: Inner, w: *std.Io.Writer) std.Io.Writer.Error!void {
            if (self.type == .type) try w.writeAll("type") else try self.type.format(w);
        }
    };

    pub fn format(t: Type, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (t) {
            .int => |int| {
                try w.writeByte(if (int.signed) 'i' else 'u');
                if (int.is_size) try w.writeAll("size") else try w.print("{d}", .{int.bits});
            },
            .float => |bits| try w.print("f{d}", .{bits}),
            .comptime_int => try w.writeAll("a whole number"),
            .comptime_float => try w.writeAll("a decimal number"),
            .generic_function => try w.writeAll("a generic function"),
            .function => |f| {
                try w.writeAll("fn(");
                for (f.params, 0..) |param, i| try w.print("{s}{f}", .{ if (i > 0) ", " else "", param.inner() });
                try w.print(") {f}", .{f.return_type.inner()});
            },
            .type => try w.writeAll("a type"),
            .any => try w.writeAll("anytype"),
            .bool, .void, .noreturn => try w.writeAll(@tagName(t)),
            .pointer => |p| try w.print("*{s}{f}", .{ if (p.is_const) "const " else "", p.child.inner() }),
            .slice => |p| try w.print("[]{s}{f}", .{ if (p.is_const) "const " else "", p.child.inner() }),
            .many_pointer => |p| try w.print("[*]{s}{f}", .{ if (p.is_const) "const " else "", p.child.inner() }),
            .array => |a| try w.print("[{d}]{f}", .{ a.len, a.child.inner() }),
            .container => |c| if (c.optional_child) |child| try w.print("?{f}", .{child.inner()}) else try w.writeAll(c.name),
        }
    }
};

/// A struct, an enum or a union.
pub const ContainerKind = enum { @"struct", @"enum", @"union" };

pub const Container = struct {
    id: u32,
    name: []const u8,
    kind: ContainerKind,
    /// Worked out when first needed, since types can refer to each other.
    fields: []const Field = &.{},
    /// How the variant of an enum or union is stored.
    tag: Type.Int = Type.byte.int,
    /// For a `packed struct`: the integer that it is stored as. Its known values
    /// are `.int`.
    backing: ?Type.Int = null,
    /// For `?T`: the `T`. It is a union of `some: T` and `none`, in that order.
    optional_child: ?Type = null,
    /// For a union: `std.Tag` of it, once it has been needed.
    tag_enum: ?Type = null,
    /// For `.{ 1, 2 }` without a type. The fields are called `0`, `1` and so on.
    is_tuple: bool = false,

    pub const Field = struct {
        name: []const u8,
        /// `void` for a variant with no payload.
        type: Type,
        default: ?Value = null,
        /// The number that stands for a variant.
        tag_value: Whole = 0,
        /// The lowest bit of a packed struct's field.
        bit: u16 = 0,
    };

    pub fn find(container: *const Container, name: []const u8) ?u32 {
        for (container.fields, 0..) |field, i| {
            if (std.mem.eql(u8, field.name, name)) return @intCast(i);
        }
        return null;
    }
};

pub const Float = struct {
    value: f64,
    /// The closest `f32`. For a literal that is the closest one to what it says, which
    /// rounding `value` once more could miss.
    narrow: f32,

    pub fn of(value: f64) Float {
        return .{ .value = value, .narrow = @floatCast(value) };
    }

    pub fn negate(self: Float) Float {
        return .{ .value = -self.value, .narrow = -self.narrow };
    }

    /// As a value of type `t`.
    pub fn round(self: Float, t: Type) Float {
        if (t != .float) return self;
        return .of(if (t.float == 32) self.narrow else self.value);
    }

    pub fn isFinite(self: Float) bool {
        return std.math.isFinite(self.value);
    }
};

pub const Value = union(enum) {
    int: Whole,
    float: Float,
    bool: bool,
    void,
    type: Type,
    any: *const Constant,
    function: *Function,
    /// The fields of a struct or the items of an array.
    aggregate: []Value,
    /// An array of `u8`, from a string.
    bytes: []const u8,
    /// An array with the same item everywhere, from `@splat`.
    repeat: struct { item: *Value, count: u64 },
    variant: struct { index: u32, payload: ?*Value = null },
    pointer: *Value,
    /// The address of a `var` outside any function. What it holds isn't known.
    global: *Global,
    /// The first `len` items after `start` of a constant array. For a `[*]T`,
    /// `len` means nothing.
    slice: struct { array: *const Constant, start: u64, len: u64 },

    pub fn len(value: Value) usize {
        return switch (value) {
            .aggregate => |values| values.len,
            .bytes => |bytes| bytes.len,
            .repeat => |r| @intCast(r.count),
            else => unreachable,
        };
    }

    pub fn isArray(value: Value) bool {
        return value == .aggregate or value == .bytes or value == .repeat;
    }

    pub fn item(value: Value, index: usize) Value {
        return switch (value) {
            .aggregate => |values| values[index],
            .bytes => |bytes| .{ .int = bytes[index] },
            .repeat => |r| r.item.*,
            else => unreachable,
        };
    }
};

/// A known array that a slice is part of, or what an `anytype` holds.
pub const Constant = struct { type: Type, value: Value };

pub const Program = struct {
    globals: []const *Global,
    functions: []const *Function,
    /// Null if this only runs tests.
    main: ?*Function,
    tests: []const Test,
    /// Only for tests.
    testing: ?Testing,
    /// In std/os.omen. Gets the arguments of the program before `main` runs.
    /// Null for a bare program.
    start: ?*Function,
    /// What the checker thinks about the size of types, for C to confirm.
    layouts: []const Layout,
    /// Null for a bare program.
    panics: ?Panics,
};

/// What runs one of the tests, in std/testing.omen.
pub const Testing = struct { chosen: *Function, finish: *Function };

pub const Test = struct { name: []const u8, function: *Function };

/// The functions in std/panic.omen.
pub const Panics = struct { message: *Function, index: *Function, part: *Function };

/// How a type is stored, in bytes.
pub const Layout = struct { type: Type, size: u64, alignment: u64 };

/// A `var` outside any function. Constants are replaced by their values.
pub const Global = struct { id: u32, name: []const u8, type: Type, value: Value };

pub const Local = struct {
    id: u32,
    name: []const u8,
    type: Type,
    is_var: bool,
    /// Null for code outside functions, which only runs while compiling.
    function: ?*Function,
};

pub const Function = struct {
    id: u32,
    name: []const u8,
    params: []const *Local,
    return_type: Type,
    /// What it is called in C, if that is where the body is.
    extern_name: ?[]const u8 = null,
    /// A `test` block, which a `try` that would return ends.
    is_test: bool = false,
    /// Filled in once the body has been checked.
    body: *Node = undefined,
};

pub const Node = struct {
    span: ast.Span,
    type: Type,
    kind: Kind,

    pub const Kind = union(enum) {
        constant: Value,

        // Places: these have an address.
        local: *Local,
        global: *Global,
        field: struct { base: *Node, index: u32 },
        /// Of a packed struct. It can be assigned to, but has no address.
        bits: struct { base: *Node, index: u32 },
        /// Of a slice.
        len: *Node,
        /// Of a slice, but not a place.
        ptr: *Node,
        /// The base is a slice, an array or a `[*]T`.
        index: struct { base: *Node, index: *Node },
        deref: *Node,

        /// Of a place, or of a copy if the operand isn't one.
        address: *Node,
        /// The base is a slice or a `[*]T`, which always has an end.
        slice: struct { base: *Node, start: *Node, end: ?*Node },
        /// Fields in the order they are written, which is the order they run.
        aggregate: []const Element,
        variant: struct { index: u32, payload: ?*Node },
        /// A packed struct, with one field replaced.
        with_bits: struct { base: *Node, index: u32, value: *Node },
        /// An array with this value everywhere.
        splat: *Node,

        /// To a type that can hold every value of the old one.
        widen: *Node,
        /// From a pointer to an array, to a slice.
        array_to_slice: *Node,
        /// Only adds `const` to a pointer or slice.
        to_const: *Node,
        /// `@cast`, which traps if the value doesn't fit.
        cast: *Node,
        truncate: *Node,
        /// To a type of the same size, without changing the bits.
        bit_cast: *Node,
        /// To a pointer to something else, or to a `*void`.
        ptr_cast: struct { operand: *Node, alignment: u64 },
        /// Which variant a union has, as an enum.
        tag: *Node,
        negate: *Node,
        not: *Node,
        bit_not: *Node,
        arithmetic: Binary,
        compare: Binary,
        /// `&&` or `||`
        logical: Binary,
        /// `++`. Only exists while compiling.
        concat: struct { left: *Node, right: *Node },
        /// `@compileError`, for code that only runs while compiling.
        compile_error: *Node,
        /// To an `anytype`.
        box: *Node,
        /// `@Struct(fields)`, `@Union(fields)` or `@Enum(tag, fields)`
        make_type: struct { kind: ContainerKind, tag: ?Type.Int, fields: *Node },
        call: struct { function: *Function, args: []const *Node },
        /// Of a function that is only known when this runs.
        call_value: struct { callee: *Node, args: []const *Node },
        /// `@print`, which is this call.
        print: *Node,
        /// The call that says what is wrong after '@expect' or '@expectEqual'.
        unexpected: *Node,
        /// `@panic`, with a string.
        panic: *Node,
        /// `if const pattern = operand`. Only used as a condition.
        matches: struct { operand: *Node, pattern: *Pattern },
        if_: struct { condition: *Node, then: *Node, else_: ?*Node },
        block: *Block,
        loop: *Loop,
        switch_: *Switch,
    };

    pub const Binary = struct { op: Token.Tag, left: *Node, right: *Node };
    pub const Element = struct { index: u32, value: *Node };

    pub fn constant(node: *const Node) ?Value {
        return if (node.kind == .constant) node.kind.constant else null;
    }
};

pub const Pattern = union(enum) {
    any,
    /// The local is a copy, or a pointer if `by_pointer`.
    bind: struct { local: *Local, by_pointer: bool },
    /// Without a pattern for the payload, any payload matches.
    variant: struct { index: u32, payload: ?*const Pattern },
    bool: bool,
    /// Whole numbers, including both ends.
    range: struct { first: Whole, last: Whole },
    type: Type,
    /// If they have names, they all have the same one with the same local.
    any_of: []const Pattern,

    pub const Bind = @FieldType(Pattern, "bind");

    /// The name in the pattern. There is never more than one, since a variant holds
    /// one value.
    pub fn name(pattern: Pattern) ?Bind {
        return switch (pattern) {
            .bind => |bind| bind,
            .variant => |v| if (v.payload) |payload| payload.name() else null,
            .any_of => |patterns| patterns[0].name(),
            .any, .bool, .range, .type => null,
        };
    }

    pub fn matches(pattern: Pattern, value: Value) bool {
        return switch (pattern) {
            .any, .bind => true,
            .variant => |v| v.index == value.variant.index and
                (v.payload == null or v.payload.?.matches(value.variant.payload.?.*)),
            .bool => |b| b == value.bool,
            .range => |range| range.first <= value.int and value.int <= range.last,
            .type => |t| t.eql(value.type),
            .any_of => |patterns| for (patterns) |p| {
                if (p.matches(value)) break true;
            } else false,
        };
    }
};

pub const Block = struct {
    id: u32,
    statements: []const Statement,
    value: ?*Node,
    /// Whether a `break` names this block.
    has_break: bool = false,
};

pub const Loop = struct {
    id: u32,
    kind: union(enum) { while_: *Node, for_: []const Input },
    body: *Node,
    has_break: bool = false,

    pub const Input = struct {
        local: *Local,
        kind: union(enum) {
            range: struct { start: *Node, end: ?*Node },
            /// A slice. The local is a pointer if `by_pointer`.
            items: struct { slice: *Node, by_pointer: bool },
        },
    };
};

pub const Switch = struct {
    id: u32,
    operand: *Node,
    arms: []Arm,
    has_break: bool = false,
    /// Whether a `continue` jumps back here with a new operand.
    has_continue: bool = false,

    pub const Arm = struct { pattern: Pattern, body: *Node };
};

pub const Defer = struct { pattern: ?Pattern, body: *Node };

pub const Target = union(enum) { block: *Block, loop: *Loop, switch_: *Switch };

pub const Statement = union(enum) {
    declare: struct { local: *Local, value: *Node },
    /// Declares the names in `pattern` if it matches. If not, this declares the
    /// ones in `else_pattern` and runs `else_`, which never comes back.
    unwrap: struct { operand: *Node, pattern: Pattern, else_pattern: Pattern, else_: *Node },
    /// Runs when the block around it is left. With a pattern, only when the
    /// function returns a value that matches.
    defer_: Defer,
    /// The target is a place.
    assign: struct { target: *Node, value: *Node },
    /// The value, if any, is ignored.
    expression: *Node,
    return_: ?*Node,
    break_: struct { target: Target, value: ?*Node },
    continue_: struct { target: Target, value: ?*Node },
};
