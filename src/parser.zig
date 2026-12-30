//! Recursive descent parser. Everything it returns lives in the arena it is given.
//!
//! After a mistake, it goes on with the next statement, `switch` arm or member.
//! The tree says what couldn't be read, so that nothing complains about that
//! again.

const std = @import("std");
const ast = @import("ast.zig");
const braces = @import("braces.zig");
const Token = @import("tokenizer.zig").Token;
const Tokenizer = @import("tokenizer.zig").Tokenizer;

const Allocator = std.mem.Allocator;
const Expr = ast.Expr;
const Pattern = ast.Pattern;
const Span = ast.Span;

const Error = error{ ParseFailed, OutOfMemory };

pub const Diagnostic = struct {
    span: Span,
    message: []const u8,
    /// The calls that led here, innermost first, for code that runs while
    /// compiling or is generic.
    trace: []const Span = &.{},
};

pub const Tree = struct {
    file: ast.Container,
    /// In the order of the file. Without any, nothing in the tree is broken.
    mistakes: []const Diagnostic,
};

/// Parses a whole file, which is the body of a struct. `base` is the position
/// of its first byte.
pub fn parse(arena: Allocator, source: []const u8, base: u32) Allocator.Error!Tree {
    var tokens: std.ArrayList(Token) = .empty;
    var tokenizer: Tokenizer = .{ .source = source };
    while (true) {
        const token = tokenizer.next();
        try tokens.append(arena, token);
        if (token.tag == .eof) break;
    }
    const repaired = try braces.repair(arena, source, tokens.items);
    var parser: Parser = .{ .arena = arena, .source = source, .base = base, .tokens = repaired.tokens };
    for (repaired.wrong) |token| try parser.mistakes.append(arena, .{
        .span = .{ .start = base + token.start, .end = base + token.end },
        .message = if (token.tag == .r_brace)
            "there is no '{' for this '}'"
        else if (braces.isAdded(token))
            "expected '{'"
        else
            "this '{' is never closed",
    });
    const file = parser.parseMembers(.@"struct", null, .eof) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        error.ParseFailed => unreachable,
    };
    if (repaired.wrong.len == 0) return .{ .file = file, .mistakes = parser.mistakes.items };

    const found = parser.mistakes.items;
    std.mem.sort(Diagnostic, found, {}, comesFirst);
    var mistakes: std.ArrayList(Diagnostic) = .empty;
    var first: usize = 0;
    var brace: usize = 0;
    while (first < found.len) {
        // All that are on one line.
        var end = first + 1;
        while (end < found.len) : (end += 1) {
            const between = source[found[end - 1].span.start - base .. found[end].span.start - base];
            if (std.mem.indexOfScalar(u8, between, '\n') != null) break;
        }
        // If one of them is about a brace, only the first is certain.
        const last = found[end - 1].span.start - base;
        const has_brace = brace < repaired.wrong.len and repaired.wrong[brace].start <= last;
        while (brace < repaired.wrong.len and repaired.wrong[brace].start <= last) brace += 1;
        try mistakes.appendSlice(arena, if (has_brace) found[first .. first + 1] else found[first..end]);
        first = end;
    }
    return .{ .file = file, .mistakes = mistakes.items };
}

