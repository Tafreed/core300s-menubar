#!/bin/sh
# Builds Core 300S.app and installs it in Applications. Run it again after changing the code.
set -e
cd "$(dirname "$0")"
installed="/Applications/Core 300S.app"
./build.sh
# Replace a running copy; its server stops with it.
if pkill -f "^$installed/Contents/MacOS/core300s"; then sleep 2; fi
rm -rf "$installed"
cp -R "build/Core 300S.app" "$installed"
rm -rf build
open "$installed"
echo "Installed $installed"
