# Values and variables

Names for values, the kinds of numbers there are, and what happens when a number doesn't fit.

```omen
const std = @import("std");
const print = std.io.print;

const wheels = 4;

const main = fn() void {
    const spokes: u32 = 32;
    var turns: u32 = 0;
    turns += 3;
    print("{d} spokes went around {d} times\n", .{ spokes * wheels, turns });
};
```

```output
128 spokes went around 3 times
```

A `const` keeps its value, and a `var` can get another one. Use `const` until you need the other. Both can also be outside of any function, where the order doesn't matter.

The type comes after the name. You can leave it out when the value has one already, like the result of a function. A plain number has none: `4` fits every kind of number, and takes the type of what is around it. That's fine for a `const` like `wheels`, but a `var` has to say what it is, since other numbers go into it later.

## A name means one thing

No two things you can see at the same time have the same name. Other languages let an inner block reuse one, which hides the outer value and is easy to miss.

```omen broken
const std = @import("std");

const main = fn() void {
    const count: u32 = 10;
    if count > 5 {
        const count: u32 = 5;
        std.io.print("at most {d}\n", .{count});
    }
};
```

```output
line 6: error: there is already something named 'count'
            const count: u32 = 5;
            ^^^^^^^^^^^^^^^^^^^^^
line 4: note: declared here
        const count: u32 = 10;
        ^^^^^^^^^^^^^^^^^^^^^^
```

Once a block has ended, its names are free again.

## Kinds of numbers

| Type | What it holds |
|---|---|
| `u8` `u16` `u32` `u64` `u128` | whole numbers from 0 on, with that many bits |
| `i8` `i16` `i32` `i64` `i128` | whole numbers that can also be negative |
| `usize` `isize` | the same, as large as a pointer; lengths and indexes are a `usize` |
| `f32` `f64` | numbers with a fraction |

A `bool` is `true` or `false`, and isn't a number. Characters are: `'a'` is the same as 97.

Numbers can have a `_` between their digits, and `0x` in front for base 16, as in `1_000_000` and `0xff`.

## From one type to another

A number becomes another type by itself if nothing can get lost, such as a `u8` that goes into a `u32`. Everything else is written with `@cast`, so you can see where it happens.

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    const small: u8 = 200;
    const large: u32 = small;

    const parts: u32 = 7;
    const half = @cast(f64, parts) / 2;
    print("{d} {d} {d}\n", .{ large, half, @cast(u32, half) });

    // Whole numbers stay whole.
    print("{d} and {d} left over\n", .{ parts / 2, parts % 2 });
};
```

```output
200 3.5 3
3 and 1 left over
```

From a fraction to a whole number, `@cast` leaves out what is after the point. If the number doesn't fit at all, the program stops. `@truncate(u8, x)` is for when you only want the lowest bits.

## Too large

The same goes for calculations. When a result doesn't fit in its type, the program stops at that line. If something else should happen, say what:

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    var level: u8 = 250;
    level += 3;

    print("{d}\n", .{level +% 10});
    print("{d}\n", .{level +| 10});
    print("{any}\n", .{std.math.add(level, 10)});
};
```

```output
7
255
.none
```

`+%` starts again at 0, and `+|` stays at the largest value. `-` and `*` have both forms too. `std.math.add` returns a `?u8`, which is `.none` if it doesn't fit.

## Blocks have a value

The last thing in a block is its value, if there's no `;` after it. This way a name can be a `const` even if it takes a few steps to work out.

```omen
const std = @import("std");

const main = fn() void {
    const is_member = true;
    const base: u32 = 80;

    const price = if is_member {
        const discount = base / 10;
        base - discount
    } else {
        base
    };
    std.io.print("{d}\n", .{price});
};
```

```output
72
```
