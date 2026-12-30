//! Repairs a file whose braces don't match, so that the parser can go on with
//! the rest of it.
//!
//! The code only says that a `}` is missing somewhere, but the indentation
//! usually tells where: a `{` is closed by a `}` below the start of its line. In
//! the same way it tells where a `{` is missing.

const std = @import("std");
const Token = @import("tokenizer.zig").Token;

const Allocator = std.mem.Allocator;

/// The line that a token is on.
pub const Line = struct {
    number: usize,
    /// How many characters are before the first token on it.
    indent: usize,
    /// Whether this is that token.
    is_first: bool,
};

pub const Repaired = struct {
    /// A brace that was added is empty.
    tokens: []const Token,
    /// Every `{` that is never closed or was added, and every `}` that closes
    /// nothing.
    wrong: []const Token,
};

pub fn isAdded(token: Token) bool {
    return token.start == token.end and token.tag != .eof;
}

pub fn repair(arena: Allocator, source: []const u8, tokens: []const Token) Allocator.Error!Repaired {
    if (isBalanced(tokens)) return .{ .tokens = tokens, .wrong = &.{} };
    const lines = try linesOf(arena, source, tokens);
    var match: Match = try .init(arena, tokens, lines);
    try match.run(true);
    // If it takes more than what is missing or left over, then the indentation
    // is no help.
    if (match.unclosed > 0 and match.extra > 0) {
        match = try .init(arena, tokens, lines);
        try match.run(false);
    }
    return match.repaired(source);
}

pub fn linesOf(arena: Allocator, source: []const u8, tokens: []const Token) Allocator.Error![]const Line {
    const lines = try arena.alloc(Line, tokens.len);
    var number: usize = 1;
    var indent: usize = 0;
    var end: usize = 0;
    for (lines, tokens, 0..) |*line, token, i| {
        const newline = std.mem.lastIndexOfScalar(u8, source[end..token.start], '\n');
        const is_first = i == 0 or newline != null;
        if (is_first) {
            number += 1;
            indent = if (newline) |at| token.start - (end + at + 1) else token.start;
        }
        line.* = .{ .number = number, .indent = indent, .is_first = is_first };
        end = token.end;
    }
    return lines;
}

fn isBalanced(tokens: []const Token) bool {
    var depth: usize = 0;
    for (tokens) |token| {
        if (token.tag == .l_brace) depth += 1;
        if (token.tag == .r_brace) {
            if (depth == 0) return false;
            depth -= 1;
        }
    }
    return depth == 0;
}

