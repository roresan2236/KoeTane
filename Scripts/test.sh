#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
swiftc -D KOETANE_API_TESTS Sources/{AICorrection,ChatGPTLogin,CorrectionAPI,Strings}.swift Tests/CorrectionAPITests.swift -o build/test-ai
build/test-ai
swiftc Sources/{AudioDevices,Design,DictionaryPrompt,DictationDraft,DictationOutput,InputPermission,KeySender,Log,RecordingBar,RecordingSpeaker,Strings,SpeechCapture,VoiceData}.swift Tests/{main,DictationDraftTests,RecordingSpeakerTests}.swift -o build/test
build/test
