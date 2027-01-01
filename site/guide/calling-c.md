# Calling C

Nearly every system and every library has functions in C. You can call them from Omen without any code in between, and C can call yours.

## Say what there is

```omen part
const std = @import("std");

const getenv = extern fn(name: [*]const u8) ?[*]const u8;

const main = fn() void {
    if const .some(name) = getenv("OMEN_NAME\0".ptr) {
        std.io.print("Hello, {s}!\n", .{std.c.text(name)});
    } else {
        std.io.print("Hello, whoever you are!\n", .{});
    }
};
```

`extern fn` declares a function that is somewhere else. It has no body, only its types. `getenv` is in the library that comes with C, and looks up a setting of the system. So this prints `Hello, Ada!` if you start it with `OMEN_NAME=Ada`.

Omen doesn't read the header files of C. You write down the functions you need yourself, and nobody can check that you got the types right. So look at the documentation, where it says `char *getenv(const char *name);`, and translate it:

| In C | In Omen |
|---|---|
| `int` | `i32` |
| `size_t` | `usize` |
| `double` | `f64` |
| `const char *` | `[*]const u8` |
| `Bird *`, to one of them | `*Bird` |
| `Bird *`, to many of them | `[*]Bird` |
| `void *` | `*void` |

If a pointer can be `NULL`, put a `?` in front. In C you have to remember that `getenv` may find nothing. Here it's an [optional](optionals.md), so the compiler does. All the types are in the [reference](../reference/#types-in-c-and-omen).

## Text

In C, a text has no length. It goes on until there is a zero, so you have to add one to what you pass: `"OMEN_NAME\0".ptr`. If the text isn't written in the program, `std.c.string(gpa, text)` makes a copy with a zero.

The other way around, `std.c.text(pointer)` finds the end, and returns a normal `[]const u8`. That's no copy, so it's only there for as long as C keeps it.

## Bring your own C

Some things in C aren't functions that Omen can call. There are macros, and functions like `printf` that take any number of arguments. Write a small function in C around them:

```c
// price.c
#include <stdio.h>

void show_price(const char *name, double price) {
    printf("%s: %.2f\n", name, price);
    fflush(stdout);
}
```

```omen part
// price.omen
const show_price = extern fn(name: [*]const u8, price: f64) void;

const main = fn() void {
    show_price("bread\0".ptr, 3.5);
};
```

`omen run price.omen price.c` compiles both, and prints `bread: 3.50`. That needs a C compiler. A program that only calls C may not, as you can see in the [reference](../reference/#code-and-libraries-in-c).

## Wrap a library

Calls to C look like C: numbers that mean an error, pointers to nobody knows what, and things you have to close. It's best to keep that in one place. This program uses SQLite, a database that is a library:

```omen part
const std = @import("std");
const Result = std.Result;

const Database = struct {
    handle: *void,

    const sqlite3_open = extern fn(path: [*]const u8, database: *?*void) i32;
    const sqlite3_close = extern fn(database: *void) i32;
    const sqlite3_errmsg = extern fn(database: *void) [*]const u8;
    const sqlite3_prepare_v2 = extern fn(
        database: *void, sql: [*]const u8, length: i32, query: *?*void, rest: ?*[*]const u8,
    ) i32;
    const sqlite3_step = extern fn(query: *void) i32;
    const sqlite3_column_int = extern fn(query: *void, column: i32) i32;
    const sqlite3_finalize = extern fn(query: *void) i32;

    // The path ends with a '\0'.
    pub const open = fn(path: []const u8) ?Database {
        var handle: ?*void = .none;
        const code = sqlite3_open(path.ptr, &handle);
        const self: Database = .{ .handle = try(.some) handle };
        if code != 0 { self.close(); return .none; }
        return .some(self);
    };

    pub const close = fn(self: Database) void { _ = sqlite3_close(self.handle); };

    // Runs some SQL. The result is the first number in it, or 0 if there is none.
    pub const run = fn(self: Database, sql: []const u8) Result(i32, []const u8) {
        var handle: ?*void = .none;
        _ = sqlite3_prepare_v2(self.handle, sql.ptr, @cast(i32, sql.len), &handle, .none);
        const .some(query) = handle else { return .err(self.problem()); };
        defer _ = sqlite3_finalize(query);

        return switch sqlite3_step(query) {
            100 => .ok(sqlite3_column_int(query, 0)),
            101 => .ok(0),
            _ => .err(self.problem()),
        };
    };

    // It's only there until the next call.
    const problem = fn(self: Database) []const u8 {
        return std.c.text(sqlite3_errmsg(self.handle));
    };
};

const main = fn() void {
    const .some(birds) = Database.open(":memory:\0") else { @panic("can't open a database"); };
    defer birds.close();

    for sql in &.{
        "create table seen (bird text, count int)",
        "insert into seen values ('crow', 12), ('wren', 7)",
        "select sum(count) from seen",
        "select sum(count) from sen",
    } {
        switch birds.run(sql) {
            .ok(number) => std.io.print("{d}\n", .{number}),
            .err(message) => std.io.print("error: {s}\n", .{message}),
        }
    }
};
```

The library is named after the file, as for a C compiler. macOS has it already, and on Linux it's a package such as `libsqlite3-dev`.

```sh
omen run birds.omen -lsqlite3
```

```
0
0
19
error: no such table: sen
```

Look at what happens between the two parts:

- **A `*void` is for what only C understands.** The struct around it gives it a name and a type, so you can't pass a query where a database belongs.
- **Many functions in C return a number, and the real result through a pointer.** `&handle` points to a variable for it. It's a `?*void`, so it can be `.none` at first.
- **A number for an error turns into a union**, here a result with the message. From there on, it's like all [other errors](errors.md).
- **`defer` closes the query**, whatever way the function ends.

`main` doesn't know anything about C any more. A whole library can be wrapped like that, but start with the functions that you need.

## When C calls you

Some functions take one of yours. `qsort` in C does, to compare two items. Write a normal `fn`, and pass its name. If C should find it by its name, write `export fn`:

```omen part
const egg_laid = export fn(eggs: i32) void {
    std.io.print("egg number {d}\n", .{eggs});
};
```

In C, this is `void egg_laid(int32_t eggs);`. The [reference](../reference/#calling-c) has a whole program for both.

## Be careful

The compiler knows nothing about what C does. These mistakes are easy to make, and it can't find them:

- a wrong type in an `extern fn`, or a missing `?`
- a text without its zero
- memory that one side frees while the other still uses it. Give things back with the function that the library has for it, and not with your allocator.

If a program crashes without a message, look there first. There is also a larger program to look at: [Breakout](https://github.com/colbyhall/omen/tree/main/examples/breakout), a game that uses SDL.
