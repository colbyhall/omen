//! Every file of a program. Each has its own range of positions, so a position
//! alone says which file it is in.

const std = @import("std");

const Target = @import("target.zig").Target;

const Allocator = std.mem.Allocator;

/// Written for each build.
const builtin_path = "<builtin>/builtin.lang";

/// The standard library is part of the compiler.
const std_directory = "<std>";
const std_files = std.StaticStringMap([]const u8).initComptime(.{
    .{ std_directory ++ "/std.lang", @embedFile("std/std.lang") },
    .{ std_directory ++ "/algo.lang", @embedFile("std/algo.lang") },
    .{ std_directory ++ "/array_list.lang", @embedFile("std/array_list.lang") },
    .{ std_directory ++ "/c.lang", @embedFile("std/c.lang") },
    .{ std_directory ++ "/debug.lang", @embedFile("std/debug.lang") },
    .{ std_directory ++ "/float.lang", @embedFile("std/float.lang") },
    .{ std_directory ++ "/float_table.lang", @embedFile("std/float_table.lang") },
    .{ std_directory ++ "/fmt.lang", @embedFile("std/fmt.lang") },
    .{ std_directory ++ "/fs.lang", @embedFile("std/fs.lang") },
    .{ std_directory ++ "/hash.lang", @embedFile("std/hash.lang") },
    .{ std_directory ++ "/hash_map.lang", @embedFile("std/hash_map.lang") },
    .{ std_directory ++ "/heap.lang", @embedFile("std/heap.lang") },
    .{ std_directory ++ "/io.lang", @embedFile("std/io.lang") },
    .{ std_directory ++ "/math.lang", @embedFile("std/math.lang") },
    .{ std_directory ++ "/mem.lang", @embedFile("std/mem.lang") },
    .{ std_directory ++ "/os.lang", @embedFile("std/os.lang") },
    .{ std_directory ++ "/panic.lang", @embedFile("std/panic.lang") },
    .{ std_directory ++ "/process.lang", @embedFile("std/process.lang") },
    .{ std_directory ++ "/string.lang", @embedFile("std/string.lang") },
    .{ std_directory ++ "/testing.lang", @embedFile("std/testing.lang") },
});

pub const std_paths = std_files.keys();
/// What `@import("std")` is.
pub const std_path = std_directory ++ "/std.lang";

pub fn stdSource(path: []const u8) ?[]const u8 {
    return std_files.get(path);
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
