#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
destination=${1:?SDK の展開先を指定してください}
version=2.11.0
archive="build/Sparkle-$version.zip"
checksum=f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15
mkdir -p build
if [[ ! -f $archive ]]; then
  download=$(mktemp build/sparkle.XXXXXX)
  curl --fail --show-error --location --proto '=https' --max-time 120 \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip" \
    -o "$download"
  echo "$checksum  $download" | shasum -a 256 -c -
  mv "$download" "$archive"
fi
echo "$checksum  $archive" | shasum -a 256 -c -
mkdir "$destination"
ditto -x -k "$archive" "$destination"
