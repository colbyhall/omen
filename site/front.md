# Omen

A small systems language in the spirit of C and Zig, with Rust's pattern matching. Whatever can be known before a program runs can be worked out by the compiler.

```omen
const std = @import("std");
const print = std.io.print;

// Errors are ordinary unions, so they can hold whatever helps.
const PortError = union(enum) { empty, too_large, bad_digit: u8 };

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
    // This call runs in the compiler. The program only has the answer in it.
    const .ok(port) = comptime parse_port("8080") else { @compileError("that isn't a port"); };
    print("listening on {d}\n", .{port});

    // The same function, while the program runs.
    switch parse_port("80a") {
        .ok(other) => print("and on {d}\n", .{other}),
        .err(.bad_digit(c)) => print("'{c}' isn't a digit\n", .{c}),
        .err(e) => print("{any}\n", .{e}),
    }
};
```

```output
listening on 8080
'a' isn't a digit
```

The real compiler is in this page. Change the program and run it again. With a letter in `"8080"`, it doesn't even compile.

## What it's like

- **No hidden work.** You get and free memory yourself, and `defer` cleans up. `defer(.err)` cleans up only when a function fails.
- **No null and no exceptions.** Something that may be missing is a `?T`, and a function that can fail says so in the type it returns. [Errors](guide/errors.md) are values like any other.
- **Types are values.** A generic type is a function that returns a type, and a program can look inside types while it compiles. That is all [comptime](guide/comptime.md).
- **Checked by default.** An overflow, a bad cast or an index out of range stops the program with the line where it happened.
- **C is one line away.** Declare a function with `extern fn` and call it, or let C call yours with `export fn`.

## Get it

You need Git and a C compiler that runs as `cc`, on macOS or Linux. This makes the compiler from its saved C code, and then runs a program:

```sh
git clone https://github.com/colbyhall/omen
cd omen
./bootstrap.sh
./omen-out/omen run examples/hello.omen
```

Omen is young, and anything can still change. The compiler is written in Omen, compiles itself, and makes C, bitcode for LLVM, or WebAssembly.
