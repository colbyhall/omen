# Loops

`for` goes over lists and ranges. `while` goes on until something changes.

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    const birds: [_][]const u8 = .{ "crow", "owl", "wren" };
    for bird in birds { print("{s}\n", .{bird}); }

    for n in 0..3 { print("{d} ", .{n}); }
    for n in 1..=3 { print("{d} ", .{n}); }
    print("\n", .{});
};
```

```output
crow
owl
wren
0 1 2 1 2 3
```

`0..3` stops before 3, which is what you want for indexes. `1..=3` goes up to and including 3.

A list that you only need for the loop can be written right there, as in `for n in &.{ 3, 5, 7 }`.

## Several at once

A `for` can go over more than one thing. With a range that has no end, you get the index of each item:

```omen
const std = @import("std");

const main = fn() void {
    const names: [_][]const u8 = .{ "crow", "owl", "wren" };
    const seen: [_]u32 = .{ 12, 1, 7 };
    for name, count, i in names, seen, 1.. {
        std.io.print("{d}. {s}: {d}\n", .{ i, name, count });
    }
};
```

```output
1. crow: 12
2. owl: 1
3. wren: 7
```

All of them have to be the same length. If they aren't, the program stops before the first round, instead of leaving something out. If the compiler can tell, it doesn't even start.

## Change the items

The name in a `for` is a copy of the item, and can't be changed. With a `*` in front, it's a pointer to the item in the list.

```omen
const std = @import("std");

const main = fn() void {
    var prices: [_]u32 = .{ 10, 25, 40 };
    for *price in &prices { price.* *= 2; }
    std.io.print("{any}\n", .{prices});
};
```

```output
.{ 20, 50, 80 }
```

## While

`while` runs its block as long as the condition is true.

```omen
const std = @import("std");

const main = fn() void {
    var n: u32 = 6;
    var steps: u32 = 0;
    while n != 1 {
        n = if n % 2 == 0 { n / 2 } else { n * 3 + 1 };
        steps += 1;
    }
    std.io.print("{d} steps\n", .{steps});
};
```

```output
8 steps
```

With `while const`, it goes on as long as a value fits a pattern. That's how you go through something that hands out one item after the other, and ends with `.none`:

```omen
const std = @import("std");

const main = fn() void {
    var words = std.string.words("the crow saw the wren");
    var longest: []const u8 = "";
    while const .some(word) = words.next() {
        if word.len > longest.len { longest = word; }
    }
    std.io.print("{s}\n", .{longest});
};
```

```output
crow
```

## Leave early

`break` ends a loop, and `continue` goes on with the next round. To leave an outer loop, give that one a name:

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    search: for a in 1..20 {
        for b in a..20 {
            const square = a * a + b * b;
            for c in b..20 {
                if c * c != square { continue; }
                print("{d}, {d} and {d}\n", .{ a, b, c });
                if c > 12 { break :search; }
            }
        }
    }
};
```

```output
3, 4 and 5
5, 12 and 13
```
