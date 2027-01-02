# Shaders

A shader is a program for the graphics card, which runs it for thousands of pixels at the same time. Most languages need another language for that. In Omen, a shader is a function like any other.

## Two functions

Graphics cards draw triangles. They ask two questions about each one: where on the screen are its corners, and what color does each pixel inside have? A function answers each of them:

```omen part
const std = @import("std");
const math = std.math;
const shader = std.shader;
const Vec2 = math.Vec2;
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;

pub const Corner = struct { position: Vec2, color: Vec3 };

// Runs for each corner of a triangle.
const place = fn(corner: Corner) shader.Placed(Vec3) {
    return .{ .position = .{ corner.position.x, corner.position.y, 0, 1 }, .out = corner.color };
};

// Runs for each pixel inside of it, and returns its color.
const shade = fn(color: Vec3) Vec4 { return math.join(color, 1.0); };

pub const triangle = shader.Program(.{ .vertex = place, .fragment = shade });
```

The first one is called a vertex shader, and the second one a fragment shader.

- `position` says where the corner is. The left edge of the screen is at -1 and the right one at 1, and it's the same from the bottom to the top. The third number is how far away it is. The fourth one is 1 for now.
- `out` goes to the fragment shader. A pixel between a red corner and a blue one gets a mix of both.
- A color is red, green, blue, and how solid it is. Each goes from 0 to 1.

`shader.Program` puts the two together, and checks that the second one takes what the first one gives.

## Try one without a graphics card

Since they are functions, you can call them yourself. This program asks a fragment shader about every pixel of a small picture, and prints a letter for how bright it is:

```omen
const std = @import("std");
const math = std.math;
const Vec2 = math.Vec2;
const Vec4 = math.Vec4;

// A ball with light from the top left. `at` goes from -1 to 1.
const shade = fn(at: Vec2) Vec4 {
    const inside = 1 - math.length_sq(at);
    if inside < 0 { return .{ 0, 0, 0, 1 }; }
    const surface = math.join(at, math.sqrt(inside));
    const sun = math.normalize(math.Vec3.{ -1, 1, 1 });
    const light = math.max(math.dot(surface, sun), 0.15);
    return .{ light, light, light, 1 };
};

const main = fn() void {
    const letters = ".,:-=+*#%@";
    for y in 0..14 {
        for x in 0..30 {
            const at = (Vec2.{ @cast(f32, x), @cast(f32, y) } - .{ 14.5, 6.5 }) / .{ 15, -7 };
            std.io.print("{c}", .{letters[@cast(usize, shade(at).x * 9.9)]});
        }
        std.io.print("\n", .{});
    }
};
```

```output
.........#%%%###**+=-.........
......@@@@@@%%%##**++=-:......
....@@@@@@@@%%%##**++==-:,....
..%@@@@@@@@%%%###**++==-:,,,..
.%@@@@@@@@%%%###**++==--:,,,,.
#%%@@@@%%%%###***++==--:,,,,,,
#%%%%%%%%###***+++==--:,,,,,,,
*########****+++==--::,,,,,,,,
+*********+++===--::,,,,,,,,,,
.=+++++++====---::,,,,,,,,,,,.
..--====----:::,,,,,,,,,,,,,..
....:::::::,,,,,,,,,,,,,,,....
......,,,,,,,,,,,,,,,,,,......
.........,,,,,,,,,,,,.........
```

Move the sun, or make a hole in the ball. On a graphics card the same function would draw it smoothly.

`std.math` has what you need for this: vectors like `Vec3`, `dot`, `length` and `normalize` for directions, and `sin` and `cos`. Operators work on a whole vector at once.

## What the program shares

A shader often needs more than the triangle, such as the place of the camera or a list of lights. That goes into a struct, which both functions can take:

```omen
const std = @import("std");
const math = std.math;
const shader = std.shader;
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;

const Camera = struct { view: math.Mat4 };
const Light = struct { at: Vec3, kind: enum { lamp, sun }, color: Vec3 };

const Scene = struct {
    camera: *const Camera,
    lights: []const Light,
};

const place = fn(corner: Vec3, scene: Scene) shader.Placed(Vec3) {
    return .{ .position = scene.camera.view.apply(math.join(corner, 1.0)), .out = corner };
};

const shade = fn(at: Vec3, scene: Scene) Vec4 {
    var light: Vec3 = .{ 0, 0, 0 };
    for one in scene.lights {
        light += switch one.kind {
            .sun => one.color,
            // A lamp is weaker when it's further away.
            .lamp => one.color / math.max(math.length_sq(one.at - at), 1),
        };
    }
    return math.join(light, 1.0);
};

pub const room = shader.Program(.{ .vertex = place, .fragment = shade });

const main = fn() void {
    const camera: Camera = .{ .view = .translation(.{ 0, 0, -5 }) };
    const scene: Scene = .{
        .camera = &camera,
        .lights = &.{
            .{ .at = .{ 0, 2, 0 }, .kind = .lamp, .color = .{ 1, 0.5, 0 } },
            .{ .at = .{ 0, 0, 0 }, .kind = .sun, .color = .{ 0.25, 0.25, 0.25 } },
        },
    };
    std.io.print("{any}\n", .{shade(.{ 0, 0, 0 }, scene)});
    std.io.print("{any}\n", .{place(.{ 1, 2, 0 }, scene).position});
};
```

