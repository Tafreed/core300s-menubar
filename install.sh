#!/bin/sh
# Builds Core 300S.app and installs it in Applications. Run it again after changing the code.
set -e
cd "$(dirname "$0")"
installed="/Applications/Core 300S.app"
./build.sh
if pkill -f "^$installed/Contents/MacOS/"; then sleep 2; fi
rm -rf "$installed"
cp -R "build/Core 300S.app" "$installed"
open "$installed"
echo "Installed $installed"
