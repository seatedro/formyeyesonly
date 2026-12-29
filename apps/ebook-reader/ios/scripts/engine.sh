#!/bin/sh
# Builds ../build/<platform>/libbookapple.a unless it is newer than everything it is made from.
set -eu
cd "$(dirname "$0")/../.."
library="build/$1/libbookapple.a"
if [ -f "$library" ] && [ -z "$(find core cabi sync apple scripts package.lock workspace.blood -type f -newer "$library" | head -1)" ]; then exit 0; fi
PATH="/usr/bin:/bin:$HOME/.blood/bin:$PATH"
command -v blood >/dev/null || { echo "error: Blood 0.0.24 is needed in ~/.blood/bin: https://github.com/anomalyco/blood/releases/tag/v0.0.24" >&2; exit 1; }
# Xcode's build settings would confuse both compilers.
env -i HOME="$HOME" PATH="$PATH" DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}" sh -c 'blood pkg fetch && scripts/build-apple.sh "$1"' sh "$1"
