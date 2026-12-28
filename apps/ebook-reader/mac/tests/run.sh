#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
case "$(uname)" in Darwin) platform=macosx ;; *) platform=linux ;; esac
scripts/build-core.sh "$platform"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd tests/sample && zip -qX0 "$tmp/sample.epub" mimetype && zip -qXr9 "$tmp/sample.epub" . -x mimetype)
out=build/$platform
swiftc -import-objc-header "$out/book_host.h" mac/Kit/Models.swift mac/Kit/Marks.swift \
    mac/Kit/Details.swift mac/Kit/Lookups.swift mac/Kit/Import.swift mac/Kit/Store.swift \
    mac/Kit/Snapshot.swift mac/tests/StoreTests.swift "$out/libbook.a" -o "$tmp/tests"
"$tmp/tests" "$tmp/support" "$tmp/sample.epub"
cd ../..
blood test shiori
