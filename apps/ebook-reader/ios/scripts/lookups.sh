#!/bin/sh
# Reads why books weren't matched from the iPhone on this Mac: lookups.sh DEVICE [FILE]
# It copies one file, which holds no titles, authors or text. DEVICE is as in `xcrun devicectl list devices`.
set -eu
[ $# -ge 1 ] || { echo "Usage: lookups.sh DEVICE [FILE]" >&2; exit 2; }
to=${2:-lookups.json}
xcrun devicectl device copy from --device "$1" --domain-type appDataContainer --domain-identifier com.seatedro.shiori \
    --source "Library/Application Support/Diagnostics/lookups.json" --destination "$to"
echo "$to"
