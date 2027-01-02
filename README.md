# Omen

A small systems language in the spirit of C and Zig, with Rust's pattern matching.
Anything that can be known before the program runs can be worked out by the compiler.

```zig
const std = @import("std");
const print = std.debug.print;

// Errors are ordinary unions, so they can hold whatever helps.
const PortError = union(enum) {
    empty,
    too_large,
    bad_digit: u8,
};

const parse_port = fn(text: []const u8) std.Result(u16, PortError) {
    if text.len == 0 { return .err(.empty); }

    var port: u32 = 0;
    for c in text {
        port = switch c {
            '0'..='9' => port * 10 + (c - '0'),
            _ => return .err(.bad_digit(c)),
        };
        if port > 65535 { return .err(.too_large); }
    }
    return .ok(@cast(u16, port));
};

// Works for any struct. The loop is unrolled by the compiler.
const print_fields = fn(value: any) void {
    const .@"struct"(info) = @typeInfo(@TypeOf(value)) else { @compileError("expected a struct"); };
    comptime for field in info.fields {
        print("{s} = {any}\n", .{ field.name, @field(value, field.name) });
    }
};

const Server = struct { port: u16, secure: bool = true };

const main = fn() void {
    // The same function, run while compiling.
    const .ok(port) = comptime parse_port("8080") else { @compileError("bad port"); };
    print_fields(Server.{ .port = port });

    switch parse_port("80a") {
        .ok(other) => print("port {d}\n", .{other}),
        .err(.bad_digit(c)) => print("'{c}' isn't a digit\n", .{c}),
        .err(e) => print("{any}\n", .{e}),
    }
};

test "ports" {
    @expectEqual(parse_port("443"), .ok(443));
    @expectEqual(parse_port("70000"), .err(.too_large));
}
```

- **No hidden work.** You allocate and free memory yourself, and `defer` cleans up.
  `defer(.err)` cleans up only when a function fails.
- **No null and no exceptions.** Something that may be missing is a `?T`, and
  `try(.ok)` passes a failure up to the caller.
- **Types are values.** Generics are functions that return a type, and a program can
  build new types from data while it compiles.
- **Checked by default.** Overflow, bad casts and indexes out of range stop the program.
- **C is one line away.** Declare a function with `extern fn` and call it.

## Status

Omen is young, and anything can change. The compiler is written in Omen and compiles
itself. It generates C, bitcode for LLVM, or WebAssembly for web pages.

Omen is developed on macOS. Every change is also tested on Linux, on x86-64 and ARM.

## Getting started

You only need a C compiler that runs as `cc`. macOS has one after `xcode-select --install`,
and Ubuntu after `sudo apt install gcc`. Build the Omen compiler, which ends up in
`omen-out/`:

```sh
./bootstrap.sh
```

Then use it:

```sh
./omen-out/omen run examples/calc.omen
./omen-out/omen test std
```

| Command | What it does |
|---|---|
| `omen run file.omen` | compiles the file and runs it |
| `omen test file.omen` | runs the `test` blocks in the file and its imports |
| `omen build file.omen` | compiles the file to `omen-out/` |
| `omen build`, `omen run name`, `omen test` | the same, for what has a name in the `build.omen` of a project |
| `omen build file.omen --target wasm32-web` | compiles the file to WebAssembly in `omen-out/` |
| `omen docs file.omen` | writes web pages about what is `pub` in the file to `omen-out/` |
| `omen c file.omen` | prints the generated C |
| `omen ir file.omen` | prints the small steps that the program is turned into |
| `omen llvm file.omen` | prints what LLVM gets, as text |
| `omen metal file.omen` | prints the code of the shaders in the file, for Apple's graphics cards |
| `omen lsp` | tells an editor about mistakes while you type |

`run`, `test` and `build` can make a program in two ways:

- **With a C compiler.** This is the default for an `omen` from `bootstrap.sh`, and `--c`
  always does it.
- **With LLVM**, after `--llvm`. This takes much less time, but the program is slower. It needs
  LLVM's linker, but no C compiler. On Linux it only works with glibc for now.

With `--release`, both take longer and make a faster program. `--optimize size` makes a small one
instead.

### Projects

A project has a `build.omen`. It is an Omen program that says what there is to build:

```zig
const std = @import("std");

pub const build = fn(b: *std.Build) void {
    const gpu = b.module("gpu", "libs/gpu.omen");
    gpu.link("SDL3");

    const game = b.program("game", "src/main.omen");
    game.use(gpu);
    game.define("version", b.ask_or("unknown", .{ "git", "describe", "--always" }));

    if b.target.os == .macos { _ = b.command("sign", .{ "codesign", "--force", "--sign", "-", game }); }
};
```

