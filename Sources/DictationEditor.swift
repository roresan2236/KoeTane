import AppKit

final class DictationPanel: NSPanel {
    var editing = false
    override var canBecomeKey: Bool { editing }
}

/// マイクを開いたまま、直近の認識結果が占める範囲だけを更新する。
final class DictationTextView: CodeEditorTextView, NSTextStorageDelegate {
    var startEditing: (() -> Bool)?
    var selectionReady: (() -> Void)?
    var onManualEdit: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    var confirm: (() -> Void)?
    private var speechRange: NSRange?
    private var deferredSpeech: String?
    private var applyingSpeech = false
    private var trackingSelection = false
    private var committingInput = false
    private static let transcriptFont = NSFont.systemFont(ofSize: 15)

    func configureTranscript() {
        appearance = NSAppearance(named: .darkAqua)
        textStorage?.delegate = self
        font = Self.transcriptFont
        textColor = .white
        insertionPointColor = .white
        typingAttributes[.foregroundColor] = NSColor.white
        var marked = markedTextAttributes ?? [:]
        marked[.foregroundColor] = NSColor.white
        markedTextAttributes = marked
        selectedTextAttributes = [.foregroundColor: NSColor.white, .backgroundColor: NSColor.systemBlue]
    }

    // 空行やペーストで AppKit が補う既定の色も、変更された範囲だけ統一する。
    func textStorage(_ storage: NSTextStorage, willProcessEditing actions: NSTextStorageEditActions,
                     range: NSRange, changeInLength delta: Int) {
        guard actions.contains(.editedCharacters), range.length > 0 else { return }
        storage.addAttributes([.foregroundColor: NSColor.white, .font: Self.transcriptFont], range: range)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { isEditable }

    /// 途中結果の末尾が訂正されたときも、共通部分の装飾とレイアウトを保つ。
    func updateFullPreview(_ value: String) {
        guard !isEditable else { return }
        guard let storage = textStorage, storage.length > 0, !value.isEmpty else {
            string = value
            return
        }
        let next = value as NSString
        let previous = string
        let existing = NSRange(location: 0, length: storage.length)
        // 追記だけなら、長い共通部分の文字列を作らずに済む。
        if next.length > storage.length,
           next.compare(previous, options: .literal, range: existing) == .orderedSame {
            storage.replaceCharacters(in: NSRange(location: storage.length, length: 0),
                                      with: next.substring(from: storage.length))
            return
        }
        // 濁点の結合などで見た目が同じでも、UTF-16 の並びが違う部分は差し替える。
        var start = next.commonPrefix(with: previous, options: .literal).utf16.count
        // 絵文字の上位サロゲートだけが一致した場合は、ペアの先頭から置き換える。
        if start > 0, UTF16.isLeadSurrogate(next.character(at: start - 1)) { start -= 1 }
        guard start < storage.length || start < next.length else { return }
        let changed = NSRange(location: start, length: storage.length - start)
        storage.replaceCharacters(in: changed, with: next.substring(from: start))
    }

    func transcriptHeights(lineLimit: Int?, maxHeight: CGFloat) -> (document: CGFloat, visible: CGFloat) {
        guard let layout = layoutManager, let container = textContainer else { return (0, 0) }
        layout.ensureLayout(for: container)
        // 末尾で改行した直後は、カーソルのある空行にグリフがない。
        let extra = layout.extraLineFragmentRect
        let single = layout.defaultLineHeight(for: Self.transcriptFont)
        let document = ceil(max(single, layout.usedRect(for: container).maxY, extra.maxY))
        var start: CGFloat = 0
        if let lineLimit {
            var end = layout.numberOfGlyphs
            var remaining = lineLimit
            if extra.height > 0 {
                start = extra.minY
                remaining -= 1
            }
            while remaining > 0, end > 0 {
                var range = NSRange()
                start = layout.lineFragmentRect(forGlyphAt: end - 1, effectiveRange: &range).minY
                end = range.location
                remaining -= 1
            }
        }
        return (document, min(maxHeight, ceil(document - start)))
    }

    override func mouseDown(with event: NSEvent) {
        let firstClick = !isEditable
        guard !firstClick || startEditing?() == true else { return }
        trackingSelection = true
        super.mouseDown(with: event)
        if firstClick { selectionReady?() }
        trackingSelection = false
        flushDeferredSpeech()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard let speechRange, selectedRange() != NSRange(location: NSMaxRange(speechRange), length: 0) else { return }
        commitSpeech()
    }

    override func didChangeText() {
        super.didChangeText()
        commitSpeech()
        onLayoutChange?()
    }

    private func commitSpeech() {
        guard !applyingSpeech, speechRange != nil else { return }
        speechRange = nil
        spokenEdit = nil
        onManualEdit?()
    }

    override func insertText(_ value: Any, replacementRange: NSRange) {
        committingInput = true
        super.insertText(value, replacementRange: replacementRange)
        committingInput = false
        flushDeferredSpeech()
    }

    override func unmarkText() {
        super.unmarkText()
        flushDeferredSpeech()
    }

    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
        onLayoutChange?()
    }

