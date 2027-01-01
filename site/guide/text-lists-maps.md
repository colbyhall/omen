# Text, lists and maps

Most programs read some text, collect things in a list, and look them up by name. The library has what you need for that, and all of it is written in Omen.

```omen
const std = @import("std");
const print = std.io.print;

const report =
    "crow 12\n"
    "wren 7\n"
    "crow 30\n";

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;
    var seen: std.HashMap([]const u8, u32) = .empty;
    defer seen.deinit(gpa);

    var lines = std.string.lines(report);
    while const .some(line) = lines.next() {
        const .some(parts) = std.string.cut(line, " ") else { continue; };
        const .some(number) = std.fmt.parse_int(u32, parts.after) else { continue; };
        const count = try(.ok) seen.get_or_put(gpa, parts.before, 0);
        count.* += number;
    }
    for name in &.{ "crow", "wren", "owl" } {
        if const .some(count) = seen.get(name) {
            print("{s}: {d}\n", .{ name, count });
        } else {
            print("no {s}\n", .{name});
        }
    }
    return .ok;
};
```

```output
crow: 42
wren: 7
no owl
```

Whatever may need memory can [fail](allocators.md#when-there-is-none-left), so there is a `try(.ok)` in front of it, and `main` returns a result.

The rest of this chapter goes through the parts of it: the text, the list, and the map.

## Text is a slice of bytes

There is no special type for text. It's a `[]const u8`: where some bytes start, and how many there are. So everything that works for [slices](pointers.md) works here. `text.len` is the length, and `text[0..4]` is a part of it, without a copy.

```omen
const std = @import("std");
const string = std.string;

const main = fn() void {
    const path = "photos/2026/crow.jpg";
    const .some(slash) = string.find_last(path, "/") else { return; };
    const name = path[slash + 1..];

    std.io.print("{s} has {d} bytes\n", .{ name, name.len });
    std.io.print("{any}\n", .{string.ends_with(name, ".jpg")});
    std.io.print("{any}\n", .{std.mem.eql(u8, name, "crow.png")});
    std.io.print("{d}\n", .{"é".len});
};
```

```output
crow.jpg has 8 bytes
true
false
2
```

Two things are different from many other languages. To compare texts, use `std.mem.eql(u8, a, b)`, since `==` doesn't work on slices. And the length is in bytes. Text is in UTF-8, where an `é` takes two of them. That's rarely a problem: looking for a text in another one, or cutting it there, always works.

## Take it apart

Most of the time, text has something between its parts. `string.cut` splits it at the first one, and the others go through all of them, one by one:

| Function | What you get |
|---|---|
| `string.cut(text, "=")` | what's before and after the first `=`, or `.none` |
| `string.lines(text)` | each line, without its end |
| `string.words(text)` | each word, whatever space is in between |
| `string.split(text, ",")` | each part between two `,`, also the empty ones |
| `string.trim(text)` | the same text, without the space around it |

```omen
const std = @import("std");
const string = std.string;

const main = fn() void {
    var fields = string.split("name = Ada, age = 36, , city=London", ",");
    while const .some(field) = fields.next() {
        const .some(parts) = string.cut(field, "=") else {
            std.io.print("skipped '{s}'\n", .{field});
            continue;
        };
        std.io.print("{s}: {s}\n", .{ string.trim(parts.before), string.trim(parts.after) });
    }
};
```

```output
name: Ada
age: 36
skipped ' '
city: London
```

None of these need memory. They only return slices of the text you have, so that has to stay around for as long as you use the parts.

To make a number from a text, use `std.fmt.parse_int(u32, text)` or `std.fmt.parse_float(f64, text)`. Both return a `?T`, which is `.none` if it isn't one.

## Put it together

A new text needs memory, so these take an [allocator](allocators.md), and you free what they return.

```omen
const std = @import("std");

const main = fn() std.mem.Result(void) {
    var arena: std.heap.Arena = .init(std.heap.default);
    defer arena.deinit();
    const gpa = arena.allocator();

    const birds = try(.ok) std.string.join(gpa, &.{ "crow", "wren", "owl" }, ", ");
    const loud = try(.ok) std.string.to_upper(gpa, birds);
    const more = try(.ok) std.string.replace(gpa, loud, "WREN", "RAVEN");
    const line = try(.ok) std.fmt.alloc(gpa, "{s} ({d} bytes)", .{ more, more.len });
    std.io.print("{s}\n", .{line});
    return .ok;
};
```

```output
CROW, RAVEN, OWL (16 bytes)
```

With this many small texts, an arena is the easiest: it frees all of them at once. If you only want to print something, you don't need to join it first. Print the parts one after the other.

## Lists

An array has a fixed length. A `std.ArrayList(T)` grows when you add to it. It starts as `.empty`, and takes the allocator wherever it may need more memory.

```omen
const std = @import("std");

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;
    var queue: std.ArrayList([]const u8) = .empty;
    defer queue.deinit(gpa);

    try(.ok) queue.append(gpa, "crow");
    try(.ok) queue.append(gpa, "owl");
    try(.ok) queue.append_slice(gpa, &.{ "wren", "raven" });
    try(.ok) queue.insert(gpa, 1, "robin");

    const first = queue.remove(0);
    const last = queue.pop();
    std.io.print("{s} and {any} are gone\n", .{ first, last });

    for name, i in queue.items, 1.. { std.io.print("{d}. {s}\n", .{ i, name }); }
    return .ok;
};
```

```output
crow and .some("raven") are gone
1. robin
2. owl
3. wren
```

`queue.items` is a normal slice with everything in it, so you can go through it, change items, or pass it to any function that takes a slice. There is no `queue.len`, since it's `queue.items.len`.

A list moves its items when it has no more room for them. So don't keep a pointer to an item, or a slice of `items`, while you still add more.

## Sort and search

`std.algo` works with every slice, so also with the `items` of a list. Numbers and text have an order already. For a struct, name the field, or write a function that says which one comes first.

```omen
const std = @import("std");
const algo = std.algo;

const Bird = struct { name: []const u8, wings: f32 };

const larger = fn(a: Bird, b: Bird) bool { return a.wings > b.wings; };

const show = fn(birds: []const Bird) void {
    for bird, i in birds, 1.. { std.io.print("{d}. {s}\n", .{ i, bird.name }); }
};

const main = fn() void {
    var birds: [_]Bird = .{
        .{ .name = "wren", .wings = 0.15 },
        .{ .name = "raven", .wings = 1.3 },
        .{ .name = "crow", .wings = 0.9 },
    };
    algo.sort_by_field(&birds, "name");
    show(&birds);
    algo.sort_by(&birds, larger);
    show(&birds);

    const numbers: [_]u32 = .{ 4, 8, 15, 16, 23, 42 };
    std.io.print("{any} {any}\n", .{ algo.max_of(&numbers), algo.search(&numbers, 16) });
};
```

```output
1. crow
2. raven
3. wren
1. raven
2. crow
3. wren
.some(42) .some(3)
```

`algo.index_of` finds an item in any list. `algo.search` is much faster for a long one, but only works if it's sorted.

## Maps

A `std.HashMap(K, V)` finds a value by its key, and stays fast with many of them. The key can be almost anything: a text, a number, an enum, or a struct with those in it.

```omen
const std = @import("std");

const Place = struct { x: i32, y: i32 };

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;
    var nests: std.HashMap(Place, []const u8) = .empty;
    defer nests.deinit(gpa);

    try(.ok) nests.put(gpa, .{ .x = 2, .y = 5 }, "crow");
    try(.ok) nests.put(gpa, .{ .x = 0, .y = -1 }, "owl");
    try(.ok) nests.put(gpa, .{ .x = 2, .y = 5 }, "raven");

    if const .some(bird) = nests.get(.{ .x = 2, .y = 5 }) {
        std.io.print("a {s} lives there\n", .{bird});
    }
    std.io.print("{any}\n", .{nests.remove(.{ .x = 9, .y = 9 })});
    std.io.print("{d} nests\n", .{nests.count});
    return .ok;
};
```

```output
a raven lives there
.none
2 nests
```

`put` replaces what was there, and `get` returns a `?V`, since the key may be missing. To change a value in its place, use `get_or_put`, as in the first example. It returns a pointer to the value, and puts in the one you give if there is none yet. So counting takes no second look.

`iterator` goes through all of them. They come in no particular order, so sort them if that matters:

```omen
const std = @import("std");

const Count = struct { word: []const u8, times: u32 };

const more_often = fn(a: Count, b: Count) bool {
    if a.times != b.times { return a.times > b.times; }
    return std.algo.is_less(a.word, b.word);
};

const main = fn() std.mem.Result(void) {
    const gpa = std.heap.default;
    var counts: std.HashMap([]const u8, u32) = .empty;
    defer counts.deinit(gpa);

    var words = std.string.words("the crow saw the owl and the owl saw the crow");
    while const .some(word) = words.next() {
        const count = try(.ok) counts.get_or_put(gpa, word, 0);
        count.* += 1;
    }

    var sorted: std.ArrayList(Count) = .empty;
    defer sorted.deinit(gpa);
    var each = counts.iterator();
    while const .some(entry) = each.next() {
        try(.ok) sorted.append(gpa, .{ .word = entry.key, .times = entry.value.* });
    }
    std.algo.sort_by(sorted.items, more_often);

    for one in sorted.items { std.io.print("{d} {s}\n", .{ one.times, one.word }); }
    return .ok;
};
```

```output
4 the
2 crow
2 owl
2 saw
1 and
```

A map doesn't copy its keys. Here they're parts of a text that is always there. If you read the text from a file, keep it until you're done with the map.

## Look it up

There is more than this page shows. The library has every function, with what it does: [`std.string`](../std/std.string.html), [`std.ArrayList`](../std/std.ArrayList.html), [`std.HashMap`](../std/std.HashMapWith.html) and [`std.algo`](../std/std.algo.html).
