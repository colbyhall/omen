# Omen's syntax

The language is called Omen, its files end in `.omen`, and the command is `omen`.

## Decided

### Functions are values

Functions are declared by binding a function expression to a name.

```zig
const foo = fn() bool {
    return true;
};
```

The return type follows the parameters, with no arrow, and is always written, even
when it is `void`.

A function that never returns says `noreturn`. It has to end every way through in
`@panic`, a loop without an end or another function like it, and a call to it works
wherever code has to leave:

```zig
const fail = fn(message: []const u8) noreturn {
    std.debug.print("{s}\n", .{message});
    std.process.exit(1);
};

const .ok(text) = fs.read(gpa, path) else .err(_) { fail("can't read it"); };
```

Nothing else can be `noreturn`: no variable, field or parameter. An `extern fn` can
say it too. If it returns anyway, the program stops.

`fn` without a body is a function type.

```zig
const Callback = fn(i32) bool;
```

### Comments

`//` starts a note for whoever reads the code. `///` describes what comes right after it:
a function, a constant, a type, a field or a variant. `//!` at the top describes the whole
file.

```zig
//! Birds, and how to count them.

/// One kind of bird.
pub const Bird = struct {
    /// In English.
    name: []const u8,
    // Not in the documentation, since this is only a note.
    seen: u32 = 0,
};
```

- Several lines in a row belong together, and an empty `///` starts a new paragraph.
- A `///` goes on a line of its own, above what it describes.
- It's an error if there is nothing to describe, such as in front of a statement or a
  test, or if a `//!` isn't at the top.
- `////` and longer is an ordinary comment.

`omen docs file.omen` makes web pages about everything `pub` in a file, and prints where
the first one is. It goes on with the files that are `pub` in it, as in
`pub const fs = @import("fs.omen");`. A name that comes from another file, like
`pub const Error = os.Error;`, gets the description from there, unless it has its own.
`omen docs std` is about the standard library.

A description can use a small part of Markdown:

- An empty line starts a new paragraph, and `- ` or `1. ` a list.
- Text in backticks is code. If it is a name, like `File.open`, it becomes a link.
- `[text](https://...)` is a link to somewhere else, and `**this**` is bold and `*this*`
  is italic.
- Lines that start with `|` are a table. The first one is its head, and the second one is
  like `|---|---|`.
- Lines that start with two more spaces, or are between two lines of three backticks, are
  code that keeps its lines.

### No closures

Functions never capture. Using a runtime local from an enclosing function is a
compile error. Globals and comptime-known values, such as an enclosing
`comptime T: type`, are allowed. To carry data along, pass a struct with a
method.

```zig
const ByDistance = struct {
    origin: Point,

    pub const less = fn(self: ByDistance, a: Point, b: Point) bool {
        return dist(self.origin, a) < dist(self.origin, b);
    };
};

std.algo.sort_with(points, ByDistance.{ .origin = origin });
```

### No parens around conditions

`if`, `while`, `for` and `switch` take their operand without parens. Braces are
always required on `if`, `while` and `for` bodies.

### No pipe captures

There is no `|x|` syntax. Names are introduced by `const` or `var`, by the names
before `in` in a `for`, or by a pattern.

```zig
if const .some(user) = find(id) { greet(user); }
while const .some(line) = lines.next() { parse(line); }
for shape, i in shapes, 0.. { draw(shape, i); }
```

`if const` and `while const` take a pattern, so they work with any union:
`if const .circle(r) = shape { }`.

### One name, one meaning

As in Zig, a new name can't be one that can already be seen: not in an inner block, not
as a parameter, and not in a pattern. After the block of a name has ended, it can be used
again.

```zig
const quit: u8 = 113;

if const .code(quit) = key { }   // error: this would not compare with 113
if const .code(c) = key { }      // c is new
if const .code(113) = key { }    // compares
```

Labels can't hide each other either: a loop or block can't have the label of one around
it. A label and a value can have the same name.

A type can have functions with the same name as something outside it, such as `File.read`
in a file that has a `read` of its own. Where both can be seen, `read` alone is an error.

### `switch`

The keyword is `switch`, with patterns in the style of Rust's `match`.

In patterns:

- A bare name compares against an existing value.
- A name inside a payload introduces a new variable.
- `_` matches anything.
- `'0'..='9'` matches a range, including both ends.
- The payload can be left out when it isn't needed: `.err` means `.err(_)`.
- `a | b` matches either one. If one part introduces a name, all of them have to, with
  the same type: `.circle(size) | .square(size) => draw(size)`.

`==` and `!=` check for a single variant. Only its name is given, whatever it holds:

```zig
if shape == .circle { round += 1; }
const is_done = next == .none;
```

Two unions can't be compared, and neither can what one holds, as in `x == .some(3)`.
Patterns do that.

An arm is an expression, `return`, `break`, `continue`, an assignment or a block.
All but the block end at the comma:

```zig
switch key {
    .left => speed = -1,
    .right => speed = 1,
    .escape => return,
    _ => {},
}
```

```zig
switch T { u32 => a(), _ => b() }                // compares T to u32
switch shape { .circle(r) => a(r), _ => b() }    // r is new
```

`return`, `break` and `continue` are statements, not expressions, so
`const x = return 5;` is an error. A `switch` arm can still be one of them without
braces.

```zig
switch token {
    .number(n) => use(n),
    .space => continue,
    .end => return .none,
}
```

### Labeled `switch`

`continue :label value` jumps back to the top of a labeled `switch` with a new
value. An arm that doesn't `continue` ends it. The value can carry data, as in
`continue :state .retry(attempts + 1)`.

```zig
var i: usize = 0;
state: switch State.integer {
    .integer => switch char_at(src, i) {
        '0'..='9' => { i += 1; continue :state .integer; },
        '.' => { i += 1; continue :state .fraction; },
        _ => {},
    },
    .fraction => switch char_at(src, i) {
        '0'..='9' => { i += 1; continue :state .fraction; },
        _ => {},
    },
}
```

### Typed literals use a dot

`Point.{ .x = 1 }`, or `.{ .x = 1 }` when the type is inferred.

### `.name` for a known struct

Where a struct type is already known, `.name` is short for `Color.name`. It works
for constants and functions declared inside the struct that give a value of that
struct, and looks like a variant of an enum.

```zig
const Color = struct {
    r: u8, g: u8, b: u8,

    pub const red = Color.{ .r = 255, .g = 0, .b = 0 };
    pub const gray = fn(level: u8) Color { return .{ .r = level, .g = level, .b = level }; };
};

var color: Color = .red;
color = .gray(20);
var arena: std.heap.Arena = .init(gpa);
```

