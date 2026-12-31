# Omen for VS Code

Syntax highlighting, bracket matching and comment toggling for `.omen` files.

To install it, run `./package.sh`, then in VS Code pick
"Extensions: Install from VSIX..." from the command palette and choose
`omen.vsix`.

The keywords and tokens in `syntaxes/omen.tmLanguage.json` follow
`src/tokenizer.omen`, so a new keyword has to be added in both.
