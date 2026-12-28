#!/bin/sh
# Builds the C library: build-core.sh linux|macosx|iphoneos|iphonesimulator
# The result is build/<platform>/libbook.a with its headers beside it.
#
# The Apple platforms also build on Linux, which shows that the code compiles for them and what it still
# needs from the system. That takes LLVM's libtool as /usr/bin/libtool, for example
#   apt install llvm-18 && ln -s /usr/lib/llvm-18/bin/llvm-libtool-darwin /usr/bin/libtool
# On Linux no Apple SDK is used, so only a Mac can link the result into an app.
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    linux) target= ;;
    macosx) target=macos-arm64 ;;
    iphoneos) target=ios-arm64 ;;
    iphonesimulator) target=ios-sim-arm64 ;;
    *) echo "usage: build-core.sh linux|macosx|iphoneos|iphonesimulator" >&2; exit 2 ;;
esac
out="build/$1"
mkdir -p "$out"
cp cabi/include/book_host.h cabi/include/book_sync.h "$out/"
set -- book.cabi --emit staticlib --emit-header "$out/book.h" -o "$out/libbook.a" ${target:+--target "$target"}
if [ "$(uname)" = Darwin ]; then
    # Blood needs Apple's clang, so /usr/bin goes first. Xcode's own build settings would confuse it.
    exec env -i HOME="$HOME" PATH="/usr/bin:/bin:$HOME/.blood/bin" blood build "$@"
fi
if [ -n "$target" ]; then
    empty=$(mktemp -d)
    trap 'rmdir "$empty"' EXIT
    export BLOOD_MACOSX_SDK="$empty" BLOOD_IOS_SDK="$empty" BLOOD_IOS_SIMULATOR_SDK="$empty"
fi
blood build "$@"