### Packed structs

A `packed struct` is stored as one unsigned number, which is also what C sees. The
first field is the lowest bit.

```zig
const WindowFlags = packed struct(u64) {
    fullscreen: bool = false,
    opengl: bool = false,
    occluded: bool = false,
    hidden: bool = false,
};

var flags: WindowFlags = .{ .opengl = true };
flags.hidden = true;
const number = @bitCast(u64, flags);          // 10
```

- Fields can be `bool` (one bit), integers, enums and other packed structs.
- They don't have to fill the number. The other bits are 0 in a literal, and
  `@bitCast` keeps whatever they were.
- `==` compares the whole number.
- A field has no address, so `&flags.hidden` is an error.
- An enum in it is checked when it is read, since the number can come from
  anywhere.

### Keywords as names

A name that clashes with a keyword is written `@"struct"` everywhere, as in Zig,
including after a dot: `info.@"struct"`.

### Logical operators

`&&`, `||` and `!`. There are no `and` / `or` keywords. `&&` and `||` skip the
right side when the left side decides the result.

### Operator precedence

Tightest first:

1. `*` `/` `%`
2. `+` `-` `++`
3. `<<` `>>`
4. `&`
5. `^`
6. `|`
7. `==` `!=` `<` `<=` `>` `>=`
8. `&&`
9. `||`

The wrapping and saturating forms, such as `+%` and `*|`, sit with their plain
operator. Unlike C, `a & b == c` means `(a & b) == c`.

Comparisons can't be chained: `a == b == c` is an error.

### Integer overflow

As in Zig. `+` traps on overflow in safe builds, `+%` wraps, and `+|` stops at the
largest value. The same goes for `-` and `*`. `std.math.add(a, b)`, `sub` and `mul`
are a `?T` that is `.none` if the result doesn't fit.

The types of the two sides decide, and not where the result goes: with two `u8`,
`const sum: u32 = a + b;` traps if the sum doesn't fit in a `u8`.

Integers have 8, 16, 32, 64 or 128 bits, or the size of a pointer (`usize` and
`isize`), which is 64 bits, or 32 for the web. A number that is only known while compiling can be as large as the
largest `u128`, in either direction.

A literal takes the type of what is around it, if it fits. For an `f32` or `f64`, a
whole number has to be exact: `const x: f32 = 16777217;` is an error, since the
closest `f32` is 16777216. A decimal number such as `0.1` is rounded to the closest
one, and is only an error if it's too large.

It also gets one through operators: in `flags & ~(1 << n)`, the `1` has the type of
`flags`.

### Casting

Number conversions that cannot lose anything are automatic, such as `u8` to
`u32`. Every other number conversion is written `@cast(T, x)`, always with the
type.

```zig
const x = @cast(f32, count) * scale;
const small = @cast(u8, total);     // traps in safe builds if it doesn't fit
const whole = @cast(i32, 3.7);      // 3
```

It converts enums to whole numbers and back as well:

```zig
const code = @cast(u32, key);       // 44
const key = @cast(Key, 44);         // .space, traps if no variant is 44
```

When the number might be wrong, `std.enum_from(Key, number)` returns a `?Key`.

Riskier conversions have their own names:

- `@truncate(T, x)` drops the high bits.
- `@bitCast(T, x)` reinterprets the bits, between numbers and packed structs of
  the same size.
- `@ptrCast(*T, p)` changes a pointer's type.

### Block values

A block's value is its last expression, when that expression has no trailing
semicolon. With a semicolon it is a statement and the block has no value.

```zig
const price = if is_member {
    const discount = lookup_discount(user);
    base - discount
} else {
    base
};
```

Function bodies are the exception: they always use an explicit `return`.

```zig
const add = fn(a: i32, b: i32) i32 {
    return a + b;
};
```

Labeled `break :label value` remains available for producing a block's value
early.

A block that always leaves, through `return`, `break`, `continue` or
`@compileError`, is allowed wherever a value of any type is expected.

### Semicolons after blocks

An operator can come right after the `}` of a block that has a value, as in
`if big { 10 } else { 1 } * count`. After one without a value, a `-`, `&` or `*` starts the
next statement.

`if`, `while`, `for`, `switch` and blocks need no semicolon when they stand alone
as statements. As part of a larger statement, that statement still needs one.

```zig
if ready { start(); }
const x = if ready { 1 } else { 2 };
```

### Generics

Generics work as in Zig: `comptime T: type` for types passed explicitly and
`any` for types taken from the argument. There is no constraint syntax.
Functions that need to restrict a type check it at the top of the body and call
`@compileError`.

```zig
const require_ordered = fn(comptime T: type) void {
    switch @typeInfo(T) {
        .int(_) | .float(_) => {},
        _ => @compileError(@typeName(T) ++ " is not ordered"),
    }
};

const max = fn(a: any, b: @TypeOf(a)) @TypeOf(a) {
    comptime require_ordered(@TypeOf(a));
    return if a > b { a } else { b };
};
```

`@hasDecl(T, "draw")` is whether a type has a function or constant with that name. Fields
and variants don't count, and neither does something private to another file. It works for
any type, and is `false` for those that can't have any.

```zig
const render = fn(shape: any) void {
    const T = @TypeOf(shape);
    if !@hasDecl(T, "draw") { @compileError(@typeName(T) ++ " needs a 'draw' function"); }
    shape.draw();
};
```

### `comptime for`

`comptime for` unrolls a loop at compile time. It replaces Zig's `inline for`.

### Types from data

`@typeInfo(T)` turns a type into data, and three builtins make a type from a
list of fields, like the ones it returns:

```zig
@Struct(fields)       // []const std.TypeInfo.Field
@Union(fields)        // []const std.TypeInfo.UnionField
@Enum(u8, fields)     // []const std.TypeInfo.EnumField
```

```zig
// Every field of `T`, but optional.
const Partial = fn(comptime T: type) type {
    const .@"struct"(info) = @typeInfo(T) else { @compileError("Partial needs a struct"); };
    var fields: []const Field = &.{};
    comptime for f in info.fields {
        const none: ?f.type = .none;
        fields = fields ++ &.{Field.{ .name = f.name, .type = ?f.type, .default = .some(none) }};
    }
    return @Struct(fields);
};

const change = Partial(Player).{ .hp = .some(3) };
```

Other types have their own syntax, so there is no `@Type`. A type made like this
has no functions; put it in a struct to add some. The same list always gives the
same type.

`@Tuple(&.{ i32, bool })` takes a list of types. It is the type of a literal without
names that holds those, such as `.{ 1, true }`.

