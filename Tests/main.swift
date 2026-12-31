import AppKit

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

func checkCancellationShortcut() throws {
    var settings = VoiceSettings()
    precondition(settings.cancelShortcut.title == "⌘Esc" && settings.shortcutError == nil)
    settings.cancelShortcut = settings.historyShortcut
    precondition(settings.shortcutError != nil)
    settings.cancelShortcut = settings.recordingShortcut
    precondition(settings.shortcutError != nil)
    settings.cancelShortcut = VoiceShortcut(keyCode: 53, modifiers: 0)
    precondition(settings.shortcutError != nil)
    settings.cancelShortcut = VoiceShortcut(keyCode: .max, modifiers: NSEvent.ModifierFlags.control.rawValue, doubleTap: true)
    precondition(settings.shortcutError == nil)
    let data = try JSONEncoder().encode(settings)
    let saved = try JSONDecoder().decode(VoiceSettings.self, from: data)
    precondition(saved.cancelShortcut == settings.cancelShortcut)
    var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    legacy.removeValue(forKey: "savedCancelShortcut")
    func decodeLegacy() throws -> VoiceSettings {
        try JSONDecoder().decode(VoiceSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
    }
    let migrated = try decodeLegacy()
    precondition(migrated.cancelShortcut == .cancel)
    legacy["recordingShortcut"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(VoiceShortcut.cancel))
    let occupied = try decodeLegacy()
    precondition(occupied.recordingShortcut == .cancel && occupied.cancelShortcut != .cancel && occupied.shortcutError == nil)
    print("Recording cancellation shortcut OK")
}

func checkBarLayout() {
    let all = RecordingBarItem.allCases
    for mask in 0..<(1 << all.count) {
        let items = Set(all.indices.filter { mask & (1 << $0) != 0 }.map { all[$0] })
        var settings = VoiceSettings()
        settings.barItems = items
        precondition(settings.barItems == items)
        for mode in VoicePreviewMode.allCases {
            for width: CGFloat in [320, 1024] {
                for connected in [false, true] {
                    let layout = RecordingBarLayout(items: items, mode: mode, availableWidth: width, hasAI: connected)
                    precondition(layout.inlineText == (items.isEmpty && mode == .single))
                    precondition(Set(layout.frames.keys) == items && layout.width <= width)
                    precondition((layout.aiFrame != nil) == (connected && !items.isEmpty))
                    let frames = (Array(layout.frames.values) + [layout.aiFrame].compactMap { $0 }).sorted { $0.minX < $1.minX }
                    for (a, b) in zip(frames, frames.dropFirst()) { precondition(a.maxX < b.minX) }
                    if let picker = layout.aiFrame {
                        precondition(picker.minX >= 0 && picker.maxX <= layout.width)
                        precondition(picker.midY == 22 && picker.height == 28)
                    }
                    if let cancel = layout.frames[.cancel] {
                        precondition(frames.first == cancel && cancel.height == 28)
                    }
                    for (item, rect) in layout.frames {
                        precondition(rect.minX >= 0 && rect.maxX <= layout.width && rect.midY == 22)
                        if item != .elapsed && item != .wave { precondition(rect.height == 28) }
                    }
                }
            }
        }
    }
    print("Recording bar layout OK")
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

func checkRecognitionModels() {
    var settings = VoiceSettings()
    precondition(settings.liveModel == VoiceModel.defaultJapanese)
    precondition(VoiceModel.initialModels.first == settings.liveModel)
    precondition(Set(VoiceModel.initialModels).count == VoiceModel.initialModels.count)
    settings.selectLiveModel(.appleJapanese)
    precondition(settings.liveModel == .appleJapanese)
    for model in VoiceModel.allCases {
        settings.model = model.rawValue
        precondition(settings.liveModel == model)
        precondition(VoiceModel.historyTitle(model.rawValue) == model.title)
    }
    print("On-device recognition models OK")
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
    precondition(AppTheme.allCases.filter { $0.palette.light }.count == 10)
    precondition(AppTheme.allCases.filter { !$0.palette.light }.count == 12)
    precondition(Set(AppTheme.allCases.map { $0.palette.title }).count == 22)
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

checkDictationDraft()
try checkModifierGestures()
try checkCancellationShortcut()
checkBarLayout()
try checkRecordingSpeaker()
checkHistoryAndPreferences()
checkOutput()
checkRecognitionModels()

let rules = ReplacementRules([
    VoiceReplacement(original: "本", replacement: "冊子"),
    VoiceReplacement(original: "本棚", replacement: "本"),
    VoiceReplacement(original: "本", replacement: "重複"),
    VoiceReplacement(original: "a+b", replacement: "$1")
])
precondition(rules.apply(to: "📚 本棚の本 a+b") == "📚 本の冊子 $1")
precondition(ReplacementRules([]).apply(to: "そのまま") == "そのまま")

func checkPartialResults() {
    var words = VoiceTranscript()
    words.update("明日、図書館から借りた本を返す", start: 0.2, end: 5)
    words.update("図書館から借りた本を返す予定です。", start: 0.95, end: 6)
    precondition(words.text == "明日、図書館から借りた本を返す予定です。")
    precondition(!words.update("図書館から借りた本を返す予定です。", start: 0.95, end: 6))
    words.update("明日、図書館から借りた本を返します。", start: 0.2, end: 6)
    precondition(words.text == "明日、図書館から借りた本を返します。")
    words.update("一個のリンゴ", start: 7, end: 8)
    words.update("二個のリンゴ", start: 7, end: 8.1)
    precondition(words.text == "明日、図書館から借りた本を返します。\n二個のリンゴ")
    words = VoiceTranscript()
    words.update("朝です。これから図書館に行きます", start: 0, end: 0)
    words.update("これから図書館に行きます", start: 0, end: 0)
    precondition(words.text == "朝です。これから図書館に行きます")
    words.commit()
    words.update("出発です。", start: 0, end: 0)
    words.update("次", start: 0, end: 0)
    precondition(words.text.hasSuffix("出発です。\n次"))
    words = VoiceTranscript()
    words.update("夏は海へ行きます", start: 0, end: 2)
    words.update("海へ行きますよ", start: 0, end: 2.2)
    precondition(words.text == "夏は海へ行きますよ")
    words.update("夏は海へ行きますよ。", start: 0, end: 2.4)
    precondition(words.text == "夏は海へ行きますよ。")
    print("Rolling transcripts, untimed restarts, duplicate callbacks and revisions OK")
}
checkPartialResults()

var words = VoiceTranscript()
words.update("最初の文章です。", start: 0, end: 0)
words.update("次の", start: 0, end: 0)
words.update("次の文章です。", start: 0, end: 0)
words.commit()
words.update("最後です。", start: 0, end: 0)
precondition(words.text == "最初の文章です。\n次の文章です。\n最後です。")
// 入力機器と認識区間の切り替えが近接しても、空区間や二重確定で語句を落とさない。
words.commit()
words.commit()
words.update("次のマイクです", start: 0, end: 1)
words.update("次のマイクです。", start: 0, end: 1.1)
precondition(words.text == "最初の文章です。\n次の文章です。\n最後です。\n次のマイクです。")
let settings = try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(VoiceSettings()))
precondition(settings.transcriptMode == .full && settings.transcriptMode.lineLimit == nil)
var gainSettings = settings
precondition(gainSettings.microphoneGain(for: .appleJapanese) == .off)
gainSettings.setMicrophoneGain(.plus40, for: .appleJapanese)
let savedGain = try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(gainSettings))
precondition(savedGain.microphoneGain(for: .appleJapanese) == .plus40)
precondition(savedGain.microphoneGain(for: .appleEnglish) == .off)
var older = settings
older.previewMode = nil
precondition(older.transcriptMode == .full)
for choice in VoicePreviewMode.allCases {
    older.previewMode = choice
    let result = try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(older))
    precondition(result.transcriptMode == choice)
}
precondition(!settings.autoPaste && settings.copyToClipboard != false && settings.model == VoiceModel.defaultJapanese.rawValue)
print("Transcript and settings OK")
#if KOETANE_STORE_TESTS
try checkVoiceStore()
#endif
