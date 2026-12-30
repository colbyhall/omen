//! The system that a program is compiled for.

const std = @import("std");
const builtin = @import("builtin");

pub const Target = struct {
    os: Os,
    arch: Arch,

    pub const Os = enum { macos, linux };
    pub const Arch = enum { aarch64, x86_64 };

    /// The one that the compiler runs on.
    pub const host: Target = .{
        .os = std.meta.stringToEnum(Os, @tagName(builtin.os.tag)) orelse @compileError("omen doesn't know this system yet"),
        .arch = std.meta.stringToEnum(Arch, @tagName(builtin.cpu.arch)) orelse @compileError("omen doesn't know this processor yet"),
    };

    /// `x86_64-linux`
    pub fn parse(text: []const u8) ?Target {
        const dash = std.mem.indexOfScalar(u8, text, '-') orelse return null;
        return .{
            .arch = std.meta.stringToEnum(Arch, text[0..dash]) orelse return null,
            .os = std.meta.stringToEnum(Os, text[dash + 1 ..]) orelse return null,
        };
    }

    pub fn format(target: Target, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{t}-{t}", .{ target.arch, target.os });
    }

    /// What `@import("builtin")` returns.
    pub fn source(target: Target, arena: std.mem.Allocator) error{OutOfMemory}![]const u8 {
        return std.fmt.allocPrint(arena,
            \\// What the compiler knows about this build. It writes this file itself.
            \\
            \\pub const Os = enum {{ {s} }};
            \\pub const Arch = enum {{ {s} }};
            \\
            \\pub const os: Os = .{t};
            \\pub const arch: Arch = .{t};
            \\
        , .{ comptime names(Os), comptime names(Arch), target.os, target.arch });
    }

    fn names(comptime E: type) []const u8 {
        var text: []const u8 = "";
        for (std.meta.fieldNames(E), 0..) |name, i| text = text ++ (if (i > 0) ", " else "") ++ name;
        return text;
    }

    /// Makes C refuse to compile the program for another system.
    pub fn guard(target: Target, arena: std.mem.Allocator) error{OutOfMemory}![]const u8 {
        return std.fmt.allocPrint(arena,
            \\#if !defined({s}) || !defined({s})
            \\#error "this program was compiled for {f}; use '--target' for another system"
            \\#endif
            \\
        , .{
            switch (target.os) {
                .macos => "__APPLE__",
                .linux => "__linux__",
            },
            switch (target.arch) {
                .aarch64 => "__aarch64__",
                .x86_64 => "__x86_64__",
            },
            target,
        });
    }
};
