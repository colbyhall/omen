# Statements and patterns

What can be in a function: deciding, repeating, leaving and cleaning up. And how a pattern picks a value apart.

| Statement | What it does |
|---|---|
| `const x = 1;` | gives a value a name, with `var` if it changes later |
| `x = 2;` | [gives it another value](#assigning) |
| `f();` | runs something |
| `{ … }` | is a block with names of its own |
| `if a { … } else { … }` | runs one of the two blocks |
| `while a { … }` | repeats the block as long as `a` is true |
| `for x in list { … }` | runs the block for each item |
| `switch x { … }` | picks what fits the value |
| `break;` `continue;` | leaves a loop, or goes on with its next round |
| `return x;` | leaves the function |
| `defer f();` | runs something when the block ends |

- A statement ends with a `;`, unless it ends with a block.
- An `if`, a `switch` or a block can also [be a value](#blocks-as-values).
- A value that isn't used is an error. `_ = f();` ignores it.

## Blocks and names

A name can be used from the line after it to the end of its block. As long as it's there, nothing else can have the same name, also not in a block inside. After the block, it's free again.

```omen
const std = @import("std");

const main = fn() void {
    {
        const bird = "crow";
        std.io.print("{s}\n", .{bird});
    }
    const bird = "wren";
    std.io.print("{s}\n", .{bird});
};
```

```output
crow
wren
```

What comes after a `return`, `break` or `continue` in the same block never runs, but still has to be correct.

## `if`

The condition is a `bool`. It doesn't need `( )`, but the block always needs its `{ }`. With `if const`, the block runs if the value fits a [pattern](#patterns).

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    const text = "size=12";
    if const .some(at) = std.string.find(text, "=") {
        print("{s} is {s}\n", .{ text[0..at], text[at + 1..] });
    } else if text.len == 0 {
        print("empty\n", .{});
    } else {
        print("no value\n", .{});
    }
};
```

```output
size is 12
```

- The names in the pattern are only there in the first block, not after the `else`. With `if var`, they can be changed.
- `if const` can't be joined with `&&`. Put another `if` inside.
- To only know which variant it is, `if x == .none` is enough.
- If the condition is known while compiling, the block that never runs isn't checked. So it can have code for another system in it.

## `while`

`while` looks at its condition before every round. `while const` goes on as long as the value fits the pattern, and works it out again each time.

```omen
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    var i: usize = 3;
    while i > 0 {
        i -= 1;
        print("{d} ", .{i});
    }
    var words = std.string.words("crow and wren");
    while const .some(word) = words.next() { print("{s} ", .{word}); }
    print("\n", .{});
};
```

```output
2 1 0 crow and wren
```

After a `while true` without a `break`, nothing can run. So a function that ends with one needs no `return` after it.

## `for`

A `for` goes over one or more of these at once, with a name for each:

| After `in` | What it goes over |
|---|---|
| `list` | the items of an array or a slice |
| `0..n` | the numbers from 0 to `n - 1` |
| `1..=n` | the numbers from 1 to `n` |
| `0..` | the numbers from 0 on, for as long as the others go |

```omen
const std = @import("std");

const main = fn() void {
    var prices: [_]u32 = .{ 10, 25, 40 };
    for *price, i in &prices, 1.. { price.* += i; }
    for price in prices { std.io.print("{d} ", .{price}); }
    for _ in 0..3 { std.io.print("*", .{}); }
    std.io.print("\n", .{});
};
```

```output
11 27 43 ***
```

- All of them need the same length. If they don't have it, the program stops before the first round. It also does if the numbers of a range like `first..` get too large for their type. If the compiler already knows, it's an error.
- The names can't be changed. With a `*`, a name is a pointer to the item. Then the list has to be a `var`, or the items of a slice that isn't `const`, to change something.
- `_` is for something that you don't need.
- The numbers have the type of the two ends, or `usize` if neither has one. So to start below zero, write `@cast(i32, -2)..2`.
- What comes after `in` is only worked out once. A range can be empty, like `3..3`, but one that ends before it starts stops the program.
- It only goes up, and by one. For anything else, use `while`.
- `comptime for` repeats its block while compiling. Then the items can also be types.

## `break` and `continue`

`break` leaves the closest loop, and `continue` goes on with its next round. A `switch` in between doesn't matter. To mean another loop, put a name in front of that one.

```omen
const std = @import("std");

