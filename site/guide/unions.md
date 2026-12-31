# Enums and unions

An enum is one of a few names. A union is too, but each of its names can come with a value.

```omen
const std = @import("std");

const Season = enum { spring, summer, autumn, winter };

const next = fn(season: Season) Season {
    return switch season {
        .spring => .summer,
        .summer => .autumn,
        .autumn => .winter,
        .winter => .spring,
    };
};

const main = fn() void {
    const now: Season = .autumn;
    std.io.print("after {s} comes {s}\n", .{ @tagName(now), @tagName(next(now)) });
    if next(now) == .winter { std.io.print("get a coat\n", .{}); }
};
```

```output
after autumn comes winter
get a coat
```

The names are called variants. Where the type is known, `.autumn` is enough, and otherwise it's `Season.autumn`. `@tagName` gives the name as text.

## With numbers

Every variant has a number, counted from 0 unless you choose another one. That's useful for files, networks and C.

```omen
const std = @import("std");
const print = std.io.print;

const Key = enum(u8) { escape = 27, space = 32, a = 97 };

const main = fn() void {
    print("{d}\n", .{@cast(u8, Key.space)});
    print("{any}\n", .{std.enum_from(Key, 97)});
    print("{any}\n", .{std.enum_from(Key, 98)});
};
```

```output
32
.some(.a)
.none
```

`@cast(Key, 97)` works too, but stops the program if no variant has that number. Use `std.enum_from` when the number comes from outside.

## Each with its own value

```omen
const std = @import("std");

const Shape = union(enum) {
    circle: f64,
    box: struct { width: f64, height: f64 },
    point,
};

const area = fn(shape: Shape) f64 {
    return switch shape {
        .circle(radius) => 3.14159 * radius * radius,
        .box(b) => b.width * b.height,
        .point => 0,
    };
};

const main = fn() void {
    const shapes: [_]Shape = .{ .circle(2), .box(.{ .width = 3, .height = 4 }), .point };
    for shape in shapes { std.io.print("{d:.2}\n", .{area(shape)}); }
};
```

```output
12.57
12.00
0.00
```

A `Shape` is a circle, a box or a point, and never two of them at once. Only the value of that one is there. So you can't ask for `shape.circle`, which might not exist. The only way to the value is a pattern that checks first:

```omen
const std = @import("std");

const Shape = union(enum) { circle: f64, point };

const main = fn() void {
    const shape: Shape = .circle(2);

    // Is it a circle, and which one?
    if const .circle(radius) = shape { std.io.print("radius {d}\n", .{radius}); }

    // Only whether it is one.
    std.io.print("{any}\n", .{shape == .circle});
};
```

```output
radius 2
true
```

This is worth using a lot. If a player is either alive with some health, or dead since some time, then a union says exactly that. A struct with both fields, and a `bool` for which of them counts, can also hold things that make no sense.

## The ones you'll meet everywhere

Two unions of the standard library are used all the time. Neither is special to the language.

```omen part
const Option = fn(comptime T: type) type {
    return union(enum) { some: T, none };
};

const Result = fn(comptime T: type, comptime E: type) type {
    return union(enum) { ok: T, err: E };
};
```

`std.Option` is for something that may be missing. It's needed so often that `?u32` is short for `std.Option(u32)`. [Optionals](optionals.md) has more about it. There is no null: a pointer always leads somewhere, unless its type has a `?` in front. `std.Result` is for what can fail, and the chapter about [errors](errors.md) is about that one.
