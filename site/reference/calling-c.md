# Calling C

How to call functions that are written in C, and how C calls yours.

| Written | What it is |
|---|---|
| `extern fn(i32) i32` | a function in C, with the name of the `const` |
| `extern("puts") fn([*]const u8) i32` | the same, with the name it has in C |
| `export fn(a: i32) void { … }` | a function that C can call |
| `export("bird_add") fn(a: i32) void { … }` | the same, with another name for C |
| `*void` | a pointer to something that only C knows |

## Functions from C

Declare each function that you need, with the types from [the table below](#types-in-c-and-omen). Omen doesn't read the header files of C, and nobody checks that your types are the right ones. The C library is always there:

```omen part
const std = @import("std");

const strlen = extern fn(text: [*]const u8) usize;
const sort = extern("qsort") fn(
    items: *void,
    count: usize,
    size: usize,
    compare: fn(*const void, *const void) i32,
) void;

const by_size = fn(a: *const void, b: *const void) i32 {
    return @ptrCast(*const i32, a).* - @ptrCast(*const i32, b).*;
};

const main = fn() void {
    var sizes: [_]i32 = .{ 30, 10, 20 };
    sort(&sizes, sizes.len, @sizeOf(i32), by_size);
    std.io.print("{any} {d}\n", .{ sizes, strlen("crow\0".ptr) });
};
```

It prints:

```
.{ 10, 20, 30 } 4
```

- It's a value like other functions, so it can be a `const` in a struct, or go into a variable. It [doesn't run while compiling](#what-works-while-compiling).
- C finds its functions by their name alone, so two libraries can't have the same one.
- A function that never returns, such as `exit`, has the type `noreturn`.
- Functions with any number of arguments, like `printf`, can't be called yet. Don't declare them with a fixed number of them, since some systems pass those in another way.
- Variables and macros of C can't be used either. Write a small function in C that returns them.

## Code and libraries in C

What follows the file goes to the C compiler, or to the linker:

| Command | What it does |
|---|---|
| `omen run nest.omen nest.c` | adds your own code in C |
| `omen run nest.omen -lsqlite3` | uses a library |
| `omen build nest.omen nest.c -L/opt/lib -lbirds` | the same with `build`, and with the folder of a library |

Code in C needs a C compiler, such as `clang`. An Omen program without any doesn't, if LLVM is inside your `omen`.

## Types in C and Omen

| In C | In Omen |
|---|---|
| `int8_t` `int16_t` `int32_t` `int64_t` | `i8` `i16` `i32` `i64` |
| `uint8_t` `uint16_t` `uint32_t` `uint64_t` | `u8` `u16` `u32` `u64` |
| `__int128` `unsigned __int128` | `i128` `u128` |
| `size_t` `ptrdiff_t` | `usize` `isize` |
| `int` `unsigned int` | `i32` `u32` |
| `long` `unsigned long` | `isize` `usize` on macOS, Linux and the web |
| `char` | `u8` |
| `float` `double` | `f32` `f64` |
| `bool` | `bool` |
| `void f(…)` | `void`, or `noreturn` if it never returns |
| `T *` to one thing | `*T`, or `?*T` if it can be `NULL` |
| `T *` to many things | `[*]T`, or `?[*]T` if it can be `NULL` |
| `const T *` | `*const T` or `[*]const T` |
| `void *` | `*void`, or `?*void` if it can be `NULL` |
| `const char *` with text | `[*]const u8` |
| `struct { float x, y; }` | `struct { x: f32, y: f32 }` |
| `enum` | `enum(u32)`, or `enum(i32)` if it has negative numbers |
| a number made of flags | `packed struct(u32)`, or the number |
| `int (*f)(int)` | `fn(i32) i32`, or `?fn(i32) i32` if it can be `NULL` |

- C can't take slices, arrays, vectors, unions or other options by themselves. For a slice, pass its `ptr` and its `len`. For an array called `a`, that's `a[0..].ptr`.
- Structs are [stored like in C](#in-memory), with the fields in the same order. An array or a [vector](#vectors) is fine in a struct.
- A pointer without a `?` promises that it's never `NULL`, and nobody checks that.

## Text for C

Text in C has no length, but ends with a zero.

| Written | What it does |
|---|---|
| `"rb\0".ptr` | a text that's written there. It needs its own `\0` |
| `std.c.string(gpa, text)` | a copy with a zero at the end. Pass its `ptr`, and free all of it |
| `std.fmt.into(&buffer, "{d}\0", .{n})` | a text with values, also with its own `\0` |
| `std.c.text(pointer)` | the other way: the text up to the zero, without a copy |

C collects what it prints, and so does Omen. To keep things in order, call `std.io.flush()` before C prints something, and `fflush(stdout)` in C before Omen does.

## Things that belong to C

Many libraries give you a pointer to something and take it back in every function. That's a `*void`. Wrap it in a struct, so nobody mixes up two of them:

```c
// nest.c
#include <stdint.h>
#include <stdlib.h>

typedef struct { float x, y; } Place;
typedef struct { Place place; int32_t eggs; } Nest;

// This one is written in Omen.
void egg_laid(int32_t eggs);

Nest *nest_open(Place place) {
    Nest *nest = malloc(sizeof *nest);
    if (nest) *nest = (Nest){ place, 0 };
    return nest;
}
void nest_lay(Nest *nest) { egg_laid(++nest->eggs); }
Place nest_place(const Nest *nest) { return nest->place; }
void nest_close(Nest *nest) { free(nest); }
```

```omen part
// nest.omen
const std = @import("std");

const Place = struct { x: f32, y: f32 };

const Nest = struct {
    handle: *void,

    const nest_open = extern fn(place: Place) ?*void;
    const nest_lay = extern fn(nest: *void) void;
    const nest_place = extern fn(nest: *const void) Place;
    const nest_close = extern fn(nest: *void) void;

    const open = fn(at: Place) ?Nest {
        return .some(.{ .handle = try(.some) nest_open(at) });
    };
    const lay = fn(self: Nest) void { nest_lay(self.handle); };
    const place = fn(self: Nest) Place { return nest_place(self.handle); };
    const close = fn(self: Nest) void { nest_close(self.handle); };
};

const egg_laid = export fn(eggs: i32) void {
    std.io.print("egg number {d}\n", .{eggs});
};

const main = fn() void {
    const .some(nest) = Nest.open(.{ .x = 1.5, .y = 2 }) else { @panic("no memory"); };
    defer nest.close();
    nest.lay();
    nest.lay();
    std.io.print("{any}\n", .{nest.place()});
};
```

`omen run nest.omen nest.c` prints:

```
egg number 1
egg number 2
.{ .x = 1.5, .y = 2 }
```

Every pointer turns into a `*void` by itself. To get back, use `@ptrCast(*Bird, p)`. For a `*void` that should move by some bytes, cast it to a `[*]u8` first.

## Functions for C

An `export fn` is a normal function that C can call too. It's checked, and a part of the program, even if nothing in Omen uses it. For C, `egg_laid` is this:

```c
void egg_laid(int32_t eggs);
```

- It only takes and returns what C knows, so it can't have `comptime` or `any` parameters.
- Only one can have each name, and it can't be `main`, since the program has one.
- To pass a function to C as a value, it doesn't need `export`. `by_size` at the top of this topic goes to `qsort` like that.
- Functions [can't use the variables around them](#functions-in-functions). Most functions in C that take one also take a `void *` and give it back, so pass what you need there.
- There's no way yet to make a library for a program in C. The program itself has to be in Omen.

## What is checked on the way

| Where an enum comes from | If it has no variant with that number |
|---|---|
| a function in C that returns it, also in a struct | the program stops |
| C that calls an `export fn` with it | the program stops |
| C that calls a function you passed to it | it isn't checked |
| something that C wrote through a pointer | it isn't checked |

In the last two cases, take a number instead and turn it into the enum with `std.enum_from(Color, number)`, which is an `?Color`.

## On the web

There is no C on the web. There, an `extern fn` is a function of the page, and the page can call each `export fn`. `omen build birds.omen --target wasm32-web` makes the file for it.

- The page gives its functions as `env`. The library needs two of them: `write(stream, bytes, count)` shows some text, and `exit(code)` ends the program.
- A pointer is a position in `memory`, which the file exports. So is a struct. A function that returns a struct takes the position for it first.
- 64-bit numbers are a `BigInt` in JavaScript.
