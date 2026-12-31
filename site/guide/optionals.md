# Optionals

A `?T` is a `T` that may be missing. The compiler doesn't let you use it before you've checked, so there's no null to trip over.

```omen
const std = @import("std");
const print = std.io.print;

const index_of = fn(text: []const u8, wanted: u8) ?usize {
    for c, i in text, 0.. { if c == wanted { return .some(i); } }
    return .none;
};

const main = fn() void {
    print("{any}\n", .{index_of("heron", 'r')});
    print("{any}\n", .{index_of("heron", 'x')});
};
```

```output
.some(2)
.none
```

`?usize` is short for `std.Option(usize)`, which is an ordinary union of `some` and `none`. You always write which one you mean. So `return .some(i);` gives an index back, and `return i;` is a mistake.

## Get the value

A `?u32` isn't a number, and can't be used like one:

```omen broken
const std = @import("std");

const main = fn() void {
    const age = std.fmt.parse_int(u32, "41");
    std.io.print("next year: {d}\n", .{age + 1});
};
```

```output
line 5: error: expected a number, found ?u32
        std.io.print("next year: {d}\n", .{age + 1});
                                           ^^^
```

There's no way to just take what's inside. You use a pattern, and that always has a place for the other case. Which one fits depends on what should happen then:

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    const age = std.fmt.parse_int(u32, "41");
    const height = std.fmt.parse_int(u32, "tall");

    // Only do something if it's there.
    if const .some(years) = age { print("{d} years\n", .{years}); }

    // Use something else if it's missing.
    const shown = if const .some(cm) = height { cm } else { 170 };
    print("{d} cm\n", .{shown});

    // Leave if it's missing. Below this, it's just a number.
    const .some(cm) = height else {
        print("that isn't a height\n", .{});
        return;
    };
    print("{d} cm\n", .{cm});
};
```

```output
41 years
170 cm
that isn't a height
```

To only know whether there is one, compare it: `if height == .none { … }`.

## Pass it on

If your function can't go on without the value, and returns something with a `?` as well, `try(.some)` is the shortest way. It gives the value, or returns `.none` right there.

```omen
const std = @import("std");

const Size = struct { width: u32, height: u32 };

const parse_size = fn(text: []const u8) ?Size {
    const parts = try(.some) std.string.cut(text, "x");
    return .some(.{
        .width = try(.some) std.fmt.parse_int(u32, parts.before),
        .height = try(.some) std.fmt.parse_int(u32, parts.after),
    });
};

const main = fn() void {
    for text in &.{ "640x480", "640", "640xtall" } {
        std.io.print("{s}: {any}\n", .{ text, parse_size(text) });
    }
};
```

```output
640x480: .some(.{ .width = 640, .height = 480 })
640: .none
640xtall: .none
```

Three things can be wrong with the text, and none of them needs a line of its own.

## Pointers that may be missing

A pointer always leads to something. If there may be nothing to lead to, its type says so, with a `?*T`. That's how a list ends in which each item leads to the next:

```omen
const std = @import("std");

const Bird = struct { name: []const u8, next: ?*const Bird = .none };

const main = fn() void {
    const wren: Bird = .{ .name = "wren" };
    const owl: Bird = .{ .name = "owl", .next = .some(&wren) };
    const crow: Bird = .{ .name = "crow", .next = .some(&owl) };

    var here: ?*const Bird = .some(&crow);
    while const .some(bird) = here {
        std.io.print("{s}\n", .{bird.name});
        here = bird.next;
    }
};
```

```output
crow
owl
wren
```

This costs nothing. A `?*Bird` is as large as a `*Bird`, and is stored the way C stores a pointer that can be null.

## Missing or failed

Use a `?T` when there is only one reason why nothing is there, and everybody knows it: the letter isn't in the text, or the list is empty. When whoever calls your function would ask why, return a `std.Result` and tell them. That's what the next chapter is about.