`omen build` makes the game, `omen run game` also starts it, `omen build sign` signs it, and
`omen test` runs all tests. In the game, `@import("gpu")` is the module and
`@import("build").version` is what git said. `omen build --list` shows what there is, also for the
[`build.omen`](build.omen) of this repository.

Only what has changed is built again, and several things are built at the same time. A command
like `sign` runs every time, unless it says what it `reads` and `makes`.

LLVM and its linker can also be inside `omen`. Then nothing has to be installed, and LLVM is
the default. The first command downloads LLVM's source and builds it, which takes a while:

```sh
./src/llvm/lld/build.sh
./omen-out/omen build src/with_lld.omen $(cat omen-out/lld/given.txt)
```

A build then leaves only the program. A C compiler or a separate linker has to read files, and
those go to `omen-out/cache/`. Nothing needs them after the build, so you can always delete that
folder.

### What else you may need

None of this is needed to build the compiler or to use it with a C compiler.

| For | You need | macOS, with Homebrew | Ubuntu |
|---|---|---|---|
| `--llvm` | LLVM's linker, `lld` | `brew install lld@21` | `sudo apt install lld` |
| `omen llvm` | `llvm-dis` from LLVM 21 | `brew install llvm@21` | the package `llvm-21`, or LLVM's own if there is none |
| LLVM inside `omen` | CMake 3.20, Ninja, Python 3, a C++ compiler, and about 2 GB of disk space | `brew install cmake ninja python` | `sudo apt install cmake ninja-build python3 g++ curl xz-utils` |
| running the tests as WebAssembly too | Node | `brew install node` | `sudo apt install nodejs` |
| comparing shaders on a graphics card with the CPU | SDL 3 | `brew install sdl3` | not on Linux yet |

### More about the commands

`omen test std` and `omen docs std` are about the standard library in the compiler. Use a
path, like `omen test std/std.omen`, for the files on disk.

The examples in the pages can run too, with the compiler as WebAssembly:

```sh
./omen-out/omen build src/web.omen --target wasm32-web -o omen-out/compiler.wasm
./omen-out/omen docs std --live omen-out/compiler.wasm
```

Browsers only run them from a web server, such as `python3 -m http.server` in
`omen-out/std-docs`.

The website is a guide to the language, a reference, the documentation of std, and a sandbox
where you can write programs and run them. This makes all of it in `omen-out/site`:

```sh
./omen-out/omen run site
```

There is also a Breakout game, which needs SDL 3. With Homebrew on an Apple silicon Mac:

```sh
./omen-out/omen run breakout
```

And two programs that draw on the graphics card, with shaders that are written in Omen.
`triangle` is the smallest one, and `boxes` has a camera, a list and a texture. They only
work on a Mac for now:

```sh
./omen-out/omen run triangle
./omen-out/omen run boxes
```

## Editors

In VS Code, the extension in `editors/vscode/` shows mistakes as you type. Its README says
how to install it.

Any other editor that speaks the Language Server Protocol can start `omen lsp`. For
Neovim 0.11 or later, put this in `init.lua`:

```lua
vim.filetype.add({ extension = { omen = 'omen' } })
vim.lsp.config('omen', { cmd = { 'omen', 'lsp' }, filetypes = { 'omen' } })
vim.lsp.enable('omen')
```

Use the full path of the compiler if a terminal doesn't find `omen`. For a program for the
web, start `omen lsp --target wasm32-web`.

## Finding your way around

| Path | What's there |
|---|---|
| `docs/syntax.md` | the whole language, and why it is the way it is |
| `examples/` | programs to read and run |
| `build.omen` | what there is to build, run and test |
| `src/` | the compiler |
| `std/` | the standard library |
| `site/` | the website, with the guide, the reference and the sandbox |
| `bootstrap/` | the compiler as C, which `bootstrap.sh` starts from |
| `editors/vscode/` | the extension for VS Code |
| `tests/` | programs that should work, fail or stop, with what they should print |

Run every test, or only those with a word in their name:

```sh
./omen-out/omen run tests
./omen-out/omen run tests -- panic
```

What a program should print is in its comments, and what the compiler should say about
one with mistakes is in a `.txt` file next to it. The top of `tests/all.omen` has more
about that. If Node is installed, the programs run as WebAssembly too.
`./bootstrap.sh check` checks that the compiler still builds itself.

After changing the compiler, build it again with `./bootstrap.sh`, or with itself:

```sh
./omen-out/omen build
```

The compiler and the standard library can only use what the compiler in `bootstrap/`
understands. To use something newer in them, add it to the compiler first and run
`./bootstrap.sh save`.

The chapters of the guide are in `site/guide/`, the topics of the reference are in
`site/reference/`, and `site/guide.omen` says how to write one. This puts what their
examples print into them:

```sh
node tests/wasm/examples.mjs --save site
```

## License

Omen is under the [MIT license](LICENSE).
