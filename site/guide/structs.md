# Structs

A struct puts values together under one name, along with the functions that belong to them.

```omen
const std = @import("std");

const Bird = struct {
    name: []const u8,
    wings: u32 = 2,
    seen: u32 = 0,
};

const main = fn() void {
    var crow: Bird = .{ .name = "crow" };
    crow.seen += 3;
    std.io.print("{any}\n", .{crow});
};
```

```output
.{ .name = "crow", .wings = 2, .seen = 3 }
```

`Bird` is a type, and a type is a value, so it gets its name from a `const` like everything else. A field with a `=` has a default, and can be left out. All the others have to be there:

```omen broken
const std = @import("std");

const Bird = struct { name: []const u8, seen: u32 = 0 };

const main = fn() void {
    const owl: Bird = .{ .seen = 1 };
    std.io.print("{any}\n", .{owl});
};
```

```output
line 6: error: the field 'name' is missing
        const owl: Bird = .{ .seen = 1 };
                          ^^^^^^^^^^^^^^
```

`.{ … }` takes its type from where it goes: a variable with a type, a parameter, or a `return`. Where nothing says it, put the type in front, as in `Bird.{ .name = "owl" }`.

## Functions in a struct

A function inside a struct can be called with a `.` after a value. The value becomes its first parameter, which is often called `self`.

```omen
const std = @import("std");

const Counter = struct {
    count: u32 = 0,
    limit: u32,

    const with_limit = fn(limit: u32) Counter { return .{ .limit = limit }; };

    const is_full = fn(self: Counter) bool { return self.count == self.limit; };

    const add = fn(self: *Counter) void {
        if !self.is_full() { self.count += 1; }
    };
};

const main = fn() void {
    var visitors: Counter = .with_limit(2);
    visitors.add();
    visitors.add();
    visitors.add();
    std.io.print("{d}, full: {any}\n", .{ visitors.count, visitors.is_full() });
};
```

```output
2, full: true
```

- `is_full` takes a `Counter`, and can only look at it. `add` takes a `*Counter`, so it can change it. The call looks the same for both, but `visitors` has to be a `var` for the second one.
- `with_limit` has no `self`. It is called on the type, as `Counter.with_limit(2)`. Where the type is known already, `.with_limit(2)` is enough.
- There are no constructors, no inheritance, and nothing that runs by itself.

## Copies

Giving a struct to another variable copies all of it. After that, the two have nothing to do with each other.

```omen
const std = @import("std");

const Point = struct { x: i32, y: i32 };

const main = fn() void {
    var a: Point = .{ .x = 1, .y = 2 };
    var b = a;
    const c = &a;
    b.x = 100;
    c.y = 50;
    std.io.print("{any}\n{any}\n", .{ a, b });
};
```

```output
.{ .x = 1, .y = 50 }
.{ .x = 100, .y = 2 }
```

`c` is a pointer, so it changes `a` itself. A `.` goes through a pointer without anything extra.

## Private to the file

A name in a struct that isn't marked `pub` can only be used in the same file, and that is true for names at the top of a file as well. Fields are always visible.

```omen part
pub const Counter = struct {
    count: u32 = 0,

    pub const add = fn(self: *Counter) void { self.count += 1; };
    const check = fn(self: Counter) void { … };
};
```

## A struct without a name

Some values are only grouped for a moment, such as when a function gives back two things. The type can be written right where it's needed:

```omen
const std = @import("std");

const divide = fn(a: u32, b: u32) struct { whole: u32, rest: u32 } {
    return .{ .whole = a / b, .rest = a % b };
};

const main = fn() void {
    const result = divide(17, 5);
    std.io.print("{d}, and {d} left over\n", .{ result.whole, result.rest });
};
```

```output
3, and 2 left over
```

## A function with data

A function can't use the variables around it. When it needs to know something that its caller doesn't pass along, put both into a struct. Here points are sorted by how far away they are from another point:

```omen
const std = @import("std");

const Point = struct { x: i32, y: i32 };

const ByDistance = struct {
    from: Point,

    pub const less = fn(self: ByDistance, a: Point, b: Point) bool {
        return self.distance(a) < self.distance(b);
    };

    const distance = fn(self: ByDistance, p: Point) i32 {
        const x = p.x - self.from.x;
        const y = p.y - self.from.y;
        return x * x + y * y;
    };
};

const main = fn() void {
    var points: [_]Point = .{ .{ .x = 9, .y = 9 }, .{ .x = 1, .y = 2 }, .{ .x = 5, .y = 4 } };
    std.algo.sort_with(&points, ByDistance.{ .from = .{ .x = 5, .y = 5 } });
    for p in points { std.io.print("{d}, {d}\n", .{ p.x, p.y }); }
};
```

```output
5, 4
1, 2
9, 9
```

`std.algo.sort_with` takes any value that has a `less`, and calls it to find out which of two points comes first. `from` comes along in `self`.