fn comesFirst(_: void, a: Diagnostic, b: Diagnostic) bool {
    return a.span.start < b.span.start;
}

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    base: u32,
    /// Their positions are inside `source`, so without `base`.
    tokens: []const Token,
    index: usize = 0,
    /// What the last `error.ParseFailed` was about.
    diagnostic: Diagnostic = undefined,
    mistakes: std.ArrayList(Diagnostic) = .empty,
    /// The token where the last mistake was.
    last_mistake: ?usize = null,
    /// Whether there was a mistake in the function or member that is being
    /// read. One in the body of a function isn't one in what is around it.
    is_broken: bool = false,
    /// Only known after a mistake.
    lines: []const braces.Line = &.{},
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
        if (braces.isAdded(token)) self.is_broken = true;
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
            const problem = self.failAt(.{ .start = end, .end = end }, "expected {s}", .{describe(tag)});
            // It's clear what was meant, so go on as if it was there.
            if (problem == error.ParseFailed and tag == .semicolon and self.isLineDone()) return self.report();
            return problem;
        }
        return self.failExpected(describe(tag));
    }

    /// The `,` after something in braces. The last one can go without.
    fn expectComma(self: *Parser) Error!void {
        if (self.peek() == .r_brace or self.peek() == .eof or self.eat(.comma)) return;
        self.expect(.comma) catch |e| {
            if (e != error.ParseFailed or isInvalid(self.peek()) or !self.isLineDone()) return e;
            try self.report();
        };
    }

    /// Whether the last token was the end of a line or of what is in braces.
    fn isLineDone(self: *const Parser) bool {
        if (self.peek() == .r_brace or self.peek() == .eof) return true;
        const token = self.tokens[self.index - 1];
        const between = self.source[token.end..self.tokens[self.index].start];
        return braces.isAdded(token) or std.mem.indexOfScalar(u8, between, '\n') != null;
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
        self.diagnostic = .{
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

    fn report(self: *Parser) Allocator.Error!void {
        // Not twice about the same token, and not next to a brace that was
        // missing.
        const is_known = self.last_mistake == self.index;
        const is_after_brace = self.index > 0 and braces.isAdded(self.tokens[self.index - 1]);
        if (!is_known and !is_after_brace and !braces.isAdded(self.tokens[self.index])) {
            try self.mistakes.append(self.arena, self.diagnostic);
        }
        self.last_mistake = self.index;
    }

    /// Reports the mistake in what starts at the token `first`, and goes to what
    /// comes after it. `separator` is what ends it, if that isn't a `}` or the
    /// end of the line.
    ///
    /// It reads the blocks on the way there, so that their mistakes are shown
    /// too.
    fn recover(self: *Parser, first: usize, separator: Token.Tag) Error!void {
        try self.report();
        self.is_broken = true;
        if (self.lines.len == 0) self.lines = try braces.linesOf(self.arena, self.source, self.tokens);

        const wrong = self.index;
        // What the next `{` is for.
        var head: ?Token.Tag = null;
        var depth: usize = 0;
        var brackets: usize = 0;
        self.index = first;
        while (self.peek() != .eof) {
            const at = self.index;
            const tag = self.peek();
            // Only what comes after the mistake can end it.
            if (at >= wrong and at > first and depth == 0) {
                if (tag == .r_brace) return;
                const line = self.lines[at];
                if (line.is_first and line.indent <= self.lines[first].indent and canStart(tag, separator)) return;
            }
            self.index += 1;
            switch (tag) {
                .l_brace => {
                    const is_literal = at > 0 and self.tokens[at - 1].tag == .dot;
                    if (head == null or is_literal or at < wrong or depth > 0) {
                        depth += 1;
                        continue;
                    }
                    if (head == .kw_switch) {
                        _ = try self.parseArms();
                    } else {
                        self.index = at;
                        _ = try self.parseBlock(null, if (head == .kw_fn) .function else .plain);
                    }
                    head = null;
                },
                .r_brace => if (depth > 0) {
                    depth -= 1;
                },
                else => {},
            }
            if (depth > 0) continue;
            switch (tag) {
                .kw_fn, .kw_if, .kw_else, .kw_while, .kw_for, .kw_switch => head = tag,
                .kw_struct, .kw_enum, .kw_union => head = null,
                .l_paren, .l_bracket => brackets += 1,
                .r_paren, .r_bracket => brackets -|= 1,
                .semicolon => {
                    // The ones in `for (i = 0; i < n; i++)` don't end anything, and
                    // neither does one that is the mistake itself.
                    const is_at_end = self.lines[self.index].is_first or self.peek() == .r_brace;
                    const is_end = is_at_end or (brackets == 0 and at != wrong);
                    if (at >= wrong and is_end and self.peek() != .kw_else) return;
                },
                .comma => if (at >= wrong and brackets == 0 and separator == .comma) return,
                else => {},
            }
        }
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

    /// Starts after the `{`, and takes the `}` too.
    fn parseMembers(self: *Parser, kind: ContainerKind, tag_type: ?*Expr, end: Token.Tag) Error!ast.Container {
        const outside = self.is_broken;
        defer self.is_broken = outside;
        var members: std.ArrayList(ast.Member) = .empty;
        var is_broken = false;
        while (self.peek() != end) {
            const first = self.index;
            self.is_broken = false;
            if (self.parseMember(kind, end)) |member| {
                if (!self.is_broken) {
                    try members.append(self.arena, member);
                    continue;
                }
            } else |e| {
                if (e == error.OutOfMemory) return e;
                try self.recover(first, if (isName(self.tokens[first].tag)) .comma else .semicolon);
            }
            if (self.declaredName(first)) |name| {
                try members.append(self.arena, .{ .broken = .{ .span = self.spanFrom(self.base + self.tokens[first].start), .name = name } });
            } else if (self.tokens[first].tag != .kw_comptime and !self.isTest(first)) {
                is_broken = true;
            }
        }
        self.is_broken = false;
        _ = self.advance();
        return .{
            .kind = kind,
            .tag_type = tag_type,
            .members = members.items,
            .is_broken = is_broken or self.is_broken,
        };
    }

    fn parseMember(self: *Parser, kind: ContainerKind, end: Token.Tag) Error!ast.Member {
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
                return .{ .declaration = .{ .is_pub = is_pub, .declaration = try self.parseDeclaration(false) } };
            },
            .kw_comptime => {
                _ = self.advance();
                return .{ .comptime_ = try self.parseBlock(null, .plain) };
            },
            .identifier, .quoted_identifier => {
                if (self.isTest(self.index)) {
                    _ = self.advance();
                    if (end != .eof) return self.failAt(self.spanFrom(from), "a 'test' can't be inside a type; put it next to the functions of the file", .{});
                    if (self.peek() != .string) return self.failAt(self.spanFrom(from), "a test needs a name, as in 'test \"adds numbers\" {{ ... }}'", .{});
                    const name = try self.parsePrimary();
                    return .{ .test_ = .{ .name = name, .body = try self.parseBlock(null, .plain) } };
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
                try self.expectComma();
                return .{ .field = .{ .span = span, .name = name, .type = type_, .default = default } };
            },
            else => return self.failExpected("a field or a declaration"),
        }
    }

    /// The name in `const x` or `pub const x`.
    fn declaredName(self: *const Parser, first: usize) ?[]const u8 {
        const keyword = if (self.tokens[first].tag == .kw_pub) first + 1 else first;
        if (self.tokens[keyword].tag != .kw_const and self.tokens[keyword].tag != .kw_var) return null;
        const token = self.tokens[keyword + 1];
        return if (isName(token.tag)) self.nameText(token) else null;
    }

    /// Whether a test starts here. Everywhere else, `test` is a name like any
    /// other.
    fn isTest(self: *const Parser, index: usize) bool {
        const token = self.tokens[index];
        if (token.tag != .identifier or !std.mem.eql(u8, token.text(self.source), "test")) return false;
        const next = self.tokens[index + 1].tag;
        return next == .string or next == .l_brace;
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
        const container = try self.parseMembers(kind, tag_type, .r_brace);
        return self.newExpr(from, .{ .container = container });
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
            const first = self.index;
            const line = self.parseLine(kind) catch |e| {
                if (e == error.OutOfMemory) return e;
                try self.recover(first, .semicolon);
                continue;
            };
            switch (line) {
                .value => |expr| value = expr,
                .statement => |statement| try statements.append(self.arena, statement),
            }
        }
        _ = self.advance();
        const block = try self.arena.create(ast.Block);
        block.* = .{ .span = self.spanFrom(from), .label = label, .statements = statements.items, .value = value };
        return block;
    }

    /// A statement, or the value at the end of a block.
    const Line = union(enum) { statement: ast.Statement, value: *Expr };

    fn parseLine(self: *Parser, kind: BlockKind) Error!Line {
        const from = self.start();
        const statement = try self.parseStatement();
        if (statement == .expression and self.tokens[self.index - 1].tag != .semicolon) {
            const expr = statement.expression;
            if (self.peek() == .r_brace and kind == .plain and hasValue(expr)) return .{ .value = expr };
            // Something like `if` or `switch`, used as a statement.
            if (!endsWithBlock(expr)) {
                if (kind == .function and self.peek() == .r_brace) {
                    return self.failAt(expr.span, "a function body needs 'return' to produce a value", .{});
                }
                try self.expect(.semicolon);
            }
        }
        return .{ .statement = .{ .span = self.spanFrom(from), .kind = statement } };
    }

    /// Takes the semicolon too. It is only missing after an expression, where
    /// `parseLine` decides what that means.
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
        const arms = try self.parseArms();
        return self.newExpr(from, .{ .switch_ = .{ .label = label, .operand = operand, .arms = arms } });
    }

    /// Starts after the `{`, and takes the `}` too.
    fn parseArms(self: *Parser) Error![]const ast.Arm {
        var arms: std.ArrayList(ast.Arm) = .empty;
        while (self.peek() != .r_brace) {
            const first = self.index;
            if (self.parseArm()) |arm| {
                try arms.append(self.arena, arm);
            } else |e| {
                if (e == error.OutOfMemory) return e;
                try self.recover(first, .comma);
            }
        }
        _ = self.advance();
        return arms.items;
    }

    fn parseArm(self: *Parser) Error!ast.Arm {
        const pattern = try self.parsePattern(.top);
        try self.expect(.fat_arrow);
        const body = try self.parseArmBody();
        try self.expectComma();
        return .{ .pattern = pattern, .body = body };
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
            try self.expectComma();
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
            const outside = self.is_broken;
            defer self.is_broken = outside;
            self.is_broken = false;
            const block = try self.parseBlock(null, .function);
            block.is_broken = self.is_broken;
            body = block;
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

/// Whether a line could start with this, instead of going on with the one before
/// it.
fn canStart(tag: Token.Tag, separator: Token.Tag) bool {
    return switch (tag) {
        .r_paren, .r_bracket, .l_brace, .semicolon, .comma, .kw_else, .equal, .fat_arrow => false,
        // Starts an arm of a `switch`, but not a statement.
        .dot => separator == .comma,
        else => precedence(tag) == 0,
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
