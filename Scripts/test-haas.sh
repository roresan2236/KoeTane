#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
zsh Scripts/haas-sdk.sh
zsh Scripts/setup-haas.sh
stage=$(mktemp -d build/haas-tests.XXXXXX)
ln -s "$PWD"/build/haas-model/Haas-ja-v1.5{,-jojonki}-int8 "$stage/"
say -v Kyoko -o "$stage/one.aiff" '今日はいい天気ですね。お昼に公園を散歩して、夕方に買い物に行きます。'
say -v Kyoko -o "$stage/two.aiff" '明日の朝は図書館に行きます。'
afconvert -f WAVE -d LEI16@48000 -c 2 "$stage/two.aiff" "$stage/two.wav"
swiftc -target arm64-apple-macos14.0 -D KOETANE_HAAS -I build/haas-sdk14 -L build/haas-sdk14 -lHaasCoreML \
    -I build/onnx-sdk/include -L build/onnx-sdk/lib -lonnxruntime -Xlinker -rpath -Xlinker "$PWD/build/onnx-sdk/lib" \
    Sources/{AudioDevices,DictationDraft,HaasEngine,HaasWorker,Log,SpeechCapture,Strings}.swift Tests/HaasTests.swift -o "$stage/run"
"$stage/run" "$stage/one.aiff" "$stage/two.wav"
