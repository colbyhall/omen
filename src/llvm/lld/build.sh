#!/bin/sh
# Builds LLVM's linker as a library, so that `omen` can have it inside. This takes a while,
# but only has to be done again for another version of LLVM.
#
#   ./src/llvm/lld/build.sh
#   ./omen-out/omen build src/with_lld.omen $(cat omen-out/lld/given.txt)
#
# It needs CMake, Ninja, a C++ compiler and a few GB. Everything goes to omen-out/lld.

set -eu
cd "$(dirname "$0")/../../.."

version=21.1.8
sum=4633a23617fa31a3ea51242586ea7fb1da7140e426bd62fc164261fe036aa142
name=llvm-project-$version.src
out=$PWD/omen-out/lld
source=$out/$name
build=$out/build

mkdir -p "$out"
if [ ! -d "$source" ]; then
    archive=$out/$name.tar.xz
    if [ ! -f "$archive" ]; then
        curl -fL --retry 3 -o "$archive.part" "https://github.com/llvm/llvm-project/releases/download/llvmorg-$version/$name.tar.xz"
        mv "$archive.part" "$archive"
    fi
    if command -v sha256sum > /dev/null; then found=$(sha256sum "$archive"); else found=$(shasum -a 256 "$archive"); fi
    if [ "${found%% *}" != "$sum" ]; then
        echo "$archive isn't what it should be; its SHA-256 is ${found%% *}" >&2
        exit 1
    fi
    # Only the parts that are needed.
    rm -rf "$out/unpacking"
    mkdir "$out/unpacking"
    tar -xf "$archive" -C "$out/unpacking" "$name/llvm" "$name/lld" "$name/cmake" "$name/third-party" "$name/libunwind/include"
    mv "$out/unpacking/$name" "$source"
    rmdir "$out/unpacking"
fi

# Only the processors that omen makes programs for, and nothing that needs other libraries.
cmake -S "$source/llvm" -B "$build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 \
    -DLLVM_ENABLE_PROJECTS=lld \
    -DLLVM_TARGETS_TO_BUILD="AArch64;X86" \
    -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_ENABLE_LIBEDIT=OFF \
    -DLLVM_ENABLE_LIBXML2=OFF \
    -DLLVM_ENABLE_ZLIB=OFF \
    -DLLVM_ENABLE_ZSTD=OFF \
    -DLLVM_ENABLE_BINDINGS=OFF \
    -DLLVM_ENABLE_PLUGINS=OFF \
    -DLLVM_ENABLE_UNWIND_TABLES=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INCLUDE_TESTS=OFF \
    > "$out/cmake.txt"
# This also builds every library that the linker needs.
ninja -C "$build" ${JOBS:+-j "$JOBS"} lld

"${CXX:-c++}" -std=c++17 -O2 -fno-exceptions -fno-rtti -c src/llvm/lld/lld.cpp -o "$out/lld.o" \
    -I"$source/llvm/include" -I"$build/include" -I"$source/lld/include" -I"$source/lld" \
    $(if [ "$(uname)" = Darwin ]; then echo -mmacosx-version-min=11.0; fi)

# One file with all of it.
rm -f "$out/libomen_lld.a"
if [ "$(uname)" = Darwin ]; then
    libtool -static -no_warning_for_no_symbols -o "$out/libomen_lld.a" "$out/lld.o" "$build"/lib/lib*.a
    echo "-Lomen-out/lld -lomen_lld -lc++ -Wl,-dead_strip" > "$out/given.txt"
else
    { echo "create $out/libomen_lld.a"; for one in "$build"/lib/lib*.a; do echo "addlib $one"; done
      echo "addmod $out/lld.o"; echo save; echo end; } | ar -M
    # The C++ library goes into omen too, since not every system has it.
    echo "-Lomen-out/lld -lomen_lld -l:libstdc++.a -Wl,--gc-sections" > "$out/given.txt"
fi
# Whoever gets the program has to get this too.
cp "$source/llvm/LICENSE.TXT" "$out/LICENSE-LLVM.txt"
