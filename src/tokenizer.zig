//! Turns source text into tokens. Problems are reported as `invalid_*` tokens
//! so that the parser can point at them.

const std = @import("std");

pub const Token = struct {
    tag: Tag,
    start: u32,
    end: u32,

    pub const Tag = enum {
        eof,
        invalid_character,
        invalid_number,
        invalid_string,
        invalid_char_literal,

        identifier,
        /// `@"struct"`
        quoted_identifier,
        /// `@typeInfo`
        builtin,
        number,
        string,
        char,

        l_paren,
        r_paren,
        l_brace,
        r_brace,
        l_bracket,
        r_bracket,
        comma,
        semicolon,
        colon,
        dot,
        dot_star,
        dot_dot,
        dot_dot_equal,
        question,
        arrow,
        fat_arrow,

        plus,
        plus_percent,
        plus_pipe,
        plus_plus,
        minus,
        minus_percent,
        minus_pipe,
        star,
        star_percent,
        star_pipe,
        slash,
        percent,
        ampersand,
        ampersand_ampersand,
        pipe,
        pipe_pipe,
        caret,
        tilde,
        bang,
        less,
        less_less,
        less_equal,
        greater,
        greater_greater,
        greater_equal,
        equal_equal,
        bang_equal,

        equal,
        plus_equal,
        plus_percent_equal,
        plus_pipe_equal,
        minus_equal,
        minus_percent_equal,
        minus_pipe_equal,
        star_equal,
        star_percent_equal,
        star_pipe_equal,
        slash_equal,
        percent_equal,
        ampersand_equal,
        pipe_equal,
        caret_equal,
        less_less_equal,
        greater_greater_equal,

        kw_break,
        kw_comptime,
        kw_const,
        kw_continue,
        kw_defer,
        kw_else,
        kw_enum,
        kw_extern,
        kw_false,
        kw_fn,
        kw_for,
        kw_if,
        kw_in,
        kw_pub,
        kw_return,
        kw_struct,
        kw_packed,
        kw_switch,
        kw_true,
        kw_try,
        kw_union,
        kw_var,
        kw_while,
    };

    pub fn text(token: Token, source: []const u8) []const u8 {
        return source[token.start..token.end];
    }
};

const Symbol = struct { []const u8, Token.Tag };

/// Longer symbols come first, so the first match is the right one.
const symbols = [_]Symbol{
    .{ "<<=", .less_less_equal },
    .{ ">>=", .greater_greater_equal },
    .{ "+%=", .plus_percent_equal },
    .{ "+|=", .plus_pipe_equal },
    .{ "-%=", .minus_percent_equal },
    .{ "-|=", .minus_pipe_equal },
    .{ "*%=", .star_percent_equal },
    .{ "*|=", .star_pipe_equal },
    .{ "..=", .dot_dot_equal },

    .{ "..", .dot_dot },
    .{ ".*", .dot_star },
    .{ "->", .arrow },
    .{ "=>", .fat_arrow },
    .{ "==", .equal_equal },
    .{ "!=", .bang_equal },
    .{ "<=", .less_equal },
    .{ ">=", .greater_equal },
    .{ "<<", .less_less },
    .{ ">>", .greater_greater },
    .{ "&&", .ampersand_ampersand },
    .{ "||", .pipe_pipe },
    .{ "++", .plus_plus },
    .{ "+%", .plus_percent },
    .{ "+|", .plus_pipe },
    .{ "-%", .minus_percent },
    .{ "-|", .minus_pipe },
    .{ "*%", .star_percent },
    .{ "*|", .star_pipe },
    .{ "+=", .plus_equal },
    .{ "-=", .minus_equal },
    .{ "*=", .star_equal },
    .{ "/=", .slash_equal },
    .{ "%=", .percent_equal },
    .{ "&=", .ampersand_equal },
    .{ "|=", .pipe_equal },
    .{ "^=", .caret_equal },

    .{ "(", .l_paren },
    .{ ")", .r_paren },
    .{ "{", .l_brace },
    .{ "}", .r_brace },
    .{ "[", .l_bracket },
    .{ "]", .r_bracket },
    .{ ",", .comma },
    .{ ";", .semicolon },
    .{ ":", .colon },
    .{ ".", .dot },
    .{ "?", .question },
    .{ "+", .plus },
    .{ "-", .minus },
    .{ "*", .star },
    .{ "/", .slash },
    .{ "%", .percent },
    .{ "&", .ampersand },
    .{ "|", .pipe },
    .{ "^", .caret },
    .{ "~", .tilde },
    .{ "!", .bang },
    .{ "<", .less },
    .{ ">", .greater },
    .{ "=", .equal },
};