const main = fn() void {
    rows: for y in 1..5 {
        for x in 1..5 {
            if x * y == 6 { break :rows; }
            if x > y { continue :rows; }
            std.io.print("{d} ", .{x * y});
        }
    }
    std.io.print("\n", .{});
};
```

```output
1 2 4
```

- A block can have a name too. `break :name;` leaves it, and `break :name value;` also gives it a value.
- A loop has no value, so `break` can't give it one.

## `switch`

A `switch` runs the first line whose pattern fits. Nothing falls through to the next one.

```omen
const std = @import("std");
const print = std.io.print;

const Shape = union(enum) { circle: u32, square: u32, box: struct { w: u32, h: u32 }, point };

const describe = fn(shape: Shape) void {
    switch shape {
        .circle(0) | .square(0) | .point => print("a point\n", .{}),
        .circle(size) | .square(size) => print("size {d}\n", .{size}),
        .box(b) => {
            const area = b.w * b.h;
            print("area {d}\n", .{area});
        },
    }
};

const main = fn() void {
    describe(.square(4));
    describe(.circle(0));
    describe(.box(.{ .w = 2, .h = 3 }));
};
```

```output
size 4
a point
area 6
```

- It works on integers, `bool`, enums, unions, optionals and types. For what a pointer points to, write `switch p.*`.
- It doesn't work on text, decimal numbers, structs or lists. Use `if` for those.
- Every value has to be handled, if need be with `_`. The error says which one is missing. A line that can never be reached is an error too.
- After the `=>` there can be a value, a block, an assignment, or a `return`, `break` or `continue`. Then comes a `,`, which can be left out after the last one.
- If the value is known while compiling, only the line that fits is checked. That's always so for a type.

## Patterns

| Pattern | What fits |
|---|---|
| `_` | anything |
| `3` `'a'` `true` `limit` | this value |
| `(limit + 1)` | the result, which needs the `( )` |
| `1..=9` | from 1 to 9, with both ends |
| `.circle` | this variant, with anything in it |
| `.circle(1..=9)` | this variant, if what's in it fits as well |
| `.circle(size)` | this variant, and `size` is what's in it |
| `.circle(*size)` | the same, but `size` is a pointer to it |
| `.circle | .square` | one or the other |

- The values have to be known while compiling.
- **A name in the parentheses of a variant is new,** so it can't be one that you already have. Anywhere else, a name is something to compare with. To compare in there too, write `.circle((limit))`.
- If one part of `a | b` has a name, every part needs it, with the same type. A part that the ones before it already handle is an error.
- Patterns don't look into structs or lists. Give the whole thing a name, and use its fields.

They can be used in these places:

| Where | What it does |
|---|---|
| `switch x { .some(n) => … }` | picks the first that fits |
| `if const .some(n) = x { … }` | runs the block if it fits |
| `while const .some(n) = f() { … }` | repeats the block as long as it fits |
| `const .some(n) = x else { … };` | goes on with `n`, or leaves |
| `try(.some) x` | gives what's in it, or returns |
| `defer(.none) f();` | runs if the function returns this |

A `switch` and a `defer` take every pattern. The others need one that starts with a variant, and `try` only takes its name.

## `const` with `else`

This goes on if the value fits, and the names are there for the rest of the block. If not, the block after `else` runs, and has to leave: with `return`, `break`, `continue`, or something that never returns, like `@panic`.

```omen
const std = @import("std");
const print = std.io.print;

const Input = std.Result(u32, []const u8);

const half = fn(input: Input) u32 {
    const .ok(number) = input else .err(message) {
        print("{s}: ", .{message});
        return 0;
    };
    return number / 2;
};

