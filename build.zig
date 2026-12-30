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
        .name = "omen",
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
    tests.root_module.addAnonymousImport("calc.omen", .{
        .root_source_file = b.path("examples/calc.omen"),
    });
    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // Whole programs, compiled and run. What each should print is in comments.
    for (sourceFiles(b, "tests/run")) |path| {
        const program = addProgram(b, exe, path);
        program.expectStdErrEqual("");
        program.expectStdOutEqual(expectedOutput(b, path));
        test_step.dependOn(&program.step);
    }
    const calc = addProgram(b, exe, "examples/calc.omen");
    calc.expectStdErrEqual(
        \\1 + 2 * 3 => 7
        \\2 * (3 + 4) => 14
        \\10 / 4 - -1 => 3.5
        \\8 / (2 - 2) => divided by zero
        \\4 + $ => unexpected '$' at 4
        \\(1 + 2 => missing ')'
        \\passed = 3
        \\failed = 3
        \\percent = 50
        \\
    );
    test_step.dependOn(&calc.step);
    const large = addProgram(b, exe, "tests/output/large.omen");
    var lines: std.ArrayList(u8) = .empty;
    for (0..5000) |i| lines.print(b.allocator, "line {d}\n", .{i}) catch @panic("OOM");
    lines.print(b.allocator, "<{0s}>\n{1s}{1s}x\n", .{ "x" ** 20000, "x" ** 8192 }) catch @panic("OOM");
    large.expectStdErrEqual("");
    large.expectStdOutEqual(lines.items);
    test_step.dependOn(&large.step);
    // Together with code in C.
    const with_c = addProgram(b, exe, "tests/c/main.omen");
    with_c.addFileArg(b.path("tests/c/helper.c"));
    with_c.expectStdErrEqual("");
    with_c.expectStdOutEqual(expectedOutput(b, "tests/c/main.omen"));
    test_step.dependOn(&with_c.step);
    const with_args = addProgram(b, exe, "tests/process/args.omen");
    with_args.addArgs(&.{ "--", "one", "two words", "", "é", "--", "-x" });
    with_args.expectStdErrEqual("");
    with_args.expectStdOutEqual(expectedOutput(b, "tests/process/args.omen"));
    test_step.dependOn(&with_args.step);
    const with_exit = addProgram(b, exe, "tests/process/exit.omen");
    // First, since the others expect 0 if nothing else is said.
    with_exit.expectExitCode(3);
    with_exit.expectStdErrEqual("");
    with_exit.expectStdOutEqual(std.mem.trimEnd(u8, expectedOutput(b, "tests/process/exit.omen"), "\n"));
    test_step.dependOn(&with_exit.step);
    const with_run = addProgram(b, exe, "tests/process/run.omen");
    with_run.expectStdErrEqual("");
    with_run.expectStdOutEqual(expectedOutput(b, "tests/process/run.omen"));
    test_step.dependOn(&with_run.step);
    // The tests of the standard library, which are next to what they test.
    const std_tests = b.addRunArtifact(exe);
    std_tests.addArgs(&.{ "test", "std" });
    std_tests.setCwd(b.path("."));
    std_tests.expectStdErrEqual("");
    std_tests.expectExitCode(0);
    test_step.dependOn(&std_tests.step);

    // `test` blocks.
    const passing = addCommand(b, exe, "test", "tests/testing/passing.omen");
    passing.expectStdErrEqual("");
    passing.expectStdOutEqual("8 passed\n");
    test_step.dependOn(&passing.step);
    const failing = addCommand(b, exe, "test", "tests/testing/failing.omen");
    failing.expectExitCode(1);
    failing.expectStdErrEqual("");
    // The program gets the whole path of the file.
    const wanted = readFile(b, "tests/testing/failing.txt");
    const directory = b.fmt("{s}/", .{b.pathFromRoot("tests/testing")});
    failing.expectStdOutEqual(std.mem.replaceOwned(u8, b.allocator, wanted, "tests/testing/", directory) catch @panic("OOM"));
    test_step.dependOn(&failing.step);

    // The compiler that is written in its own language.
    const own_tests = addCommand(b, exe, "test", "compiler/omen.omen");
    own_tests.expectStdErrEqual("");
    own_tests.expectExitCode(0);
    test_step.dependOn(&own_tests.step);
    const own = addCommand(b, exe, "build", "compiler/omen.omen");
    const both: Both = .{ .b = b, .exe = exe, .own_path = b.pathFromRoot("omen-out/omen"), .own = &own.step, .test_step = test_step };
    // Both have to find the same tokens and make the same trees.
    _ = both.compare(&.{"tokens"}, "tests/tokens/broken.omen", 0);
    for ([_][]const u8{ "compiler", "compiler/checker", "examples", "src", "src/std", "tests/bare", "tests/run", "tests/testing", "tests/wrong" }) |place| {
        for (sourceFiles(b, place)) |path| {
            _ = both.compare(&.{"tokens"}, path, 0);
            _ = both.compare(&.{"parse"}, path, 0);
        }
    }
    // They also have to write the same C, or find the same mistakes.
    for (sourceFiles(b, "tests/bare")) |path| {
        const code = both.compare(&.{ "c", "--bare" }, path, 0);
        const accepted = b.addSystemCommand(&.{ "cc", "-std=c11", "-w", "-fsyntax-only", "-x", "c" });
        accepted.addFileArg(code);
        accepted.expectExitCode(0);
        test_step.dependOn(&accepted.step);
    }
    for (sourceFiles(b, "tests/bare/wrong")) |path| _ = both.compare(&.{ "c", "--bare" }, path, 1);
    _ = both.compare(&.{ "c", "--bare", "--target", "x86_64-linux" }, "tests/bare/functions.omen", 0);
    // These use the standard library.
    for ([_][]const u8{ "examples", "tests/run", "tests/panic", "tests/output", "tests/process" }) |place| {
        for (sourceFiles(b, place)) |path| _ = both.compare(&.{"c"}, path, 0);
    }
    _ = both.compare(&.{ "c", "--target", "x86_64-linux" }, "tests/run/builtin.omen", 0);
    for (sourceFiles(b, "tests/wrong")) |path| _ = both.compare(&.{"c"}, path, 1);
    // What `omen test` runs. One of std's files has the tests of all of them.
    for (sourceFiles(b, "tests/testing")) |path| _ = both.compare(&.{ "c", "--tests" }, path, 0);
    _ = both.compare(&.{ "c", "--tests" }, "src/std/std.omen", 0);
    // The new one compiles itself. It was built from this same C, so building it from
    // what it writes gives the same compiler again.
    _ = both.compare(&.{"c"}, "compiler/omen.omen", 0);
    _ = both.compare(&.{ "c", "--tests" }, "compiler/omen.omen", 0);
    // Its other commands, which have to do the same as above.
    const own_with_c = both.ownCommand("run", "tests/c/main.omen");
    own_with_c.addFileArg(b.path("tests/c/helper.c"));
    own_with_c.expectStdErrEqual("");
    own_with_c.expectStdOutEqual(expectedOutput(b, "tests/c/main.omen"));
    const own_with_args = both.ownCommand("run", "tests/process/args.omen");
    own_with_args.addArgs(&.{ "--", "one", "two words", "", "é", "--", "-x" });
    own_with_args.expectStdErrEqual("");
    own_with_args.expectStdOutEqual(expectedOutput(b, "tests/process/args.omen"));
    const own_with_exit = both.ownCommand("run", "tests/process/exit.omen");
    own_with_exit.expectExitCode(3);
    own_with_exit.expectStdErrEqual("");
    const own_passing = both.ownCommand("test", "tests/testing/passing.omen");
    own_passing.expectStdErrEqual("");
    own_passing.expectStdOutEqual("8 passed\n");
    const own_failing = both.ownCommand("test", "tests/testing/failing.omen");
    own_failing.expectExitCode(1);
    own_failing.expectStdErrEqual("");
    own_failing.expectStdOutEqual(std.mem.replaceOwned(u8, b.allocator, wanted, "tests/testing/", directory) catch @panic("OOM"));

    for (sourceFiles(b, "tests/panic")) |path| {
        const program = addProgram(b, exe, path);
        const source = readFile(b, path);
        // Either the message, or the place and the message.
        const message = source[std.mem.indexOf(u8, source, "//! ").? + 4 ..];
        const has_place = std.mem.indexOf(u8, message, "panic: ") != null;
        program.expectStdErrMatch(b.fmt("{s}{s}", .{ if (has_place) "" else "panic: ", message }));
        program.expectExitCode(1);
        test_step.dependOn(&program.step);
    }
}

