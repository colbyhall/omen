# Functions and generics

How to write and call a function, which functions belong to a type, and how one function works with many types.

| Written | What it is |
|---|---|
| `fn(a: i32, b: i32) i32 { … }` | a function that returns an `i32` |
| `fn(a: i32) void { … }` | one that returns nothing |
| `fn(i32, i32) i32` | the [type](#function-types) of a function |
| `fn(comptime n: usize) void { … }` | one that needs to know `n` while compiling |
| `fn(x: any) void { … }` | one that takes a value of any type |
| `extern fn(i32) i32` | a function from C |
| `export fn(a: i32) void { … }` | one that C can call |

## Declaring and calling

A function is a value, and `const` gives it a name. Its parameters always have a type, and what it returns is always written after the `)`. Outside of functions, the order doesn't matter, so a function can call one that comes later in the file.

```omen
const std = @import("std");

const main = fn() void {
    std.io.print("{d} {d}\n", .{ add(2, 3), factorial(5) });
};

const add = fn(a: i32, b: i32) i32 { return a + b; };

const factorial = fn(n: u64) u64 {
    return if n == 0 { 1 } else { n * factorial(n - 1) };
};
```

```output
5 120
```

- A program starts at `main`. It's a `fn() void`, or returns a `std.Result(void, E)`. Then an error is printed to stderr, as in `error: .out_of_memory`, and the program ends with the number 1. `std.process.args(gpa)` has the arguments it was started with, and `std.process.exit(1)` ends it with a number for the system.
- Every name can only be used once, so there can't be two functions with the same name and other parameters.
- A parameter that isn't used is fine, but `_` can't be one.

## What is passed

A call needs one argument for each parameter, and each has to [convert by itself](#what-converts-by-itself) to its type. Since that type is known, `.{ … }` and `.name` work without saying what they're for.

There are no default values, and no arguments with names. A struct has both:

```omen
const std = @import("std");

const Style = enum { plain, loud };
const Options = struct { times: u32 = 1, style: Style = .plain };

const say = fn(word: []const u8, options: Options) void {
    for _ in 0..options.times {
        std.io.print("{s}{s} ", .{ word, if options.style == .loud { "!" } else { "" } });
    }
};

const main = fn() void {
    say("crow", .{});
    say("owl", .{ .times = 2, .style = .loud });
    std.io.print("\n", .{});
};
```

```output
crow owl! owl!
```

- A parameter is a copy, and can't be changed. That's also the case for a struct or an array. To change what the caller has, take a pointer.
- For a list of any length, take a slice. An array `list` is then passed as `&list`.

## `return`

`return x;` leaves the function, and `x` is the value of the call. Every way through has to get to one, or the compiler says that the function can reach its end. Only for `void` it can be left out, or written as `return;`.

- The last line isn't returned by itself, unlike in [other blocks](#blocks-as-values).
- `return f();` also works if both functions return nothing.
- For more than one value, return a struct. If there might be none, return an [optional](#optionals) or another union.

A pointer to something in the function can't be returned, since it's gone by then:

```omen broken
const std = @import("std");

const digits = fn(n: u8) []const u8 {
    var text: [2]u8 = .{ '0' + n / 10, '0' + n % 10 };
    return text[0..];
};

const main = fn() void { std.io.print("{s}\n", .{digits(42)}); };
```

```output
line 5: error: 'text' is gone once this function returns, so a pointer to it can't be returned
        return text[0..];
               ^^^^
```

Return the array itself, or get memory with an [allocator](../guide/allocators.md). The compiler only looks at what's written in the `return`. If the pointer is in a variable first, it doesn't notice.

## Functions that never return

The result `noreturn` is for a function that never comes back. Each way through has to end with `@panic`, a loop without an end, or another function like it. A call to it can be wherever a value is needed, whatever the type.

```omen broken
const std = @import("std");

const fail = fn(text: []const u8) noreturn {
    std.io.print("'{s}' isn't a number\n", .{text});
    @panic("there is nothing to add");
};

const number = fn(text: []const u8) u32 {
    return if const .some(n) = std.fmt.parse_int(u32, text) { n } else { fail(text) };
};

const main = fn() void {
    std.io.print("{d}\n", .{number("40") + number("2")});
    std.io.print("{d}\n", .{number("40") + number("2x")});
};
```

```output
42
'2x' isn't a number
line 5: panic: there is nothing to add
```

## Functions in functions

A function can be written anywhere that a value can be, also as an argument. It can use what's known while compiling, but not the variables of the function around it.

```omen
const std = @import("std");

const Near = struct {
    to: i32,

    pub const less = fn(self: Near, a: i32, b: i32) bool {
        return self.distance(a) < self.distance(b);
    };
    const distance = fn(self: Near, n: i32) i32 {
        return if n > self.to { n - self.to } else { self.to - n };
    };
};

const main = fn() void {
    var list: [_]i32 = .{ 1, 9, 5 };
    std.algo.sort_by(&list, fn(a: i32, b: i32) bool { return a > b; });
    std.io.print("{any} ", .{list});

    // What changes while the program runs goes into a struct.
    std.algo.sort_with(&list, Near.{ .to = list[1] + 1 });
    std.io.print("{any}\n", .{list});
};
```

```output
.{ 9, 5, 1 } .{ 5, 9, 1 }
```

## Functions of a type

A function in a struct, enum or union belongs to that type. `P.f(p)` calls it, and if its first parameter is a `P` or a pointer to one, so does `p.f()`.

```omen
const std = @import("std");

const Score = struct {
    points: u32,

    const start = fn(points: u32) Score { return .{ .points = points }; };
    const add = fn(self: *Score, points: u32) void { self.points += points; };
    const is_high = fn(self: Score) bool { return self.points > 99; };
};

const main = fn() void {
    var score: Score = .start(90);
    score.add(15);
    const same = Score.is_high(score);
    std.io.print("{d} {any} {any}\n", .{ score.points, score.is_high(), same });
};
```

```output
105 true true
```

| First parameter | When `p.f()` works |
|---|---|
| `self: P` | always, and it gets a copy |
| `self: *const P` | always |
| `self: *P` | if `p` is a `var`, or a pointer to one |
| anything else | never, only `P.f()` does |

- `self` is a name like any other. Inside a type that has no name, `@This()` is the type.
- `p` can be the value or a pointer to it. You write the same in both cases.
- Without `pub`, other files can't use it.
- Functions can only be added inside the type. Numbers, lists and optionals have none.
- If a field holds a function, `p.field(3)` calls it, and only passes the 3.

## `comptime` parameters

The argument for a `comptime` parameter has to be known while compiling. So it can be a type, and the types of later parameters and of the result can depend on it.

```omen
const std = @import("std");

const largest = fn(comptime T: type, list: []const T) ?T {
    if list.len == 0 { return .none; }
    var found = list[0];
    for item in list[1..] { if item > found { found = item; } }
    return .some(found);
};

const repeat = fn(comptime times: usize, c: u8) [times]u8 { return @splat(c); };

const main = fn() void {
    std.io.print("{any}\n", .{largest(u8, &.{ 3, 7, 5 })});
    std.io.print("{any}\n", .{largest(f64, &.{ 0.5, 0.25 })});
    const line = repeat(5, '-');
    std.io.print("{s}\n", .{line[0..]});
};
```

```output
.some(7)
.some(0.5)
-----
```

- The compiler makes one version of the function for each set of known arguments. The same ones give the same version.
- The type is never guessed. It's an argument that you have to pass.
- A parameter that takes a type always has to be `comptime`.

## `any` parameters

An `any` parameter takes the type of its argument. `@TypeOf(x)` is that type, for other parameters, the result, or inside the function.

```omen
const std = @import("std");

const clamp = fn(x: any, low: @TypeOf(x), high: @TypeOf(x)) @TypeOf(x) {
    return if x < low { low } else if x > high { high } else { x };
};

// A tuple can have any number of values.
const sum = fn(numbers: any) i64 {
    var total: i64 = 0;
    comptime for i in 0..numbers.len { total += numbers[i]; }
    return total;
};

const main = fn() void {
    var level: u8 = 200;
    level += 20;
    std.io.print("{d} {d}\n", .{ clamp(level, 10, 100), sum(.{ level, 3, -1 }) });
};
```

```output
100 222
```

- Take a type with `comptime T: type` if it isn't the type of an argument, or if several have to agree on it. Otherwise `any` is shorter to call.
- A number like `3` keeps having [no type](#numbers-without-a-type), and the function knows its value. If it then returns a number without a type too, the call runs while compiling, so it can't print anything.
- `.name` can't be passed, since there's no type to look in. Write `Color.red`.
- `any` is checked with what you pass, not before. The next part shows how to say what you need.

## Saying what a type needs

There is no syntax for what a type has to be able to do. Check it at the top, and call `@compileError` if it can't. Without that, the error is at the line that didn't work, with a note about the call.

```omen broken
const std = @import("std");

const needs_integer = fn(comptime T: type) void {
    if @typeInfo(T) != .int { @compileError(@typeName(T) ++ " isn't an integer"); }
};

const is_even = fn(n: any) bool {
    comptime needs_integer(@TypeOf(n));
    return n % 2 == 0;
};

const main = fn() void {
    const half: f32 = 0.5;
    std.io.print("{any}\n", .{is_even(half)});
};
```

```output
line 4: error: f32 isn't an integer
        if @typeInfo(T) != .int { @compileError(@typeName(T) ++ " isn't an integer"); }
                                  ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
line 8: note: needed here
        comptime needs_integer(@TypeOf(n));
                 ^^^^^^^^^^^^^^^^^^^^^^^^^
line 14: note: needed here
        std.io.print("{any}\n", .{is_even(half)});
                                  ^^^^^^^^^^^^^
```

`@hasDecl(T, "draw")` is for whether a type has a function. [Looking at types](#looking-at-types) has the others.

## Generic types

A generic type is a function that returns a type. `std.ArrayList` and `std.HashMap` are made this way.

```omen
const std = @import("std");

const Stack = fn(comptime T: type, comptime size: usize) type {
    return struct {
        items: [size]T = undefined,
        len: usize = 0,

        const push = fn(self: *@This(), item: T) void {
            self.items[self.len] = item;
            self.len += 1;
        };
        const top = fn(self: @This()) ?T {
            return if self.len == 0 { .none } else { .some(self.items[self.len - 1]) };
        };
    };
};

const main = fn() void {
    var stack: Stack(u8, 4) = .{};
    stack.push(3);
    stack.push(7);
    std.io.print("{any} {s}\n", .{ stack.top(), @typeName(@TypeOf(stack)) });
};
```

```output
.some(7) Stack(u8, 4)
```

- The same arguments always give the same type, so two `Stack(u8, 4)` in different files fit together.
- A function in it is only checked when it's used. So it can have one that doesn't work for every `T`.
- A `var` in it, outside of its functions, exists once for each version.

## What is checked

| Function | When it's checked |
|---|---|
| with normal parameters | always, even if nothing calls it |
| with `comptime` or `any` | for each version that is called |
| in a generic type | if it's used |

- In each version, an `if` or `switch` on something known only has the part that runs. The others aren't checked. So `if T == bool { … }` can do something for just one type.
- An error in a version comes with notes about the calls that led to it.
- While compiling, a function can call itself up to 1000 times deep.

## If you're used to something else

| Elsewhere | In Omen |
|---|---|
| `int f(int a) { … }` | `const f = fn(a: i32) i32 { … };` |
| default values, named arguments | a struct with defaults |
| two functions with one name | `any`, or two names |
| `f<T>(x)` or a template | `comptime T: type`, or `any` |
| `where T: Ord`, concepts | a check with `@compileError` |
| a lambda that captures | a struct with a function |
| `this` | the first parameter |
| a static function | one without `self` |
| `f(int n, ...)` | a tuple, with `any` |
| an interface, virtual functions | a struct with functions in its fields |
