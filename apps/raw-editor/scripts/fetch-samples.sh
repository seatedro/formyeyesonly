#!/bin/sh
# Downloads the CC0 sample RAW files listed in samples.tsv into samples/ and checks their SHA-256.
set -eu
cd "$(dirname "$0")/.."
mkdir -p samples
grep -v '^#' samples.tsv | while IFS="$(printf '\t')" read -r file sha url _; do
    if [ -f "samples/$file" ] && echo "$sha  samples/$file" | shasum -a 256 -c - >/dev/null 2>&1; then
        echo "ok      $file"
        continue
    fi
    echo "fetch   $file"
    curl -fsSL --retry 3 -o "samples/$file.part" "$url"
    echo "$sha  samples/$file.part" | shasum -a 256 -c - >/dev/null
    mv "samples/$file.part" "samples/$file"
done
