#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
swiftc Sources/{AudioDevices,Log,Strings,SpeechCapture,VoiceData}.swift Tests/main.swift -o build/test
if [[ "${1:-}" == --whisper ]]; then
  tmp=$(mktemp -d build/speech.XXXXXX)
  say -v Kyoko -o "$tmp/test.aiff" '最初の目的地は東京です。[[slnc 2500]]最後の目的地は北海道です。'
  ffmpeg -v error -i "$tmp/test.aiff" -ar 16000 -ac 1 -f f32le "$tmp/test.raw"
  build/test --whisper "$tmp/test.raw"
else
  build/test
fi
