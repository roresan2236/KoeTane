#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
if (( $# > 1 )) || [[ -n ${1:-} && $1 != --distribution ]]; then
  echo 'Usage: zsh build.sh [--distribution]' >&2
  exit 1
fi
mkdir -p build
stage=$(mktemp -d build/stage.XXXXXX)
app="$stage/KoeTane.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/KoeTane.iconset"
plutil -lint Info.plist Resources/*.lproj/InfoPlist.strings
for lang in ja en; do
  mkdir -p "$app/Contents/Resources/$lang.lproj"
  cp "Resources/$lang.lproj/InfoPlist.strings" "$app/Contents/Resources/$lang.lproj/"
done
cp Info.plist "$app/Contents/"
flags=()
if [[ ${1:-} == --distribution ]]; then
  zsh Scripts/sparkle.sh "$stage/sdk"
  framework="$stage/sdk/Sparkle.xcframework/macos-arm64_x86_64"
  flags=(-D KOETANE_RELEASE -F "$framework" -framework Sparkle)
  cp "$stage/sdk/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
else
  # 自分用のビルドには更新先や配布用の公開鍵を含めない。
  for key in $(plutil -convert xml1 -o - Info.plist | sed -n 's/.*<key>\(SU[A-Za-z]*\)<\/key>.*/\1/p'); do
    plutil -remove "$key" "$app/Contents/Info.plist"
  done
fi
swift Scripts/Icon.swift "$stage/KoeTane.iconset"
iconutil -c icns "$stage/KoeTane.iconset" -o "$app/Contents/Resources/KoeTane.icns"
# 署名対象に含めるのは、配布元とハッシュを固定したモデルファイルだけ。
zsh Scripts/haas-sdk.sh
zsh Scripts/setup-haas.sh
sdk=build/haas-sdk14
resources="$app/Contents/Resources"
ort=build/onnx-sdk
flags+=(-D KOETANE_HAAS -I "$sdk" -L "$sdk" -lHaasCoreML -I "$ort/include" -L "$ort/lib" -lonnxruntime
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
mkdir -p "$app/Contents/Frameworks"
cp -X "$ort/lib/libonnxruntime.1.dylib" "$app/Contents/Frameworks/"
codesign --force --sign - "$app/Contents/Frameworks/libonnxruntime.1.dylib"
cp "$ort/LICENSE" "$resources/ONNXRuntime-LICENSE.txt"
cp "$ort/ThirdPartyNotices.txt" "$resources/ONNXRuntime-ThirdPartyNotices.txt"
cp "$sdk/LICENSE" "$resources/HaasCoreML-LICENSE.txt"
cp "$sdk/PrivacyInfo.xcprivacy" "$resources/"
cp Resources/Haas-NOTICE.txt "$resources/"
while read -r digest file; do
  [[ "$file" == Haas-ja-v1.5*-int8/* && "$file" != *..* && -f "build/haas-model/$file" ]]
  mkdir -p "$resources/${file:h}"
  cp -X "build/haas-model/$file" "$resources/$file"
  chmod 644 "$resources/$file"
done < Scripts/haas-int8.sha256
(cd "$resources" && shasum -a 256 -c -) < Scripts/haas-int8.sha256
swiftc -target arm64-apple-macos14.0 -O -whole-module-optimization -module-name KoeTane "${flags[@]}" Sources/*.swift -o "$app/Contents/MacOS/KoeTane"
if [[ ${1:-} == --distribution ]]; then
  embedded="$app/Contents/Frameworks/Sparkle.framework"
  ditto --noextattr --norsrc --noacl "$framework/Sparkle.framework" "$embedded"
  # 内部の署名済みヘルパーはそのまま使い、開発用ヘッダーを除いた外側だけ再署名する。
  mkdir "$stage/headers" "$stage/links"
  mv "$embedded/Versions/Current/"{Headers,PrivateHeaders,Modules} "$stage/headers/"
  mv "$embedded/"{Headers,PrivateHeaders,Modules} "$stage/links/"
  codesign --force --sign - --preserve-metadata=flags "$embedded"
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if [[ -e build/KoeTane.app ]]; then
  mv build/KoeTane.app "$stage/previous.app"
fi
mv "$app" build/KoeTane.app
echo "build/KoeTane.app"
