# Types and conversions

Every type there is, which ones turn into another by themselves, and how they're stored in memory.

These names are part of the language. Your own names can't be the same.

| Type | What it holds |
|---|---|
| `u8` `u16` `u32` `u64` `u128` | whole numbers from 0 on, with that many bits |
| `i8` `i16` `i32` `i64` `i128` | whole numbers that can also be negative |
| `usize` `isize` | the same, with as many bits as a pointer |
| `f32` `f64` | decimal numbers |
| `bool` | `true` or `false` |
| `void` | nothing, for functions that return nothing |
| `noreturn` | nothing either, for functions that never return |
| `type` | a type, which only exists while compiling |
| `any` | a value of any type, which is only known while compiling |

And these are made from other types:

| Type | What it holds |
|---|---|
| `[4]T` | four `T` in a row |
| `@Vector(4, T)` | four numbers that are calculated with at once |
| `[]T` | where some `T` start, and how many there are |
| `*T` | where one `T` is |
| `[*]T` | where some `T` start, but not how many |
| `?T` | a `T`, or nothing |
| `fn(A, B) R` | a function |
| `struct`, `enum`, `union(enum)` | what you make yourself |

## Integers

A `usize` has 64 bits, and 32 bits on the web. Lengths are a `usize`, and an index can be any type that turns into one.

A number can be written in four ways, and can have a `_` between its digits. In single quotes, a character is its number in Unicode.

```omen
const std = @import("std");

const main = fn() void {
    std.io.print("{d} {d} {d} {d}\n", .{ 1_000_000, 0xff, 0b1010, 0o17 });
    std.io.print("{d} {d} {d}\n", .{ 'a', '\n', 'é' });
    std.io.print("{d} {d}\n", .{ std.math.min_int(i8), std.math.max_int(i8) });
};
```

```output
1000000 255 10 15
97 10 233
-128 127
```

## Decimal numbers

They're written like `0.5` or `1.5e3`, with at least one digit on each side of the point. An `f32` can hold every whole number up to 16,777,216, and an `f64` up to 9,007,199,254,740,992. Above that, both have gaps.

Dividing by zero gives `inf`, `-inf` or `nan` instead of stopping the program. A `nan` isn't equal to anything, not even to itself.

## Numbers without a type

A number that you write has no type yet, and neither does a `const` with one. It gets its type from where it goes, and the compiler checks that it fits.

```omen
const std = @import("std");

const main = fn() void {
    const five = 5;
    const small: u8 = five;
    const half: f32 = five;
    std.io.print("{d} {d}\n", .{ small, half / 2 });
};
```

```output
5 2.5
```

- A `var` needs a type, since other numbers go into it later: `var count: u32 = 0;`.
- So does a number that's only known when the program runs, as in `const n: u8 = if ready { 1 } else { 2 };`.
- With one side of an operator, the number takes the type of the other. For a `u8` called `x`, `x + 300` is an error.
- Two of them are worked out while compiling. The result can have up to 128 bits, and `7 / 2` is `3`, but `7 / 2.0` is `3.5`.
- A whole number only goes into an `f32` or `f64` that can hold exactly that number. One with a point is rounded to the closest, and never goes into an integer, not even `2.0`.
- In a literal that has no type itself, like `.{ 1, 2.5 }`, a whole number becomes an `i64` and a decimal number an `f64`. Whole numbers that are too large for that become a `u64`, `i128` or `u128`.

## Arrays and slices

An array `[4]u8` holds its items itself, so a copy has its own ones. Its length is a part of the type and has to be known while compiling. With `[_]u8`, the compiler counts the items.

A slice `[]u8` only says where the items are, so whoever changes them through it changes the original. `[]const u8` is for looking only.

```omen
const std = @import("std");

const main = fn() void {
    var numbers: [_]u32 = .{ 1, 2, 3 };
    const copy = numbers;
    const all: []u32 = &numbers;
    all[0] = 9;
    std.io.print("{any} {any} {any}\n", .{ numbers, copy, numbers[1..] });
};
```

```output
.{ 9, 2, 3 } .{ 1, 2, 3 } &.{ 2, 3 }
```

- `a[1..3]` is a slice with the items 1 and 2. `a[1..]` goes to the end.
- Both have a `len`. A slice also has a `ptr`, which is a `[*]T`.
- An index that's out of range stops the program.
- A text is a `[]const u8`, in UTF-8. Its `len` is the number of bytes, so `"é".len` is 2.

## Vectors

A vector is a few numbers that belong together, such as a place, a speed or a color. Operators work on all of them at once. `@Vector(3, f32)` has three `f32`, and `std.math` calls it `Vec3`.

```omen
const std = @import("std");
const math = std.math;
const Vec3 = math.Vec3;

const main = fn() void {
    var place: Vec3 = .{ 1, 2, 3 };
    const speed: Vec3 = .{ 0, 10, 0 };
    place += speed * 0.5;
    place.x = -1;
    std.io.print("{any} {any} {d}\n", .{ place, place.zy, math.dot(place, speed) });
};
```

