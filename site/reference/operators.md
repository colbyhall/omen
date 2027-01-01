# Expressions and operators

What every operator does, which one goes first, and what happens when a result doesn't fit.

## Which one goes first

The ones at the top go first. Those in the same row go from left to right.

| Operators | |
|---|---|
| `x.name` `x.*` `f(a)` `x[i]` `x[a..b]` | fields, pointers, calls, items |
| `-x` `~x` `!x` `&x` `try(.ok) x` `comptime x` | anything in front of a value |
| `*` `*%` `*|` `/` `%` | multiplying and dividing |
| `+` `+%` `+|` `-` `-%` `-|` `++` | adding, subtracting and joining |
| `<<` `>>` | moving bits |
| `&` | bits that are in both |
| `^` | bits that are in only one |
| `|` | bits that are in either |
| `==` `!=` `<` `<=` `>` `>=` | comparing |
| `&&` | both are true |
| `||` | at least one is true |

- `-x.y` is `-(x.y)`, and `&list[1]` points to the item.
- `try(.ok) f() + 1` adds to what `f` returned.
- Unlike in C, `flags & 4 == 0` is `(flags & 4) == 0`.
- Comparisons can't follow each other. `0 < x < 9` is an error, so write `0 < x && x < 9`.

## Arithmetic

`+` `-` `*` `/` and `%` work on two numbers. If their types aren't the same, one has to [convert by itself](#what-converts-by-itself), and the result has the larger type. They also work on [vectors](#vectors), for all items at once.

```omen
const std = @import("std");

const main = fn() void {
    var steps: i32 = -7;
    steps += 0;
    std.io.print("{d} {d} {d}\n", .{ steps / 2, steps % 2, @cast(f64, steps) / 2 });
};
```

```output
-3 -1 -3.5
```

- Between integers, `/` drops what is after the point. So it rounds toward zero, for negative numbers too.
- `%` is what `/` left over. It has the sign of the left side, and also works on decimal numbers.
- Dividing an integer by zero stops the program. If the zero is written there, it doesn't compile.
- `-x` needs a type that can be negative, so not a `u8`.
- With decimal numbers, nothing stops the program. A result that's too large is `inf`.

## When it doesn't fit

If the result of `+`, `-` or `*` doesn't fit in its type, the program stops. That's also the case with `--release`. The other forms are for when you expect it:

| Write | If it doesn't fit |
|---|---|
| `a + b` | stops the program |
| `a +% b` | starts again at the other end |
| `a +| b` | stays at the largest or smallest value |
| `std.math.add(a, b)` | is `.none`, and otherwise `.some(sum)` |

`-` and `*` have the same forms: `-%` `-|` `*%` `*|`, with `std.math.sub` and `std.math.mul`. All of them only work on integers.

This one stops at its last line. Use one of the other forms there.

```omen broken
const std = @import("std");
const print = std.io.print;

const main = fn() void {
    var level: u8 = 250;
    level += 3;
    print("{d} {d} {any}\n", .{ level +% 10, level +| 10, std.math.add(level, 10) });
    print("{d}\n", .{level + 10});
};
```

```output
7 255 .none
line 8: panic: integer overflow
```

The types of the two sides decide, not where the result goes. With `const sum: u32 = a + b;` and two `u8`, convert one of them first: `@cast(u32, a) + b`.

`/` and `-x` can go too far as well, but only with the smallest number of a type: `-x` doesn't fit if `x` is an `i8` with -128 in it.

## Bits

