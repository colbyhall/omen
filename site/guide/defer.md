# Defer

`defer` runs something when a block ends, whichever way it ends. This way, cleaning up can be written right next to what needs it.

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    print("open the door\n", .{});
    defer print("close the door\n", .{});

    print("light the lamp\n", .{});
    defer print("put out the lamp\n", .{});

    print("read a book\n", .{});
};
```

```output
open the door
light the lamp
read a book
put out the lamp
close the door
```

The last one runs first. That's the right way around, because what comes later often needs what was there before.

## Every way out

A function with several places to return would have to clean up at each of them. One is easily forgotten, most of all when it's added later. A `defer` is for all of them.

```omen
const std = @import("std");
const print = std.io.print;

const WordError = std.Errors(&.{ std.mem.Error, union(enum) { secret } });

const count_words = fn(gpa: std.mem.Allocator, text: []const u8) std.Result(usize, WordError) {
    const lower = try(.ok) std.string.to_lower(gpa, text);
    defer {
        gpa.free(lower);
        print("(freed) ", .{});
    }

    if std.string.contains(lower, "secret") { return .err(.secret); }
    var count: usize = 0;
    var words = std.string.words(lower);
    while words.next() != .none { count += 1; }
    return .ok(count);
};

const main = fn() void {
    const gpa = std.heap.default;
    print("{any}\n", .{count_words(gpa, "The crow and the wren")});
    print("{any}\n", .{count_words(gpa, "A SECRET plan")});
};
```

```output
(freed) .ok(5)
(freed) .err(.secret)
```

It belongs to the block that it's in, and not to the whole function. In a loop, it runs at the end of each round, also after a `continue` or a `break`.

What you `return` is worked out before. So the `count` in here is safe, even if the `defer` changed it.

## Only when it went wrong

Sometimes a function makes something and returns it. Then it must not free it, except when something fails on the way. That's what the pattern in `defer(.err)` is for: it only runs when the function returns something that fits.

```omen
const std = @import("std");
const print = std.io.print;
const Allocator = std.mem.Allocator;

const Image = struct {
    width: usize,
    pixels: []u8,

    // The caller has to call 'deinit'.
    const init = fn(gpa: Allocator, width: usize, data: []const u8) std.Result(Image, []const u8) {
        const .ok(pixels) = gpa.alloc(u8, data.len) else { return .err("there is no memory left"); };
        defer(.err) {
            gpa.free(pixels);
            print("(freed) ", .{});
        }

        if data.len % width != 0 { return .err("the last row isn't complete"); }
        for *pixel, c in pixels, data {
            pixel.* = switch c {
                '.' => 0,
                '#' => 255,
                _ => return .err("only '.' and '#' are pixels"),
            };
        }
        return .ok(.{ .width = width, .pixels = pixels });
    };

    const deinit = fn(self: Image, gpa: Allocator) void { gpa.free(self.pixels); };
};

const try_it = fn(gpa: Allocator, data: []const u8) void {
    const .ok(image) = Image.init(gpa, 3, data) else .err(message) {
        print("{s}\n", .{message});
        return;
    };
    defer image.deinit(gpa);
    print("{d} rows\n", .{image.pixels.len / image.width});
};

const main = fn() void {
    const gpa = std.heap.default;
    try_it(gpa, ".#.###");
    try_it(gpa, ".#.#");
    try_it(gpa, ".#.#x#");
};
```

```output
2 rows
(freed) the last row isn't complete
(freed) only '.' and '#' are pixels
```

It also runs when a `try` returns the error. For a function that returns a `?T`, write `defer(.none)`.

## Init and deinit

There are no destructors, so nothing is cleaned up unless you say it. By habit, a type that has something to give back has two functions: one that makes it, often called `init`, and `deinit`, which gives everything back. When you see the first one, write the `defer` for the second right after it, as with `image` above.

## What it can't do

A `defer` can't leave the block a second time, so there's no `return`, and no `break` out of it. And it only runs when the block ends. If the program stops because of a mistake, or with `@panic`, it doesn't, and the system takes back the memory.
