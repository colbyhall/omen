# Omen on the web

Omen can make programs for web pages. The examples in this guide are some: the compiler is on this page, and it makes a small file that your browser runs.

```omen
const std = @import("std");
const builtin = @import("builtin");

const main = fn() void {
    std.io.print("{any} {any}\n", .{ builtin.os, builtin.arch });
};
```

```output
.web .wasm32
```

`builtin` says what the program is compiled for. On your own computer, the same program prints something like `.macos .aarch64`.

The file is WebAssembly, a format for programs that all browsers know. It's as safe as JavaScript: the program can only do what the page lets it do. So it needs a page with some JavaScript around it, and the two of them call each other.

## A ball in a page

Here is a whole program, with a ball that moves around. It's in a file called `ball.omen`:

```omen part
const std = @import("std");

// What the page can do for the program.
const clear = extern fn() void;
const draw_circle = extern fn(x: f32, y: f32, radius: f32) void;

const width = 300;
const height = 150;
const radius = 12;

const Ball = struct { x: f32, y: f32, dx: f32, dy: f32 };
var ball: Ball = .{ .x = 40, .y = 40, .dx = 90, .dy = 70 };

// The page calls this for every picture, with the seconds since the last one.
const on_frame = export fn(seconds: f32) void {
    ball.x += ball.dx * seconds;
    ball.y += ball.dy * seconds;
    if ball.x < radius || ball.x > width - radius { ball.dx = -ball.dx; }
    if ball.y < radius || ball.y > height - radius { ball.dy = -ball.dy; }
    ball.x = std.algo.clamp(ball.x, radius, width - radius);
    ball.y = std.algo.clamp(ball.y, radius, height - radius);

    clear();
    draw_circle(ball.x, ball.y, radius);
};

const on_click = export fn(x: f32, y: f32) void {
    ball.x = x;
    ball.y = y;
};

const main = fn() void { std.io.print("the ball is ready\n", .{}); };
```

`extern fn` is a function that the page has, and `export fn` is one that the page can call. Both are the same as for [C](calling-c.md).

There is no loop that runs until the game is over. A page stands still while a program runs, so each call does a little and returns. `ball` is outside of the functions, where it stays between the calls.

## The page

This is `index.html`, in the same folder:

```html
<!doctype html>
<meta charset="utf-8">
<title>Ball</title>
<canvas width="300" height="150" style="border: 1px solid gray"></canvas>
<script type="module">
  const canvas = document.querySelector('canvas');
  const brush = canvas.getContext('2d');

  const env = {
    // The library needs these two.
    write: (stream, start, count) =>
      console.log(new TextDecoder().decode(new Uint8Array(omen.memory.buffer, start, count))),
    exit: code => { throw new Error(`the program ended with ${code}`); },

    // These are for this program.
    clear: () => brush.clearRect(0, 0, canvas.width, canvas.height),
    draw_circle: (x, y, radius) => {
      brush.beginPath();
      brush.arc(x, y, radius, 0, 2 * Math.PI);
      brush.fill();
    },
  };
  const { instance } = await WebAssembly.instantiateStreaming(fetch('ball.wasm'), { env });
  const omen = instance.exports;
  omen.main();

  canvas.onclick = event => omen.on_click(event.offsetX, event.offsetY);
  let before = performance.now();
  const frame = now => {
    omen.on_frame(Math.min(now - before, 100) / 1000);
    before = now;
    requestAnimationFrame(frame);
  };
  requestAnimationFrame(frame);
</script>
```

- `env` has the functions for the program, by their names. Every program needs `write` and `exit`, for the library. `write` is where the text from `print` goes.
- `instance.exports` has the functions of the program, and its `memory`. Call `main` first, and then whatever you like.

Now build it, and start a server in that folder. Any will do; this one comes with Python:

```sh
omen build ball.omen --target wasm32-web -o ball.wasm
python3 -m http.server
```

Then open `http://localhost:8000`, and click into the box. You don't need a C compiler for this, and the file has about 5 kB.

## Text and lists

Only numbers can go from one side to the other. For a text, the page writes its bytes into the memory of the program, and passes the place and the length. The program has to make room for it:

```omen part
const std = @import("std");
const gpa = std.heap.default;

const alloc = export fn(size: usize) ?[*]u8 {
    const .ok(bytes) = gpa.alloc(u8, size) else { return .none; };
    return .some(bytes.ptr);
};
const free = export fn(start: [*]u8, size: usize) void { gpa.free(start[0..size]); };

const count_words = export fn(start: [*]const u8, size: usize) usize {
    var words = std.string.words(start[0..size]);
    var count: usize = 0;
    while words.next() != .none { count += 1; }
    return count;
};

const main = fn() void { };
```

With that, a function in JavaScript can hide all of it. `omen` is `instance.exports`, as above:

```js
export const count_words = (omen, text) => {
  const bytes = new TextEncoder().encode(text);
  const start = omen.alloc(bytes.length);
  if (start === 0 && bytes.length > 0) throw new Error('there is no memory left');
  new Uint8Array(omen.memory.buffer, start, bytes.length).set(bytes);
  const count = omen.count_words(start, bytes.length);
  omen.free(start, bytes.length);
  return count;
};
```

`count_words(omen, 'one crow, two owls')` is 4.

A pointer is only a number for JavaScript, the position in `memory`. A `.none` is 0. To return a text, do it the other way around: return where it is, and read it from there, as `write` does. Make the `Uint8Array` right before you use it. When the program needs more memory, the old one stops working.

## What is different

- There are no files and no other programs. If you use `std.fs` or `std.process`, the compiler tells you.
- A `usize` has 32 bits, since pointers do.
- A 64-bit number is a `BigInt` in JavaScript, like `5n`.
- After a panic, `exit` is called with its number. It has to throw something, and then the program is over.

Everything else works as always, with lists, maps and allocators. To try something without a page of your own, use the [sandbox](../play/).
