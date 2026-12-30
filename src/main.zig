const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Tokenizer = @import("tokenizer.zig").Tokenizer;
const ast = @import("ast.zig");
const parser = @import("parser.zig");
const dump = @import("dump.zig");
const checker = @import("checker.zig");
const c = @import("c.zig");
const files_ = @import("files.zig");

const Files = files_.Files;
const Target = @import("target.zig").Target;

const usage =
    \\usage: lang <command> [--target <system>] <file> [for the C compiler...] [-- arguments...]
    \\
    \\  run     compile the file and run it
    \\  build   compile the file to lang-out/
    \\  c       print the generated C
    \\  parse   print the syntax tree
    \\  tokens  print the tokens
    \\
    \\'run' and 'build' pass whatever follows the file to the C compiler, such as
    \\'-lsqlite3' for a library or 'helper.c' for more code. With 'run', what follows
    \\'--' goes to the program.
    \\
    \\'--target' is for 'c'. A system is like 'aarch64-macos' or 'x86_64-linux', and
    \\this one if it is left out.
    \\
;

const Command = enum { run, build, c, parse, tokens };

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;

    var err_buffer: [1024]u8 = undefined;
    var err_writer: Io.File.Writer = .initStreaming(.stderr(), io, &err_buffer);
    const err = &err_writer.interface;
    defer err.flush() catch {};

    const args = try init.minimal.args.toSlice(arena);
    const command = (if (args.len >= 3) std.meta.stringToEnum(Command, args[1]) else null) orelse {
        try err.writeAll(usage);
        return 2;
    };
    var rest = args[2..];
    var target: Target = .host;
    if (std.mem.eql(u8, rest[0], "--target")) {
        if (rest.len < 3) {
            try err.writeAll(usage);
            return 2;
        }
        target = Target.parse(rest[1]) orelse {
            try err.print("'{s}' isn't a system that lang knows, like 'aarch64-macos' or 'x86_64-linux'\n", .{rest[1]});
            return 2;
        };
        if ((command == .run or command == .build) and !std.meta.eql(target, Target.host)) {
            try err.print("'{t}' only works for this system, {f}; 'lang c' prints the C for {f}\n", .{ command, Target.host, target });
            return 2;
        }
        rest = rest[2..];
    }
    var for_cc = rest[1..];
    var for_program: []const [:0]const u8 = &.{};
    for (for_cc, 0..) |arg, i| {
        if (!std.mem.eql(u8, arg, "--")) continue;
        if (command != .run) {
            try err.writeAll(usage);
            return 2;
        }
        for_program = for_cc[i + 1 ..];
        for_cc = for_cc[0..i];
        break;
    }
    if (for_cc.len > 0 and command != .run and command != .build) {
        try err.writeAll(usage);
        return 2;
    }

    const path = rest[0];
    const limit: Io.Limit = .limited(std.math.maxInt(u32));
    const source = Io.Dir.cwd().readFileAlloc(io, path, arena, limit) catch |e| {
        try err.print("can't read {s}: {t}\n", .{ path, e });
        return 1;
    };

    var out_buffer: [4096]u8 = undefined;
    var out_writer: Io.File.Writer = .initStreaming(.stdout(), io, &out_buffer);
    const out = &out_writer.interface;

    if (command == .tokens) {
        var tokenizer: Tokenizer = .{ .source = source };
        while (true) {
            const token = tokenizer.next();
            try out.print("{t} {s}\n", .{ token.tag, token.text(source) });
            if (token.tag == .eof) break;
        }
        try out.flush();
        return 0;
    }

    var files: Files = .{ .arena = arena, .context = &io, .read = readFile, .target = target };
    if (try files.add(path, source) == null) {
        try err.print("{s} is too big\n", .{path});
        return 1;
    }
    var diagnostics: std.ArrayList(parser.Diagnostic) = .empty;
    if (command == .parse) {
        var diagnostic: parser.Diagnostic = undefined;
        const tree = parser.parse(arena, source, 0, &diagnostic) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.ParseFailed => {
                try printDiagnostic(err, &files, diagnostic);
                return 1;
            },
        };
        try dump.file(out, tree);
        try out.flush();
        return 0;
    }

    const generated = try compileToC(arena, &files, &diagnostics) orelse {
        for (diagnostics.items) |diagnostic| try printDiagnostic(err, &files, diagnostic);
        return 1;
    };
    if (command == .c) {
        try out.writeAll(generated);
        try out.flush();
        return 0;
    }

    const name = std.fs.path.stem(path);
    const c_path = try std.fmt.allocPrint(arena, "lang-out/{s}.c", .{name});
    const exe_path = try std.fmt.allocPrint(arena, "lang-out/{s}", .{name});
    try Io.Dir.cwd().createDirPath(io, "lang-out");
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = c_path, .data = generated });

    // `-ffp-contract=off` stops C from changing how decimals are rounded, and
    // `-fno-strict-aliasing` lets memory be used as another type.
    var cc: std.ArrayList([]const u8) = .empty;
    try cc.appendSlice(arena, &.{ "cc", "-std=c11", "-O1", "-w", "-ffp-contract=off", "-fno-strict-aliasing", "-o", exe_path, c_path });
    for (for_cc) |arg| try cc.append(arena, arg);
    try cc.append(arena, "-lm");
    const cc_status = runProgram(io, cc.items) catch |e| {
        try err.print("can't run the C compiler 'cc': {t}\n", .{e});
        return 1;
    };
    if (cc_status != 0) {
        // Only the linker knows whether a C function exists.
        const uses_c = for_cc.len > 0 or std.mem.indexOf(u8, generated, "\nextern ") != null;
        if (uses_c) {
            try err.writeAll("can't build this with C; check the names of the 'extern fn's, and that their libraries are given\n");
        } else {
            try err.print("the C compiler rejected {s}; this is a bug in lang\n", .{c_path});
        }
        return 1;
    }
    if (command == .build) return 0;
    var program: std.ArrayList([]const u8) = .empty;
    try program.append(arena, exe_path);
    for (for_program) |arg| try program.append(arena, arg);
    return try runProgram(io, program.items);
}

