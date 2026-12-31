# Pointers and slices

A pointer says where a value is. A slice says where several are, and how many. Neither of them keeps what it leads to.

```omen
const std = @import("std");

const main = fn() void {
    var score: u32 = 10;
    const p = &score;
    p.* += 5;
    std.io.print("{d}\n", .{score});
};
```

```output
15
```

`&score` makes a pointer, and `p.*` is what it leads to. Its type here is `*u32`. For a struct you don't need the `.*` to get at a field: `p.x` works for a `*Point` just as it does for a `Point`.

## Only for looking

Through a `*T` you can change the value, and through a `*const T` only look at it. A function shows with this what it does with something you give it:

```omen
const std = @import("std");

const Player = struct { name: []const u8, health: u32 = 100 };

const show = fn(player: *const Player) void {
    std.io.print("{s} has {d}\n", .{ player.name, player.health });
};

const hit = fn(player: *Player, damage: u32) void {
    player.health -|= damage;
};

const main = fn() void {
    var player: Player = .{ .name = "Ada" };
    hit(&player, 30);
    show(&player);
};
```

```output
Ada has 70
```

A `*T` can go wherever a `*const T` is wanted, but not the other way around. And `&` of a `const` is always a `*const T`.

## Arrays

An array has a fixed length, which is a part of its type: `[4]u8` and `[5]u8` are two different types. With `[_]`, the compiler counts for you. Like a struct, an array is a value, so another variable gets a copy of all of it.

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    const days: [_]u32 = .{ 31, 28, 31 };
    var leap = days;
    leap[1] += 1;
    print("{any}\n{any}\n", .{ days, leap });

    // The same value everywhere, and one array in another.
    var board: [2][3]u8 = @splat(@splat('.'));
    board[1][2] = '#';
    for row in board { print("{s}\n", .{row[0..]}); }
};
```

```output
.{ 31, 28, 31 }
.{ 31, 29, 31 }
...
..#
```

## Slices

Most functions shouldn't care how long a list is, or whether it's an array. They take a slice, which is a pointer to the first item together with the length.

```omen
const std = @import("std");
const print = std.io.print;

const total = fn(items: []const u32) u32 {
    var sum: u32 = 0;
    for item in items { sum += item; }
    return sum;
};

const main = fn() void {
    var sales: [_]u32 = .{ 5, 8, 2, 9 };
    print("{d} in all\n", .{total(&sales)});
    print("{d} in the middle\n", .{total(sales[1..3])});
    print("{d} at the end\n", .{total(sales[2..])});

    // It's no copy, so this changes the array.
    const first = sales[0..2];
    first[0] = 100;
    print("{any}, {d} items in 'first'\n", .{ sales, first.len });
};
```

```output
24 in all
10 in the middle
11 at the end
.{ 100, 8, 2, 9 }, 2 items in 'first'
```

`sales[1..3]` starts at index 1 and stops before 3. A pointer to an array, like `&sales`, turns into a slice by itself.

A `[]const T` can only be looked at, just like a `*const T`. A text is a `[]const u8`: its bytes, in UTF-8. There is no zero at its end as there is in C, because the slice knows its length.

An index is always checked. This program has one that is too large:

```omen broken
const std = @import("std");

const main = fn() void {
    const birds: [_][]const u8 = .{ "crow", "owl", "wren" };
    var i: usize = 0;
    while i <= birds.len {
        std.io.print("{s}\n", .{birds[i]});
        i += 1;
    }
};
```

```output
crow
owl
wren
line 7: panic: there is no item 3, since the length is 3
```

## How long it lasts

A pointer doesn't keep anything alive. The variables of a function are gone when it returns, so a pointer to one of them must not get out:

```omen broken
const std = @import("std");

const make_score = fn() *u32 {
    var score: u32 = 10;
    return &score;
};

const main = fn() void {
    std.io.print("{d}\n", .{make_score().*});
};
```

```output
line 5: error: 'score' is gone once this function returns, so a pointer to it can't be returned
        return &score;
               ^^^^^^
```

The compiler looks at what is written in the `return`, also inside of a struct or a `.some(…)`. But it doesn't follow variables. With `const p = &score;` and then `return p;`, it says nothing, and the program is just as wrong. It may even seem to work, until something else uses the same memory. The same goes for a pointer into a list that has grown since and moved somewhere else.

So ask of every pointer that you return or keep: who has the value, and is it still there when I look? There are three good answers:

- **The caller has it.** They gave you a pointer, and you return one to the same thing, or to a part of it.
- **It's there all the time.** That goes for whatever is outside of any function, and for everything that is known while compiling, like the text `"crow"` or the list `&.{ 1, 2, 3 }`.
- **Somebody asked for the memory**, and has to give it back. That's the [next chapter](allocators.md).

If it's small, there's a fourth one, which is the easiest: return the value itself.

## Without a length

There is also `[*]T`, a pointer to the first of several items that doesn't know how many there are. Nothing can check its indexes, so it's mostly for C, and for writing things like allocators. `p[0..count]` makes a slice of it.
