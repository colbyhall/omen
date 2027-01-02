# Shaders

Functions that run on a graphics card, with `std.shader`. Only Apple's are supported for now, through Metal.

```omen
const std = @import("std");
const math = std.math;
const shader = std.shader;
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;

const Corner = struct { position: Vec3, color: Vec3 };
const Scene = struct { view: *const math.Mat4, lights: []const Vec3 };

const place = fn(corner: Corner, scene: Scene) shader.Placed(Vec3) {
    return .{ .position = scene.view.apply(math.join(corner.position, 1.0)), .out = corner.color };
};

const shade = fn(color: Vec3, scene: Scene) Vec4 {
    var light: Vec3 = .{ 0, 0, 0 };
    for one in scene.lights { light += one; }
    return math.join(color * light, 1.0);
};

pub const lit = shader.Program(.{ .vertex = place, .fragment = shade });

const main = fn() void {
    for one in lit.resources {
        std.io.print("{s}: {any} {d}\n", .{ one.name, one.kind, one.slot });
    }
};
```

```output
view: .value 0
lights: .list 0
```

| Written | What it is |
|---|---|
| `shader.Program(.{ .vertex = f, .fragment = g })` | a type for two functions that belong together |
| `lit.code(.metal)` | their code as text, which the program gives to the graphics card |
| `lit.Vertex` | the type of a corner, `void` if there is none |
| `lit.Resources` | the struct with what they read, `void` if there is none |
| `lit.resources` | each field of it, with its kind and its number |

The code is written after the whole program is checked. So a program can read it when it runs, but nothing can while compiling. `omen metal file.omen` prints the code of every `pub` shader in a file.

## The vertex shader

It runs for each corner of a triangle. It can take each of these once, in any order:

| Parameter | What it gets |
|---|---|
| `shader.VertexInfo` | `vertex`, the number of the corner, and `instance`, the number of the copy. Both are a `u32` |
| a struct with pointers, lists or textures | [what the program shares](#what-a-shader-can-read) |
| anything else | the corner itself: `f32`, `i32`, `u32`, vectors with 2 to 4 of them, or a struct with these |

It returns a `shader.Placed(T)`, which has two fields:

- `position` is a `Vec4`. `x` goes from -1 at the left to 1 at the right, and `y` from -1 at the bottom to 1 at the top. `z` is how far away it is, from 0 to 1. The graphics card divides all three by `w`.
- `out` is a `T`, which the fragment shader takes. It's a number with up to 32 bits, a `bool`, an enum, a vector with 2 to 4 of them, or a struct with these. A `Placed(void)` doesn't have this field.

Decimal numbers in `out` are blended between the three corners. Everything else is that of the first corner.

## The fragment shader

It runs for each pixel of a triangle. It takes the `T` from above and what the program shares. What it returns is one of these:

- a `Vec4`, the color: red, green, blue, and how solid it is, each from 0 to 1
- a `?Vec4`, where `.none` leaves the pixel as it was

## What a shader can read

The program shares memory with both functions through one struct. The type of each field says what it is:

| Field | What it is |
|---|---|
| `*const T` | one value |
| `[]const T` | a list, whose length the shader knows |
| `shader.Texture2D` | a picture, and how to look at it |

`T` is stored in the same way on both sides, so the program only copies the bytes. It can have whole numbers with up to 64 bits, `f32`, `bool`, enums, unions, optionals, vectors, arrays and structs. It can't have pointers, `f64`, numbers with 128 bits or vectors of `bool`.

Fields of the same kind are numbered from 0, in the order of the struct. For Metal, the values come first as `[[buffer(0)]]` and so on. The next buffer has the lengths of all lists, each as a `u32`, and after that come the lists. Textures and samplers have numbers of their own. This is the order that SDL wants.

A `shader.Texture2D` has these functions. They only work on a graphics card, and stop the program anywhere else:

| Function | What it returns |
|---|---|
| `sample(at)` | the color at a place from 0 to 1, only in a fragment shader |
| `sample_level(at, level)` | the same, from a smaller version of the picture; 0 is the whole one |
| `load(at, level)` | the color of one pixel |
| `size()` | how many pixels it has, as a `@Vector(2, u32)` |

## What a shader does differently

A graphics card can't stop a program, so what would be a panic has an answer there:

| Code | In a shader |
|---|---|
| a whole number that doesn't fit, also when a `@cast` makes it smaller | keeps its lowest bits, like `+%` |
| dividing a whole number by 0, and the rest of it | is 0 |
| an index past the end | takes the last item |
| a slice past the end | ends where the list does |
| `math.sin` and `math.cos` | are those of the graphics card |

What a `@cast` makes of a decimal number that is too large for a whole one is up to the graphics card. Decimal numbers can differ from those on the CPU in their last digit. A graphics card often multiplies and adds in one step, and it rounds only once.

These are mistakes in the code, which the compiler reports:

- `f64`, and numbers with 128 bits
- `@panic` and `@expect`
- functions from C, and variables of the program
- a function that ends up calling itself
- a pointer or a list that isn't known to lead to one place. So a shader can't choose between two of them or keep one in a `var`, an optional or a union, and a function can't return one
- changing what the program shares

```omen broken
const std = @import("std");
const math = std.math;
const shader = std.shader;

const Scene = struct { day: []const f32, night: []const f32 };

const place = fn(info: shader.VertexInfo) shader.Placed(u32) {
    return .{ .position = .{ 0, 0, 0, 1 }, .out = info.vertex };
};
const shade = fn(hour: u32, scene: Scene) math.Vec4 {
    const light = if hour < 12 { scene.day } else { scene.night };
    return @splat(light[0]);
};
const sky = shader.Program(.{ .vertex = place, .fragment = shade });

const main = fn() void { std.io.print("{s}", .{sky.code(.metal)}); };
```

```output
line 11: error: a shader can't choose a []const f32 while it runs, since it has to be known before where that leads
        const light = if hour < 12 { scene.day } else { scene.night };
                      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
line 16: note: needed here
    const main = fn() void { std.io.print("{s}", .{sky.code(.metal)}); };
                                                   ^^^^^^^^^^^^^^^^
```

Choose between the items instead, as in `if hour < 12 { scene.day[0] } else { scene.night[0] }`.
