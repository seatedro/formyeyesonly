#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd tests/sample && zip -qX0 "$tmp/sample.epub" mimetype && zip -qXr9 "$tmp/sample.epub" . -x mimetype)
export SHIORI_TEST_ROOT="$tmp/support"
export SHIORI_PICTURES="$PWD/build/pictures"
export SHIORI_SAMPLE="$tmp/sample.epub"
# Public-domain books from fetch-books.sh make better pictures. The last one is opened.
for book in alice-rackham moby-dick war-and-peace-standard sherlock-standard rashomon-japanese pride-and-prejudice; do
    if [ -f "books/$book.epub" ]; then SHIORI_SAMPLE="$SHIORI_SAMPLE:$PWD/books/$book.epub"; fi
done
mkdir -p "$SHIORI_PICTURES"
build/Shiori.app/Contents/MacOS/Shiori
# A new library, because the first run leaves its theme, place and marks behind.
export SHIORI_TEST_ROOT="$tmp/support-dark" SHIORI_PICTURES="$SHIORI_PICTURES/dark" SHIORI_DARK=1
mkdir -p "$SHIORI_PICTURES"
build/Shiori.app/Contents/MacOS/Shiori
echo "$SHIORI_PICTURES"
