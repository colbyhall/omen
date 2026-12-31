# Functions

A function is a value like any other. You give it a name with `const`, put it in a variable, or pass it to another function.

```omen
const std = @import("std");
const print = std.io.print;

const area = fn(width: u32, height: u32) u32 {
    return width * height;
};

const greet = fn(name: []const u8) void {
    print("Hello, {s}!\n", .{name});
};

const main = fn() void {
    greet("crow");
    print("{d}\n", .{area(3, 4)});
};
```

```output
Hello, crow!
12
```

Every parameter has a type, and so does the result, which comes right after the `)`. `void` means that there is no result. A function always says what it gives back with `return`, even though other blocks don't have to.

Parameters can't be changed. To work on a copy, put it into a `var` first. To change what the caller has, take a pointer:

```omen
const std = @import("std");

const add_points = fn(score: *u32, points: u32) void {
    score.* += points;
};

const main = fn() void {
    var score: u32 = 10;
    add_points(&score, 5);
    std.io.print("{d}\n", .{score});
};
```

```output
15
```

`&score` is a pointer to `score`, and `score.*` is what the pointer leads to. You can see at the call that something may change.

## Use the result

A result that nobody uses is most often a mistake, so the compiler asks about it.

```omen broken
const std = @import("std");

const double = fn(n: u32) u32 { return n * 2; };

const main = fn() void {
    const n: u32 = 4;
    double(n);
    std.io.print("{d}\n", .{n});
};
```

```output
line 7: error: this value isn't used; assign it to '_' to ignore it
        double(n);
        ^^^^^^^^^
```

If you really don't need it, write `_ = double(n);`.

## Pass a function

The type of a function looks like a function without its body, and without the names.

```omen
const std = @import("std");

const Change = fn(i32) i32;

const twice = fn(change: Change, n: i32) i32 {
    return change(change(n));
};

const add_ten = fn(n: i32) i32 { return n + 10; };

const main = fn() void {
    std.io.print("{d}\n", .{twice(add_ten, 1)});
    std.io.print("{d}\n", .{twice(fn(n: i32) i32 { return n * n; }, 3)});
};
```

```output
21
81
```

## No hidden data

A function can be written inside another one, but it can't use the variables that are around it. If it could, something would have to keep them somewhere, and you wouldn't see where.

What a function needs to know is passed to it, either as a parameter or together with the function in a struct. [Structs](structs.md#a-function-with-data) shows how that looks.

## Functions that don't return

The result of a function that never comes back is `noreturn`. It can be called wherever the program has to leave, such as after an `else`:

```omen
const std = @import("std");

const fail = fn(message: []const u8) noreturn {
    std.io.print("sorry: {s}\n", .{message});
    @panic("there is nothing left to do");
};

const main = fn() void {
    const .some(number) = std.fmt.parse_int(u32, "12") else { fail("that isn't a number"); };
    std.io.print("{d}\n", .{number + 1});
};
```

```output
13
```

Change `"12"` to `"twelve"` to see it fail.
