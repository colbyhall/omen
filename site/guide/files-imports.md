# Files and imports

Once a program gets larger, you split it into files. This chapter is about that, and about reading and writing other files.

## A file is a struct

`@import` returns a whole file as one value, and what's in it has a name after the dot. You have used that all along: `std` is a file like any other, and so is `std.string`.

So splitting a program is nothing new. This one has a struct with a `pub` function in it, and another one that only the struct itself should use:

```omen
const std = @import("std");

const scores = struct {
    pub const total = fn(points: []const u32) u32 {
        var sum: u32 = 0;
        for p in points { sum += capped(p); }
        return sum;
    };
    // Nobody gets more than 10 for one try.
    const capped = fn(p: u32) u32 { return std.algo.min(p, 10); };
};

const main = fn() void {
    std.io.print("{d}\n", .{scores.total(&.{ 3, 4, 15 })});
};
```

```output
17
```

Now put what's between the braces into a file called `scores.omen`, together with a line that imports `std`. In the program, this is left of the struct, and nothing else changes:

```omen part
const scores = @import("scores.omen");
```

## A program in two files

Here is one for a birdwatcher. `sightings.omen` reads lines like `crow 12`:

```omen part
//! Reads lists of birds, with lines like "crow 12".

const std = @import("std");

pub const Sighting = struct { bird: []const u8, count: u32 };

/// `.none` if the line doesn't look like one.
pub const parse = fn(line: []const u8) ?Sighting {
    const parts = try(.some) std.string.cut(line, " ");
    return .some(.{ .bird = parts.before, .count = try(.some) number(parts.after) });
};

const number = fn(text: []const u8) ?u32 {
    return std.fmt.parse_int(u32, std.string.trim(text));
};
```

`watch.omen` uses it. The path starts at the folder of the file it's written in:

```omen part
const std = @import("std");
const sightings = @import("sightings.omen");
const Sighting = sightings.Sighting;

const main = fn() void {
    const first: Sighting = .{ .bird = "owl", .count = 1 };
    std.io.print("{any}\n", .{first});
    std.io.print("{any}\n", .{sightings.parse("crow 12")});
    std.io.print("{any}\n", .{sightings.parse("no birds today")});
};
```

`omen run watch.omen` finds the other file by itself, and prints:

```
.{ .bird = "owl", .count = 1 }
.some(.{ .bird = "crow", .count = 12 })
.none
```

- Only what's `pub` can be used from another file. `number` isn't, so you can change it later without looking anywhere else.
- To write less, give things a shorter name, as with `Sighting`. Each name in a file is declared there, so you can always see where it's from.
- Files can import each other, also in a circle. A file that's imported twice is still there only once, and importing it doesn't run anything.

A comment with `///` says what the next thing is for, and one with `//!` is about the whole file. `omen docs sightings.omen` makes pages like the [library](../std/index.html) out of them.

## Put a file into the program

`@embedFile` is for files that aren't code. The compiler reads the file, and the program has its bytes as a text. So the file doesn't have to be there when the program runs.

```omen part
const list = @embedFile("march.txt");
```

## Read a file

`std.fs` is for the files that are there when the program runs. Say that `march.txt` has these lines:

```
crow 12
wren 7
it rained
crow 30
```

This is `total.omen`. It gets the name of a file, and adds up the birds in it:

```omen part
const std = @import("std");
const sightings = @import("sightings.omen");

const main = fn() std.mem.Result(void) {
    var arena: std.heap.Arena = .init(std.heap.default);
    defer arena.deinit();
    const gpa = arena.allocator();

    const args = try(.ok) std.process.args(gpa);
    if args.len != 2 {
        std.debug.print("usage: {s} <file>\n", .{args[0]});
        std.process.exit(2);
    }

    const .ok(text) = std.fs.read(gpa, args[1]) else .err(problem) {
        std.debug.print("can't read {s}: {any}\n", .{ args[1], problem });
        std.process.exit(1);
    };

    var total: u32 = 0;
    var lines = std.string.lines(text);
    while const .some(line) = lines.next() {
        const .some(found) = sightings.parse(line) else {
            std.debug.print("skipped: {s}\n", .{line});
            continue;
        };
        total += found.count;
    }
    std.io.print("{d} birds\n", .{total});
    return .ok;
};
```

What follows the `--` goes to the program, so this is how you run it:

```sh
omen run total.omen -- march.txt
```

```
skipped: it rained
49 birds
```

- `fs.read` returns everything in the file. It needs memory for that, and here an [arena](allocators.md) frees all of it at the end.
- Much can go wrong with files, even in a program that is right. So it returns a [result](errors.md), and the error says what happened. Without the file, the program prints `can't read march.txt: .not_found`. That there is no memory for it is one of these errors too.
- `args[0]` is the name of the program itself. What you gave it comes after that.
- `std.debug.print` is for messages to whoever runs it. They go to another place than the result, so they aren't mixed if you send the result to a file.

## Write a file

`std.fs.write("birds.txt", text)` makes a file, or replaces what was in it. If you have many small pieces, open the file, and let a writer collect them:

```omen part
const std = @import("std");
const fs = std.fs;

const path = "omen-out/reports/birds.txt";

const save = fn() fs.Result(void) {
    try(.ok) fs.make_path("omen-out/reports");

    const file = try(.ok) fs.File.open(path, .writing);
    defer file.close();
    var writer = file.writer();
    for count in 1..=3 { writer.print("crow {d}\n", .{count * 10}); }
    return writer.flush();
};

const main = fn() void {
    if const .err(problem) = save() {
        std.debug.print("can't write {s}: {any}\n", .{ path, problem });
        std.process.exit(1);
    }
    const .ok(info) = fs.info(path) else { return; };
    std.io.print("{d} bytes\n", .{info.size});
};
```

It prints `24 bytes`. Don't forget the `flush` at the end, which writes what is still waiting. It also returns the first error there was, so you don't need to check each `print`.

There is more in [`std.fs`](../std/std.fs.html), for example to list a folder, or to move and remove files. None of it works on a web page, which has no files, so most programs in this chapter can't be run here.
