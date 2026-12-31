#!/bin/sh
# Builds "build/Core 300S.app" for Apple silicon and Intel. Needs only Xcode's command line tools.
# Pass --zip to also pack it for a release.
set -e
cd "$(dirname "$0")"
. ./sdk.sh
version=2.2
app="build/Core 300S.app"

rm -rf build
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -sdk "$SDK" -target $arch-apple-macos14.0 Sources/*.swift -o build/core300s-$arch &
done
swiftc -sdk "$SDK" App/icon.swift -o build/icon
build/icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
wait
lipo -create build/core300s-arm64 build/core300s-x86_64 -output "$app/Contents/MacOS/Core 300S"
strip -x "$app/Contents/MacOS/Core 300S"

sed "s/VERSION/$version/" App/Info.plist > "$app/Contents/Info.plist"
cp App/container-migration.plist LICENSE "$app/Contents/Resources/"
# Sandboxed: it can reach the internet and its own folder, nothing else. The hardened runtime
# keeps other programs from loading code into it.
codesign --force --sign - --options runtime --entitlements App/sandbox.entitlements "$app"
codesign --verify --strict "$app"
echo "Built $app ($(du -sh "$app" | cut -f1 | tr -d ' '))"

if [ "$1" = "--zip" ]; then
  ditto -c -k --keepParent "$app" build/Core-300S.zip
  echo "Packed build/Core-300S.zip ($(du -h build/Core-300S.zip | cut -f1 | tr -d ' '))"
fi
