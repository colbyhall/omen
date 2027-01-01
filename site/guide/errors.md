# Errors

A function that can fail says so in the type it returns. There are no exceptions, so you can see every place where something goes wrong, and what happens then.

```omen
const std = @import("std");
const print = std.io.print;

const PortError = union(enum) {
    empty,
    too_large,
    bad_digit: u8,
};

const parse_port = fn(text: []const u8) std.Result(u16, PortError) {
    if text.len == 0 { return .err(.empty); }
    var port: u32 = 0;
    for c in text {
        if c < '0' || c > '9' { return .err(.bad_digit(c)); }
        port = port * 10 + (c - '0');
        if port > 65535 { return .err(.too_large); }
    }
    return .ok(@cast(u16, port));
};

const main = fn() void {
    for text in &.{ "8080", "80a", "99999" } {
        switch parse_port(text) {
            .ok(port) => print("port {d}\n", .{port}),
            .err(.bad_digit(c)) => print("'{c}' isn't a digit\n", .{c}),
            .err(.empty | .too_large) => print("a port is from 0 to 65535\n", .{}),
        }
    }
};
```

```output
port 8080
'a' isn't a digit
a port is from 0 to 65535
```

`PortError` is a union: a value is one of the three, and `bad_digit` also holds the digit. `std.Result` is a union too, with an `ok` for what you wanted and an `err` for what went wrong. Neither of them is special to the language, and you can write your own.

`switch` takes them apart again. `.err(.bad_digit(c))` only fits that one error, and gives what is in it the name `c`.

## Nothing gets lost

A `switch` has to handle everything. When you add an error to `PortError` later, the compiler shows you each place that doesn't know about it yet. Here it's `too_large` that was forgotten:

```omen broken
const std = @import("std");

const PortError = enum { empty, too_large };

const check_port = fn(port: u32) std.Result(u16, PortError) {
    if port > 65535 { return .err(.too_large); }
    return .ok(@cast(u16, port));
};

const main = fn() void {
    switch check_port(70000) {
        .ok(port) => std.io.print("port {d}\n", .{port}),
        .err(.empty) => std.io.print("there is no port\n", .{}),
    }
};
```

```output
line 11: error: this 'switch' doesn't handle '.err(.too_large)'
        switch check_port(70000) {
               ^^^^^^^^^^^^^^^^^
```

A result can't be ignored by accident either. A call whose value isn't used is a mistake, unless you write `_ = check_port(80);`.

## Get the value or leave

Often there is only one case you want to go on with. `const … else` takes it out, and the block after the `else` runs for all the others. That block has to leave, with `return`, `break`, `continue`, or by stopping the program.

```omen
const std = @import("std");
const print = std.io.print;

const parse = fn(text: []const u8) std.Result(u32, []const u8) {
    const .some(number) = std.fmt.parse_int(u32, text) else { return .err("that isn't a number"); };
    if number == 0 { return .err("it can't be zero"); }
    return .ok(number);
};

const show = fn(text: []const u8) void {
    const .ok(number) = parse(text) else .err(message) {
        print("{s}: {s}\n", .{ text, message });
        return;
    };
    print("100 / {d} = {d}\n", .{ number, 100 / number });
};

const main = fn() void {
    show("8");
    show("0");
    show("crow");
};
```

```output
100 / 8 = 12
0: it can't be zero
crow: that isn't a number
```

With a pattern after the `else`, you also get what went wrong. The same works for `?T`, a value that [may be missing](optionals.md): it's `.some(value)` or `.none`. Use that when there is nothing to say about why, as `std.fmt.parse_int` does.

An error can be anything. Here it's only a text, which is enough if all you do is show it.

## Pass it on

A function in the middle usually can't do anything about an error, except return it as well. That's what `try` is for: `try(.ok)` is the value if there is one, and otherwise returns what it got.

```omen
const std = @import("std");
const print = std.io.print;

const PortError = union(enum) { missing, not_a_number: []const u8 };
const Address = struct { host: []const u8, port: u16 };

const parse_port = fn(text: []const u8) std.Result(u16, PortError) {
    const .some(port) = std.fmt.parse_int(u16, text) else { return .err(.not_a_number(text)); };
    return .ok(port);
};

const parse_address = fn(text: []const u8) std.Result(Address, PortError) {
    const .some(parts) = std.string.cut(text, ":") else { return .err(.missing); };
    const port = try(.ok) parse_port(parts.after);
    return .ok(.{ .host = parts.before, .port = port });
};

const main = fn() void {
    print("{any}\n", .{parse_address("crow.org:8080")});
    print("{any}\n", .{parse_address("crow.org")});
    print("{any}\n", .{parse_address("crow.org:http")});
};
```

