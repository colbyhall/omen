# @ functions

These functions are part of the compiler. They do what no function written in Omen could, like looking into a type or finding out where the program went wrong.

They work everywhere, without an `@import` for them. Your own names can't start with an `@`, so the two never clash. They always have to be called, and can't be stored like other functions.

| Function | What it does |
|---|---|
| `@import` | gives you another file |
| `@embedFile` | puts what's in a file into the program |
| `@shaderCode` | the code of two functions for the graphics card |
| `@cast` | converts a number, and stops the program if it doesn't fit |
| `@truncate` | makes an integer smaller by dropping bits |
| `@bitCast` | keeps the bits and changes the type |
| `@ptrCast` | changes what a pointer points to |
| `@tag` | which variant a union has |
| `@tagName` | the name of a variant, as text |
| `@variant` | what a variant holds, by its name |
| `@splat` | fills an array or a vector with one value |
| `@sqrt` | the square root |
| `@field` | gets a field or a declaration by its name |
| `@call` | calls a function with a tuple of arguments |
| `@TypeOf` | the type of a value |
| `@This` | the type around it |
| `@typeName` | the name of a type, as text |
| `@typeInfo` | what a type is made of |
| `@hasDecl` | whether a type has a function or constant with a name |
| `@sizeOf` | how many bytes a value takes |
| `@alignOf` | what its address is a multiple of |
| `@Struct` | makes a struct from a list of fields |
| `@Union` | makes a union from a list of variants |
| `@Enum` | makes an enum from a list of names and numbers |
| `@Tuple` | makes a tuple from a list of types |
| `@Vector` | makes the type of a few numbers that are calculated with at once |
| `@panic` | stops the program |
| `@compileError` | stops the compiler |
| `@expect` | stops the program if something isn't true |
| `@expectEqual` | stops the program if two values aren't the same |

Each one below starts with what it takes and returns, written like a function of your own. `comptime` in front of a parameter means that the compiler has to know it.

## Files

### `@import`

```omen part
@import(comptime path: []const u8) type
```

A file is a struct without fields, so this gives you a type. You can use what's `pub` in it. The path starts from the folder of the file that it's written in.

```omen part
const std = @import("std");
const birds = @import("zoo/birds.omen");
```

- `"std"` is the standard library. `"builtin"` has `os` and `arch`, the system and the processor that the program is for.
- Importing a file twice gives the same type, and two files can import each other.
- A file that can't be read is an error, even if nothing uses it.

### `@embedFile`

```omen part
@embedFile(comptime path: []const u8) []const u8
```

The bytes of a file, which become a part of the program. The file doesn't have to be there when the program runs. The path works like the one of `@import`.

```omen part
const page = @embedFile("page.html");
```

### `@shaderCode`

```omen part
@shaderCode(comptime target: []const u8, comptime vertex: any, comptime fragment: any) []const u8
```

The code of two functions for a graphics card, as text. `target` can only be `"metal"` for now. `std.shader.Program` uses this and checks that the two fit together, so that is what a program should use:

```omen
const std = @import("std");
const math = std.math;
const shader = std.shader;

const place = fn(corner: math.Vec2) shader.Placed(math.Vec2) {
    return .{ .position = .{ corner.x, corner.y, 0, 1 }, .out = corner };
};
const shade = fn(at: math.Vec2) math.Vec4 { return .{ at.x, at.y, 0, 1 }; };
const square = shader.Program(.{ .vertex = place, .fragment = shade });

const main = fn() void {
    const code = square.code(.metal);
    std.io.print("{s}\n", .{code[0..24]});
};
```

```output
#include <metal_stdlib>
```

The compiler writes the code after everything else is checked. So the program can read it when it runs, but nothing can while compiling.

In these functions, whole numbers wrap around, dividing one by 0 gives 0, and an index past the end of a list becomes the last one. A graphics card has no way to stop a program. What doesn't work there is a mistake in the code: `f64`, `@panic`, functions from C, and for now also `switch`, enums and unions. Pointers and slices work if the compiler can tell where they lead. So a shader can't choose between two of them while it runs.

## Conversions

A number turns into a larger type by itself if nothing can get lost, like a `u8` into a `u32`. Everything else needs one of these.

