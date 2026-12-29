#!/bin/sh
# Tests the Apple layer without opening a window: test-apple.sh macosx|SIMULATOR BOOK.epub
# It also builds appletool, which draws pages into PNG files and takes timings.
# SIMULATOR is the identifier of one that is booted, as with `xcrun simctl boot`. Simulator.app isn't needed.
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    macosx) platform=macosx target=arm64-apple-macos15.0 run= ;;
    ?*) platform=iphonesimulator target=arm64-apple-ios17.4-simulator run="xcrun simctl spawn $1" ;;
    *) echo "usage: test-apple.sh macosx|SIMULATOR BOOK.epub" >&2; exit 2 ;;
esac
scripts/build-apple.sh "$platform"
out="$PWD/build/$platform"
rm -f "$out/sample.epub"
(cd tests/sample && zip -qX0 "$out/sample.epub" mimetype && zip -qXr9 "$out/sample.epub" . -x mimetype)
build() {
    xcrun --sdk "$platform" clang -target "$target" -std=gnu11 -fobjc-arc -O2 -g -Wall -Wextra -Werror -I"$out" "$1" "$out/libbookapple.a" \
        -framework Foundation -framework CoreText -framework CoreGraphics -framework ImageIO -o "$2"
}
build tests/c_test.c "$out/c_test"
build tests/apple_test.m "$out/apple_test"
build tests/reader_test.m "$out/reader_test"
build apple/tool.m "$out/appletool"
case "$2" in /*) book=$2 ;; *) book="$PWD/$2" ;; esac
$run "$out/c_test" "$book"
$run "$out/apple_test" "$out/sample.epub" "$book"
$run "$out/reader_test" "$out/test-library" "$out/sample.epub" "$book"
