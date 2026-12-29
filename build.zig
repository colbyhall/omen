const std = @import("std");
const builtin = @import("builtin");

// Zig is not at 1.0, so the version is pinned. Upgrade on purpose.
const required_zig = "0.16.0";
comptime {
    if (!std.mem.eql(u8, builtin.zig_version_string, required_zig)) {
        @compileError("this project needs Zig " ++ required_zig ++ ", found " ++ builtin.zig_version_string);
    }
}

pub fn build(b: *std.Build) void {
    const exe = b.addExecutable(.{
        .name = "lang",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = b.standardTargetOptions(.{}),
            .optimize = b.standardOptimizeOption(.{}),
        }),
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the compiler").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    tests.root_module.addAnonymousImport("calc.lang", .{
        .root_source_file = b.path("examples/calc.lang"),
    });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);
}
