#!/bin/zsh
# 配布版のビルドと Scripts/dmg.sh の実行後に使う。署名鍵は Sparkle がキーチェーンから読む。
set -euo pipefail
cd "${0:A:h}/.."
app=build/KoeTane.app
info="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$info")
number=$(plutil -extract CFBundleVersion raw "$info")
identifier=$(plutil -extract CFBundleIdentifier raw "$info")
publicKey=$(plutil -extract SUPublicEDKey raw "$info")
account=io.github.roresan2236.KoeTane.distribution
image="KoeTane-$version-arm64.dmg"
prefix="https://github.com/roresan2236/KoeTane/releases/download/v$version/"
[[ $identifier == io.github.roresan2236.KoeTane && -d "$app/Contents/Frameworks/Sparkle.framework" ]]
codesign --verify --deep --strict "$app"
(cd build && shasum -a 256 -c "$image.sha256")

stage=$(mktemp -d build/appcast.XXXXXX)
zsh Scripts/sparkle.sh "$stage/sdk"
bin="$stage/sdk/bin"
if [[ $("$bin/generate_keys" --account "$account" -p) != "$publicKey" ]]; then
  echo '配布版の公開鍵とキーチェーンの鍵が一致しません。' >&2
  exit 1
fi
mkdir "$stage/release"
cp "build/$image" "$stage/release/"
feed="$stage/release/appcast.xml"
"$bin/generate_appcast" --account "$account" --download-url-prefix "$prefix" \
  --maximum-deltas 0 "$stage/release"
"$bin/sign_update" --account "$account" --verify "$feed"

readFeed() {
  xmllint --nonet --xpath "string(/rss/channel/$1)" "$feed"
}
[[ $(readFeed '*[local-name()="bundleIdentifier"]') == "$identifier" ]]
[[ $(readFeed 'item/*[local-name()="version"]') == "$number" ]]
[[ $(readFeed 'item/*[local-name()="shortVersionString"]') == "$version" ]]
[[ $(readFeed 'item/enclosure/@url') == "$prefix$image" ]]
[[ $(readFeed 'item/enclosure/@length') == $(stat -f '%z' "build/$image") ]]
signature=$(readFeed 'item/enclosure/@*[local-name()="edSignature"]')
"$bin/sign_update" --account "$account" --verify "build/$image" "$signature"
if [[ -e build/appcast.xml ]]; then
  mv build/appcast.xml "$stage/previous.xml"
fi
mv "$feed" build/appcast.xml
echo 'build/appcast.xml'
