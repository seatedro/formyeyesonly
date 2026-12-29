#!/bin/sh
# Builds the Blood library for one Apple platform: build-core.sh macosx|iphonesimulator|iphoneos
# Xcode runs it before compiling. The compiler version is pinned in the root workspace.blood.
set -eu
cd "$(dirname "$0")/../core"
case "$1" in
    macosx) target=macos-arm64 ;;
    iphonesimulator) target=ios-sim-arm64 ;;
    iphoneos) target=ios-arm64 ;;
    *) echo "unknown platform $1" >&2; exit 2 ;;
esac
out="../build/core/$1"
mkdir -p "$out"
# Blood needs Apple's clang, so /usr/bin goes first. Xcode's own build settings would confuse it.
exec env -i HOME="$HOME" PATH="/usr/bin:/bin:$HOME/.blood/bin" \
    blood build rawcore --emit staticlib --target "$target" --emit-header "$out/rawcore.h" -o "$out/librawcore.a"
