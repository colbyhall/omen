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
    const texts: [3][]const u8 = .{ "8080", "80a", "99999" };
    for text in texts {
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

With a pattern after the `else`, you also get what went wrong. The same works for `?T`, which is a value that may be missing: it's `.some(value)` or `.none`. Use that when there is nothing to say about why, as `std.fmt.parse_int` does.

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

It works with every union, so `try(.some)` does this for a `?T`. The function has to be able to return what comes out: both of them have the error type `PortError` here. If yours is a different one, use `else` and say which of your errors it is.

## Clean up after a failure

`defer` runs something when the block it's in ends, however that happens. With a pattern, it only does when the function returns something that fits. So `defer(.err)` is for undoing half of the work, when the rest of it didn't go well.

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

const show = fn(has_money: bool) void {
    switch open_shop(has_money) {
        .ok => print("open!\n\n", .{}),
        .err(message) => print("closed: {s}\n", .{message}),
    }
};

const main = fn() void {
    show(true);
    show(false);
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
