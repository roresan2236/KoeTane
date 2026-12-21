#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p build
stage=$(mktemp -d build/stage.XXXXXX)
app="$stage/KoeTane.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/KoeTane.iconset"
plutil -lint Info.plist
cp Scripts/setup-whisper.sh Scripts/requirements.txt "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
swift Scripts/Icon.swift "$stage/KoeTane.iconset"
iconutil -c icns "$stage/KoeTane.iconset" -o "$app/Contents/Resources/KoeTane.icns"
swiftc -target arm64-apple-macos14.0 -O -module-name KoeTane Sources/*.swift -o "$app/Contents/MacOS/KoeTane"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -e build/KoeTane.app ]]; then
  mv build/KoeTane.app "$stage/previous.app"
fi
mv "$app" build/KoeTane.app
echo "build/KoeTane.app"