const Match = struct {
    arena: Allocator,
    tokens: []const Token,
    lines: []const Line,
    /// For a `{` that is closed, its `}`, and the other way around.
    partners: []?usize,
    /// Whether a `{` is missing in front of this token.
    is_opened: []bool,
    unclosed: usize = 0,
    extra: usize = 0,

    fn init(arena: Allocator, tokens: []const Token, lines: []const Line) Allocator.Error!Match {
        const partners = try arena.alloc(?usize, tokens.len);
        const is_opened = try arena.alloc(bool, tokens.len);
        @memset(partners, null);
        @memset(is_opened, false);
        return .{ .arena = arena, .tokens = tokens, .lines = lines, .partners = partners, .is_opened = is_opened };
    }

    fn run(self: *Match, by_indent: bool) Allocator.Error!void {
        var open: std.ArrayList(usize) = .empty;
        for (self.tokens, 0..) |token, i| {
            if (token.tag == .l_brace) try open.append(self.arena, i);
            if (token.tag != .r_brace) continue;
            const line = self.lines[i];
            const is_alone = open.items.len == 0 or self.lines[open.items[open.items.len - 1]].number != line.number;
            if (by_indent and !line.is_first and is_alone) {
                self.extra += 1;
                continue;
            }
            if (by_indent and line.is_first) {
                const indent = line.indent;
                var count = open.items.len;
                while (count > 0 and self.lines[open.items[count - 1]].indent > indent) count -= 1;
                if (count > 0 and self.lines[open.items[count - 1]].indent == indent) {
                    // The ones after it can't be closed anymore.
                    self.unclosed += open.items.len - count;
                    open.shrinkRetainingCapacity(count);
                } else if (count == open.items.len) {
                    // Everything that is open starts further to the left.
                    self.extra += 1;
                    if (self.missingOpen(i)) |at| {
                        self.is_opened[at] = true;
                        self.partners[i] = at;
                    }
                    continue;
                }
            }
            const partner = open.pop() orelse {
                self.extra += 1;
                continue;
            };
            self.partners[i] = partner;
            self.partners[partner] = i;
        }
        self.unclosed += open.items.len;
    }

    /// Where the `{` for this `}` should be: at the end of the last line that
    /// starts at the same place, if something further to the right comes after
    /// it.
    fn missingOpen(self: *const Match, close: usize) ?usize {
        var first = close;
        var next = close;
        while (first > 0) {
            first -= 1;
            const line = self.lines[first];
            if (!line.is_first) continue;
            if (line.indent > self.lines[close].indent) {
                next = first;
                continue;
            }
            if (line.indent < self.lines[close].indent or next == close) return null;
            return switch (self.tokens[next - 1].tag) {
                .semicolon, .comma, .l_brace, .r_brace => null,
                else => next,
            };
        }
        return null;
    }

    fn repaired(self: *Match, source: []const u8) Allocator.Error!Repaired {
        const count = self.tokens.len;
        // Before which token each `{` ends that has no `}`, and how many end
        // there.
        const ends = try self.arena.alloc(usize, count);
        const added = try self.arena.alloc(usize, count);
        // How many strings before a token aren't closed and hide a brace.
        const hidden_open = try self.arena.alloc(usize, count);
        const hidden_close = try self.arena.alloc(usize, count);
        var opened: usize = 0;
        var closed: usize = 0;
        for (self.tokens, 0..) |token, i| {
            added[i] = 0;
            hidden_open[i] = opened;
            hidden_close[i] = closed;
            if (token.tag == .invalid_string or token.tag == .invalid_char_literal) {
                const text = token.text(source);
                if (std.mem.indexOfScalar(u8, text, '{') != null) opened += 1;
                if (std.mem.indexOfScalar(u8, text, '}') != null) closed += 1;
            }
        }

        // The inner ones first, since the outer ones skip them.
        var next = count;
        while (next > 0) {
            next -= 1;
            if (self.tokens[next].tag == .l_brace and self.partners[next] == null) {
                ends[next] = self.endOf(next, ends);
                added[ends[next]] += 1;
            }
        }

        var tokens: std.ArrayList(Token) = .empty;
        var wrong: std.ArrayList(Token) = .empty;
        for (self.tokens, 0..) |token, i| {
            for (0..added[i]) |_| {
                const end = self.tokens[i - 1].end;
                try tokens.append(self.arena, .{ .tag = .r_brace, .start = end, .end = end });
            }
            if (self.is_opened[i]) {
                const end = self.tokens[i - 1].end;
                const brace: Token = .{ .tag = .l_brace, .start = end, .end = end };
                try tokens.append(self.arena, brace);
                if (hidden_open[i] == 0) try wrong.append(self.arena, brace);
            }
            // Something that is only hidden in a string is no mistake of its own.
            if (token.tag == .l_brace and self.partners[i] == null) {
                if (hidden_close[ends[i]] == hidden_close[i]) try wrong.append(self.arena, token);
            }
            if (token.tag == .r_brace and self.partners[i] == null) {
                if (hidden_open[i] == 0) try wrong.append(self.arena, token);
                continue;
            }
            try tokens.append(self.arena, token);
        }
        return .{ .tokens = tokens.items, .wrong = wrong.items };
    }

    /// The token that a missing `}` should be before: the first line that isn't
    /// further to the right than the one with the `{`, or what can't be inside
    /// these braces.
    fn endOf(self: *const Match, open: usize, ends: []const usize) usize {
        const is_literal = open > 0 and self.tokens[open - 1].tag == .dot;
        var brackets: usize = 0;
        var i = open + 1;
        while (true) {
            if (self.lines[i].is_first and self.lines[i].indent <= self.lines[open].indent) return i;
            switch (self.tokens[i].tag) {
                .eof => return i,
                .l_brace => {
                    i = if (self.partners[i]) |partner| partner + 1 else ends[i];
                    continue;
                },
                .r_brace => if (self.partners[i] != null) return i,
                .l_paren, .l_bracket => brackets += 1,
                .r_paren, .r_bracket => {
                    if (brackets == 0) return i;
                    brackets -= 1;
                },
                .semicolon => if (is_literal) return i,
                else => {},
            }
            i += 1;
        }
    }
};