`&` `|` `^` and `~` work on integers. A field of a [packed struct](#packed-structs) is often easier to read.

```omen
const std = @import("std");

const main = fn() void {
    var color: u32 = 0xff8040;
    color |= 0x01;
    const green = color >> 8 & 0xff;
    std.io.print("{x} {x} {x}\n", .{ color, green, ~color });
};
```

```output
ff8041 80 ff007fbe
```

- `<<` drops the bits that don't fit, and doesn't stop the program for them.
- `>>` keeps the sign, so `-8 >> 1` is `-4`.
- The right side of a shift can have any integer type. Moving by as many bits as the type has, or more, stops the program. So does a negative number.
- In `flags & ~(1 << n)`, the `1` gets the type of `flags`. If there's nothing around it that has a type, as in `const bit = 1 << n;`, give it one: `const bit: u32 = 1 << n;`.

## Comparing

A comparison gives a `bool`. What works depends on the type:

| Type | `==` `!=` | `<` `<=` `>` `>=` |
|---|---|---|
| numbers | yes | yes |
| `bool`, enums, packed structs | yes | no |
| pointers, functions | yes, if it's the same one | no |
| types | yes | no |
| unions and optionals | only which variant: `x == .some` | no |
| structs, arrays, slices | no | no |
| vectors | yes, with a `bool` for each item | the same, for numbers |

```omen
const std = @import("std");

const main = fn() void {
    const name: []const u8 = "crow";
    const found = std.string.find(name, "o");
    std.io.print("{any} {any}\n", .{ std.mem.eql(u8, name, "crow"), found != .none });
};
```

```output
true true
```

- For text and other lists, use `std.mem.eql(u8, a, b)`.
- Use a pattern to look at what a union holds: `if const .some(2) = found { … }`.
- Two numbers of different types compare if one converts to the other, like a `u8` and an `i32`.
- A number without a type has to fit in the type of the other side. For a `u8` called `x`, `x < 300` is an error, since it's always true.
- A `nan` isn't smaller, larger or equal to anything, so only `!=` is true.

## `true` and `false`

`&&` `||` and `!` only work on a `bool`. A number or a pointer isn't one, so write `count != 0`.

The right side only runs if it's needed. For `&&` that's when the left one is true, and for `||` when it's false. So this never looks at an item that isn't there:

```omen
const std = @import("std");

const starts_with_dash = fn(text: []const u8) bool { return text.len > 0 && text[0] == '-'; };

const main = fn() void {
    std.io.print("{any} {any}\n", .{ starts_with_dash("-v"), starts_with_dash("") });
};
```

```output
true false
```

If the compiler knows the left side and that settles it, the right one isn't even checked.

## Joining lists and text

`++` joins two arrays or slices with the same type of items. Both have to be known while compiling, since there's no memory for a new list while the program runs. Then use `std.string.join` or a `std.ArrayList`.

```omen
const std = @import("std");

const small: [_]u8 = .{ 1, 2 };
const all = small ++ .{ 3, 4 };

const main = fn() void {
    std.io.print("{any} {s}\n", .{ all, "red" ++ " " ++ "sky" });
};
```

```output
.{ 1, 2, 3, 4 } red sky
```

Two arrays make a longer array. If one is a slice, the result is a slice.

## Assigning

`x = 1` gives a `var` another value. So does it with a field, an item, or `p.*`, if that's not `const`. These do a calculation and an assignment in one:

| Write | Short for |
|---|---|
| `x += 1` | `x = x + 1` |
| `-=` `*=` `/=` `%=` | the same for the others |
| `+%=` `-%=` `*%=` `+|=` `-|=` `*|=` | with the forms for results that don't fit |
| `&=` `|=` `^=` `<<=` `>>=` | with bits |

- The result has to fit in the type of `x`. For a `u8`, `x += y` doesn't work if `y` is a `u32`.
- `list[next()] += 1` calls `next` only once.
- An assignment isn't a value. `a = b = 1` and `if a = b` are errors.
- `_ = f();` ignores a result. Without the `_ =`, a value that isn't used is an error.

## What runs first

Everything runs from left to right, in the order that you wrote it: both sides of an operator, the arguments of a call, the items of a list and the fields of a struct. In an assignment, the place comes before the value.

```omen
const std = @import("std");

const say = fn(number: i32) i32 {
    std.io.print("{d} ", .{number});
    return number;
};

const main = fn() void {
    std.io.print("= {d}\n", .{say(1) + say(2) * say(3)});
};
```

```output
1 2 3 = 7
```

## Blocks as values

A block, an `if` with an `else`, and a `switch` are values too. The value is what comes last in the block, without a `;` after it.

```omen
const std = @import("std");

const main = fn() void {
    var score: u32 = 72;
    score += 3;
    const bonus = if score > 70 { score / 10 } else { 0 };
    const total = {
        const twice = score * 2;
        twice + bonus
    };
    const grade: u8 = switch total { 0..=99 => 'C', 100..=199 => 'B', _ => 'A' };
    std.io.print("{d} {c}\n", .{ total, grade });
};
```

```output
157 B
```

- Every way through has to end with the same type, or with one that converts by itself. One that leaves with `return`, `break` or `continue` doesn't count.
- `break :name value;` leaves a block early, if it starts with `name: {`.
- An operator can come right after the `}`: `if big { 10 } else { 1 } * count`. If the last lines before it end with a `;`, there is no value, and a `-` or `&` starts the next statement.

## If you know other languages

Some operators that you may look for are written in another way:

| Elsewhere | In Omen |
|---|---|
| `x++` `++x` | `x += 1` |
| `c ? a : b` | `if c { a } else { b }` |
| `(u8)x` | `@cast(u8, x)` |
| `sizeof(T)` | `@sizeOf(T)` |
| `p->x` | `p.x` |
| `p + 1` for a pointer | a slice, like `list[1..]` |
| `a, b` | two statements |
| `and` `or` `not` | `&&` `||` `!` |
