# Lang for VS Code

Syntax highlighting, bracket matching and comment toggling for `.lang` files.

To install it, run `./package.sh`, then in VS Code pick
"Extensions: Install from VSIX..." from the command palette and choose
`lang.vsix`.

The keywords and tokens in `syntaxes/lang.tmLanguage.json` follow
`src/tokenizer.zig`, so a new keyword has to be added in both.