/// Returns the exit code, using the shell's convention for signals.
fn runProgram(io: Io, argv: []const []const u8) !u8 {
    var child = try std.process.spawn(io, .{ .argv = argv });
    return switch (try child.wait(io)) {
        .exited => |code| code,
        .signal => |signal| 128 +| @as(u8, @truncate(@intFromEnum(signal))),
        else => 1,
    };
}

fn readFile(context: *const anyopaque, arena: Allocator, path: []const u8) ?[]const u8 {
    const io: *const Io = @ptrCast(@alignCast(context));
    return Io.Dir.cwd().readFileAlloc(io.*, path, arena, .limited(std.math.maxInt(u32))) catch null;
}

/// Compiles the first file and whatever it imports. Returns null after adding
/// to `diagnostics` if the program has mistakes.
pub fn compileToC(
    arena: Allocator,
    files: *Files,
    diagnostics: *std.ArrayList(parser.Diagnostic),
) error{OutOfMemory}!?[]const u8 {
    // Code that runs while compiling can be deeply recursive, which the
    // normal stack has no room for.
    var result: error{OutOfMemory}!?[]const u8 = null;
    const thread = std.Thread.spawn(.{ .stack_size = 1 << 30 }, checkAndGenerate, .{
        &result, arena, files, diagnostics,
    }) catch return error.OutOfMemory;
    thread.join();
    return result;
}

fn checkAndGenerate(
    result: *error{OutOfMemory}!?[]const u8,
    arena: Allocator,
    files: *Files,
    diagnostics: *std.ArrayList(parser.Diagnostic),
) void {
    const program = checker.check(arena, files, diagnostics) catch |e| {
        result.* = e;
        return;
    };
    result.* = if (program) |p| (c.generate(arena, p, files) catch |e| e) else null;
}

fn printDiagnostic(w: *Io.Writer, files: *const Files, diagnostic: parser.Diagnostic) !void {
    try printMessage(w, files, diagnostic.span, "error", diagnostic.message);
    for (diagnostic.trace) |span| try printMessage(w, files, span, "note", "needed here");
}

fn printMessage(w: *Io.Writer, files: *const Files, span: ast.Span, kind: []const u8, message: []const u8) !void {
    const file = files.find(span.start);
    const source = file.source;
    const at = files.locate(span.start);
    const start = span.start - file.base;
    const line_start = start - (at.column - 1);
    const line_end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;

    try w.print("{s}:{d}:{d}: {s}: {s}\n", .{ file.path, at.line, at.column, kind, message });
    try w.print("    {s}\n    ", .{source[line_start..line_end]});
    // Keep tabs so the marker lines up.
    for (source[line_start..start]) |char| try w.writeByte(if (char == '\t') '\t' else ' ');
    const end = @min(span.end - file.base, line_end);
    try w.splatByteAll('^', @max(1, end -| start));
    try w.writeByte('\n');
}

test {
    _ = @import("tokenizer.zig");
    _ = @import("files.zig");
    _ = @import("parser_test.zig");
    _ = @import("checker_test.zig");
}
