//! Recursive descent parser. It stops at the first error, which it leaves in
//! `diagnostic`. Everything it returns lives in the arena it is given.

const std = @import("std");
const ast = @import("ast.zig");
const Token = @import("tokenizer.zig").Token;
const Tokenizer = @import("tokenizer.zig").Tokenizer;

const Allocator = std.mem.Allocator;
const Expr = ast.Expr;
const Pattern = ast.Pattern;
const Span = ast.Span;

pub const Error = error{ ParseFailed, OutOfMemory };

pub const Diagnostic = struct {
    span: Span,
    message: []const u8,
    /// The calls that led here, innermost first, for code that runs while
    /// compiling or is generic.
    trace: []const Span = &.{},
};

/// Parses a whole file, which is the body of a struct. `base` is the position
/// of its first byte.
pub fn parse(arena: Allocator, source: []const u8, base: u32, diagnostic: *Diagnostic) Error!ast.Container {
    var tokens: std.ArrayList(Token) = .empty;
    var tokenizer: Tokenizer = .{ .source = source };
    while (true) {
        const token = tokenizer.next();
        try tokens.append(arena, token);
        if (token.tag == .eof) break;
    }
    var parser: Parser = .{
        .arena = arena,
        .source = source,
        .base = base,
        .tokens = tokens.items,
        .diagnostic = diagnostic,
    };
    return .{
        .kind = .@"struct",
        .tag_type = null,
        .members = try parser.parseMembers(.@"struct", .eof),
    };
}

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    base: u32,
    /// Their positions are inside `source`, so without `base`.
    tokens: []const Token,
    index: usize = 0,
    diagnostic: *Diagnostic,
    /// Whether a `{` after `fn() T` starts its body. If not, it belongs to what
    /// is around it, as in `if t == fn() void { ... }`.
    takes_body: bool = true,

    // ---- Tokens ----

    fn peek(self: *const Parser) Token.Tag {
        return self.peekAt(0);
    }

    fn peekAt(self: *const Parser, offset: usize) Token.Tag {
        return self.tokens[@min(self.index + offset, self.tokens.len - 1)].tag;
    }

    fn advance(self: *Parser) Token {
        const token = self.tokens[self.index];
        if (token.tag != .eof) self.index += 1;
        return token;
    }

    fn eat(self: *Parser, tag: Token.Tag) bool {
        if (self.peek() != tag) return false;
        _ = self.advance();
        return true;
    }

    fn expect(self: *Parser, tag: Token.Tag) Error!void {
        if (self.eat(tag)) return;
        // A missing `;` or `,` belongs at the end of the previous token.
        if ((tag == .semicolon or tag == .comma) and self.index > 0 and !isInvalid(self.peek())) {
            const end = self.base + self.tokens[self.index - 1].end;
            return self.failAt(.{ .start = end, .end = end }, "expected {s}", .{describe(tag)});
        }
        return self.failExpected(describe(tag));
    }

    fn isName(tag: Token.Tag) bool {
        return tag == .identifier or tag == .quoted_identifier;
    }

    fn expectName(self: *Parser) Error![]const u8 {
        if (!isName(self.peek())) return self.failExpected("a name");
        return self.nameText(self.advance());
    }

    fn nameText(self: *const Parser, token: Token) []const u8 {
        const text = token.text(self.source);
        return if (token.tag == .quoted_identifier) text[2 .. text.len - 1] else text;
    }

    // ---- Errors ----

    fn failAt(self: *Parser, span: Span, comptime format: []const u8, args: anytype) Error {
        self.diagnostic.* = .{
            .span = span,
            .message = try std.fmt.allocPrint(self.arena, format, args),
        };
        return error.ParseFailed;
    }

    fn failExpected(self: *Parser, expected: []const u8) Error {
        const token = self.tokens[self.index];
        const span: Span = .{ .start = self.base + token.start, .end = self.base + token.end };
        const text = token.text(self.source);
        return switch (token.tag) {
            .invalid_character => self.failAt(span, "unexpected character", .{}),
            .invalid_number => self.failAt(span, "'{s}' is not a valid number", .{text}),
            .invalid_string => self.failAt(span, "string is not closed", .{}),
            .invalid_char_literal => self.failAt(span, "character is empty or not closed", .{}),
            .eof => self.failAt(span, "expected {s}, found the end of the file", .{expected}),
            else => self.failAt(span, "expected {s}, found '{s}'", .{ expected, text }),
        };
    }

    // ---- Nodes ----

    fn start(self: *const Parser) u32 {
        return self.base + self.tokens[self.index].start;
    }

    /// From `from` to the end of the last token taken.
    fn spanFrom(self: *const Parser, from: u32) Span {
        return .{ .start = from, .end = if (self.index == 0) from else self.base + self.tokens[self.index - 1].end };
    }

    fn newExpr(self: *Parser, from: u32, kind: Expr.Kind) Error!*Expr {
        const expr = try self.arena.create(Expr);
        expr.* = .{ .span = self.spanFrom(from), .kind = kind };
        return expr;
    }

    fn newPattern(self: *Parser, from: u32, kind: Pattern.Kind) Error!*Pattern {
        const pattern = try self.arena.create(Pattern);
        pattern.* = .{ .span = self.spanFrom(from), .kind = kind };
        return pattern;
    }

    // ---- Containers ----

    const ContainerKind = @FieldType(ast.Container, "kind");

    fn parseMembers(self: *Parser, kind: ContainerKind, end: Token.Tag) Error![]const ast.Member {
        var members: std.ArrayList(ast.Member) = .empty;
        while (self.peek() != end) {
            const from = self.start();
            switch (self.peek()) {
                .kw_pub, .kw_const, .kw_var => {
                    const is_pub = self.eat(.kw_pub);
                    if (self.peek() != .kw_const and self.peek() != .kw_var) {
                        return self.failExpected("'const' or 'var' after 'pub'");
                    }
                    if (self.peekAt(1) == .dot) {
                        _ = self.advance();
                        return self.failExpected("a name, since patterns only work inside functions");
                    }
                    try members.append(self.arena, .{ .declaration = .{
                        .is_pub = is_pub,
                        .declaration = try self.parseDeclaration(false),
                    } });
                },
                .kw_comptime => {
                    _ = self.advance();
                    try members.append(self.arena, .{ .comptime_ = try self.parseBlock(null, .plain) });
                },
                .identifier, .quoted_identifier => {
                    // Everywhere else, `test` is a name like any other.
                    if ((self.peekAt(1) == .string or self.peekAt(1) == .l_brace) and std.mem.eql(u8, self.tokens[self.index].text(self.source), "test")) {
                        _ = self.advance();
                        if (end != .eof) return self.failAt(self.spanFrom(from), "a 'test' can't be inside a type; put it next to the functions of the file", .{});
                        if (self.peek() != .string) return self.failAt(self.spanFrom(from), "a test needs a name, as in 'test \"adds numbers\" {{ ... }}'", .{});
                        const name = try self.parsePrimary();
                        try members.append(self.arena, .{ .test_ = .{ .name = name, .body = try self.parseBlock(null, .plain) } });
                        continue;
                    }
                    const name = try self.expectName();
                    const type_ = if (self.eat(.colon)) try self.parsePrefix() else null;
                    const default = if (self.eat(.equal)) try self.parseExpr() else null;
                    const span = self.spanFrom(from);
                    if (kind == .@"struct" and type_ == null) {
                        return self.failAt(span, "field '{s}' needs a type", .{name});
                    }
                    if (kind == .@"enum" and type_ != null) {
                        return self.failAt(span, "enum field '{s}' can't have a type", .{name});
                    }
                    try members.append(self.arena, .{ .field = .{
                        .span = span,
                        .name = name,
                        .type = type_,
                        .default = default,
                    } });
                    if (self.peek() != end) try self.expect(.comma);
                },
                else => return self.failExpected("a field or a declaration"),
            }
        }
        return members.items;
    }

    fn parseContainer(self: *Parser) Error!*Expr {
        const from = self.start();
        const is_packed = self.eat(.kw_packed);
        if (is_packed and self.peek() != .kw_struct) return self.failExpected("'struct' after 'packed'");
        var kind: ContainerKind = switch (self.advance().tag) {
            .kw_struct => .@"struct",
            .kw_enum => .@"enum",
            .kw_union => .@"union",
            else => unreachable,
        };
        var tag_type: ?*Expr = null;
        if (kind != .@"struct" and self.eat(.l_paren)) {
            if (kind == .@"union") {
                try self.expect(.kw_enum);
                kind = .tagged_union;
            } else {
                tag_type = try self.parsePrefix();
            }
            try self.expect(.r_paren);
        }
        if (is_packed) {
            if (!self.eat(.l_paren)) return self.failExpected("the size of the packed struct, as in 'packed struct(u32)'");
            tag_type = try self.parsePrefix();
            try self.expect(.r_paren);
        }
        try self.expect(.l_brace);
        const members = try self.parseMembers(kind, .r_brace);
        try self.expect(.r_brace);
        return self.newExpr(from, .{ .container = .{ .kind = kind, .tag_type = tag_type, .members = members } });
    }

    // ---- Statements ----

    /// Starts at `const` or `var`.
    fn parseDeclaration(self: *Parser, is_comptime: bool) Error!ast.Declaration {
        const from = self.start();
        const is_var = self.advance().tag == .kw_var;

        if (self.peek() == .dot) {
            const pattern = try self.parsePattern(.top);
            try self.expect(.equal);
            const value = try self.parseExpr();
            if (!self.eat(.kw_else)) return self.failExpected("'else', since the pattern might not match");
            const else_pattern = if (self.peek() == .l_brace) null else try self.parsePattern(.top);
            const body = try self.parseBlock(null, .plain);
            try self.expect(.semicolon);
            return .{
                .span = self.spanFrom(from),
                .is_var = is_var,
                .is_comptime = is_comptime,
                .target = .{ .pattern = pattern },
                .type = null,
                .value = value,
                .else_ = .{ .pattern = else_pattern, .body = body },
            };
        }

        const name = try self.expectName();
        const type_ = if (self.eat(.colon)) try self.parsePrefix() else null;
        try self.expect(.equal);
        const value = try self.parseExpr();
        try self.expect(.semicolon);
        return .{
            .span = self.spanFrom(from),
            .is_var = is_var,
            .is_comptime = is_comptime,
            .target = .{ .name = name },
            .type = type_,
            .value = value,
            .else_ = null,
        };
    }

    const BlockKind = enum {
        plain,
        /// Has no value; it must use `return`.
        function,
    };

    fn parseBlock(self: *Parser, label: ?[]const u8, kind: BlockKind) Error!*ast.Block {
        const from = self.start();
        try self.expect(.l_brace);
        var statements: std.ArrayList(ast.Statement) = .empty;
        var value: ?*Expr = null;
        while (self.peek() != .r_brace) {
            const statement_start = self.start();
            const statement = try self.parseStatement();
            if (statement == .expression and self.tokens[self.index - 1].tag != .semicolon) {
                const expr = statement.expression;
                if (self.peek() == .r_brace and kind == .plain and hasValue(expr)) {
                    value = expr;
                    break;
                }
                // Something like `if` or `switch`, used as a statement.
                if (!endsWithBlock(expr)) {
                    if (kind == .function and self.peek() == .r_brace) {
                        return self.failAt(expr.span, "a function body needs 'return' to produce a value", .{});
                    }
                    try self.expect(.semicolon);
                }
            }
            try statements.append(self.arena, .{ .span = self.spanFrom(statement_start), .kind = statement });
        }
        try self.expect(.r_brace);
        const block = try self.arena.create(ast.Block);
        block.* = .{ .span = self.spanFrom(from), .label = label, .statements = statements.items, .value = value };
        return block;
    }

    /// Takes the semicolon too. It is only missing after an expression, where
    /// `parseBlock` decides what that means.
    fn parseStatement(self: *Parser) Error!ast.Statement.Kind {
        switch (self.peek()) {
            .kw_const, .kw_var => return .{ .declaration = try self.parseDeclaration(false) },
            .kw_comptime => if (self.peekAt(1) == .kw_const or self.peekAt(1) == .kw_var) {
                _ = self.advance();
                return .{ .declaration = try self.parseDeclaration(true) };
            },
            .kw_defer => {
                _ = self.advance();
                var pattern: ?*Pattern = null;
                if (self.eat(.l_paren)) {
                    pattern = try self.parsePattern(.top);
                    try self.expect(.r_paren);
                }
                const body = try self.parseDeferBody();
                return .{ .defer_ = .{ .pattern = pattern, .body = body } };
            },
            .kw_return, .kw_break, .kw_continue => {
                const statement = try self.parseLeave();
                try self.expect(.semicolon);
                return statement;
            },
            else => {},
        }

        const expr = if (self.startsBlock()) try self.parseBlockLike() else try self.parseExpr();
        if (isAssignment(self.peek())) {
            const assign = try self.parseAssign(expr);
            try self.expect(.semicolon);
            return assign;
        }
        _ = self.eat(.semicolon);
        return .{ .expression = expr };
    }

    /// Starts at the operator.
    fn parseAssign(self: *Parser, target: *Expr) Error!ast.Statement.Kind {
        const op = self.advance().tag;
        return .{ .assign = .{ .op = op, .target = target, .value = try self.parseExpr() } };
    }

    /// An expression, an assignment or a block.
    fn parseDeferBody(self: *Parser) Error!*Expr {
        const from = self.start();
        if (self.startsBlock()) {
            const body = try self.parseBlockLike();
            _ = self.eat(.semicolon);
            return body;
        }
        var body = try self.parseExpr();
        // `defer x = y;` is short for `defer { x = y; }`.
        if (isAssignment(self.peek())) body = try self.wrapStatement(from, try self.parseAssign(body));
        try self.expect(.semicolon);
        return body;
    }

    /// `return`, `break` or `continue`, up to but not including what ends it.
    fn parseLeave(self: *Parser) Error!ast.Statement.Kind {
        const keyword = self.advance().tag;
        const label = if (keyword != .kw_return and self.eat(.colon)) try self.expectName() else null;
        const value = switch (self.peek()) {
            .semicolon, .comma, .r_brace => null,
            else => try self.parseExpr(),
        };
        return switch (keyword) {
            .kw_return => .{ .return_ = value },
            .kw_break => .{ .break_ = .{ .label = label, .value = value } },
            .kw_continue => .{ .continue_ = .{ .label = label, .value = value } },
            else => unreachable,
        };
    }

    // ---- Control flow ----

    /// Whether the next tokens start something that ends in `}` and can stand
    /// alone as a statement.
    fn startsBlock(self: *const Parser) bool {
        var offset: usize = 0;
        if (self.peek() == .kw_comptime) offset = 1;
        if (isName(self.peekAt(offset)) and self.peekAt(offset + 1) == .colon) offset += 2;
        return switch (self.peekAt(offset)) {
            .l_brace, .kw_if, .kw_while, .kw_for, .kw_switch => true,
            else => false,
        };
    }

    fn parseBlockLike(self: *Parser) Error!*Expr {
        const from = self.start();
        if (self.eat(.kw_comptime)) {
            const body = try self.parseBlockLike();
            return self.newExpr(from, .{ .comptime_ = body });
        }
        var label: ?[]const u8 = null;
        if (isName(self.peek())) {
            label = try self.expectName();
            try self.expect(.colon);
        }
        switch (self.peek()) {
            .l_brace => {
                const block = try self.parseBlock(label, .plain);
                return self.newExpr(from, .{ .block = block });
            },
            .kw_if => {
                if (label != null) return self.failExpected("a block, loop or 'switch' after a label");
                return self.parseIf();
            },
            .kw_while => {
                _ = self.advance();
                const condition = try self.parseCondition();
                const body = try self.parseBlock(null, .plain);
                return self.newExpr(from, .{ .while_ = .{ .label = label, .condition = condition, .body = body } });
            },
            .kw_for => return self.parseFor(from, label),
            .kw_switch => return self.parseSwitch(from, label),
            else => return self.failExpected("a block, loop or 'switch' after a label"),
        }
    }

    fn parseCondition(self: *Parser) Error!ast.Condition {
        if (self.peek() != .kw_const and self.peek() != .kw_var) return .{ .value = try self.parseHead() };
        const is_var = self.advance().tag == .kw_var;
        if (self.peek() != .dot) return self.failExpected("a pattern such as '.some(x)'");
        const pattern = try self.parsePattern(.top);
        try self.expect(.equal);
        return .{ .binding = .{ .is_var = is_var, .pattern = pattern, .value = try self.parseHead() } };
    }

    fn parseIf(self: *Parser) Error!*Expr {
        const from = self.start();
        try self.expect(.kw_if);
        const condition = try self.parseCondition();
        const then = try self.parseBlock(null, .plain);
        var else_: ?*Expr = null;
        if (self.eat(.kw_else)) {
            const else_start = self.start();
            else_ = if (self.peek() == .kw_if)
                try self.parseIf()
            else
                try self.newExpr(else_start, .{ .block = try self.parseBlock(null, .plain) });
        }
        return self.newExpr(from, .{ .if_ = .{ .condition = condition, .then = then, .else_ = else_ } });
    }

    fn parseFor(self: *Parser, from: u32, label: ?[]const u8) Error!*Expr {
        try self.expect(.kw_for);
        var names: std.ArrayList(ast.Name) = .empty;
        while (true) {
            const by_pointer = self.eat(.star);
            try names.append(self.arena, .{ .name = try self.expectName(), .by_pointer = by_pointer });
            if (!self.eat(.comma)) break;
        }
        try self.expect(.kw_in);
        const inputs_start = self.start();
        var inputs: std.ArrayList(ast.Input) = .empty;
        while (true) {
            const first = try self.parseHead();
            if (self.eat(.dot_dot)) {
                const open = self.peek() == .comma or self.peek() == .l_brace;
                const end = if (open) null else try self.parseHead();
                try inputs.append(self.arena, .{ .range = .{ .start = first, .end = end } });
            } else {
                try inputs.append(self.arena, .{ .value = first });
            }
            if (!self.eat(.comma)) break;
        }
        if (names.items.len != inputs.items.len) {
            return self.failAt(self.spanFrom(inputs_start), "this loop has {d} name(s) but {d} input(s)", .{
                names.items.len, inputs.items.len,
            });
        }
        const body = try self.parseBlock(null, .plain);
        return self.newExpr(from, .{ .for_ = .{
            .label = label,
            .names = names.items,
            .inputs = inputs.items,
            .body = body,
        } });
    }

    fn parseSwitch(self: *Parser, from: u32, label: ?[]const u8) Error!*Expr {
        try self.expect(.kw_switch);
        const operand = try self.parseHead();
        try self.expect(.l_brace);
        var arms: std.ArrayList(ast.Arm) = .empty;
        while (self.peek() != .r_brace) {
            const pattern = try self.parsePattern(.top);
            try self.expect(.fat_arrow);
            try arms.append(self.arena, .{ .pattern = pattern, .body = try self.parseArmBody() });
            if (self.peek() != .r_brace) try self.expect(.comma);
        }
        try self.expect(.r_brace);
        return self.newExpr(from, .{ .switch_ = .{ .label = label, .operand = operand, .arms = arms.items } });
    }

    /// `=> return x` is short for `=> { return x; }`, and the tree is the same.
    /// So is `=> x = y`.
    fn parseArmBody(self: *Parser) Error!*Expr {
        const from = self.start();
        switch (self.peek()) {
            .kw_return, .kw_break, .kw_continue => return self.wrapStatement(from, try self.parseLeave()),
            else => {},
        }
        const body = try self.parseExpr();
        if (!isAssignment(self.peek())) return body;
        return self.wrapStatement(from, try self.parseAssign(body));
    }

    /// A block holding one statement, for short forms that leave out the braces.
    fn wrapStatement(self: *Parser, from: u32, kind: ast.Statement.Kind) Error!*Expr {
        const span = self.spanFrom(from);
        const block = try self.arena.create(ast.Block);
        block.* = .{
            .span = span,
            .label = null,
            .statements = try self.arena.dupe(ast.Statement, &.{.{ .span = span, .kind = kind }}),
            .value = null,
        };
        return self.newExpr(from, .{ .block = block });
    }

    // ---- Patterns ----

    const PatternPlace = enum {
        /// A bare name compares against an existing value.
        top,
        /// A bare name is new.
        payload,
    };

    fn parsePattern(self: *Parser, place: PatternPlace) Error!*Pattern {
        const from = self.start();
        const first = try self.parseSinglePattern(place);
        if (self.peek() != .pipe) return first;
        var patterns: std.ArrayList(*Pattern) = .empty;
        try patterns.append(self.arena, first);
        while (self.eat(.pipe)) try patterns.append(self.arena, try self.parseSinglePattern(place));
        return self.newPattern(from, .{ .any_of = patterns.items });
    }

    fn parseSinglePattern(self: *Parser, place: PatternPlace) Error!*Pattern {
        const from = self.start();
        const token = self.tokens[self.index];

        if (token.tag == .identifier and std.mem.eql(u8, token.text(self.source), "_")) {
            _ = self.advance();
            return self.newPattern(from, .wildcard);
        }
        if (self.eat(.dot)) {
            const name = try self.expectName();
            var payload: ?*Pattern = null;
            if (self.eat(.l_paren)) {
                payload = try self.parsePattern(.payload);
                try self.expect(.r_paren);
            }
            return self.newPattern(from, .{ .variant = .{ .name = name, .payload = payload } });
        }
        if (place == .payload and (isName(token.tag) or token.tag == .star)) {
            const by_pointer = self.eat(.star);
            const name = try self.expectName();
            return self.newPattern(from, .{ .name = .{ .name = name, .by_pointer = by_pointer } });
        }

        const value = try self.parsePrefix();
        if (self.eat(.dot_dot_equal)) {
            const last = try self.parsePrefix();
            return self.newPattern(from, .{ .range = .{ .first = value, .last = last } });
        }
        return self.newPattern(from, .{ .value = value });
    }

    // ---- Expressions ----

    fn parseExpr(self: *Parser) Error!*Expr {
        const saved = self.takes_body;
        defer self.takes_body = saved;
        self.takes_body = true;
        return self.parseBinary(1);
    }

    /// An expression with a `{` after it that isn't part of it.
    fn parseHead(self: *Parser) Error!*Expr {
        const saved = self.takes_body;
        defer self.takes_body = saved;
        self.takes_body = false;
        return self.parseBinary(1);
    }

    /// Precedence climbing: takes operators at `min` or tighter.
    fn parseBinary(self: *Parser, min: u8) Error!*Expr {
        const from = self.start();
        var left = try self.parsePrefix();
        while (true) {
            const op = self.peek();
            const level = precedence(op);
            if (level == 0 or level < min) return left;
            _ = self.advance();
            const right = try self.parseBinary(level + 1);
            left = try self.newExpr(from, .{ .binary = .{ .op = op, .left = left, .right = right } });
            if (level == comparison_level and precedence(self.peek()) == comparison_level) {
                return self.failExpected("'&&' or '||', since comparisons can't be chained");
            }
        }
    }

    /// Prefix operators and types. Also used alone wherever a type is
    /// expected, so that the `{` or `=` after it is left for the caller.
    fn parsePrefix(self: *Parser) Error!*Expr {
        const from = self.start();
        switch (self.peek()) {
            .minus, .bang, .tilde, .ampersand => {
                const op = self.advance().tag;
                const operand = try self.parsePrefix();
                return self.newExpr(from, .{ .unary = .{ .op = op, .operand = operand } });
            },
            .kw_try => {
                _ = self.advance();
                if (self.peek() != .l_paren) return self.failExpected("the variant to unwrap, as in 'try(.ok)'");
                _ = self.advance();
                const pattern = try self.parsePattern(.top);
                if (pattern.kind != .variant or pattern.kind.variant.payload != null) {
                    return self.failAt(pattern.span, "'try' takes a single variant, as in 'try(.ok)'", .{});
                }
                try self.expect(.r_paren);
                const operand = try self.parsePrefix();
                return self.newExpr(from, .{ .try_ = .{ .pattern = pattern, .operand = operand } });
            },
            .kw_comptime => {
                if (self.startsBlock()) return self.parseBlockLike();
                _ = self.advance();
                const operand = try self.parsePrefix();
                return self.newExpr(from, .{ .comptime_ = operand });
            },
            .question => {
                _ = self.advance();
                const child = try self.parseTypeOperand();
                return self.newExpr(from, .{ .optional_type = child });
            },
            .star => {
                _ = self.advance();
                const is_const = self.eat(.kw_const);
                const child = try self.parseTypeOperand();
                return self.newExpr(from, .{ .pointer_type = .{ .is_const = is_const, .child = child } });
            },
            .l_bracket => {
                _ = self.advance();
                if (self.eat(.r_bracket)) {
                    const is_const = self.eat(.kw_const);
                    const child = try self.parseTypeOperand();
                    return self.newExpr(from, .{ .slice_type = .{ .is_const = is_const, .child = child } });
                }
                if (self.peek() == .star and self.peekAt(1) == .r_bracket) {
                    _ = self.advance();
                    _ = self.advance();
                    const is_const = self.eat(.kw_const);
                    const child = try self.parseTypeOperand();
                    return self.newExpr(from, .{ .many_type = .{ .is_const = is_const, .child = child } });
                }
                var len: ?*Expr = null;
                const token = self.tokens[self.index];
                if (token.tag == .identifier and std.mem.eql(u8, token.text(self.source), "_")) {
                    _ = self.advance();
                } else {
                    len = try self.parseExpr();
                }
                try self.expect(.r_bracket);
                const child = try self.parseTypeOperand();
                return self.newExpr(from, .{ .array_type = .{ .len = len, .child = child } });
            },
            else => return self.parsePostfix(),
        }
    }

    /// The `T` in `*T`, `?T`, `[]T` and `[n]T`.
    fn parseTypeOperand(self: *Parser) Error!*Expr {
        const child = try self.parsePrefix();
        // In `[_]u8.{ 1, 2 }` the literal would belong to `u8` alone.
        if (child.kind == .literal) {
            return self.failAt(child.span, "put the type on the name instead, as in 'const x: [_]u8 = .{{ 1, 2 }};'", .{});
        }
        return child;
    }

    fn parsePostfix(self: *Parser) Error!*Expr {
        const from = self.start();
        var expr = try self.parsePrimary();
        while (true) {
            switch (self.peek()) {
                .dot_star => {
                    _ = self.advance();
                    expr = try self.newExpr(from, .{ .deref = expr });
                },
                .dot => {
                    _ = self.advance();
                    if (self.peek() == .l_brace) {
                        expr = try self.parseLiteral(from, expr);
                    } else {
                        const name = try self.expectName();
                        expr = try self.newExpr(from, .{ .field = .{ .base = expr, .name = name } });
                    }
                },
                .l_paren => {
                    _ = self.advance();
                    var args: std.ArrayList(*Expr) = .empty;
                    while (self.peek() != .r_paren) {
                        try args.append(self.arena, try self.parseExpr());
                        if (self.peek() != .r_paren) try self.expect(.comma);
                    }
                    try self.expect(.r_paren);
                    expr = try self.newExpr(from, .{ .call = .{ .callee = expr, .args = args.items } });
                },
                .l_bracket => {
                    _ = self.advance();
                    const first = try self.parseExpr();
                    if (self.eat(.dot_dot)) {
                        const end = if (self.peek() == .r_bracket) null else try self.parseExpr();
                        try self.expect(.r_bracket);
                        expr = try self.newExpr(from, .{ .slice = .{ .base = expr, .start = first, .end = end } });
                    } else {
                        try self.expect(.r_bracket);
                        expr = try self.newExpr(from, .{ .index = .{ .base = expr, .index = first } });
                    }
                },
                else => return expr,
            }
        }
    }

    fn parsePrimary(self: *Parser) Error!*Expr {
        const from = self.start();
        if (self.startsBlock()) return self.parseBlockLike();
        const token = self.tokens[self.index];
        const text = token.text(self.source);
        switch (token.tag) {
            .identifier, .quoted_identifier => {
                const name = try self.expectName();
                return self.newExpr(from, .{ .identifier = name });
            },
            .builtin => {
                _ = self.advance();
                return self.newExpr(from, .{ .builtin = text[1..] });
            },
            .number => {
                _ = self.advance();
                return self.newExpr(from, .{ .number = text });
            },
            .string => {
                // Like in C, strings that are next to each other are one.
                var pieces: std.ArrayList(ast.StringPiece) = .empty;
                while (self.peek() == .string) {
                    const piece = self.advance();
                    try pieces.append(self.arena, .{
                        .span = .{ .start = self.base + piece.start, .end = self.base + piece.end },
                        .text = piece.text(self.source),
                    });
                }
                return self.newExpr(from, .{ .string = pieces.items });
            },
            .char => {
                _ = self.advance();
                return self.newExpr(from, .{ .char = text });
            },
            .kw_true, .kw_false => {
                _ = self.advance();
                return self.newExpr(from, .{ .bool = token.tag == .kw_true });
            },
            .l_paren => {
                _ = self.advance();
                const expr = try self.parseExpr();
                try self.expect(.r_paren);
                return expr;
            },
            .dot => {
                _ = self.advance();
                if (self.peek() == .l_brace) return self.parseLiteral(from, null);
                const name = try self.expectName();
                return self.newExpr(from, .{ .variant = name });
            },
            .kw_fn => return self.parseFunction(),
            .kw_extern => {
                _ = self.advance();
                var name: ?*Expr = null;
                if (self.eat(.l_paren)) {
                    name = try self.parseExpr();
                    try self.expect(.r_paren);
                }
                if (self.peek() != .kw_fn) return self.failExpected("'fn' after 'extern'");
                const saved = self.takes_body;
                defer self.takes_body = saved;
                self.takes_body = false;
                const function = try self.parseFunction();
                if (saved and self.peek() == .l_brace) return self.failExpected("no body, since that is in C");
                return self.newExpr(from, .{ .extern_ = .{ .name = name, .function = function } });
            },
            .kw_struct, .kw_packed, .kw_enum, .kw_union => return self.parseContainer(),
            else => return self.failExpected("an expression"),
        }
    }

    /// Starts at the `{` of `.{` or `T.{`.
    fn parseLiteral(self: *Parser, from: u32, type_: ?*Expr) Error!*Expr {
        try self.expect(.l_brace);
        var elements: std.ArrayList(ast.Element) = .empty;
        while (self.peek() != .r_brace) {
            const element_start = self.start();
            var name: ?[]const u8 = null;
            if (self.peek() == .dot and isName(self.peekAt(1)) and self.peekAt(2) == .equal) {
                _ = self.advance();
                name = try self.expectName();
                _ = self.advance();
            }
            const value = try self.parseExpr();
            if (elements.items.len > 0 and (elements.items[0].name == null) != (name == null)) {
                return self.failAt(self.spanFrom(element_start), "a literal can't mix named and unnamed values", .{});
            }
            try elements.append(self.arena, .{ .name = name, .value = value });
            if (self.peek() != .r_brace) try self.expect(.comma);
        }
        try self.expect(.r_brace);
        return self.newExpr(from, .{ .literal = .{ .type = type_, .elements = elements.items } });
    }

    fn parseFunction(self: *Parser) Error!*Expr {
        const from = self.start();
        try self.expect(.kw_fn);
        try self.expect(.l_paren);
        var params: std.ArrayList(ast.Param) = .empty;
        var unnamed: ?Span = null;
        while (self.peek() != .r_paren) {
            const param_start = self.start();
            const is_comptime = self.eat(.kw_comptime);
            var name: ?[]const u8 = null;
            if (isName(self.peek()) and self.peekAt(1) == .colon) {
                name = try self.expectName();
                _ = self.advance();
            }
            const type_ = try self.parsePrefix();
            if (name == null and unnamed == null) unnamed = self.spanFrom(param_start);
            try params.append(self.arena, .{ .is_comptime = is_comptime, .name = name, .type = type_ });
            if (self.peek() != .r_paren) try self.expect(.comma);
        }
        try self.expect(.r_paren);
        switch (self.peek()) {
            .arrow => return self.failExpected("a return type without an arrow"),
            // Without this, the body would be read as the return type.
            .l_brace, .semicolon, .comma, .r_paren => return self.failExpected("a return type, such as 'void'"),
            else => {},
        }
        const takes_body = self.takes_body;
        defer self.takes_body = takes_body;
        self.takes_body = false;
        const return_type = try self.parsePrefix();
        var body: ?*ast.Block = null;
        if (takes_body and self.peek() == .l_brace) {
            if (unnamed) |span| return self.failAt(span, "this parameter needs a name, as in 'x: T'", .{});
            body = try self.parseBlock(null, .function);
        }
        return self.newExpr(from, .{ .function = .{
            .params = params.items,
            .return_type = return_type,
            .body = body,
        } });
    }
};

