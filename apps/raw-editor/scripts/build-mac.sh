#!/bin/sh
# Builds "build/RAW Editor.app", signed to run on this Mac only. Doesn't open it.
set -eu
cd "$(dirname "$0")/.."
app="build/RAW Editor.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
(cd mac && PATH="/usr/bin:$PATH:$HOME/.blood/bin" blood build --release -o "../$app/Contents/MacOS/raweditor")
cp mac/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
