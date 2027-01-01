# Generics

Looking for something in a list works the same way for numbers and for letters. Generic code is written once, and works for many types.

```omen
const std = @import("std");

const find = fn(comptime T: type, items: []const T, wanted: T) ?usize {
    for item, i in items, 0.. {
        if item == wanted { return .some(i); }
    }
    return .none;
};

const main = fn() void {
    std.io.print("{any}\n", .{find(u32, &.{ 4, 8, 15 }, 15)});
    std.io.print("{any}\n", .{find(u8, "crow", 'w')});
    std.io.print("{any}\n", .{find(bool, &.{ true, true }, false)});
};
```

```output
.some(2)
.some(3)
.none
```

There is no special syntax for this. A type is a value that the compiler knows, so a function can take one as a parameter, as `T` here. The parameters after it can use it already.

For each type that you call it with, the compiler makes a version of its own. So it's as fast as if you had written three functions.

## Let the compiler find the type

Often the type is clear from the value. Then take the value as `any`, and ask for its type with `@TypeOf`:

```omen
const std = @import("std");

const closest = fn(value: any, low: @TypeOf(value), high: @TypeOf(value)) @TypeOf(value) {
    if value < low { return low; }
    if value > high { return high; }
    return value;
};

const main = fn() void {
    const volume: u8 = 130;
    const speed: f32 = -0.5;
    std.io.print("{d} {d}\n", .{ closest(volume, 0, 100), closest(speed, 0, 1) });
};
```

```output
100 0
```

`any` only stands for the type of one parameter. By using `@TypeOf(value)` for the others, all of them have to be the same, and so is the result.

Which one should you use? If somebody can see the type at the call, `any` is shorter to use. Take `comptime T: type` if it isn't in a value yet, as for `gpa.alloc(u32, 10)`, or if it should be clear to read.

## A type that takes a type

A function can also return a type. This one remembers the last few values, whatever they are:

```omen
const std = @import("std");

const Recent = fn(comptime T: type, comptime count: usize) type {
    return struct {
        items: [count]T = undefined,
        added: usize = 0,

        const Self = @This();

        pub const add = fn(self: *Self, item: T) void {
            self.items[self.added % count] = item;
            self.added += 1;
        };

        pub const last = fn(self: *const Self) ?T {
            if self.added == 0 { return .none; }
            return .some(self.items[(self.added - 1) % count]);
        };

        pub const average = fn(self: *const Self) T {
            const there = self.items[0..std.algo.min(self.added, count)];
            var sum: T = 0;
            for item in there { sum += item; }
            return sum / @cast(T, there.len);
        };
    };
};

const main = fn() void {
    var times: Recent(f32, 3) = .{};
    const all: [_]f32 = .{ 90, 16, 17, 15 };
    for time in all { times.add(time); }
    std.io.print("{d}\n", .{times.average()});

    var birds: Recent([]const u8, 2) = .{};
    birds.add("crow");
    birds.add("owl");
    std.io.print("{any} of {d}\n", .{ birds.last(), birds.added });
};
```

```output
16
.some("owl") of 2
```

`Recent(f32, 3)` is a type like any other. You can give it a name, with `const Times = Recent(f32, 3);`, or use it for a field. `@This()` is the struct around it, which has no name of its own.

`std.ArrayList` and `std.HashMap` are made in just this way. You can read how in the [library](../std/index.html).

## What a type has to be able to do

Nothing above says which types are allowed. The compiler makes the version for your type, and then checks it. `birds` has no `average`, since a text can't be added up. That's fine for as long as nobody asks for it:

```omen broken
const std = @import("std");

const Pair = fn(comptime T: type) type {
    return struct {
        a: T,
        b: T,
        pub const sum = fn(self: @This()) T { return self.a + self.b; };
    };
};

const main = fn() void {
    const numbers: Pair(i32) = .{ .a = 1, .b = 2 };
    const names: Pair([]const u8) = .{ .a = "crow", .b = "owl" };
    std.io.print("{d}\n", .{numbers.sum()});
    std.io.print("{s}\n", .{names.sum()});
};
```

```output
line 7: error: expected a number, found []const u8
            pub const sum = fn(self: @This()) T { return self.a + self.b; };
                                                         ^^^^^^
line 13: note: needed here
        const names: Pair([]const u8) = .{ .a = "crow", .b = "owl" };
                     ^^^^^^^^^^^^^^^^
```

The message is about the inside of `sum`, and the note shows which type it was for. If others use your code, check the type at the start and say it in your own words, with `@compileError`. There is an example in [Comptime](comptime.md).

## Say how to do it

Sometimes a type isn't enough, and the caller has to say what should happen. Take a function for that:

```omen
const std = @import("std");

const count = fn(comptime T: type, items: []const T, fits: fn(T) bool) usize {
    var found: usize = 0;
    for item in items { if fits(item) { found += 1; } }
    return found;
};

const is_even = fn(n: u32) bool { return n % 2 == 0; };

const main = fn() void {
    const numbers: [_]u32 = .{ 1, 2, 3, 4, 6 };
    std.io.print("{d} even\n", .{count(u32, &numbers, is_even)});
    std.io.print("{d} large\n", .{count(u32, &numbers, fn(n: u32) bool { return n > 2; })});
};
```

```output
3 even
3 large
```

Such a function can't use the variables around it. If it needs some, pass a struct with them instead, and call a function of it. Any struct with that function works, so the parameter is an `any`:

```omen
const std = @import("std");

const count = fn(items: any, filter: any) usize {
    var found: usize = 0;
    for item in items { if filter.fits(item) { found += 1; } }
    return found;
};

const Between = struct {
    low: u32,
    high: u32,
    pub const fits = fn(self: Between, n: u32) bool { return n >= self.low && n <= self.high; };
};

const main = fn() void {
    const numbers: [_]u32 = .{ 1, 2, 3, 4, 6 };
    const low: u32 = 2;
    std.io.print("{d}\n", .{count(&numbers, Between.{ .low = low, .high = low * 2 })});
};
```

```output
3
```

`std.algo.sort_by` and `std.algo.sort_with` are the same two ways, for sorting.

## When it isn't known yet

Everything in this chapter is decided while compiling. A list has one type for all its items, so `any` doesn't help if each of them can be something else. For that, use a [union](unions.md), which has one of a few types that you know:

```omen
const std = @import("std");

const Shape = union(enum) {
    circle: f64,
    box: struct { width: f64, height: f64 },

    const area = fn(self: Shape) f64 {
        return switch self {
            .circle(r) => 3.14159 * r * r,
            .box(b) => b.width * b.height,
        };
    };
};

const main = fn() void {
    const shapes: [_]Shape = .{ .circle(1), .box(.{ .width = 2, .height = 3 }) };
    var total: f64 = 0;
    for shape in shapes { total += shape.area(); }
    std.io.print("{d:.2}\n", .{total});
};
```

```output
9.14
```

Start with a union, or with a function for just the type that you have. Making it generic is easy once there is a second one.
