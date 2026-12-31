# Your first program

Print something, see what each line is for, and run it on your own computer. This guide is for people who already program, in any language.

```omen
const std = @import("std");

const main = fn() void {
    std.io.print("Hello, {s}!\n", .{"world"});
};
```

```output
Hello, world!
```

Press **Run**, or click the code to change it. The page has the whole compiler in it, and it checks what you type.

## Line by line

`const std = @import("std");` gives the standard library the name `std`. Names that start with an `@` are built into the language, and everything else is a name that somebody declared.

`const main = fn() void { … };` declares a function the same way. A function is a value like a number or a text, so it gets its name from a `const`, and there is a `;` at the end. `void` is the type it returns, here nothing. The program starts in `main`.

`std.io.print` takes a text with places to fill in, and a list of what goes there. `{s}` is for a text, `{d}` for a number, and `{any}` for anything at all. The list is written `.{ … }`, also when it's empty. The compiler checks that the places and the values fit.

## A bit more

```omen
const std = @import("std");
const print = std.io.print;

const is_leap_year = fn(year: u32) bool {
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
};

const main = fn() void {
    var found: u32 = 0;
    for year in 1996..=2004 {
        const days: u32 = if is_leap_year(year) { 366 } else { 365 };
        print("{d} has {d} days\n", .{ year, days });
        if days == 366 { found += 1; }
    }
    print("{d} of them are leap years\n", .{found});
};
```

```output
1996 has 366 days
1997 has 365 days
1998 has 365 days
1999 has 365 days
2000 has 366 days
2001 has 365 days
2002 has 365 days
2003 has 365 days
2004 has 366 days
3 of them are leap years
```

- A `const` never changes, and a `var` can. The type comes after the name, as in `found: u32`. It can be left out when the value has one already, but `0` and `366` don't: they fit any kind of number.
- `u32` is a whole number with 32 bits that can't be negative. `i32` can, and `f64` is for numbers with a fraction. A `usize` is as large as a pointer, and is used for sizes and indexes.
- `if`, `while` and `for` have no parentheses around what they check, but they always need the braces.
- `1996..=2004` goes up to and including 2004. Without the `=`, it stops before.
- `if` can be used for its value. So can other blocks: the last thing in them, without a `;`, is the result. Only a function needs a `return`.
- Functions can be used before the line where they are declared.

## When something is wrong

The compiler finds most mistakes before anything runs. This program has one. See whether you can fix it.

```omen broken
const std = @import("std");

const main = fn() void {
    const prices: [3]u32 = .{ 3, 5, 7 };
    const total: u32 = 0;
    for price in prices { total += price; }
    std.io.print("{d}\n", .{total});
};
```

```output
line 6: error: 'total' can't be changed; only a 'var' can
        for price in prices { total += price; }
                              ^^^^^
```

Other mistakes only show up while the program runs. Then it stops at that line, instead of going on with a wrong number.

```omen broken
const std = @import("std");

const main = fn() void {
    var small: u8 = 250;
    for _ in 0..10 { small += 1; }
    std.io.print("{d}\n", .{small});
};
```

```output
line 5: panic: integer overflow
```

A `u8` goes up to 255. If starting again at 0 is what you want, write `+%=`. With `+|=` it stays at 255.

## On your computer

You need Git and a C compiler that runs as `cc`, on macOS or Linux. The first two lines get Omen, and the third one builds it:

```sh
git clone https://github.com/colbyhall/omen
cd omen
./bootstrap.sh
```

Now put a program into a file, such as `hello.omen`, and run it:

```sh
./omen-out/omen run hello.omen
```

These are the commands you'll use most. `omen` stands for `./omen-out/omen` here:

| Command | What it does |
|---|---|
| `omen run hello.omen` | compiles the program and runs it |
| `omen build hello.omen` | only compiles it, to `omen-out/hello` |
| `omen test hello.omen` | runs the tests that are in the file |

A test is a block next to the code that it is about:

```omen part
test "leap years" {
    @expect(is_leap_year(2024));
    @expect(!is_leap_year(1900));
}
```

There is also the [sandbox](../play/), where you can write programs without installing anything. Every example in this guide can be opened there.
