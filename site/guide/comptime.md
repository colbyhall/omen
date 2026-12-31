# Comptime

Any code can run while the program compiles. That one idea does the work of generics, macros and code generators, and it's the same language that you already write.

## Run a function early

Put `comptime` in front of a call, and the compiler runs it. `parse_port` below is a normal function, used once while compiling and once while running.

```omen
const std = @import("std");

const parse_port = fn(text: []const u8) ?u16 {
    var port: u32 = 0;
    for c in text {
        if c < '0' || c > '9' { return .none; }
        port = port * 10 + (c - '0');
        if port > 65535 { return .none; }
    }
    return if text.len > 0 { .some(@cast(u16, port)) } else { .none };
};

const main = fn() void {
    // Runs in the compiler. The program only has the answer in it.
    const .some(port) = comptime parse_port("8080") else {
        @compileError("that isn't a port");
    };
    std.io.print("listening on {d}\n", .{port});

    // The same function, in the running program.
    std.io.print("{any}\n", .{parse_port("70000")});
};
```

```output
listening on 8080
.none
```

Try changing `"8080"` to `"80a"`. Now the program doesn't compile, so nobody can ever start it with a bad port.

## Build data once

A `comptime` block can have variables and loops. The last thing in it is the result, so the compiler works out this list, and the program only has the numbers in it.

```omen
const std = @import("std");

const primes = comptime {
    var found: []const u32 = &.{};
    for n in 2..60 {
        var is_prime = true;
        for p in found { if n % p == 0 { is_prime = false; } }
        if is_prime { found = found ++ &.{@cast(u32, n)}; }
    }
    found
};

const main = fn() void {
    std.io.print("{d} primes: {any}\n", .{ primes.len, primes });
};
```

```output
17 primes: &.{ 2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59 }
```

`++` puts two lists together. It only works while compiling, because it makes a new list each time, and a running program should say where the memory for that comes from.

## Types are values

There is no extra syntax for generic types. One of those is a function that takes types or numbers, and returns a `struct`. Calling it twice with the same ones gives the same type.

```omen
const std = @import("std");

const Grid = fn(comptime T: type, comptime width: usize, comptime height: usize) type {
    return struct {
        cells: [width * height]T,

        pub const filled = fn(value: T) @This() { return .{ .cells = @splat(value) }; };

        pub const at = fn(self: *@This(), x: usize, y: usize) *T {
            return &self.cells[y * width + x];
        };
    };
};

const main = fn() void {
    var board: Grid(u8, 9, 3) = .filled('.');
    board.at(4, 1).* = '#';
    board.at(7, 2).* = '#';
    for y in 0..3 { std.io.print("{s}\n", .{board.cells[y * 9..y * 9 + 9]}); }
};
```

```output
.........
....#....
.......#.
```

`comptime T: type` means that the compiler has to know `T`, so it can't depend on what happens while the program runs. `@This()` is the struct around it, which has no name of its own here. `std.ArrayList` and `std.HashMap` are made like this.

## Look inside a type

`@typeInfo` describes a type: which fields it has, and their names and types. `comptime for` repeats its body for each of them while compiling, so every field can have another type. `@field` gets one by its name.

```omen
const std = @import("std");

const print_fields = fn(value: anytype) void {
    const .@"struct"(info) = @typeInfo(@TypeOf(value)) else {
        @compileError("print_fields needs a struct");
    };
    comptime for field in info.fields {
        std.io.print("{s:<8} {any}\n", .{ field.name, @field(value, field.name) });
    }
};

const Server = struct { host: []const u8, port: u16, secure: bool = true };

const main = fn() void {
    print_fields(Server.{ .host = "localhost", .port = 8080 });
};
```

```output
host     "localhost"
port     8080
secure   true
```

None of this is left in the program. It's as if you had written one `print` for each field. `{any}` shows every value this way, and it's how a `std.HashMap` can have any struct as a key.

`struct` is a word of the language, so as a name it is written `@"struct"`.

## Your own error messages

`anytype` takes a value of any type. Check first that it has what you need, and call `@compileError` if not. Then whoever uses your function gets an answer they understand, and not a mistake somewhere inside your code.

This one doesn't compile. Take out the line that draws a `Square`, and run it.

```omen broken
const std = @import("std");

const render = fn(shape: anytype) void {
    const T = @TypeOf(shape);
    if !@hasDecl(T, "draw") {
        @compileError(@typeName(T) ++ " needs a 'draw' function");
    }
    shape.draw();
};

const Circle = struct {
    radius: u32,
    pub const draw = fn(self: Circle) void {
        std.io.print("circle {d}\n", .{self.radius});
    };
};
const Square = struct { side: u32 };

const main = fn() void {
    render(Circle.{ .radius = 3 });
    render(Square.{ .side = 4 });
};
```

```output
line 6: error: Square needs a 'draw' function
            @compileError(@typeName(T) ++ " needs a 'draw' function");
            ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
line 21: note: needed here
        render(Square.{ .side = 4 });
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

## What can't run early

- Whatever needs the computer that the program runs on: files, printing, the time, or getting memory.
- Functions from C.
- Values that are only known later, such as a function's normal parameters.

The compiler says so when you try. If code never ends, it gives up after a while and says that too.
