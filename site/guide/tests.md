# Tests

A test checks that your code does what you think it does. Tests are part of the language, so there is nothing to install, and they go right next to the code that they're for.

```omen part
const std = @import("std");

// Reads an amount like "3.50", and returns it in cents.
const parse_price = fn(text: []const u8) ?u64 {
    const parts = try(.some) std.string.cut(text, ".");
    if parts.after.len != 2 { return .none; }
    const whole: u64 = try(.some) std.fmt.parse_int(u32, parts.before);
    const cents = try(.some) std.fmt.parse_int(u32, parts.after);
    return .some(whole * 100 + cents);
};

test "prices" {
    @expectEqual(parse_price("3.50"), .some(350));
    @expectEqual(parse_price("0.05"), .some(5));
    @expectEqual(parse_price("7"), .some(700));
}

test "not a price" {
    @expect(parse_price("cheap") == .none);
    @expect(parse_price("3.5") == .none);
}
```

`omen test price.omen` runs them, and one of them finds something:

```
failed: prices
    price.omen:15:5: this isn't what was expected
        expected: .some(700)
        found:    .none
1 passed, 1 failed
```

Nobody thought of a price like `7`, which has no dot. With this at the start of `parse_price`, it prints `2 passed`:

```omen part
    if !std.string.contains(text, ".") {
        const whole: u64 = try(.some) std.fmt.parse_int(u32, text);
        return .some(whole * 100);
    }
```

Everything else ignores the tests. They aren't in the program that you build, so there's no reason to have only a few.

## Two checks

`@expect` takes anything that is `true` or `false`. `@expectEqual(found, wanted)` compares two values: first what you got, then what it should be. Both also work in normal code, where they stop the program, so you can try them here:

```omen broken
const std = @import("std");

const main = fn() void {
    const birds: [_][]const u8 = .{ "crow", "owl" };
    @expectEqual(birds[0], "crow");

    var letters: usize = 0;
    for bird in birds { letters += bird.len; }
    @expect(letters == 7);
    @expect(letters < 5);
};
```

```output
line 10: expected letters < 5, but letters is 7
```

If the condition is a comparison, `@expect` shows both sides of it. `@expectEqual` can do more than `==`: it also compares texts, lists and structs, by what's in them.

`try` is useful here too. It takes the value out of a result or an optional, and if that isn't there, the test fails and shows what was found instead:

```omen part
test "cents" {
    const price = try(.some) parse_price("12.34");
    @expectEqual(price % 100, 34);
}
```

## Each one by itself

Every test runs in a process of its own. That has a few nice consequences:

- If one stops with a panic or a crash, only that one fails. The others still run.
- A `var` outside of functions has its first value again in each test, so no test depends on another one.
- A loop that never ends doesn't hold up everything. The test is stopped after a minute.

What a test prints is only shown if it fails. So you can leave a `print` in there that helps you find out why.

## Memory

Use `std.testing.gpa` in tests, and not `std.heap.default`. It's an allocator that fails the test if something wasn't freed. The chapter about [allocators](allocators.md) has an example, and one for an allocator that runs out of memory.

To get that for everything, write functions so that they take the allocator from whoever calls them. Then the program gives them one, and the test another one.

## A test as an example

Instead of a text, a test can have the name of something in the file. Then it's the example for that:

```omen part
const std = @import("std");

/// The average of some numbers, or `.none` if there are none.
pub const average = fn(numbers: []const f64) ?f64 {
    if numbers.len == 0 { return .none; }
    var sum: f64 = 0;
    for n in numbers { sum += n; }
    return .some(sum / @cast(f64, numbers.len));
};

test average {
    @expectEqual(average(&.{ 1, 2, 6 }), .some(3));
    @expectEqual(average(&.{}), .none);
}
```

`omen docs` shows the example under the description, as on the pages of the [library](../std/index.html). Since it's also a test, it can't be out of date. There can be one for each name, and as many other tests as you like.

## More than one file

`omen test main.omen` also runs the tests in all the files that it imports. It doesn't need a `main`, so this works with any file.

Code is easiest to test if it gets what it needs, and returns what it found. In the chapter about [files](files-imports.md), `parse` takes a line and not the name of a file. So a test for it needs no file at all:

```omen part
test "a line without a number" {
    @expectEqual(parse("crow 12"), .some(.{ .bird = "crow", .count = 12 }));
    @expectEqual(parse("crow many"), .none);
}
```
