#!/bin/sh
# Builds Shiori, signs it and puts it on the iPhone: install.sh [DEVICE]
# The iPhone is unlocked and on USB or the same Wi-Fi. DEVICE is a name or identifier from `xcrun devicectl list devices`.
# It signs with a development certificate and profile that are already on this Mac, and creates none.
set -eu
cd "$(dirname "$0")"
[ -f ../books/sherlock-standard.epub ] || ../scripts/fetch-books.sh || echo "No sample books: continuing without them." >&2
xcodebuild -project Shiori.xcodeproj -scheme Shiori -configuration Release -destination 'generic/platform=iOS' -derivedDataPath ../build/phone SHIORI_COMMIT="$(git describe --always --dirty 2>/dev/null || true)" -quiet build
app=../build/phone/Build/Products/Release-iphoneos/Shiori.app
device=${1:-}
if [ -z "$device" ]; then
    list=$(mktemp)
    xcrun devicectl list devices --json-output "$list" >/dev/null
    device=$(/usr/bin/python3 -c '
import json, sys
found = [d for d in json.load(open(sys.argv[1]))["result"]["devices"] if d["hardwareProperties"].get("deviceType") == "iPhone" and d["hardwareProperties"].get("reality", "physical") == "physical"]
print(found[0]["identifier"] if found else "")' "$list")
    rm -f "$list"
fi
[ -n "$device" ] || { echo "Built $app, but this Mac knows no iPhone." >&2; exit 1; }
xcrun devicectl device install app --device "$device" "$app"
xcrun devicectl device process launch --device "$device" com.seatedro.shiori || echo "Installed. Unlock the iPhone and open Shiori."
