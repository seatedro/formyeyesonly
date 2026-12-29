#!/bin/sh
# Times decode, edit frames and export on this Mac. Writes before and after JPEGs to build/exports.
set -eu
cd "$(dirname "$0")/.."
./scripts/build-core.sh macosx
mkdir -p build/exports
PATH="/usr/bin:$PATH" xcrun --sdk macosx clang -O2 -fobjc-arc -std=gnu23 -mmacosx-version-min=15.0 \
    -Iengine/include -Ibuild/core/macosx bench/bench.m engine/raw_engine.m build/core/macosx/librawcore.a \
    -framework Foundation -framework Metal -framework CoreImage -framework ImageIO -lcompression -framework CoreGraphics -o build/bench
./build/bench -o build/exports samples/*.*
