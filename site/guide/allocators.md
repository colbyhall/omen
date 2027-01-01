# Allocators

The variables of a function are gone when it returns, and an array needs a length that is known early. For everything else you ask an allocator for memory, and give it back when you're done.

```omen
const std = @import("std");

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;

    const count: usize = 5;
    const squares = try(.ok) gpa.alloc(u32, count);
    defer gpa.free(squares);

    for *square, n in squares, 1..=5 { square.* = n * n; }
    std.io.print("{any}\n", .{squares});
    return .ok;
};
```

```output
&.{ 1, 4, 9, 16, 25 }
```

`gpa.alloc(u32, count)` asks for a slice with room for that many. There may not be enough memory, so the answer is a result, and [`try`](errors.md) takes the slice out of it. `std.mem.Result(T)` is short for a `std.Result` whose only error is `.out_of_memory`. That's what `main` returns here, and then the program ends with a message if there is none.

What is in it at first can be anything, so give every item a value before you read it. `gpa.free` gives the memory back. [`defer`](defer.md) runs that at the end of the block, so the two lines can stand next to each other.

`std.heap.default` gets its memory from the system. The name `gpa` is short for "general purpose allocator", and it's what everything in the library calls it.

## Say who allocates

There is no memory behind your back. A function that needs some takes an allocator as a parameter, so you can see at the call that it does.

```omen
const std = @import("std");
const Allocator = std.mem.Allocator;

// The caller frees the result.
const repeat = fn(gpa: Allocator, text: []const u8, count: usize) std.mem.Result([]u8) {
    const result = try(.ok) gpa.alloc(u8, text.len * count);
    for i in 0..count {
        const start = i * text.len;
        std.mem.copy(u8, result[start..start + text.len], text);
    }
    return .ok(result);
};

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;
    const call = try(.ok) repeat(gpa, "caw ", 3);
    defer gpa.free(call);
    std.io.print("{s}\n", .{call});
    return .ok;
};
```

```output
caw caw caw
```

This is the pattern to follow: if a function returns new memory, whoever called it has to free it. The comment says so, since the type can't. The whole library works like this, for example `std.fmt.alloc` or `std.fs.read`. If a function takes no allocator, there is nothing to free afterwards.

## When there is none left

On a large computer, you may never see this happen. On a small one, on the web, or with a size that came from a broken file, you do. Then it's an error like any other one, and each part of the program can decide what to do:

- Pass it on with `try(.ok)`, which is right nearly everywhere. What you have to clean up is in a `defer` or a `defer(.err)` already.
- Handle it where there is a way to go on: close a document, do without a cache, or refuse that one file.

What failed has changed nothing. A list that couldn't grow still has all its items, and you can go on using it. To say that a function has other errors too, [put them together](errors.md#errors-from-several-places) with `std.Errors`.

## One value

`create` makes room for a single value and returns a pointer, and `destroy` gives that back. It's for values that have to outlive the function that makes them, and stay where they are.

```omen
const std = @import("std");
const Allocator = std.mem.Allocator;

const Plate = struct { number: u32, below: ?*Plate };

const Stack = struct {
    top: ?*Plate = .none,

    const push = fn(self: *Stack, gpa: Allocator, number: u32) std.mem.Result(void) {
        const plate = try(.ok) gpa.create(Plate);
        plate.* = .{ .number = number, .below = self.top };
        self.top = .some(plate);
        return .ok;
    };

    const pop = fn(self: *Stack, gpa: Allocator) ?u32 {
        const plate = try(.some) self.top;
        defer gpa.destroy(plate);
        self.top = plate.below;
        return .some(plate.number);
    };
};

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;
    var stack: Stack = .{};
    for number in 1..=3 { try(.ok) stack.push(gpa, number); }
    while const .some(number) = stack.pop(gpa) { std.io.print("{d}\n", .{number}); }
    return .ok;
};
```

```output
3
2
1
```

In a real program, a `std.ArrayList` does the same with less work. It has one block of memory for all its items, and asks for a larger one when that is full.

## All at once

Often many small pieces are needed for the same time: while a file is read, or while one frame of a game is drawn. An arena hands them out, and frees all of them together. Then you don't have to think about each of them.

```omen
const std = @import("std");

const main = fn() std.mem.Result(void) {
    var arena: std.heap.Arena = .init(std.heap.default);
    defer arena.deinit();
    const gpa = arena.allocator();

    var lines: std.ArrayList([]const u8) = .empty;
    for n in 1..=3 {
        try(.ok) lines.append(gpa, try(.ok) std.fmt.alloc(gpa, "{d} times 7 is {d}", .{ n, n * 7 }));
    }
    std.io.print("{s}\n", .{try(.ok) std.string.join(gpa, lines.items, "\n")});
    return .ok;
};
```

```output
1 times 7 is 7
2 times 7 is 14
3 times 7 is 21
```

Nothing in here is freed by itself, and yet nothing is left at the end. The functions that you call don't know the difference, because an arena is used through the same `std.mem.Allocator`. You can write an allocator of your own in the same way.

The price is that the memory is in use until the end. For something that runs for a long time and always needs more, use an arena for each round, or free the pieces.

## What can go wrong

You decide when memory is freed, so you can also get it wrong:

- **You forget it.** The program keeps on using more memory. For one that is done after a second, that may not even matter.
- **You free it twice**, or something that didn't come from this allocator.
- **You use it after that.** This is the worst one, since it may seem to work for a long time.

Tests find most of these. In a `test`, use `std.testing.gpa`. It counts what it hands out, and fills what is freed with nonsense, so that using it is easier to notice.

```omen part
test "repeat" {
    const gpa = std.testing.gpa;
    const call = try(.ok) repeat(gpa, "ab", 2);
    @expectEqual(call, "abab");
}
```

This one forgets to free `call`, and `omen test` says so:

```
failed: repeat
    1 allocation(s) with 4 byte(s) weren't freed
0 passed, 1 failed
```

And what does a function do when there's no memory? `std.testing.Failing` is an allocator that hands out something as often as you say, and then has nothing left:

```omen part
test "repeat without memory" {
    var failing: std.testing.Failing = .{ .left = 0 };
    @expectEqual(repeat(failing.allocator(), "ab", 2), .err(.out_of_memory));
}
```
