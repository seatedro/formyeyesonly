#!/bin/sh
# Runs the Mac app over copies of the samples without a window and saves a picture of each screen in
# build/pictures.
set -eu
cd "$(dirname "$0")/.."
out="$PWD/build/pictures"
rm -rf "$out"
mkdir -p "$out/photos"
for round in 1 2 3; do
    for photo in samples/*.*; do cp -c "$photo" "$out/photos/$round-$(basename "$photo")"; done
done
cd mac
PATH="/usr/bin:$PATH:$HOME/.blood/bin" RAW_PICTURES_OF="$out/photos" RAW_PICTURES_TO="$out" blood test raweditor -k "pictures of" --show-output
PATH="/usr/bin:$PATH:$HOME/.blood/bin" RAW_PICTURES_OF="$out/photos" RAW_PICTURES_TO="$out" blood test raweditor -k "timings of" --show-output
ls "$out"