    private func flushDeferredSpeech() {
        guard !hasMarkedText(), !trackingSelection, !committingInput, let speech = deferredSpeech else { return }
        deferredSpeech = nil
        applySpeech(speech)
    }

    func applySpeech(_ speech: String) {
        guard isEditable, !speech.isEmpty else { return }
        guard !trackingSelection, !hasMarkedText(), !committingInput else {
            // 認識の途中結果は累積なので、変換中は最新のものだけを保持する。
            deferredSpeech = speech
            return
        }
        applyingSpeech = true
        defer { applyingSpeech = false }
        collapseToPrimaryCursor()
        let range = speechRange ?? selectedRange()
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        if speechRange == nil {
            breakUndoCoalescing()
            let original = (string as NSString).substring(with: range)
            let edit = SpokenEdit(range: range, replacement: original)
            spokenEdit = edit
            registerUndo(for: edit)
        }
        storage.replaceCharacters(in: range, with: speech)
        let newRange = NSRange(location: range.location, length: speech.utf16.count)
        let caret = NSRange(location: NSMaxRange(newRange), length: 0)
        speechRange = newRange
        spokenEdit?.range = newRange
        setSelectedRange(caret)
        onLayoutChange?()
        scrollRangeToVisible(caret)
    }

    // 途中結果は何度更新されても、ひとまとまりの発話として取り消す。
    private final class SpokenEdit {
        var range: NSRange
        let replacement: String
        init(range: NSRange, replacement: String) {
            self.range = range
            self.replacement = replacement
        }
    }
    private var spokenEdit: SpokenEdit?

    private func registerUndo(for edit: SpokenEdit) {
        undoManager?.registerUndo(withTarget: self) { editor in
            guard let storage = editor.textStorage, NSMaxRange(edit.range) <= storage.length else { return }
            editor.commitSpeech()
            let old = (editor.string as NSString).substring(with: edit.range)
            let restored = NSRange(location: edit.range.location, length: edit.replacement.utf16.count)
            editor.registerUndo(for: SpokenEdit(range: restored, replacement: old))
            storage.replaceCharacters(in: edit.range, with: edit.replacement)
            editor.setSelectedRange(restored)
            editor.didChangeText()
            editor.scrollRangeToVisible(restored)
        }
    }

    func finalDraft() -> DictationDraft {
        if hasMarkedText() { unmarkText() }
        flushDeferredSpeech()
        return DictationDraft(text: string, selection: speechRange ?? selectedRange())
    }

    func resetSpeech() {
        speechRange = nil
        spokenEdit = nil
        deferredSpeech = nil
        resetCursors()
        undoManager?.removeAllActions()
    }

    override func keyDown(with event: NSEvent) {
        if !handleEditingKey(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleEditingKey(event) || super.performKeyEquivalent(with: event)
    }

    private func handleEditingKey(_ event: NSEvent) -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.keyCode, flags) {
        case (36, []), (76, []), (38, .control): doCommand(by: #selector(insertNewline(_:)))
        case (36, .command), (76, .command): confirm?()
        case (2, .command): selectNextOccurrence()
        case (6, .command): undoManager?.undo()
        case (6, [.command, .shift]): undoManager?.redo()
        case (38, .option): doCommand(by: #selector(moveDown(_:)))
        default: return false
        }
        return true
    }
}