const keywords = std.StaticStringMap(Token.Tag).initComptime(.{
    .{ "break", .kw_break },
    .{ "comptime", .kw_comptime },
    .{ "const", .kw_const },
    .{ "continue", .kw_continue },
    .{ "defer", .kw_defer },
    .{ "else", .kw_else },
    .{ "enum", .kw_enum },
    .{ "extern", .kw_extern },
    .{ "false", .kw_false },
    .{ "fn", .kw_fn },
    .{ "for", .kw_for },
    .{ "if", .kw_if },
    .{ "in", .kw_in },
    .{ "packed", .kw_packed },
    .{ "pub", .kw_pub },
    .{ "return", .kw_return },
    .{ "struct", .kw_struct },
    .{ "switch", .kw_switch },
    .{ "true", .kw_true },
    .{ "try", .kw_try },
    .{ "union", .kw_union },
    .{ "var", .kw_var },
    .{ "while", .kw_while },
});

pub const Tokenizer = struct {
    source: []const u8,
    index: usize = 0,

    pub fn next(self: *Tokenizer) Token {
        self.skipSpaceAndComments();
        const start = self.index;
        const tag = self.scan();
        return .{ .tag = tag, .start = @intCast(start), .end = @intCast(self.index) };
    }

    fn scan(self: *Tokenizer) Token.Tag {
        if (self.index >= self.source.len) return .eof;
        const c = self.source[self.index];
        if (isNameStart(c)) {
            const name = self.scanName();
            return keywords.get(name) orelse .identifier;
        }
        if (std.ascii.isDigit(c)) return self.scanNumber();
        if (c == '"') return if (self.scanQuoted('"')) .string else .invalid_string;
        if (c == '\'') return if (self.scanQuoted('\'')) .char else .invalid_char_literal;
        if (c == '@') {
            self.index += 1;
            if (self.peek(0) == '"') return if (self.scanQuoted('"')) .quoted_identifier else .invalid_string;
            if (!isNameStart(self.peek(0))) return .invalid_character;
            _ = self.scanName();
            return .builtin;
        }
        const rest = self.source[self.index..];
        for (symbols) |symbol| {
            if (std.mem.startsWith(u8, rest, symbol[0])) {
                self.index += symbol[0].len;
                return symbol[1];
            }
        }
        // Take a whole UTF-8 character so the error covers all of it.
        const len = std.unicode.utf8ByteSequenceLength(c) catch 1;
        self.index = @min(self.index + len, self.source.len);
        return .invalid_character;
    }

    /// The byte `offset` places ahead, or 0 past the end.
    fn peek(self: *const Tokenizer, offset: usize) u8 {
        const i = self.index + offset;
        return if (i < self.source.len) self.source[i] else 0;
    }

    fn skipSpaceAndComments(self: *Tokenizer) void {
        while (self.index < self.source.len) {
            switch (self.source[self.index]) {
                ' ', '\t', '\r', '\n' => self.index += 1,
                '/' => {
                    if (self.peek(1) != '/') return;
                    while (self.index < self.source.len and self.source[self.index] != '\n') self.index += 1;
                },
                else => return,
            }
        }
    }

    fn scanName(self: *Tokenizer) []const u8 {
        const start = self.index;
        while (isNamePart(self.peek(0))) self.index += 1;
        return self.source[start..self.index];
    }

    fn scanNumber(self: *Tokenizer) Token.Tag {
        if (self.peek(0) == '0') {
            const base: u8 = switch (self.peek(1)) {
                'x' => 16,
                'o' => 8,
                'b' => 2,
                else => 10,
            };
            if (base != 10) {
                self.index += 2;
                const digits = self.scanName();
                return if (validDigits(digits, base)) .number else .invalid_number;
            }
        }
        var valid = validDigits(self.scanDigits(), 10);
        // `0..n` is a range and `1.max` a field, so a fraction needs a digit.
        if (self.peek(0) == '.' and std.ascii.isDigit(self.peek(1))) {
            self.index += 1;
            valid = validDigits(self.scanDigits(), 10) and valid;
        }
        if (self.peek(0) == 'e' or self.peek(0) == 'E') {
            self.index += 1;
            if (self.peek(0) == '+' or self.peek(0) == '-') self.index += 1;
            valid = validDigits(self.scanDigits(), 10) and valid;
        }
        // `12abc` is one bad number, not a number followed by a name.
        if (self.scanName().len > 0) valid = false;
        return if (valid) .number else .invalid_number;
    }

    fn scanDigits(self: *Tokenizer) []const u8 {
        const start = self.index;
        while (std.ascii.isDigit(self.peek(0)) or self.peek(0) == '_') self.index += 1;
        return self.source[start..self.index];
    }

    /// Escapes are only skipped over here. Their meaning is checked later.
    fn scanQuoted(self: *Tokenizer, quote: u8) bool {
        self.index += 1;
        const start = self.index;
        while (self.index < self.source.len) {
            const c = self.source[self.index];
            if (c == '\n') return false;
            if (c == quote) {
                const empty = self.index == start;
                self.index += 1;
                return quote == '"' or !empty;
            }
            self.index += 1;
            if (c == '\\' and self.peek(0) != '\n' and self.index < self.source.len) self.index += 1;
        }
        return false;
    }
};