### `@call`

`@call(f, args)` calls a function with the arguments in a tuple. `@call(add, .{ 1, 2 })`
is the same as `add(1, 2)`. This makes it possible to wrap any function:

```zig
const timed = fn(comptime f: any, args: std.Args(f)) std.Return(f) {
    const start = now();
    defer report(start);
    return @call(f, args);
};

const sum = timed(add, .{ 1, 2 });
```

- `std.Args(f)` is a tuple type with the parameters of `f`, and `std.Return(f)` is what it
  returns. Both also take the type of a function, but not a generic function, since that
  has different types for each call. With `args: std.Args(f)` the `1` above is an `i32`,
  where with `args: any` it would be an `i64`.
- `@call` itself also takes generic functions. In a literal, each argument gets its type
  from the parameter, as in any call.
- A function that returns nothing can `return` a call to another one that returns nothing,
  so wrappers like this work for those too.

### `any` values

A field, constant or item can have the type `any`, which holds any value
together with its type. It only exists while compiling. Once the value is known,
using it gives the value itself, with its own type:

```zig
if const .some(value) = f.default { print("{s} = {any}\n", .{ f.name, value }); }
```

### Errors

Errors are ordinary `union(enum)` types. There are no error sets and no `E!T`
syntax. A function that can fail returns a union.

```zig
const ParseError = union(enum) {
    unexpected_token: struct { line: u32, found: Token },
    unexpected_eof,
};

const ParseResult = union(enum) {
    ok: Ast,
    err: ParseError,
};
```

### Optionals

`?T` is shorthand for `std.Option(T)`, an ordinary library union.

```zig
const Option = fn(comptime T: type) type {
    return union(enum) { some: T, none };
};
```

Only the type has a shorthand. Values are always written `.some(x)` and `.none`,
and nothing is wrapped automatically. There is no `orelse`.

### Pointers are never null

A `*T` always points at something. A pointer that may be missing is `?*T`, which
is stored as a single pointer with null meaning `.none`, so it matches a C
pointer. The language has no `null`.

```zig
const find = fn(list: *List, id: u32) ?*Node {
    var next = list.head;
    while const .some(node) = next {
        if node.id == id { return .some(node); }
        next = node.next;
    }
    return .none;
};

const .some(node) = find(list, 7) else { return; };
```

### Pointers, slices and arrays

As in Zig.

```zig
const p: *Player = &player;             // p.hp works directly, p.* is the whole value
const view: *const Player = &player;    // read-only
const grid: [4]u8 = .{ 1, 2, 3, 4 };    // the size is part of the type
const part: []const u8 = grid[1..3];    // pointer plus length, checked in safe builds
```

Array literals take their type from the name. `_` counts the items. There is no
`[_]T.{ ... }` form.

```zig
const inputs: [_][]const u8 = .{ "1 + 2", "3 * 4" };
```

`@splat(x)` fills an array or a vector with one value, which is worked out once. The type has
to be known from where it goes.

```zig
var buffer: [16]u8 = @splat(0);
var bricks: [rows][columns]bool = @splat(@splat(true));
```

A function can't return a pointer or slice to its own variables, since they are gone
by then. What is known while compiling is a constant of the program, so a pointer to
that can be returned.

```zig
const vtable = fn() *const VTable { return &.{ .go = go }; };                 // fine
const wrong = fn(go: fn() void) *const VTable { return &.{ .go = go }; };     // error
```

This looks at what is written in the `return`, also inside structs and variants like
`.some(&x)`. It doesn't follow variables, so `const p = &x; return p;` isn't noticed.
While compiling, variables stay for as long as something leads to them, so functions
that only run then may do it.

### Vectors

`@Vector(3, f32)` is three `f32` that operators work on all at once. The length comes
first, as in `[3]f32`. `std.math` has `Vec2`, `Vec3` and `Vec4` for `f32`.

```zig
var place: Vec3 = .{ 1, 2, 3 };
place += speed * 0.5;
place.y -= 1;
const side = place.zx;
if math.all(place == goal) { … }
```

- Items are numbers or `bool`, from 1 to 64 of them.
- `.x`, `.y`, `.z`, `.w` and `v[i]` are one item. Up to four letters give a new vector.
  There is no `.rgb`, and only one item can be assigned at a time.
- A plain number next to an operator counts for every item. Anywhere else, such as for an
  argument, it takes `@splat`. So a number doesn't turn into a vector unseen.
- Two vectors need the same type. `@cast` converts each item.
- Integers still stop the program if one item doesn't fit.
- A comparison gives a vector of `bool`, also with `==`. `math.all` makes one `bool` of it.
- In memory a vector is the same as an array, so `Vec3` takes 12 bytes. C gets one
  through a pointer or in a struct.
- There are no loops over a vector, and no slices of one.

`math.length(v)` is how long a vector is, since `v.len` is how many items it has. There are
also `length_sq`, `distance` and `normalize`, which gives `nan` if all items are 0. They are
functions and not methods, like everything else for vectors.

`@sqrt` is part of the compiler, because processors have an instruction for it. `math.sin`
and `math.cos` are written in Omen, so they give the same result on every system and while
compiling.

A matrix is a struct in `std.math`, made of columns. `m.apply(v)` is the matrix times a
vector on its right, and `a.mul(b)` does `b` first. There is no `*` for it. `Mat4` is also
made with `scaling`, `translation`, `rotation` and `perspective`.

### `undefined`

`undefined` makes room for a value that comes later, as in Zig. The type has to be known
from where it goes, and it works for any type.

```zig
var buffer: [4096]u8 = undefined;

const Text = struct { bytes: [64]u8 = undefined, len: usize = 0 };
```

This is how code that works with any struct can make one, field by field:

```zig
const convert = fn(comptime T: type, from: any) T {
    var out: T = undefined;
    const .@"struct"(info) = @typeInfo(T) else { @compileError("needs a struct"); };
    comptime for field in info.fields { @field(out, field.name) = @field(from, field.name); }
    return out;
};
```

- Nothing checks that every part gets a value before it is used. When the program runs, the
  room is filled with `0xaa` bytes first, so that a mistake is easier to notice. In a `var`
  outside any function it's zeros instead, which take no room in the program.
- While compiling, using something before it has a value is an error. So is a string or
  slice made while compiling that still has a part like that.
- `const x: i32 = undefined` is an error, since `x` could never get a value.
- It can't be used in a calculation or a condition: `x + undefined` is an error.

### Binding by pointer

`*` before a new name in a `for` or a pattern makes it a pointer to the original
instead of a read-only copy.

