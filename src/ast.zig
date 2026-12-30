//! The syntax tree. Nodes are plain tagged unions allocated in an arena.
//! Types are expressions, so there is no separate tree for them.

const Token = @import("tokenizer.zig").Token;

pub const Span = struct { start: u32, end: u32 };

pub const Expr = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        identifier: []const u8,
        /// `@name`, stored without the `@`.
        builtin: []const u8,
        /// Literals keep their source text.
        number: []const u8,
        /// `"a" "b"` is one string, written in pieces. There is at least one.
        string: []const StringPiece,
        char: []const u8,
        bool: bool,
        /// `.name`. With a payload it is a `call` of one of these.
        variant: []const u8,

        unary: struct { op: Token.Tag, operand: *Expr },
        binary: struct { op: Token.Tag, left: *Expr, right: *Expr },
        try_: struct { pattern: *Pattern, operand: *Expr },
        comptime_: *Expr,

        field: struct { base: *Expr, name: []const u8 },
        deref: *Expr,
        call: struct { callee: *Expr, args: []const *Expr },
        index: struct { base: *Expr, index: *Expr },
        slice: struct { base: *Expr, start: *Expr, end: ?*Expr },
        /// `.{ ... }` or `T.{ ... }`
        literal: struct { type: ?*Expr, elements: []const Element },

        pointer_type: struct { is_const: bool, child: *Expr },
        slice_type: struct { is_const: bool, child: *Expr },
        /// `[*]T`
        many_type: struct { is_const: bool, child: *Expr },
        /// `len` is null for `[_]T`.
        array_type: struct { len: ?*Expr, child: *Expr },
        optional_type: *Expr,
        /// Without a body this is a function type.
        function: struct { params: []const Param, return_type: *Expr, body: ?*Block },
        /// `extern fn(A) B` or `extern("name") fn(A) B`. The function has no body.
        extern_: struct { name: ?*Expr, function: *Expr },
        container: Container,

        block: *Block,
        if_: struct { condition: Condition, then: *Block, else_: ?*Expr },
        while_: struct { label: ?[]const u8, condition: Condition, body: *Block },
        for_: struct { label: ?[]const u8, names: []const Name, inputs: []const Input, body: *Block },
        switch_: struct { label: ?[]const u8, operand: *Expr, arms: []const Arm },
    };
};

pub const Element = struct { name: ?[]const u8, value: *Expr };
pub const Param = struct { is_comptime: bool, name: ?[]const u8, type: *Expr };
pub const Name = struct { name: []const u8, by_pointer: bool };
pub const Arm = struct { pattern: *Pattern, body: *Expr };

/// One input of a `for`: a value to loop over, or a range.
pub const Input = union(enum) {
    value: *Expr,
    range: struct { start: *Expr, end: ?*Expr },
};

pub const Condition = union(enum) {
    value: *Expr,
    /// `if const .some(x) = value`
    binding: struct { is_var: bool, pattern: *Pattern, value: *Expr },
};

pub const Container = struct {
    kind: enum { @"struct", @"enum", @"union", tagged_union },
    /// `enum(u8)`, or `packed struct(u8)`. Other structs have none.
    tag_type: ?*Expr,
    members: []const Member,
    /// Whether something in it couldn't be read, so that a name or field may be
    /// missing.
    is_broken: bool = false,
};

/// With its quotes, as it is in the source.
pub const StringPiece = struct { span: Span, text: []const u8 };

pub const Member = union(enum) {
    field: struct { span: Span, name: []const u8, type: ?*Expr, default: ?*Expr },
    declaration: struct { is_pub: bool, declaration: Declaration },
    comptime_: *Block,
    /// `test "name" { ... }`. The name keeps its quotes.
    test_: struct { name: *Expr, body: *Block },
    /// A declaration that couldn't be read.
    broken: struct { span: Span, name: []const u8 },
};

pub const Declaration = struct {
    span: Span,
    is_var: bool,
    is_comptime: bool,
    target: union(enum) { name: []const u8, pattern: *Pattern },
    type: ?*Expr,
    value: *Expr,
    /// Always present for a pattern, never for a name.
    else_: ?struct { pattern: ?*Pattern, body: *Block },
};

pub const Block = struct {
    span: Span,
    label: ?[]const u8,
    statements: []const Statement,
    /// The last expression, when it has no semicolon.
    value: ?*Expr,
    /// Whether something in the body of a function couldn't be read.
    is_broken: bool = false,
};

pub const Statement = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        declaration: Declaration,
        /// `op` is `equal` or a compound assignment.
        assign: struct { op: Token.Tag, target: *Expr, value: *Expr },
        defer_: struct { pattern: ?*Pattern, body: *Expr },
        return_: ?*Expr,
        break_: Jump,
        continue_: Jump,
        expression: *Expr,
    };
};

pub const Jump = struct { label: ?[]const u8, value: ?*Expr };

pub const Pattern = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        /// `_`
        wildcard,
        /// A new name. Only found inside payloads.
        name: Name,
        variant: struct { name: []const u8, payload: ?*Pattern },
        /// Compared with `==`.
        value: *Expr,
        /// Includes both ends.
        range: struct { first: *Expr, last: *Expr },
        any_of: []const *Pattern,
    };
};
