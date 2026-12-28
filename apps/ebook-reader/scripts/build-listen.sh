#!/bin/sh
# Builds build/macosx/listen, which runs Apple's speech recognition on audio files without opening a window.
# It needs macOS 26 and its SDK. build-listen.sh check only checks the code, for the Mac and for iPhone.
set -eu
cd "$(dirname "$0")/.."
if [ "${1:-}" = check ]; then
    xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-macos26.0 -parse-as-library -typecheck apple/listen/*.swift
    xcrun --sdk iphoneos swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-ios26.0 -parse-as-library -typecheck apple/listen/Listener.swift
    exit
fi
mkdir -p build/macosx
xcrun --sdk macosx swiftc -swift-version 6 -O -target arm64-apple-macos26.0 -parse-as-library apple/listen/*.swift -o build/macosx/listen