```output
.{ -1, 7, 3 } .{ 3, 7 } 70
```

- **Items:** `.x`, `.y`, `.z` and `.w` are the first four. `v[i]` works for all of them, and stops the program if there is no such item. `v.len` is how many there are.
- **Several items:** up to four letters make a new vector, in any order, like `v.zyx` or `v.xxy`. You can only assign one item at a time, so `v.xy = …` is an error.
- **Operators:** `+` `-` `*` `/` `%`, and for integers also those for bits and the forms with `%` and `|`. Each item is calculated on its own, and has to fit as usual.
- **Two vectors** need the same length and the same type of items. To convert one, use `@cast(@Vector(3, f64), v)`.
- **A plain number** next to an operator counts for every item, as in `v * 2.0` or `1.0 - v`. Anywhere else, write `@splat(1.0)`.

Comparing gives a vector of `bool`, with an answer for each item. An `if` needs a single one, which `math.all` makes of it. `!`, `&` and `|` work on those vectors.

```omen
const std = @import("std");
const math = std.math;

const main = fn() void {
    const numbers: @Vector(4, i32) = .{ 3, -1, 4, -5 };
    const is_negative = numbers < 0;
    std.io.print("{any}\n", .{is_negative});
    std.io.print("{any}\n", .{math.select(is_negative, -numbers, numbers)});
    if math.all(numbers > -10) { std.io.print("none is that small\n", .{}); }
};
```

```output
.{ false, true, false, true }
.{ 3, 1, 4, 5 }
none is that small
```

`std.math` also has `length`, `distance`, `normalize`, `cross`, `sum`, `min`, `max` and `join`, and [matrices](../std/std.math.Matrix/) to turn and move vectors.

Programs made with LLVM use the instructions of the processor for several numbers at once. Those exist for 2, 4, 8 or 16 items, so these lengths are the fastest.

## Pointers

`&x` is a pointer to `x`, and `p.*` is what it points to. If `x` is a `var`, that's a `*T`, and otherwise a `*const T`, which can't change it.

- A pointer always points to something. One that may not is a `?*T`.
- `.` looks through a pointer: `p.name` is the same as `p.*.name`.
- `[*]T` is what C uses for lists. `p[i]` works, but nothing checks `i`. `p[0..n]` makes a slice from it.
- `*void` points to something of an unknown type. Use `@ptrCast` to get a type back.
- You can't add a number to a pointer. Use a slice instead.

## Optionals

`?T` is a union with the variants `.some(T)` and `.none`. A value doesn't turn into one by itself, so write `.some(5)`, not `5`. There's more in the [chapter about optionals](../guide/optionals.md).

## Function types

A function has a type like `fn(i32, i32) i32`. Variables, fields and parameters can have that type, and hold any function with exactly those parameters and that result. A function with `comptime` or `any` parameters doesn't have such a type, and can only be passed to a parameter that's one of those itself.

```omen
const std = @import("std");

const add = fn(a: i32, b: i32) i32 { return a + b; };
const multiply = fn(a: i32, b: i32) i32 { return a * b; };

const main = fn() void {
    var operation: fn(i32, i32) i32 = add;
    std.io.print("{d}\n", .{operation(3, 4)});
    operation = multiply;
    std.io.print("{d}\n", .{operation(3, 4)});
};
```

```output
7
12
```

## Structs, enums and unions

These are in the guide: [structs](../guide/structs.md), and [enums and unions](../guide/unions.md). These rules are easy to miss:

- The variants of an enum count from 0. After one with its own number, as in `enum { a, b = 10, c }`, the next ones go on from there. No two can have the same.
- `enum(u16)` says what it's stored as. Without that, it's the smallest integer type that has room for every number.
- A struct can't have itself as a field, since it would never end. It can have a pointer to itself.
- A field can't be `void`, but a variant of a union can.

A literal without names, like `.{ 1, true }`, is a **tuple**. `t[0]` is its first field, and the index has to be known while compiling. `@Tuple` makes the type of one.

## Packed structs

A `packed struct(u16)` is stored as that one integer, which has to be unsigned. The first field has the lowest bits. This is for formats and hardware where each bit has a meaning.

```omen
const std = @import("std");

const Flags = packed struct(u16) { level: u8 = 0, visible: bool = false, locked: bool = false };

const main = fn() void {
    var flags: Flags = .{ .level = 3 };
    flags.visible = true;
    std.io.print("{x}\n", .{@bitCast(u16, flags)});
};
```

```output
103
```

- A field can be a `bool`, which is one bit, or an integer, an enum or another packed struct.
- The fields can leave some bits free, but can't need more than there are.
- You can't take the address of a field.

## `undefined`

`undefined` fits every type, and gives a variable no value to start with. That saves time for something large that gets its values right after:

```omen part
var buffer: [4096]u8 = undefined;
```

