#!/bin/sh
# Runs the iPhone app in a simulator that is already booted: phone-ui.sh SIMULATOR-ID
# Its photos are copies of the samples, in the Files app under "On My iPhone". Simulator.app isn't needed.
set -eu
cd "$(dirname "$0")/.."
group=$(xcrun simctl get_app_container "$1" com.apple.DocumentsApp groups | awk '$1 == "group.com.apple.FileProvider.LocalStorage" { print $2 }')
shoot="$group/File Provider Storage/Shoot"
rm -rf "$shoot" build/phone.xcresult build/phone-pictures
mkdir -p "$shoot"
cp samples/*.* "$shoot"
xcrun simctl uninstall "$1" dev.local.raweditor.phone 2>/dev/null || true
status=0
xcodebuild test -project RawEditor.xcodeproj -scheme Phone -destination "id=$1" -derivedDataPath build/dd -resultBundlePath build/phone.xcresult > build/phone-ui.log 2>&1 || status=$?
xcrun xcresulttool export attachments --path build/phone.xcresult --output-path build/phone-pictures > /dev/null
echo "sidecars beside the photos:"
ls "$shoot" | grep json || echo none
for photo in samples/*.*; do cmp "$photo" "$shoot/$(basename "$photo")"; done
exit $status
