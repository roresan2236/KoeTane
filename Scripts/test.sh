#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
swiftc Sources/{AudioDevices,Design,DictionaryPrompt,DictationOutput,InputPermission,KeySender,Log,RecordingBar,RecordingSpeaker,Strings,SpeechCapture,VoiceData}.swift Tests/{main,RecordingSpeakerTests}.swift -o build/test
if [[ "${1:-}" == --whisper ]]; then
  tmp=$(mktemp -d build/speech.XXXXXX)
  say -v Kyoko -o "$tmp/test.aiff" '最初の目的地は東京です。[[slnc 2500]]最後の目的地は北海道です。'
  afconvert -f caff -d LEF32@48000 -c 1 "$tmp/test.aiff" "$tmp/test.caf"
  build/test --whisper "$tmp/test.caf"
else
  build/test
fi
