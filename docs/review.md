# Code review

What to fix once the compiler in Zig is gone. Until then, both compilers have to
give the same messages, so every fix would have to be written twice.

## From text to syntax tree

- [ ] Go on after a syntax mistake, from the next declaration. Now only the first
      one is shown, and it hides the type errors too.
- [ ] When a `}` is missing, also point to the `{` that is never closed. Now the
      message is only about the end of the file.
- [ ] Limit how deep code can be nested, with a message. `omen parse` crashes
      somewhere between 3,000 and 10,000 parentheses, and `omen c` between 700,000
      and a million.
- [ ] Put the `^^^` marker in the right place after characters that aren't ASCII. It
      counts bytes now.
- [ ] Skip a byte order mark at the start of a file.
- [ ] Say what to write instead of `let x = 5`, `fn main()`, `and`, `or`, `/* */`
      and `for i in 0..=9`.
- [ ] Don't accept `@""` as a name, and decide what a backslash means in a quoted
      name. In `@"a\"b"` it is part of the name now.
