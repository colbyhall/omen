# Comptime

What runs while the program is compiled, what it can do there, and what ends up in the program.

These always run while compiling, with no need to say so:

| Where | For example |
|---|---|
| the value of a `const` or `var` outside of functions | `const size = f(3);` |
| the length of an array | `var list: [f(3)]u8 = …;` |
| the default of a field | `struct { size: u32 = f(3) }` |
| a number in an enum | `enum(u8) { a = f(3) }` |
| a value in a pattern | `f(3) => …` |
| the argument for a `comptime` parameter | `repeat(f(3), 'x')` |
| a call that takes or returns a type | `Stack(u8, 4)` |

Anywhere else, write `comptime` in front. Any function can run at both times, as long as it does nothing that [only works later](#what-works-while-compiling).

## What is known

Some things need a value that's known while compiling. This is one:

| Value | Known? |
|---|---|
| `3`, `"text"`, a type | yes |
| a `const` outside of functions | yes |
| a `const` in a function, made from known values, as in `const b = a * 2;` | yes |
| the same with a call, as in `const b = f(a);` | no, but with `comptime f(a)` it is |
| a `var`, or a normal parameter | no |
| a `comptime` parameter | yes |
| the length of an array or a tuple | yes |

If the condition of an `if` is known, only the block that runs is checked and becomes a part of the program. It's the same for `switch`, and for the right side of `&&` and `||`.

## `comptime` in front

`comptime` works in front of a value, a block, and a `const`. A block can have variables and loops, and its last line is the value.

```omen
const std = @import("std");

const count = fn(text: []const u8, wanted: u8) u32 {
    var found: u32 = 0;
    for c in text { if c == wanted { found += 1; } }
    return found;
};

// For each byte, how many of its bits are 1.
const bits = comptime {
    var table: [256]u8 = @splat(0);
    for *entry, i in &table, 0.. {
        var rest = i;
        while rest > 0 {
            entry.* += @cast(u8, rest & 1);
            rest >>= 1;
        }
    }
    table
};

comptime {
    if bits[255] != 8 { @compileError("the table is wrong"); }
}

const main = fn() void {
    std.io.print("{d} {d}\n", .{ comptime count("banana", 'a'), bits[7] });
};
```

```output
3 3
```

- It goes before `+` and the like, so `comptime f(2) + x` only runs `f(2)` early.
- The block can use what's known around it, but not the variables. It can't leave what's around it either, so there's no `return` in it.
- Outside of functions, a `comptime { … }` is for checks. In a [generic type](#generic-types), it runs for each version.
- A `comptime var` isn't possible yet. Use a `var` in a `comptime` block.

## `comptime for`

This one is different. It doesn't run its block while compiling, but repeats it in the program, once for each item. In each of them, the item is a known value. So the items can be types, or have different types.

```omen
const std = @import("std");

const Bird = struct { name: []const u8, wings: u8, sings: bool };

const main = fn() void {
    var bird: Bird = .{ .name = "wren", .wings = 2, .sings = true };
    bird.wings += 0;
    const .@"struct"(info) = @typeInfo(Bird) else { @compileError("it's a struct"); };
    comptime for field in info.fields {
        std.io.print("{s}={any} ", .{ field.name, @field(bird, field.name) });
    }
    std.io.print("\n", .{});
};
```

```output
name="wren" wings=2 sings=true
```

- What it goes over has to be known, but the block can use everything. For the values of a tuple or an array, go over `0..list.len`, and use `list[i]`.
- `break` and `continue` work as in any loop.
- Use it in a `comptime` block too, if the types in the loop depend on the item, like `@sizeOf(T)` for a list of types.
- `comptime if`, `comptime while` and `comptime switch` are like a `comptime` block: all of it runs while compiling. To only know the condition early, write `if comptime f(3) { … }`.

## What works while compiling

Almost everything does: variables, loops, pointers, functions that call themselves, and much of the library, like `std.algo.sort` and `std.fmt.parse_int`. Numbers behave as they will in the program. These don't work:

| Only when the program runs | What to do instead |
|---|---|
| printing, files and other programs | `@embedFile` for a file |
| an allocator, and what needs one | an array, or `++` for lists that grow. For numbers as text, `std.fmt.into` |
| functions from C | |
| reading a `var` from outside of functions | make it a `const`, or only take its address |
| changing the type of a pointer with `@ptrCast` | `@bitCast` for the value |

```omen
const std = @import("std");

const sizes = comptime {
    var list: [_]u32 = .{ 64, 16, 128, 32 };
    std.algo.sort(&list);
    list
};

const menu = comptime {
    var text: []const u8 = "";
    for word, i in &.{ "start", "load", "quit" }, 1.. {
        text = text ++ &.{'0' + @cast(u8, i)} ++ " " ++ word ++ "\n";
    }
    text
};

const main = fn() void { std.io.print("{any}\n{s}", .{ sizes, menu }); };
```

```output
.{ 16, 32, 64, 128 }
1 start
2 load
3 quit
```

## What only exists while compiling

Types, numbers without a type, generic functions, and `any` in a field or a list have no place in a running program. A `const` can hold them, and so can a `var` in a `comptime` block. A `var` in the program can't.

```omen
const std = @import("std");

const Smallest = fn(comptime largest: u64) type {
    comptime for T in &.{ u8, u16, u32 } {
        if largest <= std.math.max_int(T) { return T; }
    }
    return u64;
};

const main = fn() void {
    const year: Smallest(3000) = 2026;
    std.io.print("{d} {s}\n", .{ year, @typeName(@TypeOf(year)) });
};
```

```output
2026 u16
```

## What ends up in the program

Only the result does, as if you had written it there. The code that made it doesn't, unless the program also uses it.

- A result can have pointers in it, also to variables of the block that made it. They stay for as long as the program runs.
- Nothing can change what they point to, so they have to be a `*const T` or `[]const T`. To change it later, return the array itself and put it in a `var`.
- Each part of a list behind a pointer needs a value, so none can still be `undefined`.

## When something goes wrong

A mistake that would stop the program is an error here: a number that doesn't fit, an index outside of a list, or a `@panic`, whose text becomes the error. The notes say which calls led there.

`@compileError` is for your own checks. In code that runs while compiling, it has to be reached. Anywhere else, it's reported as soon as the compiler gets to the line, whether it would run or not. So a check with a loop needs a `comptime` block around it:

```omen broken
const std = @import("std");

const color = fn(comptime text: []const u8) u32 {
    return comptime {
        if text.len != 6 { @compileError("'" ++ text ++ "' needs 6 digits"); }
        var number: u32 = 0;
        for c in text {
            const digit = switch c {
                '0'..='9' => c - '0',
                'a'..='f' => c - 'a' + 10,
                _ => @compileError("'" ++ text ++ "' isn't a color"),
            };
            number = number * 16 + digit;
        }
        number
    };
};

const main = fn() void {
    std.io.print("{d}\n", .{color("ff8040")});
    std.io.print("{d}\n", .{color("ff80g0")});
};
```

```output
line 11: error: 'ff80g0' isn't a color
                    _ => @compileError("'" ++ text ++ "' isn't a color"),
                         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
line 21: note: needed here
        std.io.print("{d}\n", .{color("ff80g0")});
                                ^^^^^^^^^^^^^^^
```

## Limits

The compiler stops code that may never end:

| What | At most |
|---|---|
| calls and rounds of loops, for each thing that runs | 2,000,000 |
| calls inside each other | 1,000 |
| rounds of a `comptime for` | 10,000 |

## Which system it's for

`@import("builtin")` has what the compiler knows about the program that it's making. `os` is `.macos`, `.linux` or `.web`, and `arch` is `.aarch64`, `.x86_64` or `.wasm32`. Both are known, so code for another system isn't checked, and isn't in the program.

```omen
const std = @import("std");
const builtin = @import("builtin");

const line_end = switch builtin.os {
    .web => "<br>",
    .macos | .linux => "\n",
};

const main = fn() void {
    std.io.print("{s} {d}{s}", .{ @tagName(builtin.os), @sizeOf(usize) * 8, line_end });
};
```

```output
web 32<br>
```

## What others have for it

| Elsewhere | In Omen |
|---|---|
| `#define SIZE 64`, `constexpr` | `const size = 64;` |
| `#ifdef _WIN32` | `if builtin.os == .linux { … }` |
| `static_assert(a == b)` | `comptime { if a != b { @compileError("…"); } }` |
| macros that write code | `comptime for`, and functions that return a type |
| a script that makes a table | a `comptime` block |
| reflection | `@typeInfo`, and `@field` |
| `inline for` | `comptime for` |
