#!/bin/sh
# Puts a few public-domain books into the app, for "Add sample books". They come from ../scripts/fetch-books.sh.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p "$1/Samples"
for name in sherlock-standard pride-and-prejudice alice-rackham moby-dick; do
    [ ! -f "books/$name.epub" ] || cp -p "books/$name.epub" "$1/Samples/"
done