```zig
for *enemy in enemies { enemy.hp -= 1; }

switch shape {
    .circle(*r) => { r.* *= 2; },
    _ => {},
}
```

### Files and imports

As in Zig. A file is a struct, and `@import` returns it. Declarations are private
to their file unless marked `pub`.

```zig
const std = @import("std");

pub const parse = fn(src: []const u8) Result(Ast, ParseError) { ... };
```

A module is a file with a name, and `@import("gpu")` works in every file of the program. The names
come from `build.omen`, or from `--module gpu=libs/gpu.omen`.

### Calling C

`extern fn` declares a function whose body is in C. The name in C is the name of
the constant, unless another is given in parentheses.

```zig
const abs = extern fn(i32) i32;
const init = extern("SDL_Init") fn(flags: u32) i32;
```

`*void` is C's `void *`: a pointer to something unknown. Other pointers turn into
it without a cast, and `@ptrCast` gets back. There is no `opaque`; a handle from C
is wrapped in a struct:

```zig
const File = struct {
    handle: *void,

    const fclose = extern fn(file: *void) i32;
    pub const close = fn(self: File) void { _ = fclose(self.handle); };
};
```

C headers can't be imported, so there is no `@cImport`.

`export fn` is the other direction: a function with a body that C can call by its
name. It also takes another name in parentheses.

```zig
const add_score = export fn(player: i32, points: i32) void { ... };
const add = export("game_add") fn(a: i32, b: i32) i32 { return a + b; };
```

For C these are `void add_score(int32_t player, int32_t points);` and
`int32_t game_add(int32_t a, int32_t b);`. On the web, the page calls them.

### Unwrapping with `else`

`const <pattern> = expr else <pattern> { };` unwraps one variant and handles the
rest. It works with any union. Leaving out the second pattern covers everything
the first one didn't match. The `else` body must leave the scope.

```zig
const .ok(ast) = parse(src) else .err(e) { return .err(e); };
const .connected(session) = connect(addr) else { return; };
```

### Passing failures up with `try`

`try(<pattern>) expr` evaluates to the payload of the named variant. Any other
variant is returned from the function. It is an expression and works with any
union.

```zig
const ast = try(.ok) parse(src);

// same as
const .ok(ast) = parse(src) else .err(e) { return .err(e); };
```

- Other variants are returned by name, so the function's return type needs a
  variant with the same name and payload type. Otherwise it is a compile error.
- A payload that is an enum or a union can go into a larger union. That needs a variant
  with the same name and payload for each one it has. `std.Errors` makes such a type out
  of smaller ones. Nothing else is converted; when the payload types differ otherwise,
  use `else`.
- It counts as a return, so `defer(<pattern>)` runs.

There is no `catch`; `switch` and `else` cover it.

`main` is a `fn() void`, or returns a `std.Result(void, E)`. An error is then printed to
stderr, like `error: .not_found`, and the exit code is 1.

### Cleanup

Cleanup is manual and visible. `defer` runs an expression, an assignment or a
block when the scope exits. There are no destructors and no move semantics.

```zig
depth += 1;
defer depth -= 1;
```

`defer(<pattern>) stmt;` runs only when the function returns a value matching
the pattern. The value tested is always the function's return value, so it works
with any return type: optionals, `Result`, or any other union.

```zig
const make_node = fn(gpa: Allocator, src: []const u8) ?*Node {
    const node = gpa.create(Node);
    defer(.none) gpa.destroy(node);

    if src.len == 0 { return .none; }   // node is destroyed
    return .some(node);                 // node is kept
};
```

Both forms run together in reverse order. Reaching the end of a block or using
`break` does not trigger the pattern form.

The statement after a plain `defer` cannot start with `(`; wrap it in braces.

### Tests

```zig
const half = fn(x: i32) i32 { return x / 2; };

test "half rounds down" {
    @expect(half(9) < 5);
    @expectEqual(half(9), 4);
}
```

`omen test file.omen` runs the tests in a file and in what it imports, except for
the standard library. It needs no `main`. Everything else skips tests, without looking
for mistakes in them.

`omen test std` runs the tests of the standard library that is in the compiler. With a
path to one of its files, like `std/fs.omen`, it runs those of the library in that folder.

- A test goes next to the functions of a file, not inside a type. Everywhere else,
  `test` is a name like any other.
- A test can be named after something in the same file instead of with a string. Then
  it is the example for that, and `omen docs` shows its code under the description:

  ```zig
  test half { @expectEqual(half(9), 4); }
  test ArrayList.insert { ... }   // for something inside a type, also a generic one
  ```

  It is an error if there is nothing with that name. There can be one for each.
- With `omen docs file.omen --live compiler.wasm`, readers can change the examples in the
  pages and run them. `compiler.wasm` is this compiler for the web, from
  `omen build src/web.omen --target wasm32-web -o compiler.wasm`. An example is compiled
  as the test that it is, so it can use everything in its file. One that needs files,
  other programs or functions from C stays plain text.
- `@expect(condition)` shows both sides if the condition is a comparison:
  `expected n == limit, but n is 3 and limit is 4`.
- `@expectEqual(found, wanted)` also works for what has no `==`, like strings,
  structs and optionals. `wanted` gets the type of `found`.
- Both work in any function, not only in tests. When it isn't what was expected, the
  program stops.
- A `try` that would return something fails the test.
- Each test runs in a process of its own. So a panic or a crash only fails that test,
  and a `var` outside functions starts over for each. One that takes over a minute
  is stopped.
- What a test prints is only shown if it fails.
- `std.testing.gpa` is an allocator that fails the test if it doesn't free
  everything. `std.testing.Failing` is one that works as often as its `left` says, and
  then has no memory.

## Proposed

Chosen while writing the type checker, not yet confirmed.

- A value can't be silently dropped. `half(3);` is an error if `half` returns
  something; `_ = half(3);` ignores it.
- A variable needs a type when only a literal gives it one: `var x: i32 = 1;`, not
  `var x = 1;`. A `const` with a known value doesn't: `const x = 1;`.
- Operands and arguments run from left to right.
- `/` on integers rounds toward zero, and `%` takes the sign of the left side.
- A shift amount can be any integer type. Shifting by the full width or more
  traps, and `<<` drops bits that don't fit.

- `value.f()` passes `value` as the first argument, or a pointer to it if that is
  what `f` takes. If `f` takes a `*T`, `value` has to be a `var`.
- `.` looks through one pointer: `p.x` and `p.f()` work on a `*Point`.
- `&x` is a `*T` if `x` can be changed and a `*const T` if not. `*T` turns into
  `*const T`, `[]T` into `[]const T`, and a pointer to an array into a slice,
  without a cast.
