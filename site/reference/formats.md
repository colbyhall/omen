# The formats of print

How `std.io.print` and everything like it turns values into text.

The first argument is the text, with a `{}` for each value. The second has the values, always in a `.{ }`.

| Format | For | What it writes |
|---|---|---|
| `{}` | everything | text as it is, and the rest like `{any}`, or [your own way](#your-own-format) |
| `{s}` | text | the text |
| `{d}` | numbers | whole and decimal numbers in base 10 |
| `{e}` | decimal numbers | with an exponent, as in `1.5e3` |
| `{x}` | whole numbers | base 16, in small letters and without `0x` |
| `{c}` | whole numbers | the character with that number in Unicode |
| `{any}` | everything | like the code that would make it |
| `{{` `}}` | | a single `{` or `}` |

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    print("{s} has {d} birds, or {x} in base 16\n", .{ "Ada", 42, 42 });
    print("{d} {e} {c} {{}}\n", .{ 0.25, 1500.0, '🐦' });
    print("no values\n", .{});
};
```

```output
Ada has 42 birds, or 2a in base 16
0.25 1.5e3 🐦 {}
no values
```

The compiler reads the text, so it has to be known while compiling. A format that doesn't exist, one that doesn't fit its value, and too few or too many values are errors:

```omen broken
const std = @import("std");

const main = fn() void {
    std.io.print("{d} birds\n", .{"three"});
};
```

```output
line 4: error: '{d}' can't write []const u8
        std.io.print("{d} birds\n", .{"three"});
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

- A negative number keeps its minus in base 16 too: `-ff`.
- A `u8` with `{c}` is written as a single byte, since it can be a part of a longer character. So `{c}` for each byte of a text writes that text. For a number that no character has, the program stops.

## What `{any}` looks like

| Value | Written as |
|---|---|
| a number or a `bool` | `42` `0.5` `true` |
| text, so every `[]const u8` | `"one\ntwo"` |
| an array or a tuple | `.{ 1, 2 }` |
| a slice | `&.{ 1, 2 }` |
| a struct | `.{ .x = 1, .y = 2 }` |
| an enum | `.red` |
| a union | `.circle(3)`, or `.empty` if it holds nothing |
| an optional | `.some(3)` or `.none` |
| a pointer or a function | only its type, as in `*const Bird` |

- `{}` differs only for text and for types with their own `format`. Text inside of something else has its quotes with both of them.
- Types and generic functions can't be written. For the name of a type, use `{s}` with `@typeName(T)`.

## How decimal numbers look

`{d}` writes as few digits as it takes to read back the same number. So `1.0` is `1`, and `0.1` is `0.1`, but `0.1 + 0.2` is `0.30000000000000004`. Very large and very small ones get an exponent, as in `1e21` and `1e-7`. The special ones are `inf`, `-inf` and `nan`.

## Width and rounding

After a `:` comes how much room a value gets, and how it's rounded:

| Format | What it does | Example |
|---|---|---|
| `{d:8}` | at least 8 characters, with spaces in front | `"      42"` |
| `{s:<8}` | with spaces behind it | `"ada     "` |
| `{s:^8}` | with spaces on both sides | `"  ada   "` |
| `{d:0>8}` | with zeros in front | `"00000042"` |
| `{d:.2}` | two digits after the point | `"3.14"` |
| `{d:8.2}` | both | `"    3.14"` |

```omen
const std = @import("std");

const Bird = struct { name: []const u8, weight: f64 };

const main = fn() void {
    const birds: [_]Bird = .{
        .{ .name = "wren", .weight = 9.5 },
        .{ .name = "raven", .weight = 1150 },
    };
    for bird in birds {
        std.io.print("{s:.<10}{d:.>8.1} g\n", .{ bird.name, bird.weight });
    }
};
```

```output
wren...........9.5 g
raven.......1150.0 g
```

- The order is always the same: what to fill up with, the side, the width, and the digits after the point. Without a side, it's `>`.
- Any single character can fill the room, but it needs one of `<`, `^` and `>` after it.
- A value that needs more room gets it. Nothing is cut off.
- Zeros go after a minus, so `-42` becomes `-0000042` with `{d:0>8}`.
- The width counts characters, not bytes, so `é` is one. An emoji is one too, although it's often shown twice as wide.
- Only decimal numbers can be rounded, with `{d}`, `{e}`, `{}` and `{any}`. It goes by the digits that `{d}` shows, and up from a 5. So `2.675` becomes `2.68`.
- Both numbers have to be written in the format. They can't come from a variable.

## Your own `format`

A struct, an enum or a union can say how `{}` writes it, also when it's inside of something else. It needs a function that's called `format`:

```omen
const std = @import("std");

const Celsius = struct {
    degrees: f64,

    pub const format = fn(self: Celsius, writer: any) void {
        std.fmt.write(writer, "{d:.1} °C", .{self.degrees});
    };
};

const main = fn() void {
    const today: Celsius = .{ .degrees = 21.46 };
    const warmest: ?Celsius = .some(today);
    std.io.print("{} {} [{:10}]\n", .{ today, warmest, today });
    std.io.print("{any}\n", .{today});
};
```

```output
21.5 °C .some(21.5 °C) [   21.5 °C]
.{ .degrees = 21.46 }
```

- It has to be `pub`. Without that, nobody else can see it, and `{}` shows what's in the value.
- It can run more than once for the same value, to find out how much room it needs. So it always has to write the same.
- `writer.add("text")` writes some text without any formats.

## Where the text goes

| Function | Where it writes |
|---|---|
| `std.io.print(format, values)` | to the output of the program |
| `std.debug.print(format, values)` | to the errors, for messages while you work on something |
| `std.io.write(.stderr, format, values)` | to the one that you name, `.stdout` or `.stderr` |
| `std.fmt.alloc(gpa, format, values)` | into new memory, which you free |
| `std.fmt.into(buffer, format, values)` | into memory that's there, as a `?[]u8`. It's `.none` if it doesn't fit |
| `std.fmt.write(&x, format, values)` | to any type with a `pub` function `add(self: *T, bytes: []const u8) void` |

- What goes to the output is collected, and written when there is a lot of it or when the program ends. A terminal gets it right away. Before C prints something, call `std.io.flush()`.
- `std.fmt.into` and `std.fmt.write` also work [while compiling](#what-works-while-compiling). The others don't.

## Coming from `printf` and others

| Elsewhere | In Omen |
|---|---|
| `%d`, `%s`, `%c` | `{d}`, `{s}`, `{c}` |
| `%08.2f` | `{d:0>8.2}` |
| `%-8s` | `{s:<8}` |
| `%#x` | `0x{x}` |
| `{:?}` in Rust | `{any}` |
| `%p` | not there yet |
| `f"{name}"`, `${name}` | `{s}`, with the name in the list of values |
| a list of values without an end | the `.{ }` |
