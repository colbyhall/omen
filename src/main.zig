const std = @import("std");
const Io = std.Io;
const Tokenizer = @import("tokenizer.zig").Tokenizer;
const parser = @import("parser.zig");
const dump = @import("dump.zig");

const usage =
    \\usage: lang <command> <file>
    \\
    \\  tokens  print the file's tokens
    \\  parse   print the file's syntax tree
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;

    var err_buffer: [1024]u8 = undefined;
    var err_writer: Io.File.Writer = .initStreaming(.stderr(), io, &err_buffer);
    const err = &err_writer.interface;
    defer err.flush() catch {};

    const args = try init.minimal.args.toSlice(arena);
    const Command = enum { tokens, parse };
    const command = if (args.len == 3) std.meta.stringToEnum(Command, args[1]) else null;
    if (command == null) {
        try err.writeAll(usage);
        return 2;
    }

    const path = args[2];
    const limit: Io.Limit = .limited(std.math.maxInt(u32));
    const source = Io.Dir.cwd().readFileAlloc(io, path, arena, limit) catch |e| {
        try err.print("can't read {s}: {t}\n", .{ path, e });
        return 1;
    };

    var out_buffer: [4096]u8 = undefined;
    var out_writer: Io.File.Writer = .initStreaming(.stdout(), io, &out_buffer);
    const out = &out_writer.interface;

    switch (command.?) {
        .tokens => {
            var tokenizer: Tokenizer = .{ .source = source };
            while (true) {
                const token = tokenizer.next();
                try out.print("{t} {s}\n", .{ token.tag, token.text(source) });
                if (token.tag == .eof) break;
            }
        },
        .parse => {
            var diagnostic: parser.Diagnostic = undefined;
            const tree = parser.parse(arena, source, &diagnostic) catch |e| switch (e) {
                error.OutOfMemory => return e,
                error.ParseFailed => {
                    try printDiagnostic(err, path, source, diagnostic);
                    return 1;
                },
            };
            try dump.file(out, tree);
        },
    }
    try out.flush();
    return 0;
}

fn printDiagnostic(w: *Io.Writer, path: []const u8, source: []const u8, diagnostic: parser.Diagnostic) !void {
    const start = @min(diagnostic.span.start, source.len);
    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..start], '\n')) |i| i + 1 else 0;
    const line_end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
    const line_number = std.mem.count(u8, source[0..line_start], "\n") + 1;

    try w.print("{s}:{d}:{d}: error: {s}\n", .{ path, line_number, start - line_start + 1, diagnostic.message });
    try w.print("    {s}\n    ", .{source[line_start..line_end]});
    // Keep tabs so the marker lines up.
    for (source[line_start..start]) |c| try w.writeByte(if (c == '\t') '\t' else ' ');
    const end = @min(diagnostic.span.end, line_end);
    try w.splatByteAll('^', @max(1, end -| start));
    try w.writeByte('\n');
}

test {
    _ = @import("tokenizer.zig");
    _ = @import("parser_test.zig");
}
