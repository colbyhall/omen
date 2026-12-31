# State machines

Some code goes from state to state, such as something that reads text one character at a time. A `switch` can do that by itself, without a loop around it.

```omen
const std = @import("std");

const State = enum { start, whole, fraction, done, wrong };

const is_number = fn(text: []const u8) bool {
    var i: usize = 0;
    return state: switch State.start {
        .start => {
            if text.len > 0 && is_digit(text[0]) { continue :state .whole; }
            continue :state .wrong;
        },
        .whole => {
            i += 1;
            if i == text.len { continue :state .done; }
            if text[i] == '.' { continue :state .fraction; }
            if is_digit(text[i]) { continue :state .whole; }
            continue :state .wrong;
        },
        .fraction => {
            i += 1;
            if i == text.len { continue :state .done; }
            if is_digit(text[i]) { continue :state .fraction; }
            continue :state .wrong;
        },
        .done => true,
        .wrong => false,
    };
};

const is_digit = fn(c: u8) bool { return c >= '0' && c <= '9'; };

const main = fn() void {
    for text in &.{ "12", "3.25", "x1", "1.2.3" } {
        std.io.print("{s}: {any}\n", .{ text, is_number(text) });
    }
};
```

```output
12: true
3.25: true
x1: false
1.2.3: false
```

The `switch` has a name here, like a loop can have one. `continue :state .whole` jumps back to it, as if it had started with `.whole`. A line that doesn't jump ends the `switch`, and what it gives is the value of the whole thing. So this returns `true` or `false`.

In a loop, you'd keep the state in a variable, and decide again in each round what to do with it. Here you can see at each place where it goes next.

## States with a value

The value to jump back with can be anything that the `switch` takes. With a union, a state can bring along what it needs:

```omen
const std = @import("std");
const print = std.io.print;

const Step = union(enum) { connect: u32, wait: u32, connected, give_up };

// The third time, it works.
const can_connect = fn(attempt: u32) bool { return attempt == 3; };

const main = fn() void {
    step: switch Step.connect(1) {
        .connect(attempt) => {
            print("attempt {d}\n", .{attempt});
            if can_connect(attempt) { continue :step .connected; }
            continue :step .wait(attempt);
        },
        .wait(attempt) => {
            if attempt == 5 { continue :step .give_up; }
            print("wait {d} s\n", .{attempt * 2});
            continue :step .connect(attempt + 1);
        },
        .connected => print("connected\n", .{}),
        .give_up => print("it doesn't answer\n", .{}),
    }
};
```

```output
attempt 1
wait 2 s
attempt 2
wait 4 s
attempt 3
connected
```

The number of the attempt is only there in the states that need it, so nothing else can use an old one by mistake.