- `&.{ 1, 2 }` and `&f()` point to a temporary that lasts until the function
  returns.
- `==` works on numbers, `bool`, enums, pointers and types. It doesn't work on
  structs, slices or arrays, and on unions only to check which variant one has.
- A `switch` has to handle every value, and an arm that can never match is an
  error. The error names a value that is missing, such as `'.lex(.bad)'`.
- `for x in list` takes an array or a slice directly. With several inputs, the
  lengths have to be equal, which is checked when the loop starts. `0..` has no
  length, so it needs another input next to it. `a..b` traps if `b` is below `a`.
- `a..=b` goes up to and including `b`, like in a pattern. `1..=0` has nothing in it, so
  `1..=count` works when the count is 0, and anything lower than that traps.
- The numbers of `first..` have to fit in its type for as long as the loop goes on. That is
  checked when the loop starts too. Whatever is already known while compiling is an error.
- `for x in &.{ 3, 5, 7 }` goes over a list that is written right there. The items have
  one type together, which is `i64` for plain numbers and `f64` for those with a fraction.
  For another type, declare the list first, as in `const list: [_]u8 = .{ 3, 5, 7 };`.
- A string is a `[]const u8`. The escapes are `\n`, `\r`, `\t`, `\0`, `\\`, `\'`,
  `\"` and `\x41`.
- Strings that are next to each other are one, as in C. This is how to write text
  over several lines:

  ```zig
  const usage =
      "usage: omen <command> <file>\n"
      "\n"
      "  tokens  print the tokens\n";
  ```

  Comments can go in between, and an escape can't go on in the next one. A comma
  that is missing in a list of strings isn't an error, but joins two of them.
- A default for a field has to be known while compiling. A field and a
  declaration of the same type can't share a name.
- An enum is stored in the smallest integer that fits, or in the one given, as in
  `enum(u16)`. Values can be given, as in `missing = 404`.

Running code while compiling:

- Any function can run while compiling. It happens wherever a value has to be
  known: constants outside functions, array lengths, defaults of fields, values
  of an enum, `comptime` arguments, and after `comptime`. A function that takes
  or returns a type always runs then.
- Such code can use variables, loops and pointers freely, but can't print or
  read a `var` from outside any function. It stops with an error after two
  million calls and rounds of loops.
- Memory made while compiling can't be changed by the program, so a pointer to
  it has to be a `*const T` or `[]const T`.
- The address of a `var` outside any function is known, so constants can hold it.
  If the `var` has its type written out, even its own value can.
- If the condition of an `if` is already known, only the branch that runs is
  checked. The same goes for `switch`, and for the right side of `&&` and `||`.
- A generic function is checked for each set of types and known values it is
  used with. The functions inside a generic type are only checked when used.
- Using the same arguments again gives the same type: `List(u8)` is always one
  type.
- An `any` argument that is a type, a function or a number literal is known
  inside the function, so `max(2, 3)` is worked out while compiling.
- A parameter that takes a type has to be marked `comptime`.
- `comptime for` makes each item a constant, so the items can be types or have
  different types. `break` and `continue` work.
- `++` joins arrays, slices and strings, but only ones that are known.
- `@compileError` is reported as soon as the code around it is checked. In code
  that only runs while compiling, it has to be reached.
- `@typeInfo(T)` returns the union in `src/builtin.omen`. Fields are in
  `.@"struct"(info)` as `info.fields`, each with a `name`, a `type` and a
  `default`, which is an `?any`. `info.backing` is the `u32` of a
  `packed struct(u32)`. `std.TypeInfo` is the type of that union.

Cleanup and unwrapping:

- `return`, `break`, `continue` and `try` can't leave a `defer`. A loop inside
  the `defer` can still use `break` and `continue`.
- The value of a `return`, a `break` or a block is worked out before anything
  deferred runs, so `defer x = 0;` doesn't change what `return x;` returns.
- `defer(<pattern>)` works with every pattern a `switch` takes, and can name
  what it matched: `defer(.err(e)) report(e);`. The name is a copy, so it can't
  change what is returned.
- The two patterns of `const ... else ...` have to cover every value together,
  and the first one may not cover all of them alone. Its names don't exist
  inside `else`. `var` makes them variables.
- A variant of a union can be `void`, which is the same as leaving out its type.
  So a function that only succeeds or fails can return `Result(void, E)`, and is
  called as `try(.ok) save();`.
- What comes after something that always leaves isn't checked, so
  `if @TypeOf(x) == bool { return 0; }` can guard the code below it. Code right
  after a plain `return`, `break` or `continue` is still checked.

Functions as values:

- `fn(i32) bool` is an ordinary type. A variable, a field, an array or a `?T` can
  hold a function, with no `*const` in front as in Zig. Only the exact same
  type fits, and `==` tells whether two are the same function.
- A function with `comptime` or `any` parameters is generic. It has no type
  of its own, so it can be called or passed as `comptime` or `any`, but not
  stored.
- `x.f(1)` calls a function in the field `f` with only `1`. A function declared
  in the type of `x` also gets `x`.
- The function is worked out before its arguments.
- After `if`, `while`, `for`, `switch` and a return type, `fn() void` is a type,
  and the `{` after it belongs to what is around it. Parentheses make it a
  function with a body.
- A known function passed as `any` stays known, so calls to it are direct.

Calling C:

- An `extern fn` is a function value like any other, but can't run while
  compiling. Functions of a program can be passed to C as they are.
- A pointer from C that can be null is a `?*T`, `?[*]T` or `?*void`. A plain `*T`
  promises that it never is.
- Structs are stored as in C, with the fields in order, so C can take them. An
  enum is its integer, so C's enums are `enum(u32)` or `enum(i32)`. C can't take
  slices, arrays, unions or other options.
- An enum that a C function returns is checked, also inside a struct, and traps
  if it has no such variant. The same goes for what C passes to an `export fn`.
  What it passes to a callback or writes through a pointer isn't checked, so use a
  number there and `std.enum_from`.
- For arithmetic on a `*void`, cast it to `[*]u8`: `p[a..b].ptr`.
- `run` and `build` pass whatever follows the file to the C compiler:
  `omen run a.omen -lsqlite3 helper.c`. The C library is always there.
- An `export fn` takes and returns what an `extern fn` can, so it can't be generic.
  It is part of the program even if nothing uses it, and Omen calls it like any
  other function. Its name in C can't be `main`, and only one can have each name.
- C functions that take any number of arguments, such as `printf`, don't work
  yet, and neither do variables from C.