### `@cast`

```omen part
@cast(comptime T: type, value: any) T
```

Converts between numbers, and between enums and integers. It keeps the value, and stops the program if `T` can't hold it.

```omen
const std = @import("std");

const Key = enum(u8) { tab = 9, enter = 13, space = 32 };

const main = fn() void {
    const total: u32 = 200;
    std.io.print("{d}\n", .{@cast(u8, total)});
    std.io.print("{d} {d}\n", .{ @cast(i32, 3.99), @cast(i32, -3.99) });
    std.io.print("{d} {any}\n", .{ @cast(u32, Key.enter), @cast(Key, 32) });
};
```

```output
200
3 -3
13 .space
```

- From a decimal number to an integer, it drops what's after the point.
- From an integer to a decimal number, and from `f64` to `f32`, it gives the closest one there is. That never stops the program: a number that's far too large for an `f32` becomes `inf`.
- An integer that no variant of the enum has stops the program. `std.enum_from` gives you an optional instead.
- If the compiler knows the value, one that doesn't fit is an error.
- It doesn't take a `bool`. Write `if b { 1 } else { 0 }`.
- It also converts each item of a [vector](#vectors) at once, to another vector that is as long.

This one is stopped. Change `300` to `200`, and it runs.

```omen broken
const std = @import("std");

const main = fn() void {
    var total: u32 = 0;
    total += 300;
    std.io.print("{d}\n", .{@cast(u8, total)});
};
```

```output
line 6: panic: the number doesn't fit in u8
```

### `@truncate`

```omen part
@truncate(comptime T: type, value: any) T
```

Makes an integer smaller by keeping only its lowest bits. Unlike `@cast`, it never stops the program.

```omen
const std = @import("std");

const main = fn() void {
    const color: u32 = 0xc92f20;
    std.io.print("{x} {x} {x}\n", .{
        @truncate(u8, color >> 16), @truncate(u8, color >> 8), @truncate(u8, color),
    });
};
```

```output
c9 2f 20
```

- `T` can't have more bits than the type of `value`. It can have as many, which turns a `-1` of type `i32` into the largest `u32`.
- `value` needs a type, so it can't be a number like `300` by itself.

### `@bitCast`

```omen part
@bitCast(comptime T: type, value: any) T
```

Takes the same bits as another type. Both can be an integer, a decimal number or a `packed struct`, and they need the same number of bits.

```omen
const std = @import("std");

const Color = packed struct(u32) { blue: u8, green: u8, red: u8, alpha: u8 };

const main = fn() void {
    std.io.print("{x}\n", .{@bitCast(u32, 1.0)});
    const color = @bitCast(Color, 0xffc92f20);
    std.io.print("{x} {x} {x}\n", .{ color.red, color.green, color.blue });
};
```

```output
3f800000
c9 2f 20
```

Here a number like `1.0` can stand by itself. It gets the size that `T` has.

### `@ptrCast`

```omen part
@ptrCast(comptime T: type, pointer: any) T
```

Gives you the same address as another type of pointer. Both have to be a `*X` or a `[*]X`. It's mostly for code in C, and for getting a type back from a `*void`.

```omen
const std = @import("std");

const main = fn() void {
    var score: u32 = 1200;
    const unknown = @ptrCast(*void, &score);
    const again = @ptrCast(*u32, unknown);
    again.* += 50;
    std.io.print("{d}\n", .{score});
};
```

```output
1250
```

- **Nobody checks that `T` is right.** With the wrong one, the program reads something that makes no sense, or changes memory that isn't its own.
- It stops the program if the address isn't a multiple of `@alignOf` for the new type.
- It can't turn a `*const X` into a `*X`.
- For a slice, use its `ptr`. For an optional pointer, get the pointer out first.

## Enums and unions

### `@tag`

```omen part
@tag(value: any) std.Tag(@TypeOf(value))
```

Which variant a union has, as an enum with the same names. `value` can also be a pointer to a union. `std.tag` is the same as a normal function, so that one can be passed on.

```omen
const std = @import("std");

const Shape = union(enum) { circle: f32, square: f32, point };

const main = fn() void {
    const a: Shape = .circle(2.0);
    const b: Shape = .circle(5.0);
    std.io.print("{any} {any}\n", .{ @tag(a), @tag(a) == @tag(b) });
};
```

```output
.circle true
```

To ask about one variant, `a == .circle` is enough.

### `@tagName`

```omen part
@tagName(value: any) []const u8
```

The name of the variant that an enum or a union has. `value` can also be a pointer to one.

```omen
const std = @import("std");

const Bird = enum { crow, heron, wren };

const main = fn() void {
    for bird in &.{ Bird.heron, Bird.wren } { std.io.print("{s}\n", .{@tagName(bird)}); }
};
```

```output
heron
wren
```

### `@variant`

```omen part
@variant(value: any, comptime name: []const u8) ?Payload
```

What the variant called `name` holds, or `.none` if `value` has another one. `Payload` is the type of what's in it, so the variant has to hold something. This is for code that goes through a type with `@typeInfo`. Everywhere else, use a [pattern](../guide/patterns.md).

```omen
const std = @import("std");

const Shape = union(enum) { circle: f32, square: f32, point };

const main = fn() void {
    const shape: Shape = .circle(2.0);
    std.io.print("{any}\n", .{@variant(shape, "circle")});
    std.io.print("{any}\n", .{@variant(shape, "square")});
};
```

```output
.some(2)
.none
```

## Values

### `@splat`

```omen part
@splat(value: Item) [n]Item
@splat(value: Item) @Vector(n, Item)
```

An array or a vector with `value` in every place. How long it is comes from where it goes, so that needs a type.

```omen
const std = @import("std");

const main = fn() void {
    const zeros: [4]u8 = @splat(0);
    const grid: [2][3]u8 = @splat(@splat('.'));
    std.io.print("{any} {s} {s}\n", .{ zeros, grid[0][0..], grid[1][0..] });
};
```

```output
.{ 0, 0, 0, 0 } ... ...
```

`value` is only worked out once. With `@splat(next())`, every place has the same number.

### `@sqrt`

```omen part
@sqrt(value: any) @TypeOf(value)
```

The square root of a decimal number, or of each item of a [vector](#vectors).

```omen
const std = @import("std");

const main = fn() void {
    const sides: @Vector(2, f32) = .{ 2, 9 };
    std.io.print("{d} {any}\n", .{ @sqrt(6.25), @sqrt(sides) });
};
```

```output
2.5 .{ 1.4142135, 3 }
```

A negative number gives `nan`. `std.math.sqrt` does the same. Next to it are `sin` and `cos`, which need nothing from the compiler.

### `@field`

```omen part
@field(value: any, comptime name: []const u8) Field
```

The field called `name`. `@field(p, "x")` is the same as `p.x`, and you can change it too. If `value` is a type, this gives you something declared in it.

```omen
const std = @import("std");

const Player = struct {
    hp: i32 = 10,
    mana: i32 = 5,

    pub const max_hp = 100;
};

const main = fn() void {
    var player: Player = .{};
    comptime for name in &.{ "hp", "mana" } { @field(player, name) *= 2; }
    std.io.print("{any}\n", .{player});
    std.io.print("{d}\n", .{@field(Player, "max_hp")});
};
```

```output
.{ .hp = 20, .mana = 10 }
100
```

### `@call`

```omen part
@call(function: any, arguments: any) Return
```

Calls a function with the arguments in a tuple. `@call(add, .{ 1, 2 })` is the same as `add(1, 2)`. That's how a function can wrap any other one:

```omen
const std = @import("std");

const add = fn(a: i32, b: i32) i32 { return a + b; };

const logged = fn(comptime f: any, arguments: std.Args(f)) std.Return(f) {
    std.io.print("calling with {any}\n", .{arguments});
    return @call(f, arguments);
};

const main = fn() void { std.io.print("{d}\n", .{logged(add, .{ 1, 2 })}); };
```

```output
calling with .{ 1, 2 }
3
```

`std.Args` is a tuple type with the parameters of a function, and `std.Return` is what it returns. Without `std.Args`, the tuple `.{ 1, 2 }` would hold two `i64`, which `add` doesn't take.

## Looking at types

### `@TypeOf`

```omen part
@TypeOf(value: any) type
```

The type of a value. The compiler only looks at `value` and doesn't run it, so `next` only runs once here:

```omen
const std = @import("std");

const next = fn() u16 {
    std.io.print("next\n", .{});
    return 1;
};

const twice = fn(value: any) @TypeOf(value) { return value * 2; };

const main = fn() void {
    const T = @TypeOf(next());
    const number: T = twice(next());
    std.io.print("{s} {d}\n", .{ @typeName(T), number });
};
```

```output
next
u16 2
```

### `@This`

```omen part
@This() type
```

The struct, union or enum that this is written in. It's for types that have no name inside of themselves, like the ones that a function returns. Outside of any type, it's the file.

```omen
const std = @import("std");

const Pair = fn(comptime T: type) type {
    return struct {
        first: T,
        second: T,

        pub const swapped = fn(self: @This()) @This() {
            return .{ .first = self.second, .second = self.first };
        };
    };
};

const main = fn() void {
    const pair: Pair(u8) = .{ .first = 1, .second = 2 };
    std.io.print("{any}\n", .{pair.swapped()});
};
```

```output
.{ .first = 2, .second = 1 }
```

### `@typeName`

```omen part
@typeName(comptime T: type) []const u8
```

The name of a type, as messages of the compiler show it.

```omen
const std = @import("std");

const Bird = struct { name: []const u8 };

const main = fn() void {
    std.io.print("{s}\n", .{@typeName(?*const Bird)});
    std.io.print("{s}\n", .{@typeName(std.ArrayList(Bird))});
};
```

```output
?*const Bird
ArrayList(Bird)
```

It's for people to read. Two types in different files can have the same name, so compare the types themselves with `==`.

### `@typeInfo`

```omen part
@typeInfo(comptime T: type) std.TypeInfo
```

What a type is made of, as a union with a variant for each kind of type. It only exists while compiling, so go through the fields with `comptime for`.

```omen
const std = @import("std");

const Server = struct { host: []const u8, port: u16 = 80 };

const main = fn() void {
    const .@"struct"(info) = @typeInfo(Server) else { @compileError("it is a struct"); };
    comptime for field in info.fields {
        std.io.print("{s}: {s}", .{ field.name, @typeName(field.type) });
        if const .some(value) = field.default { std.io.print(" = {any}", .{value}); }
        std.io.print("\n", .{});
    }
};
```

```output
host: []const u8
port: u16 = 80
```

These are the variants, and what each of them holds:

| Variant | For | What it holds |
|---|---|---|
| `.int` | `u8`, `i32`, `usize` | `signed: bool`, `bits: u16` |
| `.float` | `f32`, `f64` | `bits: u16` |
| `.bool` | `bool` | |
| `.void` | `void` | |
| `.noreturn` | `noreturn` | |
| `.type` | `type` | |
| `.any` | `any` | |
| `.comptime_int` | the type of `5` | |
| `.comptime_float` | the type of `1.5` | |
| `.pointer` | `*T` | `is_const: bool`, `child: type` |
| `.many_pointer` | `[*]T` | `is_const: bool`, `child: type` |
| `.slice` | `[]T` | `is_const: bool`, `child: type` |
| `.array` | `[4]T` | `len: usize`, `child: type` |
| `.vector` | `@Vector(4, T)` | `len: usize`, `child: type` |
| `.optional` | `?T` | `child: type` |
| `.function` | `fn(A) B` | `params: []const type`, `return_type: type` |
| `.generic_function` | a function with `comptime` or `any` parameters | |
| `.struct` | structs, tuples and files | `is_tuple: bool`, `backing: ?type`, `fields` |
| `.enum` | enums | `tag: type`, `fields` |
| `.union` | unions | `tag: type`, `fields` |

- `struct`, `enum` and `union` are words of the language, so as names they're written like `.@"struct"`.
- Each of the `fields` has a `name`. For a struct there's also `type` and `default`, which is an `?any`. For an enum there's `value`, and for a union `type`, which is `void` if the variant holds nothing.
- `backing` is the `u32` of a `packed struct(u32)`, and `tag` is the integer that a variant is stored as.

### `@hasDecl`

```omen part
@hasDecl(comptime T: type, comptime name: []const u8) bool
```

Whether a type has a function, constant or variable with this name. Fields and variants don't count, and neither does what isn't `pub` in another file. For anything that isn't a struct, enum or union, it's `false`.

```omen
const std = @import("std");

const Crow = struct {
    age: u32,
    pub const speak = fn(self: Crow) void { std.io.print("caw\n", .{}); };
};
const Rock = struct { weight: u32 };

const speak = fn(thing: any) void {
    if @hasDecl(@TypeOf(thing), "speak") { thing.speak(); } else { std.io.print("...\n", .{}); }
};

const main = fn() void {
    speak(Crow.{ .age = 3 });
    speak(Rock.{ .weight = 12 });
};
```

```output
caw
...
```

### `@sizeOf`

```omen part
@sizeOf(comptime T: type) usize
```

How many bytes a value of this type takes in memory. It's the same as `sizeof` in C, with the empty space that keeps each field at an address that suits it.

```omen
const std = @import("std");

const Mixed = struct { a: u8, b: u32, c: u8 };

const main = fn() void {
    std.io.print("{d} {d} {d}\n", .{ @sizeOf(u32), @sizeOf(?u8), @sizeOf(Mixed) });
};
```

```output
4 2 12
```

`void`, and types that only exist while compiling, have no size.

### `@alignOf`

```omen part
@alignOf(comptime T: type) usize
```

The address of every value with this type is a multiple of this number. It's `1`, `2`, `4`, `8` or `16`. A struct has the largest one of its fields. You need it for your own allocator, and when a pointer goes through `@ptrCast`.

```omen
const std = @import("std");

const Mixed = struct { a: u8, b: u32, c: u8 };

const main = fn() void { std.io.print("{d} {d}\n", .{ @alignOf(u8), @alignOf(Mixed) }); };
```

```output
1 4
```

## Making types

The first four turn a list into a type, which is the opposite of `@typeInfo`. The lists hold the same structs that it returns. The same list always gives the same type, and that type has no functions. To add some, put it in a struct of your own.

### `@Struct`

```omen part
@Struct(comptime fields: []const std.TypeInfo.Field) type
```

A struct with these fields. Each has a `name`, a `type`, and a `default` if it needs one. This makes every field of another struct optional:

```omen
const std = @import("std");

const Partial = fn(comptime T: type) type {
    const .@"struct"(info) = @typeInfo(T) else { @compileError("Partial needs a struct"); };
    var fields: []const std.TypeInfo.Field = &.{};
    comptime for field in info.fields {
        const none: ?field.type = .none;
        fields = fields ++ &.{std.TypeInfo.Field.{
            .name = field.name, .type = ?field.type, .default = .some(none),
        }};
    }
    return @Struct(fields);
};

const Player = struct { hp: i32, mana: i32 };

const main = fn() void {
    const change: Partial(Player) = .{ .mana = .some(3) };
    std.io.print("{any}\n", .{change});
};
```

```output
.{ .hp = .none, .mana = .some(3) }
```

### `@Union`

```omen part
@Union(comptime variants: []const std.TypeInfo.UnionField) type
```

A `union(enum)` with these variants. Each has a `name` and a `type`, which is `void` for one that holds nothing.

```omen
const std = @import("std");

const Answer = @Union(&.{
    .{ .name = "number", .type = i32 },
    .{ .name = "unknown", .type = void },
});

const main = fn() void {
    for answer in &.{ Answer.number(42), Answer.unknown } { std.io.print("{any}\n", .{answer}); }
};
```

```output
.number(42)
.unknown
```

### `@Enum`

```omen part
@Enum(comptime Tag: type, comptime variants: []const std.TypeInfo.EnumField) type
```

An enum that's stored as `Tag`, which is an integer type. Each variant has a `name` and a `value`, and no two can have the same.

```omen
const std = @import("std");

const Level = @Enum(u8, &.{ .{ .name = "low", .value = 1 }, .{ .name = "high", .value = 200 } });

const main = fn() void {
    const level: Level = .high;
    std.io.print("{any} {d} {d}\n", .{ level, @cast(u32, level), @sizeOf(Level) });
};
```

```output
.high 200 1
```

### `@Tuple`

```omen part
@Tuple(comptime types: []const type) type
```

The type of a literal without names, such as `.{ 1, true }`.

```omen
const std = @import("std");

const main = fn() void {
    var pair: @Tuple(&.{ i32, bool }) = .{ 1, true };
    pair = .{ 2, false };
    std.io.print("{any}\n", .{pair});
};
```

```output
.{ 2, false }
```

### `@Vector`

```omen part
@Vector(comptime len: usize, comptime Item: type) type
```

A few numbers that operators work on all at once, such as a place in a game. The [section about vectors](#vectors) has everything you can do with one.

```omen
const std = @import("std");

const main = fn() void {
    var place: @Vector(2, f32) = .{ 3, 4 };
    place += .{ 0.5, 1 };
    std.io.print("{any}\n", .{place * 2.0});
};
```

```output
.{ 7, 10 }
```

`len` is from 1 to 64, and `Item` is a number type or `bool`. `std.math` has `Vec2`, `Vec3` and `Vec4` for `f32`.

## Stopping

### `@panic`

```omen part
@panic(message: []const u8) noreturn
```

Prints where it is and the message, and ends the program with exit code 1. It's for mistakes in the program itself. For what can go wrong with a correct one, like a missing file, return an [error](../guide/errors.md).

```omen broken
const std = @import("std");

const average = fn(numbers: []const u32) u32 {
    if numbers.len == 0 { @panic("there has to be a number"); }
    var sum: u32 = 0;
    for n in numbers { sum += n; }
    return sum / @cast(u32, numbers.len);
};

const main = fn() void {
    defer std.io.print("this is never printed\n", .{});
    std.io.print("{d}\n", .{average(&.{ 2, 4 })});
    std.io.print("{d}\n", .{average(&.{})});
};
```

```output
3
line 4: panic: there has to be a number
```

It ends the program right there, without running any `defer`. While compiling, it's an error with this message.

### `@compileError`

```omen part
@compileError(comptime message: []const u8) noreturn
```

An error of the compiler, with your own message. It's for generic functions that can't work with every type.

```omen broken
const std = @import("std");

const half = fn(value: any) @TypeOf(value) {
    if @typeInfo(@TypeOf(value)) != .int { @compileError("half needs an integer"); }
    return value / 2;
};

const main = fn() void { std.io.print("{d}\n", .{half(1.5)}); };
```

```output
line 4: error: half needs an integer
        if @typeInfo(@TypeOf(value)) != .int { @compileError("half needs an integer"); }
                                               ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
line 8: note: needed here
    const main = fn() void { std.io.print("{d}\n", .{half(1.5)}); };
                                                     ^^^^^^^^^
```

It's an error as soon as the compiler looks at it, which can be before anything runs. The compiler doesn't look at:

- what's behind an `if`, `switch` or `else` that it can already decide against, like the `if` above for an `i32`, or one that asks for another system than this one.
- a function with `comptime` or `any` parameters that nobody calls.
- what a `comptime` block doesn't get to.

So in a normal function, `if text.len == 0 { @compileError("…"); }` is always an error, also if nobody calls it with an empty text. Use `@panic` there, which is an error too if it happens while compiling.

### `@expect`

```omen part
@expect(condition: bool) void
```

Stops the program if `condition` is false. For a comparison, it shows both sides. This is what tests are made of, but it works everywhere.

```omen broken
const main = fn() void {
    var count: i32 = 3;
    count += 1;
    @expect(count < 4);
};
```

```output
line 4: expected count < 4, but count is 4
```

### `@expectEqual`

```omen part
@expectEqual(found: any, wanted: @TypeOf(found)) void
```

Stops the program if the two aren't the same, and shows both. It also works for what has no `==`, like text, structs, slices and optionals. Slices and text are the same if everything in them is.

```omen broken
const Bird = struct { name: []const u8, age: ?u32 };

const main = fn() void {
    const bird: Bird = .{ .name = "crow", .age = .some(3) };
    @expectEqual(bird, .{ .name = "crow", .age = .none });
};
```

```output
line 5: this isn't what was expected
    expected: .{ .name = "crow", .age = .none }
    found:    .{ .name = "crow", .age = .some(3) }
```
