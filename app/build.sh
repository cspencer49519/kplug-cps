#!/bin/sh
# Builds "build/KPlug CPS.app".
set -e
cd "$(dirname "$0")"
swift build -c release
app="build/KPlug CPS.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/KPlugCPS "$app/Contents/MacOS/"
# No build paths in the copy that is given away.
xcrun strip -S -x "$app/Contents/MacOS/KPlugCPS"
cp Info.plist "$app/Contents/"
cp -R site data "$app/Contents/Resources/"
cp ../LICENSE "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "$PWD/$app"
