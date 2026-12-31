#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
zsh Scripts/onnx-sdk.sh
mkdir -p build/haas-sdk14
cd build/haas-sdk14

# third-intelligence/Haas-ASR (Apache-2.0) の Swift ライブラリのみを静的リンクする。
# KoeTane は macOS 14 から起動できる。Haas の認識処理は macOS 15 以降のみ。
revision=e8764a8b01a3db66b1260eb43b424c3a3536828a
checksum=4a19b324c49e8eff792527393f080bd55a2b5cfa171e88b0ea602a178c8f0dc4
archive="Haas-ASR-$revision.tar.gz"
if [[ ! -f $archive ]]; then
  download=$(mktemp download.XXXXXX)
  curl --fail --show-error --location --proto '=https' --max-time 180 \
    "https://codeload.github.com/third-intelligence/Haas-ASR/tar.gz/$revision" \
    -o "$download"
  echo "$checksum  $download" | shasum -a 256 -c -
  mv "$download" "$archive"
fi
echo "$checksum  $archive" | shasum -a 256 -c -

# Swift のバイナリモジュールはコンパイラや SDK を更新したら作り直す。
key="$(shasum -a 256 ../../Scripts/{haas-sdk.sh,onnx-sdk.sh,WhisperEncoder.swift}) $(swiftc --version 2>&1) $(xcrun --sdk macosx --show-sdk-version)"
if [[ -f build-key && $(<build-key) == "$key" && -s libHaasCoreML.a && \
      -s HaasCoreML.swiftmodule && -s LICENSE && -s PrivacyInfo.xcprivacy ]]; then
  exit 0
fi

stage=$(mktemp -d stage.XXXXXX)
sources=ondevice/coreml/swift/Sources/HaasCoreML
tar -xzf "$archive" -C "$stage" --strip-components=1 \
  "Haas-ASR-$revision/LICENSE" "Haas-ASR-$revision/$sources"
# 展開したコピーだけで、macOS 15 から提供される Core ML と Swift の API を保護する。
sed -i '' '/^        configuration.functionName = function$/i\
        // Modified by KoeTane to guard macOS 15 APIs.\
        guard #available(macOS 15, *) else { throw HaasError.unsupported("Haas requires macOS 15") }
' "$stage/$sources/ModelStore.swift"
# 他のアプリやテストが使ったモデルの場所を調べると、書類フォルダなどの
# アクセス許可を待って起動時の読み込みが止まる。現在のモデルだけを管理する。
store="$stage/$sources/ModelStore.swift"
sed -i '' '
  s|appendingPathComponent("HaasCoreML",|appendingPathComponent("io.github.roresan2236.KoeTane/HaasCoreML",|
  s/removeStaleEntries(in: root)/removeStaleEntries(in: root, for: package, currentStamp: stamp)/
  s/removeStaleEntries(in root: URL)/removeStaleEntries(in root: URL, for package: URL, currentStamp: String)/
  /let package = URL(fileURLWithPath: String(stamp/c\
            // Modified by KoeTane: never probe paths from other model installations.
  /if !fm.fileExists.*sourceStamp(of: package)/c\
            if stamp[..<bar] == package.standardizedFileURL.path && stamp != currentStamp {
' "$store"
grep -Fq 'io.github.roresan2236.KoeTane/HaasCoreML' "$store"
grep -Fq 'stamp[..<bar] == package.standardizedFileURL.path && stamp != currentStamp' "$store"
sed -i '' '/^    case \.float16:$/a\
        // Modified by KoeTane to guard macOS 15 APIs.\
        guard #available(macOS 15, *) else { return }
' "$stage/$sources/Encoder.swift"
sed -i '' '/^func decodeUTF8(.*{$/a\
    // Modified by KoeTane to guard macOS 15 APIs.\
    guard #available(macOS 15, *) else { return Array(String(decoding: data, as: UTF8.self).unicodeScalars) }
' "$stage/$sources/Tokenizer.swift"
for file in ModelStore Encoder Tokenizer; do
  grep -Fq 'Modified by KoeTane' "$stage/$sources/$file.swift"
done
# ささやき声用は音響エンコーダーだけを差し替え、デコーダーと辞書を共用する。
sed -i '' '
  s/computeUnits: MLComputeUnits = .all) async throws -> HaasTranscriber/computeUnits: MLComputeUnits = .all, streamingONNX: URL? = nil) async throws -> HaasTranscriber/
  /let encoderURL = try await ModelStore.compiledModel/c\
        // Modified by KoeTane: optional streaming ONNX encoder.\
        let encoderURL: URL\
        if let streamingONNX { encoderURL = streamingONNX }\
        else { encoderURL = try await ModelStore.compiledModel(named: "encoder", in: directory) }
' "$stage/$sources/HaasTranscriber.swift"
sed -i '' '
  /private var streamFast:/a\
    // Modified by KoeTane: optional streaming ONNX encoder.\
    private var whisper: WhisperEncoder?
  /func prepareStream(.*throws {/a\
        if url.pathExtension == "onnx" {\
            guard fast else { throw HaasError.unsupported("ONNX requires stream_fast") }\
            if whisper == nil { whisper = try WhisperEncoder(url: url) }\
            return\
        }
  /if releaseStreaming {/a\
            whisper = nil
  /try await prepareStream(fast: fast)/a\
        if let whisper {\
            return try whisper.encode(mel: mel, frames: frames, left: left, chunk: chunk, right: right, offset: offset)\
        }
' "$stage/$sources/Encoder.swift"
grep -Fq 'return try whisper.encode' "$stage/$sources/Encoder.swift"
cat >> "$stage/LICENSE" <<EOF

HaasCoreML
https://github.com/third-intelligence/Haas-ASR/tree/$revision/ondevice/coreml
KoeTane adds macOS 15 availability checks in ModelStore.swift, Encoder.swift and Tokenizer.swift.
ModelStore.swift uses a dedicated cache and only checks the current model for changes.
HaasTranscriber.swift and Encoder.swift support an alternative ONNX streaming encoder.
EOF
swiftc -target arm64-apple-macos14.0 -swift-version 5 -O -whole-module-optimization \
  -Xcc -DACCELERATE_NEW_LAPACK -parse-as-library -module-name HaasCoreML \
  -emit-module -emit-module-path "$stage/HaasCoreML.swiftmodule" \
  -I ../onnx-sdk/include -emit-library -static ../../Scripts/WhisperEncoder.swift "$stage/$sources"/*.swift -o "$stage/libHaasCoreML.a"
mv "$stage/HaasCoreML.swiftmodule" "$stage/libHaasCoreML.a" \
   "$stage/LICENSE" "$stage/$sources/PrivacyInfo.xcprivacy" .
print -r -- "$key" > build-key
