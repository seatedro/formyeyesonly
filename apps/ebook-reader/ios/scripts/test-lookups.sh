#!/bin/sh
# Checks how lookups are matched and explained, without a network. It needs a Mac.
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -o "$out/lookups" Shiori/Details.swift Shiori/Lookups.swift tests/main.swift
"$out/lookups"
