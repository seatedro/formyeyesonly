#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export PATH="/usr/bin:$PATH:$HOME/.blood/bin"
scripts/build-apple.sh macosx
out="$PWD/build/macosx"
app="${SHIORI_MAC_OUTPUT:-$PWD/build/Shiori.app}"
kit="$app/Contents/Frameworks/ShioriKit.dylib"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp mac/Info.plist "$app/Contents/Info.plist"
if [ -f mac/Shiori.icns ]; then cp mac/Shiori.icns "$app/Contents/Resources/"; fi
xcrun clang -target arm64-apple-macos15.0 -fobjc-arc -Iapple -I"$out" -c mac/Kit/Volume.m -o "$out/Volume.o"
xcrun swiftc -target arm64-apple-macos15.0 -swift-version 5 -O -emit-library -module-name ShioriKit \
    -import-objc-header mac/Kit/Volume.h -I"$out" -L"$out" mac/Kit/*.swift ios/Shiori/Sync*.swift "$out/Volume.o" -lbookapple \
    -framework CoreText -framework ImageIO -framework Metal -Xlinker -install_name -Xlinker @rpath/ShioriKit.dylib -o "$kit"
for symbol in kit_command kit_answer kit_render; do
    xcrun nm -gU "$kit" | grep -q " T _$symbol$"
done
(cd ../.. && blood build shiori.main --release -o "$app/Contents/MacOS/Shiori")
codesign --force --sign - "$kit"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