fn isNameStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isNamePart(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Digits may be separated by single underscores, as in `1_000`.
fn validDigits(digits: []const u8, base: u8) bool {
    var after_digit = false;
    for (digits) |c| {
        if (c == '_') {
            if (!after_digit) return false;
            after_digit = false;
        } else {
            _ = std.fmt.charToDigit(c, base) catch return false;
            after_digit = true;
        }
    }
    return after_digit;
}

fn expectTags(source: []const u8, expected: []const Token.Tag) !void {
    var tokenizer: Tokenizer = .{ .source = source };
    for (expected) |tag| try std.testing.expectEqual(tag, tokenizer.next().tag);
    try std.testing.expectEqual(.eof, tokenizer.next().tag);
}

test "longest symbol wins" {
    try expectTags("a.* *= 2", &.{ .identifier, .dot_star, .star_equal, .number });
    try expectTags("+ +% +| +|= ++", &.{ .plus, .plus_percent, .plus_pipe, .plus_pipe_equal, .plus_plus });
    try expectTags("- -> => =", &.{ .minus, .arrow, .fat_arrow, .equal });
    try expectTags(". .. ..=", &.{ .dot, .dot_dot, .dot_dot_equal });
}

test "numbers" {
    try expectTags("0.. 1.5 1e9 2.5e-3 0xff_00 1_000", &.{ .number, .dot_dot, .number, .number, .number, .number, .number });
    for ([_][]const u8{ "12abc", "0x", "0b12", "1__0", "1_", "1e" }) |source| {
        try expectTags(source, &.{.invalid_number});
    }
}

test "names" {
    try expectTags("struct @\"struct\" @typeInfo _ match", &.{ .kw_struct, .quoted_identifier, .builtin, .identifier, .identifier });
}

test "strings and characters" {
    try expectTags(
        \\"a \" b" '\'' '"' // "comment"
    , &.{ .string, .char, .char });
    try expectTags("\"open", &.{.invalid_string});
    try expectTags("\"open\\", &.{.invalid_string});
    try expectTags("''", &.{.invalid_char_literal});
}

test "invalid characters" {
    try expectTags("a $ b", &.{ .identifier, .invalid_character, .identifier });
    try expectTags("é", &.{.invalid_character});
}
