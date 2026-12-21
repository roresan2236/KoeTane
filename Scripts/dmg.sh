#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
app=build/KoeTane.app
codesign --verify --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
stage=$(mktemp -d build/volume.XXXXXX)
ditto --noextattr --norsrc --noacl "$app" "$stage/KoeTane.app"
cp LICENSE "$stage/LICENSE.txt"
ln -s /Applications "$stage/Applications"
image="build/KoeTane-$version-arm64.dmg"
hdiutil create -volname KoeTane -srcfolder "$stage" -fs HFS+ -format UDZO "$image"
hdiutil verify "$image"
(cd build && shasum -a 256 "${image:t}" > "${image:t}.sha256")
