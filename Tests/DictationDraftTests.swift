import Foundation

func checkDictationDraft() {
    let text = "📚 月曜日に\n本を返す。"
    let selection = (text as NSString).range(of: "月曜日")
    let replacement = DictationDraft(text: text, selection: selection)
    precondition(replacement.inserting("火") == "📚 火に\n本を返す。")
    precondition(replacement.inserting("火曜日") == "📚 火曜日に\n本を返す。")
    precondition(replacement.inserting(" \n") == text)
    let caret = DictationDraft(text: text, selection: NSRange(location: selection.location, length: 0))
    precondition(caret.inserting("来週の") == "📚 来週の" + text.dropFirst(2))
    let prefix = String(repeating: "前の区間の文章。", count: 150)
    let previous = DictationDraft.fromPreview(text, selection: selection, fullText: prefix + text)
    precondition(previous.inserting("金曜日") == prefix + "📚 金曜日に\n本を返す。")
    let edited = DictationDraft(text: replacement.inserting("金曜日"), selection: NSRange(location: 0, length: 2))
    precondition(edited.inserting("🚲") == "🚲 金曜日に\n本を返す。")
    let invalid = DictationDraft(text: text, selection: NSRange(location: 1, length: 0))
    precondition(invalid.inserting("追記") == text + "追記")
    let long = prefix + text + prefix
    let cursor = prefix.utf16.count + selection.location
    let view = TranscriptPreview(long, insertion: cursor)
    precondition(view.text.count <= 512 && view.text.contains(text))
    let range = (view.text as NSString).range(of: "月曜日")
    let middle = DictationDraft.fromPreview(view.text, selection: range, fullText: long, start: view.offset)
    precondition(middle.inserting("火曜日") == prefix + "📚 火曜日に\n本を返す。" + prefix)
    precondition(TranscriptPreview(long, insertion: 0).text == long.prefix(128))
    precondition(TranscriptPreview(long, insertion: long.utf16.count).text == long.suffix(512))
    var old = VoiceSettings()
    old.model = "whisper-en"
    precondition(old.liveModel == .appleEnglish)
    old.model = "whisper-auto"
    old.lastAppleModel = VoiceModel.appleFrench.rawValue
    precondition(old.liveModel == .appleFrench)
    print("Cursor insertion, replacement, silent retakes and long drafts OK")
}
