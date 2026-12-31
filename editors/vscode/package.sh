#!/bin/sh
# Makes omen.vsix, which VS Code can install. A .vsix is a zip with the
# extension inside a folder called "extension".
set -e
cd "$(dirname "$0")"
out="$PWD/omen.vsix"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/extension"
cp -R package.json extension.js language-configuration.json syntaxes README.md "$work/extension/"
cat > "$work/[Content_Types].xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension=".json" ContentType="application/json"/><Default Extension=".js" ContentType="application/javascript"/><Default Extension=".md" ContentType="text/markdown"/><Default Extension=".vsixmanifest" ContentType="text/xml"/></Types>
XML
rm -f "$out"
(cd "$work" && zip -qr "$out" .)
echo "made $out"