```output
.ok(.{ .host = "crow.org", .port = 8080 })
.err(.missing)
.err(.not_a_number("http"))
```

The line with `try` means the same as this one:

```omen part
const .ok(port) = parse_port(parts.after) else .err(e) { return .err(e); };
```

It works with every union, so `try(.some)` does this for a `?T`. The function has to be able to return what comes out. Here both of them have the error type `PortError`.

## Errors from several places

A function that calls others can fail in all of their ways, and maybe in one of its own. `std.Errors` makes one type out of several:

```omen
const std = @import("std");
const print = std.io.print;

const NumberError = union(enum) { not_a_number: []const u8 };
const NameError = union(enum) { empty };
const BirdError = std.Errors(&.{ NumberError, NameError, union(enum) { too_many: u32 } });

const parse_number = fn(text: []const u8) std.Result(u32, NumberError) {
    const .some(number) = std.fmt.parse_int(u32, text) else { return .err(.not_a_number(text)); };
    return .ok(number);
};

const check_name = fn(name: []const u8) std.Result(void, NameError) {
    return if name.len == 0 { .err(.empty) } else { .ok };
};

const count_birds = fn(name: []const u8, text: []const u8) std.Result(u32, BirdError) {
    try(.ok) check_name(name);
    const count = try(.ok) parse_number(text);
    if count > 1000 { return .err(.too_many(count)); }
    return .ok(count);
};

const main = fn() void {
    print("{any}\n", .{count_birds("crow", "12")});
    print("{any}\n", .{count_birds("", "12")});
    print("{any}\n", .{count_birds("crow", "many")});
    print("{any}\n", .{count_birds("crow", "4000")});
};
```

```output
.ok(12)
.err(.empty)
.err(.not_a_number("many"))
.err(.too_many(4000))
```

`BirdError` is a union with `not_a_number`, `empty` and `too_many`, as if you had written all three. `try` passes on an error if the larger type has all the variants of the smaller one. Then nothing has to be changed by hand, and a `switch` can still tell all of them apart.

If a name is in two of the types, it's only there once, and has to hold the same in both. If you want to say where an error came from, give it a variant of its own instead, like `lex: LexError`. Then use `else` to put it in there: `else .err(e) { return .err(.lex(e)); }`.

## An error in main

`main` can return a result too. If it's an error, the program prints it, and ends with the number 1, which tells the system that it didn't work. Every `defer` still runs before that.

```omen broken
const std = @import("std");

const ShopError = union(enum) { no_money, no_room: u32 };

const rent = fn(square_meters: u32) std.Result(void, ShopError) {
    return if square_meters > 50 { .err(.no_room(square_meters)) } else { .ok };
};

const main = fn() std.Result(void, ShopError) {
    defer std.io.print("lock the door\n", .{});
    try(.ok) rent(20);
    std.io.print("rented 20\n", .{});
    try(.ok) rent(80);
    std.io.print("rented 80\n", .{});
    return .ok;
};
```

```output
rented 20
lock the door
error: .no_room(80)
```

That's good enough for a small program, or for errors that hardly ever happen. If somebody else will read the message, `switch` over the error in `main` and write a real sentence for each of them.

## Clean up after a failure

`defer` runs something when the block it's in ends, however that happens. With a pattern, it only does when the function returns something that fits. So `defer(.err)` is for undoing half of the work, when the rest of it didn't go well. There is more about it in [Defer](defer.md).

```omen
const std = @import("std");
const print = std.io.print;

const open_shop = fn(has_money: bool) std.Result(void, []const u8) {
    print("rent the room\n", .{});
    defer(.err) print("give the room back\n", .{});

    if !has_money { return .err("no money for shelves"); }
    print("buy shelves\n", .{});
    return .ok;
};

const main = fn() void {
    for has_money in &.{ true, false } {
        switch open_shop(has_money) {
            .ok => print("open!\n\n", .{}),
            .err(message) => print("closed: {s}\n", .{message}),
        }
    }
};
```

```output
rent the room
buy shelves
open!

rent the room
give the room back
closed: no money for shelves
```

## When to stop instead

Errors are for what can go wrong in a program that is right: a file that isn't there, or text that somebody typed. If something can only happen because of a mistake in the program itself, stop it with `@panic("…")`, and say what was expected. The language does the same for an index that is out of range.