Files:

- The path in `@import("dir/a.omen")` starts from the file it is written in.
  Files can import each other, and a file imported twice is the same type.
- `@import("std")` is the standard library, which is part of the compiler. Only
  the parts that a program uses are checked.
- `@embedFile("notes.txt")` is what a file holds, as a `[]const u8`. It becomes a
  part of the program, and the path works as in `@import`.
- `@import("builtin")` is what the compiler knows about this build: `os`, which is
  `.macos`, `.linux` or `.web`, and `arch`, which is `.aarch64`, `.x86_64` or
  `.wasm32`. Code for another system doesn't end up in the program:

  ```zig
  const builtin = @import("builtin");

  const errno_pointer = switch builtin.os {
      .macos => extern("__error") fn() *i32,
      .linux => extern("__errno_location") fn() *i32,
      .web => @compileError("the web has no numbers for errors"),
  };
  ```

  `omen c a.omen --target x86_64-linux` prints the C for another system. It only
  compiles on the system it was made for.

Projects:

- `omen build`, `omen run` and `omen test` without a file run `build` in the closest
  `build.omen`, which is an ordinary program. It gets a `*std.Build`. What isn't an option of
  `omen` is for that: names, and values such as `lld=true` for
  `b.option(bool, "lld", false, "...")`. What ends in `.omen` is always a file.
- `build` only describes programs, modules and commands. The work starts after it returns, and
  `std.Build` calls `omen` again for each program. Only `b.ask` runs something right away.
- What is done already isn't done again. That goes by what is in the files and not by their dates,
  so a file that was written again without a change doesn't matter. For a program, `omen` knows
  what it read. A command has to say it with `reads` and `makes`, and runs every time otherwise.
- What doesn't need each other runs at the same time. The output looks as if it ran in order.
- These are objects with methods, and not chains, since an unused result is an error.
- `program.define("version", ...)` is for values that the program gets from
  `@import("build").version`.
- `--release` is short for everything that a release needs. `--optimize` with `none`, `speed` or
  `size` only changes that one part, whichever comes first.

The web:

- `omen build a.omen --target wasm32-web` writes `omen-out/a.wasm`, or the file after
  `-o`, without a C compiler. The page runs it by calling `main`, which the file exports
  together with its `memory`.
- An `extern fn` is a function that the page provides, in the module `env`. The
  standard library needs two: `write(stream, bytes, count)` shows some text, which is
  for stdout if `stream` is 1 and for stderr if it is 2, and `exit(code)` ends the
  program by throwing something. `tests/wasm/run.mjs` has both.
- There are no files and no other programs, so using `std.fs` or `std.process` is an
  error while compiling. Everything else works, and memory grows as it is needed.
- The page can call every `export fn`, also after `main` is done, and what they print
  is shown when they return. A number loses the bits that its type has no room for, and
  for a `bool` everything but 0 is `true`. 64-bit numbers are a `BigInt`, and unsigned
  32-bit results need `>>> 0`.
- A struct is passed as its address in `memory`. A function that returns one takes the
  address for the result before its other arguments.

Literals without a known type:

- `.{ 1, "a" }` and `.{ .x = 1 }` get a struct type of their own when nothing
  says what type to use. Whole numbers in them become `i64`, or something larger
  if they have to, others `f64`. Two with the same names and types have the same
  type.
- Without names it is a tuple: `t[0]` with a known index, and `t.len`.

Memory:

- `[*]T` points to items without knowing how many. `items.ptr` gives one, `p[i]`
  isn't checked, and `p[a..b]` makes a slice, so it needs the end.
- `@ptrCast` can't remove `const`. It traps if the pointer isn't aligned for the
  new type.
- `@sizeOf(T)` and `@alignOf(T)` give what C uses.

More built-in functions:

- `@panic("...")` stops the program with a message and the place.
- `@tagName(x)` is the name of the variant that `x` has.
- `@tag(x)` is the variant that a union has, as an enum. `std.tag(x)` is the same.
- `@variant(x, "name")` is a `?T` with what that variant holds. It is for code
  that goes through `@typeInfo`; otherwise use a pattern.

The standard library so far:

- `std.Option(T)`, which is `?T`, and `std.Result(T, E)` with `.ok` and `.err`.
- `std.Errors(&.{ A, B })` is a union with the variants of all these unions and enums. A
  name can be in several of them if it holds the same everywhere.
- `std.Args(f)` and `std.Return(f)` are what a function takes and returns, for `@call`.
- `std.enum_from(E, number)` is the variant with that number, as an `?E`.
- `std.tag(x)` is the variant that a union or an option has, without what it holds:
  `std.tag(a) == std.tag(b)`. Its type is the enum `std.Tag(@TypeOf(x))`, which can be
  a key in a `HashMap`.
- `std.debug.print` writes to stderr and `std.io.print` to stdout. Formats are
  checked while compiling: `{}` is anything, `{s}` text, `{d}` numbers, `{e}` decimal
  numbers that always have an exponent, `{x}` base 16, `{c}` a character, and `{any}`
  anything, looking like the code that would make it. `{}` is the same, except that
  text is written as it is. `{c}` writes the character in UTF-8, or a single byte if
  the value is a `u8`.
- After a `:` a format can say how much room a value gets and how it is rounded:

  ```zig
  print("{d:.2}", .{3.14159});    // 3.14
  print("{d:8}", .{42});          // "      42"
  print("{s:<8}", .{"ada"});      // "ada     ", and `^` is for the middle
  print("{d:0>8.2}", .{-1.5});    // -0001.50
  ```

  Any character can be used instead of a space, right before the `<`, `^` or `>`.
  Rounding goes by the digits that `{d}` shows, and up from a 5: 2.675 becomes 2.68.
- A struct, an enum or a union can say how `{}` writes it, also when it is part of
  something else. `{any}` doesn't use that, and still shows what is in it.

  ```zig
  const Celsius = struct {
      degrees: f64,

      pub const format = fn(self: Celsius, writer: any) void {
          std.fmt.write(writer, "{d:.1} °C", .{self.degrees});
      };
  };

  print("{}", .{today});       // 21.5 °C
  print("{any}", .{today});    // .{ .degrees = 21.46 }
  ```

  It has to be `pub`. The same value can be written more than once to find out how much
  room it needs, so `format` should always write the same.
- Printing only works when the program runs, not while compiling.
- What goes to stdout is collected and written in large pieces: when there is
  enough of it, when the program ends or panics, and before anything goes to
  stderr. A terminal gets all of it right away. C has a buffer of its own, so call
  `std.io.flush()` before code in C prints something.
