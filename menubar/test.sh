#!/bin/sh
# Tests the menu bar app's display and menu.
set -e
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 Status.swift App.swift tests/main.swift -o "$out/core300s-tests"
"$out/core300s-tests"
