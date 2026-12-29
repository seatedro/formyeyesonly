#!/bin/sh
# Builds what an Apple app links: build-apple.sh macosx|iphoneos|iphonesimulator
# The result is build/<platform>/libbookapple.a, which holds the core too, with its headers beside it.
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    macosx) target=arm64-apple-macos15.0 ;;
    iphoneos) target=arm64-apple-ios17.4 ;;
    iphonesimulator) target=arm64-apple-ios17.4-simulator ;;
    *) echo "usage: build-apple.sh macosx|iphoneos|iphonesimulator" >&2; exit 2 ;;
esac
scripts/build-core.sh "$1"
out="build/$1"
cp apple/include/* "$out/"
for file in fonts page library reader; do
    xcrun --sdk "$1" clang -target "$target" -std=gnu11 -fobjc-arc -O2 -g -Wall -Wextra -Werror -I"$out" -c "apple/$file.m" -o "$out/$file.o"
done
xcrun --sdk "$1" libtool -static -o "$out/libbookapple.a" "$out/fonts.o" "$out/page.o" "$out/library.o" "$out/reader.o" "$out/libbook.a"
