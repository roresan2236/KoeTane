#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
swiftc -D KOETANE_API_TESTS Sources/{AICorrection,ChatGPTLogin,CorrectionAPI,Strings}.swift Tests/CorrectionAPITests.swift -o build/test-ai
build/test-ai
swiftc -D KOETANE_STORE_TESTS Sources/{AudioDevices,Design,DictionaryPrompt,DictationDraft,DictationOutput,InputPermission,KeySender,Log,RecordingBar,RecordingSpeaker,Strings,SpeechCapture,VoiceData}.swift Tests/{main,DictationDraftTests,RecordingSpeakerTests,VoiceStoreTests}.swift -o build/test
build/test
swiftc Sources/{CodeEditorTextView,DictationDraft,DictationEditor}.swift Tests/LiveEditorTests.swift -o build/test-editor
build/test-editor
swiftc -D KOETANE_UPDATE_TESTS Sources/AppUpdates.swift Tests/UpdateTests.swift -o build/test-updates
build/test-updates
swiftc Sources/{AudioDevices,Strings}.swift Tests/MicrophonePreparationTests.swift -o build/test-microphones
build/test-microphones