/// The compiler in Zig, and the one in its own language.
const Both = struct {
    b: *std.Build,
    exe: *std.Build.Step.Compile,
    own_path: []const u8,
    /// Builds the second one.
    own: *std.Build.Step,
    test_step: *std.Build.Step,

    /// Runs a command of the second one. It writes to a folder of its own, since the
    /// programs of the first one have the same names.
    fn ownCommand(both: Both, name: []const u8, path: []const u8) *std.Build.Step.Run {
        const b = both.b;
        const run = b.addSystemCommand(&.{both.own_path});
        run.addFileInput(.{ .cwd_relative = both.own_path });
        run.step.dependOn(both.own);
        run.addArg(name);
        run.addArg(b.pathFromRoot(path));
        run.addFileInput(b.path(path));
        for (sourceFiles(b, "tests/testing")) |file| run.addFileInput(b.path(file));
        const folder = b.addWriteFiles();
        _ = folder.add("for.txt", b.fmt("{s} {s}", .{ name, path }));
        // One of the programs reads its own files.
        _ = folder.addCopyDirectory(b.path("tests/c"), "tests/c", .{});
        run.setCwd(folder.getDirectory());
        both.test_step.dependOn(&run.step);
        return run;
    }

    /// Checks that a command prints the same with both, and returns that.
    fn compare(both: Both, command: []const []const u8, path: []const u8, exit_code: u8) std.Build.LazyPath {
        const b = both.b;
        const zig = b.addRunArtifact(both.exe);
        const own = b.addSystemCommand(&.{both.own_path});
        own.addFileInput(.{ .cwd_relative = both.own_path });
        own.step.dependOn(both.own);
        var outputs: [2][2]std.Build.LazyPath = undefined;
        for ([_]*std.Build.Step.Run{ zig, own }, &outputs) |run, *output| {
            run.addArgs(command);
            run.addFileArg(b.path(path));
            for ([_][]const u8{ "tests/bare", "tests/bare/more", "tests/bare/wrong/names", "tests/run/import", "tests/wrong/import", "tests/wrong/import/dir" }) |directory| {
                for (sourceFiles(b, directory)) |file| run.addFileInput(b.path(file));
            }
            if (std.mem.startsWith(u8, path, "compiler/")) for ([_][]const u8{ "compiler", "compiler/checker" }) |directory| {
                for (sourceFiles(b, directory)) |file| run.addFileInput(b.path(file));
            };
            run.expectExitCode(exit_code);
            output.* = .{ run.captureStdOut(.{}), run.captureStdErr(.{}) };
        }
        for (outputs[0], outputs[1]) |zig_output, own_output| {
            const difference = b.addSystemCommand(&.{ "diff", "-a" });
            difference.setName(b.fmt("compare 'omen {s} {s}'", .{ command[0], path }));
            difference.addFileArg(zig_output);
            difference.addFileArg(own_output);
            difference.expectStdOutEqual("");
            both.test_step.dependOn(&difference.step);
        }
        return outputs[0][0];
    }
};

