#!/bin/sh
set -eu
case "${1:-}" in
    ios|mac) platform=$1 ;;
    *) echo "Usage: $0 ios|mac path-to-installed-development-profile" >&2; exit 2 ;;
esac
profile=$(realpath "${2:?Specify a development profile}")
cd "$(dirname "$0")/.."
export PATH="/usr/bin:$PATH:$HOME/.blood/bin"
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
security cms -D -i "$profile" -o "$tmp/profile.plist"
uuid=$(python3 scripts/icloud-profile.py "$platform" "$tmp/profile.plist" "$tmp/sign.entitlements")
out="$PWD/build/icloud/$platform"
mkdir -p "$out"
if [ "$platform" = ios ]; then
    xcodebuild -quiet -project ios/Shiori.xcodeproj -scheme Shiori -configuration Release \
        -destination 'generic/platform=iOS' -derivedDataPath "$out" \
        CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" PROVISIONING_PROFILE_SPECIFIER="$uuid" \
        CODE_SIGN_ENTITLEMENTS="$PWD/apple/Shiori.entitlements" build
    app="$out/Build/Products/Release-iphoneos/Shiori.app"
else
    identity=${SHIORI_MAC_IDENTITY:?Specify the SHA-1 identity of the Apple Development certificate}
    app="$out/Shiori.app"
    SHIORI_MAC_OUTPUT="$tmp/Shiori.app" scripts/build-mac.sh
    cp "$profile" "$tmp/Shiori.app/Contents/embedded.provisionprofile"
    codesign --force --sign "$identity" "$tmp/Shiori.app/Contents/Frameworks/ShioriKit.dylib"
    codesign --force --sign "$identity" --entitlements "$tmp/sign.entitlements" "$tmp/Shiori.app"
    codesign --verify --strict "$tmp/Shiori.app"
    if [ -e "$app" ]; then mv "$app" "$tmp/previous.app"; fi
    mv "$tmp/Shiori.app" "$app" || {
        if [ -e "$tmp/previous.app" ]; then mv "$tmp/previous.app" "$app"; fi
        exit 1
    }
fi
codesign --verify --strict "$app"
codesign --display --entitlements - "$app" > "$tmp/signed.plist"
python3 scripts/icloud-profile.py "$platform" "$tmp/profile.plist" "$tmp/sign.entitlements" "$tmp/signed.plist" >/dev/null
echo "$app"
