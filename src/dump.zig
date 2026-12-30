//! Prints the syntax tree as nested lists, for debugging and tests. Anything
//! with a body goes over several lines; everything else stays on one.

const std = @import("std");
const ast = @import("ast.zig");
const Token = @import("tokenizer.zig").Token;

const Writer = std.Io.Writer;
const Error = Writer.Error;

pub fn file(w: *Writer, container: ast.Container) Error!void {
    var dumper: Dumper = .{ .w = w };
    for (container.members) |member| {
        try dumper.member(member);
        try w.writeByte('\n');
    }
}

const Dumper = struct {
    w: *Writer,
    depth: usize = 0,

    fn line(self: *Dumper) Error!void {
        try self.w.writeByte('\n');
        try self.w.splatByteAll(' ', self.depth * 2);
    }

    fn members(self: *Dumper, list: []const ast.Member) Error!void {
        self.depth += 1;
        defer self.depth -= 1;
        for (list) |m| {
            try self.line();
            try self.member(m);
        }
    }

    fn member(self: *Dumper, m: ast.Member) Error!void {
        const w = self.w;
        switch (m) {
            .field => |f| {
                try w.print("(field {s}", .{f.name});
                if (f.type) |t| try self.labeled(" : ", t);
                if (f.default) |d| try self.labeled(" = ", d);
                try w.writeByte(')');
            },
            .declaration => |d| {
                if (d.is_pub) try w.writeAll("pub ");
                try self.declaration(d.declaration);
            },
            .test_ => |t| {
                try self.labeled("(test ", t.name);
                try w.writeByte(' ');
                try self.block(t.body);
                try w.writeByte(')');
            },
            .comptime_ => |b| {
                try w.writeAll("(comptime ");
                try self.block(b);
                try w.writeByte(')');
            },
            .broken => |b| try w.print("(broken {s})", .{b.name}),
        }
    }

    fn labeled(self: *Dumper, label: []const u8, e: *const ast.Expr) Error!void {
        try self.w.writeAll(label);
        try self.expr(e);
    }

    fn declaration(self: *Dumper, d: ast.Declaration) Error!void {
        const w = self.w;
        try w.writeByte('(');
        if (d.is_comptime) try w.writeAll("comptime ");
        try w.writeAll(if (d.is_var) "var " else "const ");
        switch (d.target) {
            .name => |name| try w.writeAll(name),
            .pattern => |p| try self.pattern(p),
        }
        if (d.type) |t| try self.labeled(" : ", t);
        try self.labeled(" = ", d.value);
        if (d.else_) |e| {
            try w.writeAll(" else ");
            if (e.pattern) |p| {
                try self.pattern(p);
                try w.writeByte(' ');
            }
            try self.block(e.body);
        }
        try w.writeByte(')');
    }

    fn block(self: *Dumper, b: *const ast.Block) Error!void {
        const w = self.w;
        try w.writeAll("(block");
        if (b.label) |label| try w.print(" :{s}", .{label});
        self.depth += 1;
        defer self.depth -= 1;
        for (b.statements) |s| {
            try self.line();
            try self.statement(s);
        }
        if (b.value) |value| {
            try self.line();
            try self.labeled("(value ", value);
            try w.writeByte(')');
        }
        try w.writeByte(')');
    }

    fn statement(self: *Dumper, s: ast.Statement) Error!void {
        const w = self.w;
        switch (s.kind) {
            .declaration => |d| try self.declaration(d),
            .assign => |a| {
                try w.print("({s} ", .{symbol(a.op)});
                try self.expr(a.target);
                try self.labeled(" ", a.value);
                try w.writeByte(')');
            },
            .defer_ => |d| {
                try w.writeAll("(defer ");
                if (d.pattern) |p| {
                    try w.writeAll("on ");
                    try self.pattern(p);
                    try w.writeByte(' ');
                }
                try self.expr(d.body);
                try w.writeByte(')');
            },
            .return_ => |value| try self.jump("return", .{ .label = null, .value = value }),
            .break_ => |j| try self.jump("break", j),
            .continue_ => |j| try self.jump("continue", j),
            .expression => |e| try self.expr(e),
        }
    }

    fn jump(self: *Dumper, name: []const u8, j: ast.Jump) Error!void {
        try self.w.print("({s}", .{name});
        if (j.label) |label| try self.w.print(" :{s}", .{label});
        if (j.value) |value| try self.labeled(" ", value);
        try self.w.writeByte(')');
    }

    fn condition(self: *Dumper, c: ast.Condition) Error!void {
        switch (c) {
            .value => |value| try self.expr(value),
            .binding => |b| {
                try self.w.writeAll(if (b.is_var) "(var " else "(const ");
                try self.pattern(b.pattern);
                try self.labeled(" = ", b.value);
                try self.w.writeByte(')');
            },
        }
    }

    fn pattern(self: *Dumper, p: *const ast.Pattern) Error!void {
        const w = self.w;
        switch (p.kind) {
            .wildcard => try w.writeByte('_'),
            .name => |n| try w.print("new {s}{s}", .{ if (n.by_pointer) "*" else "", n.name }),
            .variant => |v| {
                try w.print(".{s}", .{v.name});
                if (v.payload) |payload| {
                    try w.writeByte('(');
                    try self.pattern(payload);
                    try w.writeByte(')');
                }
            },
            .value => |value| try self.labeled("== ", value),
            .range => |r| {
                try self.expr(r.first);
                try self.labeled("..=", r.last);
            },
            .any_of => |list| for (list, 0..) |item, i| {
                if (i > 0) try w.writeAll(" | ");
                try self.pattern(item);
            },
        }
    }

    fn typePrefix(self: *Dumper, prefix: []const u8, is_const: bool, child: *const ast.Expr) Error!void {
        try self.w.print("{s}{s}", .{ prefix, if (is_const) "const " else "" });
        try self.expr(child);
    }

    fn expr(self: *Dumper, e: *const ast.Expr) Error!void {
        const w = self.w;
        switch (e.kind) {
            .identifier, .number, .char => |text| try w.writeAll(text),
            .string => |pieces| {
                if (pieces.len == 1) return w.writeAll(pieces[0].text);
                try w.writeAll("(string");
                for (pieces) |piece| try w.print(" {s}", .{piece.text});
                try w.writeByte(')');
            },
            .builtin => |name| try w.print("@{s}", .{name}),
            .bool => |value| try w.print("{}", .{value}),
            .variant => |name| try w.print(".{s}", .{name}),
            .unary => |u| {
                try w.print("({s} ", .{symbol(u.op)});
                try self.expr(u.operand);
                try w.writeByte(')');
            },
            .binary => |b| {
                try w.print("({s} ", .{symbol(b.op)});
                try self.expr(b.left);
                try self.labeled(" ", b.right);
                try w.writeByte(')');
            },
            .try_ => |t| {
                try w.writeAll("(try ");
                try self.pattern(t.pattern);
                try self.labeled(" ", t.operand);
                try w.writeByte(')');
            },
            .comptime_ => |operand| {
                try self.labeled("(comptime ", operand);
                try w.writeByte(')');
            },
            .field => |f| {
                try self.labeled("(field ", f.base);
                try w.print(" {s})", .{f.name});
            },
            .deref => |base| {
                try self.labeled("(deref ", base);
                try w.writeByte(')');
            },
            .call => |c| {
                try self.labeled("(call ", c.callee);
                for (c.args) |arg| try self.labeled(" ", arg);
                try w.writeByte(')');
            },
            .index => |i| {
                try self.labeled("(index ", i.base);
                try self.labeled(" ", i.index);
                try w.writeByte(')');
            },
            .slice => |s| {
                try self.labeled("(slice ", s.base);
                try self.labeled(" ", s.start);
                if (s.end) |end| try self.labeled(" ", end);
                try w.writeByte(')');
            },
            .literal => |l| {
                try w.writeAll("(literal");
                if (l.type) |t| try self.labeled(" ", t);
                for (l.elements) |element| {
                    if (element.name) |name| {
                        try w.print(" .{s}=", .{name});
                    } else {
                        try w.writeByte(' ');
                    }
                    try self.expr(element.value);
                }
                try w.writeByte(')');
            },
            .pointer_type => |t| try self.typePrefix("*", t.is_const, t.child),
            .slice_type => |t| try self.typePrefix("[]", t.is_const, t.child),
            .many_type => |t| try self.typePrefix("[*]", t.is_const, t.child),
            .array_type => |t| {
                try w.writeByte('[');
                if (t.len) |len| try self.expr(len) else try w.writeByte('_');
                try w.writeByte(']');
                try self.expr(t.child);
            },
            .optional_type => |child| try self.typePrefix("?", false, child),
            .function => |f| {
                try w.writeAll("(fn (");
                for (f.params, 0..) |param, i| {
                    if (i > 0) try w.writeAll(", ");
                    if (param.is_comptime) try w.writeAll("comptime ");
                    if (param.name) |name| try w.print("{s}: ", .{name});
                    try self.expr(param.type);
                }
                try self.labeled(") ", f.return_type);
                if (f.body) |body| {
                    try w.writeByte(' ');
                    try self.block(body);
                }
                try w.writeByte(')');
            },
            .extern_ => |x| {
                try w.writeAll("(extern ");
                if (x.name) |name| {
                    try self.expr(name);
                    try w.writeByte(' ');
                }
                try self.expr(x.function);
                try w.writeByte(')');
            },
            .container => |c| {
                try w.writeByte('(');
                try w.writeAll(switch (c.kind) {
                    .@"struct" => if (c.tag_type != null) "packed struct" else "struct",
                    .@"enum" => "enum",
                    .@"union" => "union",
                    .tagged_union => "union(enum)",
                });
                if (c.tag_type) |t| {
                    try self.labeled("(", t);
                    try w.writeByte(')');
                }
                try self.members(c.members);
                try w.writeByte(')');
            },
            .block => |b| try self.block(b),
            .if_ => |i| {
                try w.writeAll("(if ");
                try self.condition(i.condition);
                try w.writeByte(' ');
                try self.block(i.then);
                if (i.else_) |else_| try self.labeled(" else ", else_);
                try w.writeByte(')');
            },
            .while_ => |l| {
                try self.loopStart("while", l.label);
                try self.condition(l.condition);
                try w.writeByte(' ');
                try self.block(l.body);
                try w.writeByte(')');
            },
            .for_ => |l| {
                try self.loopStart("for", l.label);
                for (l.names, 0..) |name, i| {
                    if (i > 0) try w.writeAll(", ");
                    try w.print("{s}{s}", .{ if (name.by_pointer) "*" else "", name.name });
                }
                try w.writeAll(" in ");
                for (l.inputs, 0..) |input, i| {
                    if (i > 0) try w.writeAll(", ");
                    switch (input) {
                        .value => |value| try self.expr(value),
                        .range => |r| {
                            try self.expr(r.start);
                            try w.writeAll("..");
                            if (r.end) |end| try self.expr(end);
                        },
                    }
                }
                try w.writeByte(' ');
                try self.block(l.body);
                try w.writeByte(')');
            },
            .switch_ => |s| {
                try self.loopStart("switch", s.label);
                try self.expr(s.operand);
                self.depth += 1;
                defer self.depth -= 1;
                for (s.arms) |arm| {
                    try self.line();
                    try w.writeByte('(');
                    try self.pattern(arm.pattern);
                    try self.labeled(" => ", arm.body);
                    try w.writeByte(')');
                }
                try w.writeByte(')');
            },
        }
    }

    fn loopStart(self: *Dumper, name: []const u8, label: ?[]const u8) Error!void {
        try self.w.print("({s} ", .{name});
        if (label) |l| try self.w.print(":{s} ", .{l});
    }
};

