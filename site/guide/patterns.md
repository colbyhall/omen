# Switch and patterns

A pattern says what a value looks like, and gives names to what is in it. `switch` tries one after the other.

```omen
const std = @import("std");

const describe = fn(n: u32) []const u8 {
    return switch n {
        0 => "nothing",
        1 | 2 => "a few",
        3..=9 => "several",
        _ => "many",
    };
};

const main = fn() void {
    const numbers: [_]u32 = .{ 0, 2, 7, 80 };
    for n in numbers { std.io.print("{d}: {s}\n", .{ n, describe(n) }); }
};
```

```output
0: nothing
2: a few
7: several
80: many
```

`|` is for either of two, `3..=9` for everything from 3 to 9, and `_` for whatever is left. The first one that fits is used, and nothing falls through to the next.

## All of them

A `switch` has to have an answer for every value. Leave one out, and the compiler tells you which:

```omen broken
const std = @import("std");

const Light = enum { red, yellow, green };

const main = fn() void {
    const light: Light = .yellow;
    switch light {
        .red => std.io.print("stop\n", .{}),
        .green => std.io.print("go\n", .{}),
    }
};
```

```output
line 7: error: this 'switch' doesn't handle '.yellow'
        switch light {
               ^^^^^
```

This is why `_` is best left out for enums and unions. Without it, you can add a variant, and the compiler finds every `switch` that has to change. It also tells you about a line that can never be reached.

## Look inside

Patterns go as deep as the value does. A name in one is new, and holds what is at that place.

```omen
const std = @import("std");
const print = std.io.print;

const Key = union(enum) { letter: u8, arrow: enum { left, right }, escape };
const Event = union(enum) { press: Key, click: struct { x: i32, y: i32 }, quit };

const handle = fn(event: Event) void {
    switch event {
        .press(.letter('q')) | .quit => print("goodbye\n", .{}),
        .press(.letter(c)) => print("typed {c}\n", .{c}),
        .press(.arrow(.left)) => print("back\n", .{}),
        .press(_) => {},
        .click(at) => print("clicked at {d}, {d}\n", .{ at.x, at.y }),
    }
};

const main = fn() void {
    handle(.press(.letter('a')));
    handle(.press(.arrow(.left)));
    handle(.press(.escape));
    handle(.click(.{ .x = 20, .y = 35 }));
    handle(.press(.letter('q')));
};
```

```output
typed a
back
clicked at 20, 35
goodbye
```

`{}` does nothing. After the `=>` there can be a value, a block, an assignment, or a `return`, `break` or `continue`.

## Compare or name

On its own, a name in a pattern is something that exists already, and the value is compared with it. In the parentheses of a variant, a name is always new. The two can't get mixed up: if a new name is already taken, the compiler says so.

```omen
const std = @import("std");

const newline: u8 = 10;

const count_lines = fn(text: []const u8) u32 {
    var lines: u32 = 1;
    for c in text {
        switch c {
            newline => lines += 1,
            _ => {},
        }
    }
    return lines;
};

const main = fn() void {
    std.io.print("{d}\n", .{count_lines("one\ntwo\nthree")});
};
```

```output
3
```

## Only one case

A whole `switch` is too much when only one case matters. Patterns also work in these places:

| Written | What it does |
|---|---|
| `if const .some(x) = value { … }` | runs the block if it fits |
| `while const .some(x) = next() { … }` | goes on as long as it fits |
| `const .some(x) = value else { … };` | goes on with `x`, or leaves |

```omen
const std = @import("std");
const print = std.io.print;

const find = fn(text: []const u8, wanted: u8) ?usize {
    for c, i in text, 0.. { if c == wanted { return .some(i); } }
    return .none;
};

const main = fn() void {
    if const .some(i) = find("crow", 'o') { print("found at {d}\n", .{i}); }

    const .some(place) = find("crow", 'x') else {
        print("there is no x\n", .{});
        return;
    };
    print("found at {d}\n", .{place});
};
```

```output
found at 2
there is no x
```

## Change what's inside

A name in a pattern is a copy. With a `*` in front, it's a pointer to the value in the union, as it is in a `for`:

```omen
const std = @import("std");

const Shape = union(enum) { circle: f64, square: f64, point };

const main = fn() void {
    var shape: Shape = .circle(2);
    switch shape {
        .circle(*size) | .square(*size) => size.* *= 3,
        .point => {},
    }
    std.io.print("{any}\n", .{shape});
};
```

```output
.circle(6)
```

A `switch` can also jump back to its start with another value. That is for [state machines](state-machines.md), which have a chapter of their own.
