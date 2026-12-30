//! Every file of a program. Each has its own range of positions, so a position
//! alone says which file it is in.

const std = @import("std");

const Target = @import("target.zig").Target;

const Allocator = std.mem.Allocator;

/// Written for each build.
const builtin_path = "<builtin>/builtin.lang";

/// The standard library is part of the compiler.
const std_directory = "<std>";
pub const std_files = [_]struct { path: []const u8, source: []const u8 }{
    .{ .path = std_directory ++ "/std.lang", .source = @embedFile("std/std.lang") },
    .{ .path = std_directory ++ "/algo.lang", .source = @embedFile("std/algo.lang") },
    .{ .path = std_directory ++ "/array_list.lang", .source = @embedFile("std/array_list.lang") },
    .{ .path = std_directory ++ "/c.lang", .source = @embedFile("std/c.lang") },
    .{ .path = std_directory ++ "/debug.lang", .source = @embedFile("std/debug.lang") },
    .{ .path = std_directory ++ "/float.lang", .source = @embedFile("std/float.lang") },
    .{ .path = std_directory ++ "/float_table.lang", .source = @embedFile("std/float_table.lang") },
    .{ .path = std_directory ++ "/fmt.lang", .source = @embedFile("std/fmt.lang") },
    .{ .path = std_directory ++ "/fs.lang", .source = @embedFile("std/fs.lang") },
    .{ .path = std_directory ++ "/hash.lang", .source = @embedFile("std/hash.lang") },
    .{ .path = std_directory ++ "/hash_map.lang", .source = @embedFile("std/hash_map.lang") },
    .{ .path = std_directory ++ "/heap.lang", .source = @embedFile("std/heap.lang") },
    .{ .path = std_directory ++ "/io.lang", .source = @embedFile("std/io.lang") },
    .{ .path = std_directory ++ "/math.lang", .source = @embedFile("std/math.lang") },
    .{ .path = std_directory ++ "/mem.lang", .source = @embedFile("std/mem.lang") },
    .{ .path = std_directory ++ "/os.lang", .source = @embedFile("std/os.lang") },
    .{ .path = std_directory ++ "/panic.lang", .source = @embedFile("std/panic.lang") },
    .{ .path = std_directory ++ "/process.lang", .source = @embedFile("std/process.lang") },
    .{ .path = std_directory ++ "/string.lang", .source = @embedFile("std/string.lang") },
    .{ .path = std_directory ++ "/testing.lang", .source = @embedFile("std/testing.lang") },
};

/// What `@import("std")` is.
pub const std_path = std_directory ++ "/std.lang";

pub fn stdSource(path: []const u8) ?[]const u8 {
    for (std_files) |file| if (std.mem.eql(u8, file.path, path)) return file.source;
    return null;
}

pub const File = struct {
    path: []const u8,
    source: []const u8,
    /// The position of the first byte.
    base: u32,

    pub fn isStd(file: *const File) bool {
        return std.mem.startsWith(u8, file.path, std_directory ++ "/");
    }

    /// `src/list.lang` is called `list`.
    pub fn name(file: *const File) []const u8 {
        return std.fs.path.stem(file.path);
    }
};

/// Lines and columns start at 1.
pub const Location = struct { index: usize, line: usize, column: usize };

pub const Files = struct {
    arena: Allocator,
    list: std.ArrayList(*const File) = .empty,
    contents: std.StringHashMapUnmanaged(?[]const u8) = .empty,
    target: Target = .host,
    /// Whether the program is the tests instead of `main`.
    for_tests: bool = false,
    /// Leaves out what std adds to every program: a failed check only stops the
    /// program, without a message, and there is no `@typeInfo`. This is for
    /// comparing this compiler with the one in compiler/.
    is_bare: bool = false,
    /// Reads a file of the program. Returns null if it can't.
    context: *const anyopaque,
    read_program: *const fn (context: *const anyopaque, arena: Allocator, path: []const u8) ?[]const u8,

    /// Null if there is no room for more positions.
    pub fn add(files: *Files, path: []const u8, source: []const u8) error{OutOfMemory}!?*const File {
        // The position after the last byte belongs to the file too.
        const base = if (files.list.getLastOrNull()) |last| last.base + last.source.len + 1 else 0;
        if (base + source.len >= std.math.maxInt(u32)) return null;
        const file = try files.arena.create(File);
        file.* = .{ .path = path, .source = source, .base = @intCast(base) };
        try files.list.append(files.arena, file);
        return file;
    }

    pub fn load(files: *Files, path: []const u8) error{OutOfMemory}!?*const File {
        if (std.mem.eql(u8, path, builtin_path)) return files.add(path, try files.target.source(files.arena));
        return files.add(path, try files.read(path) orelse return null);
    }

    /// The same file is only read once.
    pub fn read(files: *Files, path: []const u8) error{OutOfMemory}!?[]const u8 {
        if (stdSource(path)) |source| return source;
        const entry = try files.contents.getOrPut(files.arena, path);
        if (!entry.found_existing) entry.value_ptr.* = files.read_program(files.context, files.arena, path);
        return entry.value_ptr.*;
    }

    /// The path of `name` when imported from a file. The same file always gets
    /// the same path.
    pub fn resolve(files: *Files, from: *const File, name: []const u8) error{OutOfMemory}![]const u8 {
        if (std.mem.eql(u8, name, "std")) return std_path;
        if (std.mem.eql(u8, name, "builtin")) return builtin_path;
        return files.resolvePath(from, name);
    }

    /// The same, for a file that isn't necessarily a program.
    pub fn resolvePath(files: *Files, from: *const File, name: []const u8) error{OutOfMemory}![]const u8 {
        return std.fs.path.resolvePosix(files.arena, &.{ std.fs.path.dirnamePosix(from.path) orelse "", name });
    }

    fn indexOf(files: *const Files, position: u32) usize {
        var index = files.list.items.len - 1;
        while (files.list.items[index].base > position) index -= 1;
        return index;
    }

    pub fn find(files: *const Files, position: u32) *const File {
        return files.list.items[files.indexOf(position)];
    }

    pub fn locate(files: *const Files, position: u32) Location {
        const index = files.indexOf(position);
        const file = files.list.items[index];
        const before = file.source[0..@min(position - file.base, file.source.len)];
        const line_start = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |i| i + 1 else 0;
        return .{
            .index = index,
            .line = std.mem.count(u8, before, "\n") + 1,
            .column = before.len - line_start + 1,
        };
    }
};