fn symbol(tag: Token.Tag) []const u8 {
    return switch (tag) {
        .plus => "+",
        .plus_percent => "+%",
        .plus_pipe => "+|",
        .plus_plus => "++",
        .minus => "-",
        .minus_percent => "-%",
        .minus_pipe => "-|",
        .star => "*",
        .star_percent => "*%",
        .star_pipe => "*|",
        .slash => "/",
        .percent => "%",
        .ampersand => "&",
        .ampersand_ampersand => "&&",
        .pipe => "|",
        .pipe_pipe => "||",
        .caret => "^",
        .tilde => "~",
        .bang => "!",
        .less => "<",
        .less_less => "<<",
        .less_equal => "<=",
        .greater => ">",
        .greater_greater => ">>",
        .greater_equal => ">=",
        .equal_equal => "==",
        .bang_equal => "!=",
        .equal => "=",
        .plus_equal => "+=",
        .plus_percent_equal => "+%=",
        .plus_pipe_equal => "+|=",
        .minus_equal => "-=",
        .minus_percent_equal => "-%=",
        .minus_pipe_equal => "-|=",
        .star_equal => "*=",
        .star_percent_equal => "*%=",
        .star_pipe_equal => "*|=",
        .slash_equal => "/=",
        .percent_equal => "%=",
        .ampersand_equal => "&=",
        .pipe_equal => "|=",
        .caret_equal => "^=",
        .less_less_equal => "<<=",
        .greater_greater_equal => ">>=",
        else => unreachable,
    };
}
