#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd tests/sample && zip -qX0 "$tmp/sample.epub" mimetype && zip -qXr9 "$tmp/sample.epub" . -x mimetype)
export SHIORI_TEST_ROOT="$tmp/support"
export SHIORI_PICTURES="$PWD/build/pictures"
export SHIORI_SAMPLE="$tmp/sample.epub"
mkdir -p "$SHIORI_PICTURES"
build/Shiori.app/Contents/MacOS/Shiori
echo "$SHIORI_PICTURES"