const main = fn() void {
    print("{d}\n", .{half(.ok(12))});
    print("{d}\n", .{half(.err("not a number"))});
};
```

```output
6
not a number: 0
```

- The pattern after `else` is for what's left, and has to fit all of it. It can be left out.
- With `var` instead of `const`, the names can be changed.
- It needs a `;` at the end, since it's a declaration.
- It only works inside functions.

## `try`

`try(.ok) x` is what the `.ok` in `x` holds. If `x` is another variant, the function returns that one. It works with every union, so for an optional it's `try(.some) x`.

```omen
const std = @import("std");

const first_word = fn(text: []const u8) ?[]const u8 {
    var words = std.string.words(text);
    const word = try(.some) words.next();
    return if word.len > 3 { .some(word) } else { .none };
};

const both = fn(a: []const u8, b: []const u8) ?usize {
    return .some((try(.some) first_word(a)).len + (try(.some) first_word(b)).len);
};

const main = fn() void {
    std.io.print("{any} {any}\n", .{ both("crow sings", "wrens"), both("crow", "") });
};
```

```output
.some(9) .none
```

- What the function returns needs a variant with the same name for each of the others, and holding the same type.
- An error can also go into a larger type, if that is a union with all of its variants. `std.Errors(&.{ A, B })` makes one out of several enums and unions. Nothing else is converted.
- `try(.some) f().x` is `try(.some) (f().x)`, so to get a field of the result, write `(try(.some) f()).x`.
- It counts as a `return`, so every `defer` runs.
- In a `test`, any other variant makes the test fail.

## Going back into a `switch`

If a `switch` has a name, `continue :name value` starts it again with another value. This is made for [state machines](../guide/state-machines.md).

```omen
const std = @import("std");

const State = union(enum) { check: u32, half: u32, triple: u32 };

// How many steps it takes to get to 1.
const steps_from = fn(start: u32) u32 {
    var steps: u32 = 0;
    return state: switch State.check(start) {
        .check(n) => {
            if n == 1 { break :state steps; }
            steps += 1;
            if n % 2 == 0 { continue :state .half(n); }
            continue :state .triple(n);
        },
        .half(n) => continue :state .check(n / 2),
        .triple(n) => continue :state .check(n * 3 + 1),
    };
};

const main = fn() void { std.io.print("{d}\n", .{steps_from(6)}); };
```

```output
8
```

- A line that doesn't jump ends the `switch`, and its value is the value of the whole thing. `break :name value;` does the same from inside a block.
- Without the name, `continue` still means the closest loop.
- A pattern with a `*` doesn't work in one yet, and neither does a `switch` on a type.

## `defer`

`defer` runs something when its block ends, whether that's at the last line or with `return`, `break`, `continue` or `try`. If there's more than one, the last one runs first. With a pattern, it only runs if the function returns something that fits.

```omen
const std = @import("std");
const print = std.io.print;

const open = fn(name: []const u8) std.Result(u32, []const u8) {
    print("open, ", .{});
    defer print("done\n", .{});
    defer(.err(why)) print("{s}, ", .{why});

    if name.len == 0 { return .err("no name"); }
    print("use {s}, ", .{name});
    return .ok(3);
};

const main = fn() void {
    _ = open("a.txt");
    _ = open("");
};
```

```output
open, use a.txt, done
open, no name, done
```

- After it comes a call, an assignment or a block.
- One that isn't reached doesn't run.
- What the function returns is worked out before. `defer x = 0;` doesn't change what `return x;` gives.
- One with a pattern only runs with a `return` or `try` from inside its block. The end of the block, `break` and `continue` don't count.
- It can't leave its block: there's no `return` or `try` in it, and no `break` to something around it.
- It doesn't run when the program stops, like with `@panic` or `std.process.exit`.

## If it's different in your language

| Elsewhere | In Omen |
|---|---|
| `for (i = 0; i < n; i++)` | `for i in 0..n { … }` |
| `do { … } while (a);` | `while true { …; if !a { break; } }` |
| `case 1: case 2:` | `1 | 2 =>` |
| `default:` or `else =>` | `_ =>` |
| `if (x) |n| { … }` | `if const .some(n) = x { … }` |
| `x?` or `try x` | `try(.ok) x` |
| `x orelse return` | `const .some(n) = x else { return; };` |
| `errdefer` | `defer(.err)` |
| `goto` | a name for a loop, a block or a `switch` |
