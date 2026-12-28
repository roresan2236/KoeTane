import AppKit

@main
enum LiveEditorTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        checkFullPreview()
        let editor = DictationTextView(usingTextLayoutManager: false)
        let panel = DictationPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 60),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = editor.embedInScrollView(frame: panel.frame)
        editor.configureTranscript()
        panel.editing = true
        panel.makeFirstResponder(editor)
        var edits = 0
        editor.onManualEdit = { edits += 1 }
        editor.string = "明日は晴れです。"
        editor.setSelectedRange((editor.string as NSString).range(of: "晴れ"))
        editor.applySpeech("くも")
        editor.applySpeech("曇り")
        precondition(edits == 0 && editor.string == "明日は曇りです。")
        precondition(editor.finalDraft().inserting("雨") == "明日は雨です。")

        editor.moveLeft(nil)
        precondition(edits == 1)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.setMarkedText("ごご", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: editor.selectedRange())
        editor.applySpeech("から")
        editor.applySpeech("から先")
        precondition(editor.hasMarkedText() && !editor.string.contains("から"))
        editor.insertText("午後", replacementRange: editor.markedRange())
        precondition(editor.string == "明日午後から先は曇りです。")
        editor.deleteBackward(nil)
        precondition(edits == 2)
        editor.insertText("先", replacementRange: editor.selectedRange())
        editor.applySpeech("ずっと")
        precondition(editor.string == "明日午後から先ずっとは曇りです。")
        editor.selectAll(nil)
        precondition(editor.finalDraft().inserting("") == editor.string)
        editor.resetSpeech()

        let prefix = String(repeating: "🌿", count: 2000)
        editor.string = prefix + "本を読む"
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        editor.applySpeech("図書")
        editor.applySpeech("図書館で")
        precondition(editor.finalDraft().inserting("自宅で") == prefix + "自宅で本を読む")
        editor.resetSpeech()
        editor.string = ""
        editor.applySpeech("新しい入力")
        precondition(editor.string == "新しい入力")
        checkEditingKeys(editor)
        print("Live speech, revisions, arrows, typing, IME, empty selection and long drafts OK")
    }

    @MainActor private static func checkFullPreview() {
        let preview = DictationTextView(usingTextLayoutManager: false)
        preview.configureTranscript()
        preview.isEditable = false
        let storage = preview.textStorage!
        let prefix = String(repeating: "文章の続き🌱\n", count: 1000)
        preview.updateFullPreview("話してください…")
        preview.updateFullPreview(prefix)
        let marker = NSAttributedString.Key("testMarker")
        storage.addAttribute(marker, value: "preserved", range: NSRange(location: 0, length: 1))
        preview.updateFullPreview(prefix + "きょう")
        precondition(storage.attribute(marker, at: 0, effectiveRange: nil) as? String == "preserved")
        precondition(preview.string == prefix + "きょう")
        precondition(storage.attribute(.foregroundColor, at: storage.length - 1, effectiveRange: nil) as? NSColor == .white)
        preview.updateFullPreview(prefix + "今日")
        precondition(preview.string == prefix + "今日")
        precondition(storage.attribute(marker, at: 0, effectiveRange: nil) as? String == "preserved")
        preview.updateFullPreview(prefix + "🌱です")
        preview.updateFullPreview(prefix + "🌸")
        precondition(preview.string == prefix + "🌸")
        preview.updateFullPreview(prefix)
        precondition(preview.string == prefix)
        preview.updateFullPreview("が")
        preview.updateFullPreview("か\u{3099}くせい")
        precondition(preview.string.utf8.elementsEqual("か\u{3099}くせい".utf8))
        preview.updateFullPreview("")
        precondition(preview.string.isEmpty)
        preview.updateFullPreview("Start\n")
        preview.updateFullPreview("Start\n👩‍💻")
        preview.isEditable = true
        preview.updateFullPreview("replacement")
        precondition(preview.string == "Start\n👩‍💻")
    }

    @MainActor private static func checkEditingKeys(_ editor: DictationTextView) {
        func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: 0, windowNumber: editor.window!.windowNumber, context: nil,
                                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)!
            editor.keyDown(with: event)
        }
        func height(_ count: Int? = nil) -> CGFloat {
            editor.transcriptHeights(lineLimit: count, maxHeight: 600).visible
        }
        editor.resetSpeech()
        editor.string = "春"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        let first = height()
        press(36)
        precondition(editor.string == "春\n" && height() > first)
        let second = height()
        press(38, .control)
        precondition(editor.string == "春\n\n" && height() > second)
        let third = height()
        editor.applySpeech("夏\n秋")
        precondition(height() > third && height(3) == third && height(1) == first)
        editor.insertText(NSAttributedString(string: "冬", attributes: [.foregroundColor: NSColor.black]),
                          replacementRange: editor.selectedRange())
        editor.textStorage!.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: editor.string.utf16.count)) {
            value, _, _ in precondition(value as? NSColor == NSColor.white)
        }
        editor.resetSpeech()
        editor.string = "abcd\nefgh"
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        press(38, .option)
        precondition(editor.selectedRange().location == 7)
        editor.string = "cat and cat"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        press(2, .command)
        precondition(editor.selectedRange() == NSRange(location: 0, length: 3))
        press(2, .command)
        precondition(editor.isMultiCursor)
        editor.insertText("dog", replacementRange: editor.selectedRange())
        precondition(editor.string == "dog and dog")
        press(6, .command)
        precondition(editor.string == "cat and cat")
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        editor.applySpeech("bi")
        editor.applySpeech("bird")
        press(6, .command)
        precondition(editor.string == "cat and cat")
        press(6, [.command, .shift])
        precondition(editor.string == "bird and cat")
        print("Newlines, full text, line limits, white text, navigation, multi-cursor and undo OK")
    }
}
