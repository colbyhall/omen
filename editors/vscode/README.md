# Omen for VS Code

Mistakes as you type, syntax highlighting, bracket matching and comment toggling for
`.omen` files.

To install it, run `./package.sh`, then in VS Code pick
"Extensions: Install from VSIX..." from the command palette and choose
`omen.vsix`.

The mistakes come from the compiler, which the extension runs as `omen lsp`. It takes the
one in `omen-out/omen` of the open folder, or else the `omen` that a terminal would run.
The setting `omen.path` is for any other place. After building the compiler again, pick
"Omen: Restart the Compiler" from the command palette.

The keywords and tokens in `syntaxes/omen.tmLanguage.json` follow
`src/tokenizer.omen`, so a new keyword has to be added in both.
