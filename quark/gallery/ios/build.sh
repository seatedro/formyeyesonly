#!/bin/bash
# Builds build/Gallery.app for the iOS simulator. Needs Blood 0.0.24 and Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
# Blood refuses a Nix clang, so Apple's comes first.
export PATH="$HOME/.blood/bin:/usr/bin:$PATH"
out=../build/ios app=../build/Gallery.app
mkdir -p "$out" "$app"
(cd ios && blood build --emit staticlib --target ios-sim-arm64 -o "../$out/libgallery.a" --emit-header "../$out/BloodApp.h")
# Blood's own UIKit view and Metal renderer, from the package the lock file names.
hash=$(awk '/name: "ui"$/ { ui = 1 } ui && /hash:/ { gsub(/.*blake3:|"/, ""); print; exit }' ../package.lock)
ui="$HOME/.cache/blood/v1/pkgs/$hash"
xcrun --sdk iphonesimulator clang -std=c23 -fobjc-arc -O2 -target arm64-apple-ios17.4-simulator \
    -I "$out" -I ../app/ios -I "$ui" -I "$ui/ios" -I "$ui/mac" \
    ios/main.m engine.m ../app/ios/QuarkViewController.m "$ui/mac/metal_mac.m" "$out/libgallery.a" \
    -framework UIKit -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics \
    -framework ImageIO -framework UniformTypeIdentifiers -framework CoreVideo -framework IOSurface \
    -o "$app/Gallery"
cp ios/Info.plist "$app/Info.plist"
codesign --force --sign - "$app"
echo "built quark/build/Gallery.app"