Nobody checks that you don't read it too early. What you get then can be anything.

## When two types are the same

- A name for a type is just that. After `const Id = u32;`, an `Id` is a `u32`.
- Each `struct`, `enum` or `union` that you write is a type of its own, even if another one has the same fields.
- A function that returns a type gives the same one for the same arguments. So `std.ArrayList(u8)` is the same type everywhere.
- Tuples are the same if their fields have the same types.

`==` compares types too, as in `@TypeOf(x) == u8`.

## What converts by itself

A value turns into another type by itself if nothing can go wrong:

| From | To | |
|---|---|---|
| an integer | a larger integer | if that can hold every value, so `u8` to `i16`, but not to `i8` |
| `u8` `i8` `u16` `i16` | `f32` | |
| `u8` to `u32`, `i8` to `i32` | `f64` | |
| `f32` | `f64` | |
| `*T` | `*const T` | also for `[]T` and `[*]T` |
| `*[4]T` | `[]T` | with `const` if the array has it |
| `*T` or `[*]T` | `*void` | with `const` if it was there |
| anything | `any` | only while compiling |
| `noreturn` | anything | so `@panic` can stand where a value should be |

This happens wherever it's clear which type is needed: for a variable with a type, an argument, a result, a field or an item. It also happens when two types meet, on both sides of an operator, or at the ends of an `if` or `switch`. Then the smaller one becomes the larger one.

```omen
const std = @import("std");

const main = fn() void {
    var small: u8 = 200;
    small += 1;
    const large: i32 = small;
    const sum = small + large;
    std.io.print("{d} {s}\n", .{ sum, @typeName(@TypeOf(sum)) });
};
```

```output
402 i32
```

- **Neither is larger:** a `u32` and an `i32` don't mix, because each has numbers that the other can't hold.
- **Nothing inside changes:** a `?u8` doesn't become a `?u32`, and a `[]u8` doesn't become a `[]u32`.
- **The result is converted, not the calculation:** with `const sum: u32 = a + b;` and two `u8`, the addition still has to fit in a `u8`.
- **`usize` depends on the system:** a `u64` turns into a `usize` where that has 64 bits, but not on the web.

This one doesn't compile. Add a `@cast` to the last line of `main`.

```omen broken
const std = @import("std");

const main = fn() void {
    var total: u32 = 40;
    total += 2;
    const change: i32 = -2;
    std.io.print("{d}\n", .{total + change});
};
```

```output
line 7: error: u32 and i32 don't mix; convert one with '@cast'
        std.io.print("{d}\n", .{total + change});
                                ^^^^^^^^^^^^^^
```

## What you convert yourself

| You have | You want | Write |
|---|---|---|
| a number | another type of number | `@cast(u8, x)`, which stops the program if it doesn't fit |
| an integer | only its lowest bits | `@truncate(u8, x)` |
| a number or a packed struct | the same bits as another type | `@bitCast(u32, x)` |
| an enum | its number | `@cast(u8, key)` |
| a number | an enum | `@cast(Key, x)`, or `std.enum_from(Key, x)` for a `?Key` |
| a union | which variant it has | `@tag(x)` |
| an enum or a union | its name | `@tagName(x)` |
| a `bool` | a number | `if b { 1 } else { 0 }` |
| a number | a `bool` | `x != 0` |
| a value | an optional | `.some(x)` |
| a slice | a pointer for C | `s.ptr` |
| a `[*]T` | a slice | `p[0..n]` |
| a pointer | another type of pointer | `@ptrCast(*T, p)` |

There's more about each of the functions with an `@` in [their own list](#at-functions).

## In memory

Everything is stored the way C does it, so your types work with code in C. `@sizeOf` and `@alignOf` tell you the numbers for a type.

| Type | How it's stored |
|---|---|
| integers, `f32`, `f64` | one byte for every 8 bits |
| `bool` | one byte |
| pointers, functions | 8 bytes, and 4 on the web |
| `[]T` | a pointer and then a `usize` |
| `[4]T`, `@Vector(4, T)` | the items, with nothing between them |
| `struct` | the fields in the order that you wrote them |
| `packed struct(u16)`, `enum(u16)` | like a `u16` |
| `union(enum)` | the number of the variant, and then space for the largest one |
| `?T` | like a union, so `?u8` takes two bytes |
| `?*T`, `?fn() void` | as much as the pointer alone, since `.none` is the address 0 |

Numbers and pointers start at an address that's a multiple of their size. A struct starts at one that suits each of its fields. That can leave gaps, so the order of the fields matters:

```omen
const std = @import("std");

const Gaps = struct { a: u8, b: u32, c: u8 };
const Tight = struct { b: u32, a: u8, c: u8 };

const main = fn() void {
    std.io.print("{d} {d}\n", .{ @sizeOf(Gaps), @sizeOf(Tight) });
};
```

```output
12 8
```

Nothing takes 0 bytes. An empty struct takes one, and an empty array as much as one item.
