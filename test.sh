#!/bin/sh
# Tests everything but the window's looks, against a pretend VeSync inside the test. No account needed.
set -e
cd "$(dirname "$0")"
. ./sdk.sh
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -sdk "$SDK" $(ls Sources/*.swift | grep -v main.swift) Tests/*.swift -o "$out/core300s-tests"
"$out/core300s-tests"