- `std.fmt.into(buffer, format, args)` writes to memory and returns the part it
  used as a `?[]u8`, or `.none` if it doesn't fit. `std.fmt.alloc(gpa, format,
  args)` makes new memory of the right size. `std.fmt.write(&x, format, args)`
  writes to any type with a `pub` function `add(self: *T, bytes: []const u8) void`.
- `std.fmt.parse_int(T, text)` and `parse_float(T, text)` return a `?T`. A decimal
  number becomes the closest one there is, and is written with as few digits as it
  takes to read back the same number. Both also work while compiling, and so does
  `std.fmt.into`.
- `std.json.parse(&arena, text)` reads JSON as a `std.json.Value`, a union to `switch` on.
  `value.get("name")` looks into an object. `std.json.write(&x, value)` and
  `std.json.alloc(gpa, value)` write one, and also take structs, tuples, slices and enums:
  `.{ .name = "owl", .eggs = .{ 3, 4 } }`.
- `std.mem.Allocator` has `alloc`, `free`, `create`, `destroy` and `remap`.
  `remap(items, count)` makes room for `count` items, which may move them. It
  returns `.none` if copying them to new memory would be just as good.
- Running out of memory is an error, which every function passes on that needs some:
  the allocator, lists and maps, `std.string.join`, `std.fmt.alloc` and so on.
  `std.mem.Result(T)` is a `std.Result` with only that error, `std.mem.Error`. The
  errors of `std.fs` and `std.process` have an `out_of_memory` too. What failed has
  changed nothing, so a list or a map can still be used.
- `std.heap.default` is the memory of the operating system. `std.heap.Arena`
  frees everything at once.
- An `Allocator` is a pointer to its owner, if it needs one, and one to a table
  of functions, so any type can be one:

  ```zig
  const Counting = struct {
      child: Allocator,
      used: usize = 0,

      pub const allocator = fn(self: *Counting) Allocator {
          return .{ .owner = .some(self), .vtable = &.{ .alloc = alloc, .remap = remap, .free = free } };
      };

      const alloc = fn(owner: ?*void, size: usize, alignment: usize) ?[*]u8 {
          const self = self_of(owner);
          const .ok(bytes) = self.child.alloc_bytes(size, alignment) else { return .none; };
          self.used += size;
          return .some(bytes);
      };
      const remap = fn(owner: ?*void, bytes: []u8, alignment: usize, size: usize) ?[*]u8 {
          const self = self_of(owner);
          const .some(moved) = self.child.remap_bytes(bytes, alignment, size) else { return .none; };
          self.used = self.used - bytes.len + size;
          return .some(moved);
      };
      const free = fn(owner: ?*void, bytes: []u8, alignment: usize) void {
          const self = self_of(owner);
          self.used -= bytes.len;
          self.child.free_bytes(bytes, alignment);
      };

      const self_of = fn(owner: ?*void) *Counting {
          const .some(self) = owner else { @panic("no owner"); };
          return @ptrCast(*Counting, self);
      };
  };
  ```
- `std.ArrayList(T)` is a list that grows. The allocator is passed to each call
  that needs it, and `list.items` is an ordinary slice:

  ```zig
  var list: std.ArrayList(u32) = .empty;
  defer list.deinit(gpa);

  try(.ok) list.append(gpa, 4);
  for item in list.items { ... }
  ```

  It also has `append_slice`, `insert`, `pop`, `remove`, `swap_remove`, `clear`,
  `reserve` and `to_slice`. Adding items can move them, so pointers to them don't
  last.
- `std.HashMap(K, V)` finds values by key, in no particular order. Strings go by
  their text, structs and slices by what is in them, and pointers by their
  address. Floats can't be keys. Keys aren't copied.

  ```zig
  var ages: std.HashMap([]const u8, u32) = .empty;
  defer ages.deinit(gpa);

  try(.ok) ages.put(gpa, "ada", 36);
  const bob = try(.ok) ages.get_or_put(gpa, "bob", 0);   // a pointer, to 0 if it is new
  bob.* += 1;
  if const .some(age) = ages.get("ada") { ... }

  var entries = ages.iterator();
  while const .some(entry) = entries.next() { ... }   // entry.key, entry.value.*
  ```

  It also has `get_pointer`, `contains`, `remove`, `clear`, `reserve` and `count`.
- `std.HashMapWith(K, V, Context)` is the same with your own `pub` functions
  `hash(key: K) u64` and `eql(a: K, b: K) bool` in `Context`. `std.hash.of(x)` and
  `std.hash.eql(T, a, b)` are what `HashMap` uses.
- `std.math.max_int(T)` and `min_int(T)` are the ends of a type.
- `std.algo` sorts, searches and compares. It takes slices, or pointers to arrays.

  ```zig
  algo.sort(numbers);                             // numbers, text, enums
  algo.sort_by_field(players, "name");
  algo.sort_by(players, higher_score);            // fn(a: Player, b: Player) bool
  algo.sort_with(order, ByScore.{ .scores = scores });

  try(.ok) algo.sort_stable(gpa, numbers);        // also `_by_field`, `_by`, `_with`
  ```

  - `sort` may change the order of equal items, and needs no memory. `sort_stable`
    keeps their order, and needs room for half of the items while it runs. Neither
    gets slow for any input.
  - The function for `sort_by` says whether `a` comes first. If the order depends on
    something else, `sort_with` takes a value with a `pub` function
    `less(self, a: T, b: T) bool`.
  - `index_of(items, value)` is a `?usize`, and `contains` a `bool`.
    `search(items, value)` is like `index_of`, but fast, for items that are sorted.
    `is_sorted(items)` checks that.
  - `reverse(items)`, and `min_of(items)` and `max_of(items)`, which are `.none` if
    there are no items.
  - `min(a, b)`, `max(a, b)`, `clamp(x, low, high)`, `swap(&a, &b)` and
    `is_less(a, b)`, the order that `sort` uses.
- `std.string` looks through strings, cuts them and makes new ones. It has no type of
  its own: a string is a `[]const u8`, and everything goes by bytes.

  ```zig
  var lines = string.lines(text);
  while const .some(line) = lines.next() {
      const .some(setting) = string.cut(line, "=") else { continue; };
      put(string.trim(setting.before), string.trim(setting.after));
  }
  ```

  - `find(text, part)` and `find_last` are where it starts, as a `?usize`.
    `contains`, `starts_with`, `ends_with` and `eql_ignore_case` are a `bool`.
  - `trim`, `trim_start` and `trim_end` leave out the spaces, tabs and line ends
    around it. `cut(text, separator)` is what is `before` and `after` the first
    separator, or `.none`.
  - `split(text, separator)`, `lines(text)` and `words(text)` return the parts one
    after another. None of these copy anything, so the parts last as long as the
    text does.
  - `join(gpa, parts, separator)`, `replace(gpa, text, old, new)`, `to_upper(gpa,
    text)` and `to_lower` make a new string, which you free. Only the letters from a
    to z have an upper and a lower case.
- `std.fs` has files and folders. Everything that can fail returns a
  `fs.Result(T)`. Paths are relative to where the program was started.

  ```zig
  const text = try(.ok) fs.read(gpa, "notes.txt");
  defer gpa.free(text);

  try(.ok) fs.make_path("out/logs");
  try(.ok) fs.write("out/copy.txt", text);      // creates or replaces it
  ```

  - `list(gpa, path)` is what is in a folder, sorted by name, each with a `name`
    and a `kind`. `free_list(gpa, entries)` frees it.
  - `info(path)` has the `kind`, `size` and `modified` time, in nanoseconds since
    the start of 1970.
  - `rename(from, to)` replaces a file that is already there. `remove(path)`
    deletes a file or an empty folder.
- `fs.File` is an open file, for large ones or to add to one. How to open it is a
  packed struct: `.reading`, `.writing` and `.appending`, or your own, like
  `.{ .read = true, .write = true }`.

  ```zig
  const file = try(.ok) fs.File.open("log.txt", .appending);
  defer file.close();

  var out = file.writer();
  out.print("{s}: {d}\n", .{ name, score });
  try(.ok) out.flush();
  ```

  - `read(buffer)` returns the part of the buffer that it filled, which is empty
    at the end. `write(bytes)` always writes all of it. It also has `seek`,
    `info` and `sync`.
  - A `writer()` collects small pieces. It remembers the first error, which
    `flush` returns. Without `flush` the last pieces are lost.
  - `File.stdin`, `File.stdout` and `File.stderr` are always open.
- `std.testing.gpa` is for tests: a test that doesn't free everything it got from it
  fails. See "Tests" above.
- `std.process.args(gpa)` is what the program was started with, as a list that you
  free. The first one is its own name. `omen run file.omen -- one two` passes
  arguments on.

  ```zig
  const args = std.process.args(gpa);
  defer gpa.free(args);
  if args.len < 2 {
      std.debug.print("usage: {s} <file>\n", .{args[0]});
      std.process.exit(1);
  }
  ```

  `std.process.exit(code)` ends the program right there, without running any
  `defer`. What was printed is still written.
- `std.process.run(arguments, options)` runs another program and waits for it. It
  uses the same terminal. `capture(gpa, …)` returns what the program printed instead.
  Everything that can fail returns a `process.Result(T)`.

  ```zig
  const ended = try(.ok) std.process.run(&.{ "cc", "-o", "tool", "tool.c" }, .{});
  if const .exited(0) = ended { std.io.print("it worked\n", .{}); }

  const output = try(.ok) std.process.capture(gpa, &.{"./tool"}, .{ .timeout_ms = .some(1000) });
  defer output.deinit(gpa);
  switch output.ended {
      .exited(code) => std.io.print("{d}: {s}", .{ code, output.stdout }),
      .signal(number) => std.io.print("stopped by signal {d}\n", .{number}),
      .timed_out => std.io.print("it took too long\n", .{}),
  }
  ```

  - The first argument is the program, which is looked for like in a terminal. There
    is no shell in between, so spaces and quotes mean nothing.
  - An error means that it didn't start, such as `.not_found`. A program that fails
    is not an error; that is in `ended`.
  - Options are `folder`, which is where the program runs, and `timeout_ms`.
- `std.process.spawn(arguments, streams, options)` doesn't wait. Each stream is
  `.inherit` if left out, `.ignore`, or a `.pipe` to this program.

  ```zig
  var child = try(.ok) std.process.spawn(&.{"sort"}, .{ .stdin = .pipe, .stdout = .pipe }, .{});
  if const .some(input) = child.stdin { try(.ok) input.write("b\na\n"); }
  const output = try(.ok) child.collect(gpa);
  ```

  `wait` closes the pipe to stdin and waits. `collect` also returns what comes from
  the other pipes. `kill` stops the program, but one of the first two is still needed.
- `std.c.string(gpa, text)` copies text with a zero at the end, for C.
  `std.c.text(pointer)` is the text up to the zero. A string that is written out
  can end with its own: `"rb\0".ptr`.
- `std.mem` also has `eql` and `copy`.
- `std.shader` is for functions that run on a graphics card. They are ordinary functions,
  which a test can call too. Only Metal for now.

  ```zig
  const place = fn(corner: Corner) shader.Placed(Vec3) {
      return .{ .position = math.join(corner.position, Vec2.{ 0, 1 }), .out = corner.color };
  };
  const shade = fn(color: Vec3) Vec4 { return math.join(color, 1.0); };
  const triangle = shader.Program(.{ .vertex = place, .fragment = shade });

  const code = triangle.code(.metal);
  ```

  - `code` is text in the program. It is written after everything is checked, so
    nothing can read it while compiling.
  - There are no notes on fields. What a parameter is for comes from its type, such as
    `shader.VertexInfo`. What a shader reads from the program is a struct, where a
    `*const T` is one value, a `[]const T` is a list and a `shader.Texture2D` is a
    picture with how to look at it. Both shaders take the same one:

    ```zig
    const Scene = struct { camera: *const Camera, models: []const Mat4, color: shader.Texture2D };

    const shade = fn(surface: Surface, scene: Scene) Vec4 { return scene.color.sample(surface.uv); };
    ```

  - Where each of them goes comes from the order of the fields. `Program.resources` has
    the list, for the code that talks to the graphics card.
  - Memory is the same on both sides, so a `Vec3` has 12 bytes there too.
  - A fragment shader can return a `?Vec4`. `.none` leaves the pixel as it is:

    ```zig
    const shade = fn(surface: Surface, scene: Scene) ?Vec4 {
        const color = scene.color.sample(surface.uv);
        return if color.w < 0.5 { .none } else { .some(color) };
    };
    ```

  - A pointer or a list can't be chosen while a shader runs. The compiler has to know
    where each one leads. So a union can't hold one either.
  - A shader can't stop. Whole numbers wrap, dividing by 0 gives 0, and an index stays
    inside its list.
  - `std.math.sin` and `cos` are those of the graphics card, since ours need `f64`.

Not in the compiler yet: `*name` in a labeled `switch`, unions without `(enum)` and
`comptime var`.
