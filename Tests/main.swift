import AppKit
import AVFoundation

func checkModifierGestures() throws {
    let legacy = Data(#"{"keyCode":65535,"modifiers":1048576}"#.utf8)
    let command = try JSONDecoder().decode(VoiceShortcut.self, from: legacy)
    precondition(command.isSingleCommand)
    var gesture = VoiceShortcut.Gesture()
    func tap(_ flags: NSEvent.ModifierFlags, at time: TimeInterval) -> VoiceShortcut {
        precondition(gesture.update(flags, at: time) == nil)
        return gesture.update([], at: time + 0.04)!
    }
    let keys: [NSEvent.ModifierFlags] = [.command, .option, .control, .shift, [.command, .option]]
    for flags in keys {
        let first = tap(flags, at: 0)
        let second = tap(flags, at: 0.2)
        precondition(first.doubleTap == nil && second.doubleTap == true)
        precondition(first.conflicts(with: second) && !second.isSingleCommand)
        let encoded = try JSONEncoder().encode(second)
        let decoded = try JSONDecoder().decode(VoiceShortcut.self, from: encoded)
        precondition(decoded == second && decoded.title.hasSuffix("× 2"))
        precondition(tap(flags, at: 0.3).doubleTap == nil)
        precondition(tap(flags, at: 1).doubleTap == nil)
        gesture.interrupt()
        precondition(tap(flags, at: 1.1).doubleTap == nil)
        _ = gesture.update(flags, at: 1.2)
        gesture.interrupt()
        precondition(gesture.update([], at: 1.3) == nil)
    }
    _ = gesture.update(.option, at: 2)
    _ = gesture.update([.option, .command], at: 2.05)
    _ = gesture.update(.command, at: 2.1)
    precondition(gesture.update([], at: 2.15)?.flags == [.option, .command])
    precondition(tap(.command, at: 2.2) == command)
}

func checkOutput() {
    let text = String(repeating: "声を、作品のタネに。🌱🎧", count: 12)
    let chunks = KeySender.chunks(text)
    precondition(chunks.allSatisfy { $0.count <= 20 })
    precondition(chunks.map { String(decoding: $0, as: UTF16.self) }.joined() == text)
    for (copy, paste, expected): (Bool?, Bool, [String]) in [
        (nil, true, ["copy", "paste"]), (true, true, ["copy", "paste"]),
        (nil, false, ["copy"]), (true, false, ["copy"]), (false, true, ["insert"]), (false, false, [])
    ] {
        var settings = VoiceSettings()
        settings.autoPaste = paste
        settings.copyToClipboard = copy
        var actions: [String] = []
        let ok = DictationOutput(settings: settings).deliver(text,
            copy: { actions.append("copy"); return $0 == text },
            paste: { actions.append("paste"); return true },
            insert: { actions.append("insert"); return $0 == text })
        precondition(ok && actions == expected)
    }
    print("Clipboard, direct insertion and paste options OK")
}

func checkCorrection() {
    for apple in VoiceModel.allCases where !apple.usesWhisper {
        var settings = VoiceSettings()
        settings.model = apple.rawValue
        settings.setCorrection(true, for: apple)
        let whisper = VoiceModel(rawValue: settings.model)!
        let expected: VoiceModel = apple == .appleJapanese ? .whisperJapanese :
            (apple == .appleEnglish ? .whisperEnglish : .whisperAuto)
        precondition(whisper == expected)
        settings.setCorrection(true, for: whisper)
        precondition(settings.model == whisper.rawValue)
        settings.setCorrection(false, for: whisper)
        precondition(settings.model == apple.rawValue)
    }
    print("Whisper correction and language selection OK")
}

func checkHistoryAndPreferences() {
    let records = (0..<4).map { i in
        VoiceRecord(date: Date(timeIntervalSinceReferenceDate: Double(i)), text: "sample-\(i)", model: "test", source: "test", duration: 1)
    }
    let kept = VoiceStore.limitedHistory(records, limit: 2)
    precondition(kept.transcriptText == "sample-3\n\nsample-2")
    precondition(VoiceStore.limitedHistory(records, limit: nil).count == 4)
    precondition(VoiceStore.limitedHistory(records, limit: 0).count == 4)
    precondition(VoiceSettings().historyLimit == nil)
    precondition(AppTheme.allCases.filter { $0.palette.light }.count == 3)
    precondition(AppTheme.allCases.filter { !$0.palette.light }.count == 5)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for language in ["ja", "en"] {
        UserDefaults.standard.setVolatileDomain(["uiLanguage": language], forName: UserDefaults.argumentDomain)
        precondition(DictionaryPrompt.copy(to: board))
        let text = board.string(forType: .string)!
        precondition(text.contains("VoiceHistory.json") && text.contains("VoiceDictionary.json"))
        precondition(text.contains("original") && text.contains("replacement") && !text.contains("/Users/"))
    }
    print("History, themes and private dictionary prompt OK")
}

try checkModifierGestures()
try checkRecordingSpeaker()
checkHistoryAndPreferences()
checkOutput()
checkCorrection()

var words = VoiceTranscript()
words.update("最初の文章です。", start: 0, end: 0)
words.update("次の", start: 0, end: 0)
words.update("次の文章です。", start: 0, end: 0)
words.commit()
words.update("最後です。", start: 0, end: 0)
precondition(words.text == "最初の文章です。\n次の文章です。\n最後です。")
for rate in [44100, 48000, 16000] {
    let part = VoiceAudioPart(samples: Data(count: rate * 4), sampleRate: Double(rate))
    guard let output = part.resampled() else { fatalError("Conversion failed") }
    precondition(abs(output.count / 4 - 16000) < 64)
}
let settings = try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(VoiceSettings()))
precondition(!settings.autoPaste && settings.copyToClipboard != false && settings.model == "apple-ja")
print("Transcript and settings OK")

guard CommandLine.arguments.contains("--whisper") else { exit(0) }
guard WhisperTranscriber.isInstalled else { fatalError("Whisper のセットアップが必要です") }
let blank = VoiceAudioPart(samples: Data(count: 16000 * 4 * 3), sampleRate: 16000)
let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments.last!))
let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
try file.read(into: buffer)
let data = Data(bytes: buffer.floatChannelData![0], count: Int(buffer.frameLength) * 4)
let speech = VoiceAudioPart(samples: data, sampleRate: file.processingFormat.sampleRate)
WhisperTranscriber.transcribe([blank], model: .whisperJapanese) { result in
    precondition(result == "")
    WhisperTranscriber.transcribe([speech], model: .whisperJapanese) { text in
        print(text ?? "No result")
        guard let text, text.contains("東京"), text.contains("北海道") else { exit(1) }
        print("Whisper OK")
        exit(0)
    }
}
RunLoop.main.run()
