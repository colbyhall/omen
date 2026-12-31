#!/bin/sh
# Builds the compiler, omen-out/omen, with nothing but a C compiler.
#
#   ./bootstrap.sh          build it
#   ./bootstrap.sh check    build it, and check that it can build itself
#   ./bootstrap.sh save     the same, then save its C in bootstrap/
#
# bootstrap/ has the C that an earlier version of the compiler wrote for itself. That
# version compiles today's source, so src/ and std/ can only use what it understands.
# To use something new in them, first add it to the compiler without using it, then run
# `./bootstrap.sh save`.
set -eu
cd "$(dirname "$0")"

fail() {
    echo "$1" >&2
    exit 1
}

case "${1:-build}" in
    build | check | save) ;;
    *) fail "usage: ./bootstrap.sh [check | save]" ;;
esac
[ $# -le 1 ] || fail "usage: ./bootstrap.sh [check | save]"

case "$(uname -s)" in
    Darwin) os=macos ;;
    Linux) os=linux ;;
    *) fail "there is no saved compiler for $(uname -s)" ;;
esac
case "$(uname -m)" in
    arm64 | aarch64) arch=aarch64 ;;
    x86_64 | amd64) arch=x86_64 ;;
    *) fail "there is no saved compiler for $(uname -m)" ;;
esac

# These only run a few times, so building them quickly matters more than their speed.
compile() {
    cc -std=c11 -O0 -w -ffp-contract=off -fno-strict-aliasing -o "$2" "$1" -lm
}

out=omen-out/bootstrap
mkdir -p "$out"
compile "bootstrap/$arch-$os.c" "$out/saved"
"$out/saved" build --std std src/main.omen ||
    fail "the saved compiler can't build this source; see the top of bootstrap.sh"
# A program is named after its file.
mv omen-out/main omen-out/omen
echo "built omen-out/omen"
[ "${1:-build}" != build ] || exit 0

# The saved version made this compiler. Once that has made one too, the C has to stay
# the same.
omen-out/omen c src/main.omen > "$out/second.c"
compile "$out/second.c" "$out/second"
"$out/second" c src/main.omen > "$out/third.c"
cmp "$out/second.c" "$out/third.c" || fail "the compiler doesn't build itself the same way twice"
echo "it builds itself"
[ "$1" = save ] || exit 0

# All of them are written before any is replaced.
systems="aarch64-macos x86_64-macos aarch64-linux x86_64-linux"
for system in $systems; do
    omen-out/omen c --target "$system" src/main.omen > "$out/$system.c"
done
for system in $systems; do mv "$out/$system.c" "bootstrap/$system.c"; done
echo "saved its C in bootstrap/"