const comparison_level = 3;

/// Higher binds tighter. 0 means the token is not a binary operator.
fn precedence(tag: Token.Tag) u8 {
    return switch (tag) {
        .pipe_pipe => 1,
        .ampersand_ampersand => 2,
        .equal_equal, .bang_equal, .less, .less_equal, .greater, .greater_equal => comparison_level,
        .pipe => 4,
        .caret => 5,
        .ampersand => 6,
        .less_less, .greater_greater => 7,
        .plus, .plus_percent, .plus_pipe, .plus_plus, .minus, .minus_percent, .minus_pipe => 8,
        .star, .star_percent, .star_pipe, .slash, .percent => 9,
        else => 0,
    };
}

fn isAssignment(tag: Token.Tag) bool {
    return switch (tag) {
        .equal,
        .plus_equal,
        .plus_percent_equal,
        .plus_pipe_equal,
        .minus_equal,
        .minus_percent_equal,
        .minus_pipe_equal,
        .star_equal,
        .star_percent_equal,
        .star_pipe_equal,
        .slash_equal,
        .percent_equal,
        .ampersand_equal,
        .pipe_equal,
        .caret_equal,
        .less_less_equal,
        .greater_greater_equal,
        => true,
        else => false,
    };
}

fn isInvalid(tag: Token.Tag) bool {
    return switch (tag) {
        .invalid_character, .invalid_number, .invalid_string, .invalid_char_literal => true,
        else => false,
    };
}

/// Whether a statement made of this expression can go without a semicolon.
fn endsWithBlock(expr: *const Expr) bool {
    return switch (expr.kind) {
        .block, .if_, .while_, .for_, .switch_ => true,
        .comptime_ => |operand| endsWithBlock(operand),
        else => false,
    };
}

/// Whether the expression could be the value of the block it ends. Loops and
/// an `if` without `else` are only ever statements.
fn hasValue(expr: *const Expr) bool {
    return switch (expr.kind) {
        .while_, .for_ => false,
        .if_ => |if_| if_.else_ != null,
        .comptime_ => |operand| hasValue(operand),
        else => true,
    };
}

fn describe(tag: Token.Tag) []const u8 {
    return switch (tag) {
        .l_paren => "'('",
        .r_paren => "')'",
        .l_brace => "'{'",
        .r_brace => "'}'",
        .r_bracket => "']'",
        .comma => "','",
        .semicolon => "';'",
        .colon => "':'",
        .equal => "'='",
        .fat_arrow => "'=>'",
        .kw_in => "'in'",
        .kw_enum => "'enum'",
        else => @tagName(tag),
    };
}
