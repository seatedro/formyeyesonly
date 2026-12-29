#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -o "$out/recording" ../apple/listen/Listener.swift Shiori/Recording.swift tests/RecordingTests.swift
"$out/recording"
