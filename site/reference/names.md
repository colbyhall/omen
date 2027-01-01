# Names and literals

How to write names, numbers, text and comments, and where a name can be used.

| Written | What it is |
|---|---|
| `bird` `_x2` | a [name](#what-a-name-can-look-like) |
| `@"two words"` | a name too, made of any text |
| `@sizeOf` | a function that's [part of the language](#at-functions) |
| `42` `0xff` | a [whole number](#writing-numbers) |
| `1.5` `2e-3` | a decimal number |
| `'a'` | a [character](#writing-text), which is a whole number |
| `"text"` | a text |
| `true` `false` | the two values of a `bool` |
| `.red` | a [variant](#structs--enums-and-unions), if it's clear of which type |
| `.{ 1, 2 }` `.{ .x = 1 }` | values for an array, a tuple or a struct |
| `undefined` | room for a value that comes later |

A file is text in UTF-8. Spaces, tabs and line ends only separate things, so how you lay out the code is up to you. Statements and declarations end with a `;`.

## What a name can look like

A name has the letters `a` to `z` and `A` to `Z`, digits, and `_`. It can't start with a digit. `crow` and `Crow` are two names.

Between `@"` and `"`, anything can be a name. That's for a field that has to be called like a reserved word, or like something from elsewhere. There are no escapes in it.

```omen
const std = @import("std");

const Key = enum { @"return", @"page up", escape };

const main = fn() void {
    const key: Key = .@"page up";
    std.io.print("{s} {any}\n", .{ @tagName(key), key == .@"return" });
};
```

```output
page up false
```

The language doesn't care about the style. The library has `snake_case` for values and functions, and `PascalCase` for types, also for a function that returns a type.

## Reserved words

These can't be names, unless they're written as `@"return"`:

`break` `comptime` `const` `continue` `defer` `else` `enum` `export` `extern` `false` `fn` `for` `if` `in` `packed` `pub` `return` `struct` `switch` `true` `try` `undefined` `union` `var` `while`

- The [types with a name](#types), like `u8` and `any`, can't be used for a declaration either, not even with `@"u8"`. A field or a variant can have such a name, as in `struct { type: u8 }`.
- `_` isn't a name. It takes what you don't need, as in `_ = f();` and `for _ in 0..3 { … }`.

## Where a name works

| Name of | Where it works |
|---|---|
| something outside of functions | in the whole file, also above it |
| something in a struct, enum or union | everywhere in it, and from outside as `Bird.name` |
| something in a function | from the line after it to the end of its block |
| a parameter | in the function |
| a name in a loop or a pattern | in the block that belongs to it |

Two things can't have the same name where both work, so no name ever hides another one.

```omen broken
const std = @import("std");

const size = 10;

const area = fn(size: u32) u32 { return size * size; };

const main = fn() void { std.io.print("{d}\n", .{area(size)}); };
```

```output
line 5: error: there is already something named 'size'
    const area = fn(size: u32) u32 { return size * size; };
                    ^^^^
line 3: note: declared here
    const size = 10;
    ^^^^^^^^^^^^^^^^
```

- Blocks next to each other can have the same names.
- The [name of a loop](#break-and-continue) is apart from these. It can be the same as the one of a value, but not as the one of a loop or block around it.
- Fields and variants are always written after a `.`, so they can be called like anything else. Only a declaration in the same type can't have the name of a field.
- A function in a type can have the name of one outside of it. Where both work, write `Bird.reset()` for the one in the type. The other one can't be used there.
- A function in a function can't use the [variables around it](#functions-in-functions).
- Other files can only use a declaration with `pub` in front. Fields and variants can always be used.

## Declaring values

| Written | What it does |
|---|---|
| `const x = 3;` | gives a value a name, for good |
| `const x: u8 = 3;` | the same, and says which type it has |
| `var x: u8 = 3;` | makes a variable, which can change |
| `var x: u8 = undefined;` | the same, without a value so far |
| `pub const x = 3;` | other files can use it |
| `comptime const x = f();` | works out the value [while compiling](#comptime) |

- The type can be left out if the value has one. A plain number [has none](#numbers-without-a-type), which is fine for a `const` but not for a `var`.
- There's always a value or `undefined`. Nothing is set to zero by itself.
- [`undefined`](#undefined) is only for a `var`.
- Outside of functions, the value has to be known while compiling.
- A name that's never used is fine.

## Writing numbers

| Written | What it is |
|---|---|
| `1000` `1_000` | a whole number |
| `0xff` `0xFF` | one in base 16 |
| `0b1010` | one in base 2 |
| `0o755` | one in base 8 |
| `1.5` `0.5` | a decimal number |
| `1e3` `2.5e-3` | one with a power of ten, so 1000 and 0.0025 |

- A `_` goes between two digits, in every one of them.
- A point needs a digit on both sides, so `.5` and `5.` are errors.
- `0x`, `0b` and `0o` are always small, and can't have a point.
- A zero in front changes nothing: `010` is ten.
- There are no endings for the type, like in `10u8`. Write the type of the name, or `@cast(u8, 10)`.
- `1e3` is a decimal number, so it doesn't go into a `u32`.
- `-5` is a `-` in front of a `5`. A whole number can have up to 128 bits.

## Writing text

A text is between `"` and is a `[]const u8`, in UTF-8. A character is between `'` and is its number in Unicode, without a type like other whole numbers. Both end on the same line.

| Escape | What it is |
|---|---|
| `\n` | a new line |
| `\r` | back to the start of the line |
| `\t` | a tab |
| `\0` | the byte 0 |
| `\\` | a `\` |
| `\"` | a `"`, which needs this only in a text |
| `\'` | a `'`, which needs this only as a character |
| `\x1b` | any byte, as two digits in base 16 |

Texts that are next to each other are one. That's how to write one over several lines:

```omen
const std = @import("std");

const help =
    "usage: birds <file>\n"
    // A comment can go in between.
    "\n"
    "  \"birds\" counts the 🐦 in a file\n";

const main = fn() void {
    std.io.print("{s}", .{help});
    std.io.print("{d} {d} {d}\n", .{ "🐦".len, '🐦', 'a' + 1 });
};
```

```output
usage: birds <file>

  "birds" counts the 🐦 in a file
4 128038 98
```

- Forgetting the `,` between two texts in a list isn't an error, but makes them one.
- An `é` has two bytes in a text, but `'é'` is the one number 233. So look for text in text, not for a character like this one.
- To join texts while compiling, use [`++`](#joining-lists-and-text). There is no operator for it in a running program.
- Texts can't be compared with `==`. Use `std.mem.eql(u8, a, b)`.

## Comments

| Written | What it's for |
|---|---|
| `// …` | a note for whoever reads the code |
| `/// …` | describes what comes right after it, for `omen docs` |
| `//! …` | describes the file, at the top of it |

```omen
//! Everything about birds.

const std = @import("std");

/// How many wings `birds` birds have.
pub const wings = fn(birds: u32) u32 {
    return birds * 2; // Nobody has lost one.
};

const main = fn() void { std.io.print("{d}\n", .{wings(3)}); };
```

```output
6
```

- All of them go to the end of the line. There is no `/* … */`.
- A `///` has a line of its own, above a declaration, a field or a variant. Anywhere else it's an error.
- A line that starts with `////` is a plain comment.

## The same in other languages

| Elsewhere | In Omen |
|---|---|
| `int x = 3;`, `let x = 3;` | `var x: i32 = 3;`, or a `const` |
| `int x;` | `var x: i32 = undefined;` |
| `null`, `nil` | [`.none`](#optionals) |
| `0755` | `0o755` |
| `10u8`, `1.0f` | `const x: u8 = 10;`, `const x: f32 = 1.0;` |
| `"\u{e9}"` | `"é"`, or its bytes as `"\xc3\xa9"` |
| `"""…"""`, or `\\…` in Zig | one text for each line |
| `/* … */` | `//` on each line |