/// Tests run at the same time, and what they compile to is named after them.
var program_names: std.StringHashMapUnmanaged(void) = .empty;

fn addProgram(b: *std.Build, exe: *std.Build.Step.Compile, path: []const u8) *std.Build.Step.Run {
    return addCommand(b, exe, "run", path);
}

fn addCommand(b: *std.Build, exe: *std.Build.Step.Compile, command: []const u8, path: []const u8) *std.Build.Step.Run {
    const stem = std.fs.path.stem(path);
    const name = if (std.mem.eql(u8, command, "test")) b.fmt("{s}-test", .{stem}) else stem;
    if ((program_names.getOrPut(b.allocator, name) catch @panic("OOM")).found_existing) {
        std.debug.panic("two test programs are called '{s}'", .{name});
    }
    const run = b.addRunArtifact(exe);
    run.addArg(command);
    run.addFileArg(b.path(path));
    run.setCwd(b.path("."));
    // What the programs import.
    for ([_][]const u8{ "tests/run/import", "tests/run/import/more", "tests/panic/import", "tests/testing", "compiler", "compiler/checker" }) |directory| {
        for (sourceFiles(b, directory)) |file| run.addFileInput(b.path(file));
    }
    run.addFileInput(b.path("tests/run/import/notes.txt"));
    run.addFileInput(b.path("src/runtime.h"));
    return run;
}

fn sourceFiles(b: *std.Build, directory: []const u8) []const []const u8 {
    const io = b.graph.io;
    var paths: std.ArrayList([]const u8) = .empty;
    var dir = b.build_root.handle.openDir(io, directory, .{ .iterate = true }) catch @panic("can't open tests");
    defer dir.close(io);
    var files = dir.iterate();
    while (files.next(io) catch @panic("can't list tests")) |file| {
        if (!std.mem.endsWith(u8, file.name, ".omen")) continue;
        paths.append(b.allocator, b.pathJoin(&.{ directory, file.name })) catch @panic("OOM");
    }
    return paths.items;
}

fn readFile(b: *std.Build, path: []const u8) []const u8 {
    return b.build_root.handle.readFileAlloc(b.graph.io, path, b.allocator, .unlimited) catch @panic("can't read test");
}

/// `//= 1 2` means that the program prints 1 and then 2, on separate lines, and
/// `//== 1 2` that it prints all of it on one line.
fn expectedOutput(b: *std.Build, path: []const u8) []const u8 {
    var output: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, readFile(b, path), '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "//== ")) |i| {
            output.print(b.allocator, "{s}\n", .{line[i + 5 ..]}) catch @panic("OOM");
        }
        const start = std.mem.indexOf(u8, line, "//= ") orelse continue;
        var values = std.mem.splitScalar(u8, line[start + 4 ..], ' ');
        while (values.next()) |value| output.print(b.allocator, "{s}\n", .{value}) catch @panic("OOM");
    }
    return output.items;
}
