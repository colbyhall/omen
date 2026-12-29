//! The program after checking: every name resolved, every node with a type, and
//! every conversion spelled out. This is what C is generated from.

const std = @import("std");
const ast = @import("ast.zig");
const Token = @import("tokenizer.zig").Token;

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
    function,

    pub const Int = struct {
        signed: bool,
        bits: u16,
        /// `usize` and `isize`. Only 64-bit targets are supported.
        is_size: bool = false,

        pub fn min(int: Int) i128 {
            return if (int.signed) -(@as(i128, 1) << @intCast(int.bits - 1)) else 0;
        }

        pub fn max(int: Int) i128 {
            return (@as(i128, 1) << @intCast(int.bits - @intFromBool(int.signed))) - 1;
        }

        pub fn fits(int: Int, value: i128) bool {
            return value >= int.min() and value <= int.max();
        }
    };

    pub fn eql(a: Type, b: Type) bool {
        return std.meta.eql(a, b);
    }

    pub fn isNumber(t: Type) bool {
        return switch (t) {
            .int, .float, .comptime_int, .comptime_float => true,
            else => false,
        };
    }

    /// Only exists while compiling, unlike the types a variable can have.
    pub fn isComptimeOnly(t: Type) bool {
        return switch (t) {
            .comptime_int, .comptime_float, .type, .function => true,
            else => false,
        };
    }

    pub fn named(name: []const u8) ?Type {
        const names = std.StaticStringMap(Type).initComptime(.{
            .{ "i8", Type{ .int = .{ .signed = true, .bits = 8 } } },
            .{ "i16", Type{ .int = .{ .signed = true, .bits = 16 } } },
            .{ "i32", Type{ .int = .{ .signed = true, .bits = 32 } } },
            .{ "i64", Type{ .int = .{ .signed = true, .bits = 64 } } },
            .{ "isize", Type{ .int = .{ .signed = true, .bits = 64, .is_size = true } } },
            .{ "u8", Type{ .int = .{ .signed = false, .bits = 8 } } },
            .{ "u16", Type{ .int = .{ .signed = false, .bits = 16 } } },
            .{ "u32", Type{ .int = .{ .signed = false, .bits = 32 } } },
            .{ "u64", Type{ .int = .{ .signed = false, .bits = 64 } } },
            .{ "usize", Type{ .int = .{ .signed = false, .bits = 64, .is_size = true } } },
            .{ "f32", Type{ .float = 32 } },
            .{ "f64", Type{ .float = 64 } },
            .{ "bool", Type.bool },
            .{ "void", Type.void },
            .{ "type", Type.type },
        });
        return names.get(name);
    }

    pub fn format(t: Type, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (t) {
            .int => |int| {
                try w.writeByte(if (int.signed) 'i' else 'u');
                if (int.is_size) try w.writeAll("size") else try w.print("{d}", .{int.bits});
            },
            .float => |bits| try w.print("f{d}", .{bits}),
            .comptime_int => try w.writeAll("a whole number"),
            .comptime_float => try w.writeAll("a decimal number"),
            .function => try w.writeAll("a function"),
            .type => try w.writeAll("a type"),
            .bool, .void, .noreturn => try w.writeAll(@tagName(t)),
        }
    }
};

pub const Value = union(enum) {
    int: i128,
    float: f64,
    bool: bool,
    void,
    type: Type,
    function: *Function,
};

pub const Program = struct {
    globals: []const *Global,
    functions: []const *Function,
    main: *Function,
};

/// A `var` outside any function. Constants are replaced by their values.
pub const Global = struct { id: u32, name: []const u8, type: Type, value: Value };

pub const Local = struct {
    id: u32,
    name: []const u8,
    type: Type,
    is_var: bool,
    function: *Function,
};

pub const Function = struct {
    id: u32,
    name: []const u8,
    params: []const *Local,
    return_type: Type,
    /// Filled in once the body has been checked.
    body: *Node = undefined,
};

pub const Node = struct {
    span: ast.Span,
    type: Type,
    kind: Kind,

    pub const Kind = union(enum) {
        constant: Value,
        local: *Local,
        global: *Global,
        /// To a type that can hold every value of the old one.
        widen: *Node,
        /// `@cast`, which traps if the value doesn't fit.
        cast: *Node,
        truncate: *Node,
        negate: *Node,
        not: *Node,
        bit_not: *Node,
        arithmetic: Binary,
        compare: Binary,
        /// `&&` or `||`
        logical: Binary,
        call: struct { function: *Function, args: []const *Node },
        print: *Node,
        if_: struct { condition: *Node, then: *Node, else_: ?*Node },
        block: *Block,
        loop: *Loop,
    };

    pub const Binary = struct { op: Token.Tag, left: *Node, right: *Node };

    pub fn constant(node: *const Node) ?Value {
        return if (node.kind == .constant) node.kind.constant else null;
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
    condition: *Node,
    body: *Node,
    has_break: bool = false,
};

pub const Target = union(enum) { block: *Block, loop: *Loop };

pub const Statement = union(enum) {
    declare: struct { local: *Local, value: *Node },
    /// The target is a local or a global.
    assign: struct { target: *Node, value: *Node },
    /// The value, if any, is ignored.
    expression: *Node,
    return_: ?*Node,
    break_: struct { target: Target, value: ?*Node },
    continue_: *Loop,
};