```output
.{ 0.5, 0.375, 0.25, 1 }
.{ 1, 2, -5, 1 }
```

The type of each field says what it is. A pointer is one value, and a slice is a list. A `shader.Texture2D` is a picture, and `scene.wall.sample(at)` is its color at a place.

Both sides use the same `Light`, and it has the same bytes in both. So the program copies its list to the graphics card as it is. If you add a field, both change, and there's no second version of the struct to keep up to date.

## Leave a pixel out

A fragment shader can also return a `?Vec4`. Where it's `.none`, you see what was there before:

```omen part
const shade = fn(at: Vec2, scene: Scene) ?Vec4 {
    const color = scene.leaf.sample(at);
    // Around the leaf, the picture is empty.
    return if color.w < 0.5 { .none } else { .some(color) };
};
```

## Move and turn things

A matrix says how to move, turn or grow something. `mul` puts two of them together, and the one on the right comes first:

```omen
const std = @import("std");
const math = std.math;
const Mat4 = math.Mat4;

const main = fn() void {
    const up: math.Vec3 = .{ 0, 1, 0 };
    const turn = Mat4.rotation(up, math.pi / 4);
    // It sees a quarter of a turn from the bottom to the top, and the picture is twice as wide
    // as high.
    const camera = Mat4.perspective(math.pi / 2, 2, 0.1, 100);

    // The same corner of a box, 3 and 30 steps in front of the camera.
    const distances: [_]f32 = .{ 3, 30 };
    for away in distances {
        const all = camera.mul(Mat4.translation(.{ 0, 0, -away })).mul(turn);
        const position = all.apply(.{ 1, 1, 1, 1 });
        // In percent of the way from the middle to the edge.
        const percent = position.xy / position.w * 100.0;
        std.io.print("{d:.1} to the right, {d:.1} up\n", .{ percent.x, percent.y });
    }
};
```

```output
23.6 to the right, 33.3 up
2.4 to the right, 3.3 up
```

`perspective` is what makes things smaller when they are far away. It puts the distance into the fourth number of a position, and the graphics card divides the others by it.

## Onto the screen

`triangle.code(.metal)` is the code of both functions, as text. It's part of your program, so there are no extra files to load. Omen doesn't open windows itself, so give the text to a library that can, such as SDL.

Two examples in the [repository](https://github.com/colbyhall/omen) do that. With a Mac and SDL 3, run them like this:

```sh
brew install sdl3
./omen-out/omen run examples/triangle/main.omen -L/opt/homebrew/lib -lSDL3
./omen-out/omen run examples/boxes/main.omen -L/opt/homebrew/lib -lSDL3
```

The first one draws a triangle with three colors. In the second one, a camera goes around three boxes with a picture on them. Both use `examples/shared/gpu.omen`, which tells SDL what a shader needs by looking at its types. You can copy that file.

Only Apple's graphics cards work for now. To see what they get, use `omen metal file.omen`.

## What is different

A graphics card has no way to stop a program. So some things that would be a panic go on with an answer:

- A whole number that is too large starts over, like with `+%`.
- Dividing by 0 gives 0.
- An index past the end takes the last item.

A test of the same function on the CPU finds these mistakes, so write some:

```omen part
test "a lamp is as bright as it gets up close" {
    const lamp: Light = .{ .at = .{ 0, 0, 0 }, .kind = .lamp, .color = .{ 1, 1, 1 } };
    const scene: Scene = .{ .camera = &.{ .view = .identity }, .lights = &.{lamp} };
    @expectEqual(shade(.{ 0, 0, 0 }, scene), .{ 1, 1, 1, 1 });
}
```

Some things don't work at all, and the compiler tells you: `f64`, `@panic`, functions from C, and choosing between two pointers while the shader runs. The [reference](../reference/#what-a-shader-does-differently) has the whole list.
