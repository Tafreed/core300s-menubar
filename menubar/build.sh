#!/bin/sh
# Builds build/Core 300S.app for this Mac's processor, with the server and Python inside.
# Needs Xcode's command line tools and uv. Pass --zip to also pack it for a release.
set -e
cd "$(dirname "$0")"
for tool in swiftc uv; do
  command -v $tool >/dev/null || { echo "Missing $tool. See 'Build it yourself' in README.md." >&2; exit 1; }
done
arch=$(uname -m)
app="build/Core 300S.app"
res="$app/Contents/Resources"

rm -rf build
mkdir -p "$app/Contents/MacOS" "$res/server"
swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" Status.swift App.swift main.swift -o build/core300s &
swift_job=$!

cp ../app.py ../purifier.py ../store.py "$res/server/"
cp -R ../static "$res/server/"
cp ../LICENSE "$res/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.core300s.menubar</string>
<key>CFBundleName</key><string>Core 300S</string>
<key>CFBundleExecutable</key><string>core300s</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST

# uv's Python is relocatable, so it works from inside the app. Leave out what a server never uses.
uv python install -q 3.12
found=$(uv python find --managed-python 3.12)
cp -R "$("$found" -c 'import sys; print(sys.base_prefix)')" "$res/python"
lib="$res/python/lib"
chmod -R u+w "$res/python"
rm -rf "$res/python/include" "$res/python/share" "$lib"/tcl* "$lib"/tk* "$lib"/itcl* "$lib"/thread* "$lib"/libtcl* "$lib"/libtk* "$lib"/libpython* "$lib/pkgconfig" \
  "$lib"/python3.12/test "$lib"/python3.12/idlelib "$lib"/python3.12/tkinter "$lib"/python3.12/turtledemo \
  "$lib"/python3.12/ensurepip "$lib"/python3.12/lib2to3 "$lib"/python3.12/config-* "$lib"/python3.12/site-packages/* \
  "$lib"/python3.12/lib-dynload/_tkinter*
find "$res/python/bin" -mindepth 1 ! -name python3.12 -delete
uv pip install -q --python "$found" --target "$lib/python3.12/site-packages" -r ../requirements.txt
find "$res" -name __pycache__ -type d -prune -exec rm -rf {} +
# uv records where it installed Python and the packages. That names the builder's home folder.
grep -rlI "$HOME" "$res/python" | while read -r f; do sed -i '' "s#$HOME[^'\" ]*/cpython[^/'\" ]*#/python#g; s#$HOME#/home#g" "$f"; done
# Compiled ahead of time, so it starts fast and never tries to write into the app.
"$res/python/bin/python3.12" -m compileall -q --invalidation-mode unchecked-hash "$lib/python3.12" "$res/server"

swiftc icon.swift -o build/icon
build/icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$res/AppIcon.icns"
wait $swift_job
cp build/core300s "$app/Contents/MacOS/"
codesign --force --sign - "$app" 2>/dev/null
codesign --verify --strict "$app"
# (GitHub's build machines have nothing personal on them, and their user name is a common word.)
if [ -z "$CI" ] && grep -rlaF -e "$HOME" -e "$(id -un)" "$app"; then
  echo "The files above contain your home folder or user name; not safe to share." >&2
  exit 1
fi
echo "Built menubar/$app ($(du -sh "$app" | cut -f1 | tr -d ' '))"

if [ "$1" = "--zip" ]; then
  zip="build/Core-300S-$arch.zip"
  ditto -c -k --keepParent "$app" "$zip"
  echo "Packed menubar/$zip ($(du -h "$zip" | cut -f1 | tr -d ' '))"
fi
