import AppKit

/// VS Code に近い編集操作を持つテキスト欄。入力欄を持つ機能はこれを使う。
///
/// NSTextView は長さ0のカーソルを2つ以上持てないので、複数カーソルの間は cursors に全カーソルを持ち、
/// NSTextView 自身の選択には主カーソル（最後に足したもの）だけを入れて、残りは自分で描く。
class CodeEditorTextView: NSTextView {
    struct Cursor {
        var anchor: Int
        var head: Int

        init(anchor: Int, head: Int) {
            self.anchor = anchor
            self.head = head
        }

        init(caret: Int) {
            self.init(anchor: caret, head: caret)
        }

        init(range: NSRange) {
            self.init(anchor: range.location, head: NSMaxRange(range))
        }

        var range: NSRange {
            NSRange(location: min(anchor, head), length: abs(head - anchor))
        }
    }

    /// 複数カーソルの間だけ中身を持つ。1つ以下のときは空で、NSTextView の選択がそのまま使われる。
    private(set) var cursors: [Cursor] = []
    private var primary = 0
    private var isSyncingSelection = false
    private var isApplyingEdits = false
    /// 日本語の変換を始めたときのカーソル。変換を確定したら、主カーソル以外にも同じ文字を入れる。
    private var compositionSnapshot: (cursors: [Cursor], primary: Int)?

    var isMultiCursor: Bool { cursors.count > 1 }
    private var text: NSString { string as NSString }

    /// スクロールできる入れ物に入れて、その入れ物を返す。
    /// 複数カーソルの位置を計算するため、`init(usingTextLayoutManager: false)`（TextKit 1）で作ったものに使う。
    func embedInScrollView(frame: NSRect) -> NSScrollView {
        let scrollView = NSScrollView(frame: frame)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true

        let contentSize = scrollView.contentSize
        self.frame = NSRect(origin: .zero, size: contentSize)
        minSize = NSSize(width: 0, height: contentSize.height)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        isRichText = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false

        scrollView.documentView = self
        return scrollView
    }

    func resetCursors() {
        cursors = []
        compositionSnapshot = nil
        needsDisplay = true
    }

    /// 複数カーソルを主カーソル1つに戻す。戻したら true。
    @discardableResult
    func collapseToPrimaryCursor() -> Bool {
        guard isMultiCursor else { return false }
        let range = cursors[primary].range
        cursors = []
        setSelectedRange(range)
        needsDisplay = true
        return true
    }

    // MARK: - ショートカット

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() && handleShortcut(event) { return }
        super.keyDown(with: event)
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let up: UInt16 = 126, down: UInt16 = 125, keyD: UInt16 = 2, keyL: UInt16 = 37, keyK: UInt16 = 40
        switch (event.keyCode, flags) {
        case (keyD, [.command]): selectNextOccurrence()
        case (keyL, [.command, .shift]): selectAllOccurrences()
        case (keyL, [.command]): selectLines()
        case (keyK, [.command, .shift]): deleteLines()
        case (up, [.option]): moveLines(up: true)
        case (down, [.option]): moveLines(up: false)
        case (up, [.option, .shift]): duplicateLines(up: true)
        case (down, [.option, .shift]): duplicateLines(up: false)
        case (up, [.command, .option]): addCursor(above: true)
        case (down, [.command, .option]): addCursor(above: false)
        default: return false
        }
        return true
    }

    // MARK: - 複数カーソルを作る

    /// Cmd+D：カーソルの単語を選ぶ。選んでいれば、次に同じ文字列がある所にもカーソルを足す。
    func selectNextOccurrence() {
        if !isMultiCursor {
            let range = selectedRange()
            if range.length == 0 {
                selectWord(at: range.location)
                return
            }
            cursors = [Cursor(range: range)]
            primary = 0
        }
        let current = cursors[primary].range
        if current.length == 0 {
            let word = wordRange(at: current.location)
            guard word.length > 0 else { return }
            cursors[primary] = Cursor(range: word)
            normalizeAndSync()
            return
        }
        let needle = text.substring(with: current)
        guard let found = nextOccurrence(of: needle, after: current) else {
            normalizeAndSync()
            return
        }
        cursors.append(Cursor(range: found))
        primary = cursors.count - 1
        normalizeAndSync()
    }

    /// Cmd+Shift+L：選んでいる文字列（無ければカーソルの単語）がある所すべてにカーソルを置く。
    func selectAllOccurrences() {
        var current = isMultiCursor ? cursors[primary].range : selectedRange()
        if current.length == 0 { current = wordRange(at: current.location) }
        guard current.length > 0 else { return }
        let needle = text.substring(with: current)
        var found: [Cursor] = []
        var searchRange = NSRange(location: 0, length: text.length)
        while true {
            let match = text.range(of: needle, options: [], range: searchRange)
            if match.location == NSNotFound { break }
            found.append(Cursor(range: match))
            let next = NSMaxRange(match)
            searchRange = NSRange(location: next, length: text.length - next)
        }
        cursors = found
        primary = found.firstIndex { $0.range == current } ?? 0
        normalizeAndSync()
    }

    /// Cmd+Option+↑↓：いちばん上（下）のカーソルの1行上（下）にカーソルを足す。
    func addCursor(above: Bool) {
        let base = isMultiCursor ? cursors : [Cursor(range: selectedRange())]
        guard let edge = above ? base.min(by: { $0.head < $1.head }) : base.max(by: { $0.head < $1.head }) else { return }
        let bounds = lineBounds(at: edge.head)
        if above && bounds.start == 0 { return }
        if !above && bounds.end == bounds.contentsEnd { return }
        let head = above ? indexAbove(edge.head) : indexBelow(edge.head)
        cursors = base + [Cursor(caret: head)]
        primary = cursors.count - 1
        normalizeAndSync()
    }

    /// Option+クリック：クリックした所にカーソルを足す。Option+ドラッグは NSTextView の矩形選択のまま。
    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard flags == [.option], event.clickCount == 1 else {
            super.mouseDown(with: event)
            return
        }
        let before = isMultiCursor ? cursors : [Cursor(range: selectedRange())]
        super.mouseDown(with: event)
        let clicked = selectedRange()
        guard selectedRanges.count == 1, clicked.length == 0 else { return }
        cursors = before + [Cursor(caret: clicked.location)]
        primary = cursors.count - 1
        normalizeAndSync()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !isSyncingSelection else { return }
        if !stillSelecting && ranges.count > 1 {
            // 矩形選択や検索バーの「すべてを選択」で選んだ範囲を、複数カーソルとして扱う
            cursors = ranges.map { Cursor(range: $0.rangeValue) }
            primary = cursors.count - 1
            normalizeAndSync()
        } else if !cursors.isEmpty {
            cursors = []
            needsDisplay = true
        }
    }

    // MARK: - 複数カーソルでの編集

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let inserted = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        if let snapshot = compositionSnapshot {
            super.insertText(string, replacementRange: replacementRange)
            compositionSnapshot = nil
            applyComposition(inserted, snapshot: snapshot)
            return
        }
        guard isMultiCursor else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        replaceAtAllCursors(with: inserted)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        if marked.isEmpty {
            compositionSnapshot = nil
        } else if isMultiCursor && !hasMarkedText() {
            compositionSnapshot = (cursors, primary)
        }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func doCommand(by selector: Selector) {
        guard isMultiCursor else {
            super.doCommand(by: selector)
            return
        }
        if !handleMultiCursorCommand(selector) {
            collapseToPrimaryCursor()
            super.doCommand(by: selector)
        }
    }

    private func handleMultiCursorCommand(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(moveLeft(_:)): moveCursors(modify: false, collapseTo: { $0.location }) { self.previousIndex($0) }
        case #selector(moveRight(_:)): moveCursors(modify: false, collapseTo: { NSMaxRange($0) }) { self.nextIndex($0) }
        case #selector(moveUp(_:)): moveCursors(modify: false) { self.indexAbove($0) }
        case #selector(moveDown(_:)): moveCursors(modify: false) { self.indexBelow($0) }
        case #selector(moveLeftAndModifySelection(_:)): moveCursors(modify: true) { self.previousIndex($0) }
        case #selector(moveRightAndModifySelection(_:)): moveCursors(modify: true) { self.nextIndex($0) }
        case #selector(moveUpAndModifySelection(_:)): moveCursors(modify: true) { self.indexAbove($0) }
        case #selector(moveDownAndModifySelection(_:)): moveCursors(modify: true) { self.indexBelow($0) }
        case #selector(moveToLeftEndOfLine(_:)), #selector(moveToBeginningOfParagraph(_:)):
            moveCursors(modify: false) { self.lineBounds(at: $0).start }
        case #selector(moveToRightEndOfLine(_:)), #selector(moveToEndOfParagraph(_:)):
            moveCursors(modify: false) { self.lineBounds(at: $0).contentsEnd }
        case #selector(moveToLeftEndOfLineAndModifySelection(_:)), #selector(moveToBeginningOfParagraphAndModifySelection(_:)):
            moveCursors(modify: true) { self.lineBounds(at: $0).start }
        case #selector(moveToRightEndOfLineAndModifySelection(_:)), #selector(moveToEndOfParagraphAndModifySelection(_:)):
            moveCursors(modify: true) { self.lineBounds(at: $0).contentsEnd }
        case #selector(insertNewline(_:)): replaceAtAllCursors(with: "\n")
        case #selector(insertTab(_:)): replaceAtAllCursors(with: "\t")
        case #selector(deleteBackward(_:)):
            deleteAtAllCursors { NSRange(location: self.previousIndex($0), length: $0 - self.previousIndex($0)) }
        case #selector(deleteForward(_:)):
            deleteAtAllCursors { NSRange(location: $0, length: self.nextIndex($0) - $0) }
        case #selector(cancelOperation(_:)): collapseToPrimaryCursor()
        default: return false
        }
        return true
    }

    override func paste(_ sender: Any?) {
        guard isMultiCursor, let pasted = NSPasteboard.general.string(forType: .string) else {
            super.paste(sender)
            return
        }
        replaceAtAllCursors(with: pasted)
    }

    override func copy(_ sender: Any?) {
        guard isMultiCursor else {
            super.copy(sender)
            return
        }
        let joined = cursors.map { text.substring(with: $0.range) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(joined, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard isMultiCursor else {
            super.cut(sender)
            return
        }
        copy(sender)
        deleteAtAllCursors { NSRange(location: $0, length: 0) }
    }

    override func didChangeText() {
        super.didChangeText()
        // 取り消しなど、複数カーソルの編集以外で中身が変わったら、カーソルの位置が当てにならないので1つに戻す
        if !isApplyingEdits && compositionSnapshot == nil && !cursors.isEmpty {
            cursors = []
            needsDisplay = true
        }
    }

    private func replaceAtAllCursors(with inserted: String) {
        let carets = applyEdits(cursors.map { ($0.range, inserted) })
        cursors = carets.map { Cursor(caret: $0) }
        normalizeAndSync()
    }

    /// 選んでいるカーソルはその範囲を、選んでいないカーソルは rangeForCaret の範囲を消す。
    private func deleteAtAllCursors(_ rangeForCaret: (Int) -> NSRange) {
        let ranges = cursors.map { $0.range.length > 0 ? $0.range : rangeForCaret($0.head) }
        let merged = mergeOverlapping(ranges)
        let carets = applyEdits(merged.map { ($0, "") })
        cursors = carets.map { Cursor(caret: $0) }
        primary = min(primary, cursors.count - 1)
        normalizeAndSync()
    }

    private func applyComposition(_ inserted: String, snapshot: (cursors: [Cursor], primary: Int)) {
        let composed = snapshot.cursors[snapshot.primary].range
        let delta = inserted.utf16.count - composed.length
        let primaryCaret = composed.location + inserted.utf16.count
        var edits: [(NSRange, String)] = []
        for (index, cursor) in snapshot.cursors.enumerated() {
            if index == snapshot.primary {
                // 確定済みの主カーソルは動かさず、位置だけ追う
                edits.append((NSRange(location: primaryCaret, length: 0), ""))
                continue
            }
            var range = cursor.range
            if range.location >= NSMaxRange(composed) { range.location += delta }
            edits.append((range, inserted))
        }
        let carets = applyEdits(edits)
        cursors = carets.map { Cursor(caret: $0) }
        primary = snapshot.primary
        normalizeAndSync()
    }

    /// 後ろから順に置き換え、置き換えた後のカーソルの位置を edits と同じ順で返す。
    private func applyEdits(_ edits: [(NSRange, String)]) -> [Int] {
        breakUndoCoalescing()
        isApplyingEdits = true
        undoManager?.beginUndoGrouping()
        for index in edits.indices.sorted(by: { edits[$0].0.location > edits[$1].0.location }) {
            let (range, replacement) = edits[index]
            if range.length == 0 && replacement.isEmpty { continue }
            guard shouldChangeText(in: range, replacementString: replacement) else { continue }
            textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: typingAttributes))
            didChangeText()
        }
        undoManager?.endUndoGrouping()
        isApplyingEdits = false

        var carets = Array(repeating: 0, count: edits.count)
        var shift = 0
        for index in edits.indices.sorted(by: { edits[$0].0.location < edits[$1].0.location }) {
            let (range, replacement) = edits[index]
            carets[index] = range.location + shift + replacement.utf16.count
            shift += replacement.utf16.count - range.length
        }
        return carets
    }

    private func moveCursors(modify: Bool, collapseTo: ((NSRange) -> Int)? = nil, _ newHead: (Int) -> Int) {
        cursors = cursors.map { cursor in
            if !modify, cursor.range.length > 0, let collapseTo {
                return Cursor(caret: collapseTo(cursor.range))
            }
            let head = newHead(cursor.head)
            return modify ? Cursor(anchor: cursor.anchor, head: head) : Cursor(caret: head)
        }
        normalizeAndSync()
    }

    // MARK: - 行の操作

    /// Cmd+L：カーソルの行を選ぶ。行を選んでいれば、次の行まで広げる。
    func selectLines() {
        collapseToPrimaryCursor()
        let selection = selectedRange()
        let lines = selectedLinesRange()
        if selection == lines && NSMaxRange(lines) < text.length {
            let next = text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))
            setSelectedRange(NSRange(location: lines.location, length: NSMaxRange(next) - lines.location))
        } else {
            setSelectedRange(lines)
        }
    }

    /// Cmd+Shift+K：選んでいる行を消す。
    func deleteLines() {
        collapseToPrimaryCursor()
        var lines = selectedLinesRange()
        let endsWithNewline = lines.length > 0 && text.character(at: NSMaxRange(lines) - 1) == 10
        if !endsWithNewline && lines.location > 0 {
            // 最後の行は、前の行の改行ごと消す
            lines = NSRange(location: lines.location - 1, length: lines.length + 1)
        }
        guard replace(lines, with: "") else { return }
        let caret = min(lines.location, text.length)
        setSelectedRange(NSRange(location: lineBounds(at: caret).start, length: 0))
    }

    /// Option+↑↓：選んでいる行を1行上（下）へ動かす。
    func moveLines(up: Bool) {
        collapseToPrimaryCursor()
        let selection = selectedRange()
        let lines = selectedLinesRange()
        if up {
            guard lines.location > 0 else { return }
            let previous = text.lineRange(for: NSRange(location: lines.location - 1, length: 0))
            guard swapAdjacent(first: previous, second: lines) != nil else { return }
            setSelectedRange(NSRange(location: selection.location - lines.location + previous.location, length: selection.length))
        } else {
            guard NSMaxRange(lines) < text.length else { return }
            let next = text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))
            guard let movedLength = swapAdjacent(first: lines, second: next) else { return }
            setSelectedRange(NSRange(location: selection.location + movedLength, length: selection.length))
        }
    }

    /// Option+Shift+↑↓：選んでいる行を上（下）に複製する。
    func duplicateLines(up: Bool) {
        collapseToPrimaryCursor()
        let selection = selectedRange()
        let lines = selectedLinesRange()
        let block = text.substring(with: lines)
        let shift: Int
        if block.hasSuffix("\n") {
            guard replace(NSRange(location: lines.location, length: 0), with: block) else { return }
            shift = block.utf16.count
        } else {
            guard replace(NSRange(location: NSMaxRange(lines), length: 0), with: "\n" + block) else { return }
            shift = block.utf16.count + 1
        }
        if !up {
            setSelectedRange(NSRange(location: selection.location + shift, length: selection.length))
        } else {
            setSelectedRange(selection)
        }
    }

    /// 隣り合う2つの行の塊を入れ替え、後ろの塊が前に来たときの長さを返す。
    private func swapAdjacent(first: NSRange, second: NSRange) -> Int? {
        var front = text.substring(with: first)
        var back = text.substring(with: second)
        if !back.hasSuffix("\n") {
            // 最後の行には改行が無いので、入れ替えた後も最後の行に改行が付かないようにする
            back += "\n"
            front.removeLast()
        }
        let combined = NSRange(location: first.location, length: first.length + second.length)
        guard replace(combined, with: back + front) else { return nil }
        return back.utf16.count
    }

    private func selectedLinesRange() -> NSRange {
        var selection = selectedRange()
        // 行末の改行まで選んでいるときは、次の行を含めない
        if selection.length > 0 && text.character(at: NSMaxRange(selection) - 1) == 10 {
            selection.length -= 1
        }
        return text.lineRange(for: selection)
    }

    private func replace(_ range: NSRange, with replacement: String) -> Bool {
        guard shouldChangeText(in: range, replacementString: replacement) else { return false }
        isApplyingEdits = true
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: typingAttributes))
        didChangeText()
        isApplyingEdits = false
        return true
    }

    // MARK: - 位置の計算

    private func selectWord(at index: Int) {
        let word = wordRange(at: index)
        if word.length > 0 { setSelectedRange(word) }
    }

    private func wordRange(at index: Int) -> NSRange {
        selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord)
    }

    private func nextOccurrence(of needle: String, after current: NSRange) -> NSRange? {
        let starts = [NSMaxRange(current), 0]
        for start in starts {
            var searchRange = NSRange(location: start, length: text.length - start)
            while searchRange.length > 0 {
                let match = text.range(of: needle, options: [], range: searchRange)
                if match.location == NSNotFound { break }
                let overlapsExisting = cursors.contains { NSIntersectionRange($0.range, match).length > 0 }
                if !overlapsExisting { return match }
                let next = NSMaxRange(match)
                searchRange = NSRange(location: next, length: text.length - next)
            }
        }
        return nil
    }

    private func previousIndex(_ index: Int) -> Int {
        index <= 0 ? 0 : text.rangeOfComposedCharacterSequence(at: index - 1).location
    }

    private func nextIndex(_ index: Int) -> Int {
        index >= text.length ? text.length : NSMaxRange(text.rangeOfComposedCharacterSequence(at: index))
    }

    private func lineBounds(at index: Int) -> (start: Int, end: Int, contentsEnd: Int) {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: min(index, text.length), length: 0))
        return (start, end, contentsEnd)
    }

    /// 1行上の同じ桁。改行で区切った行で数え、折り返しは見ない。
    private func indexAbove(_ index: Int) -> Int {
        let current = lineBounds(at: index)
        guard current.start > 0 else { return 0 }
        let above = lineBounds(at: current.start - 1)
        return min(above.start + index - current.start, above.contentsEnd)
    }

    private func indexBelow(_ index: Int) -> Int {
        let current = lineBounds(at: index)
        guard current.end != current.contentsEnd else { return text.length }
        let below = lineBounds(at: current.end)
        return min(below.start + index - current.start, below.contentsEnd)
    }

    private func mergeOverlapping(_ ranges: [NSRange]) -> [NSRange] {
        var merged: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, range.location < NSMaxRange(last) || range == last {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// 範囲外のカーソルを詰め、重なったカーソルをまとめてから、主カーソルを NSTextView の選択に入れる。
    private func normalizeAndSync() {
        guard !cursors.isEmpty else { return }
        let length = text.length
        let primaryHead = min(cursors[min(primary, cursors.count - 1)].head, length)
        let clamped = cursors
            .map { Cursor(anchor: min($0.anchor, length), head: min($0.head, length)) }
            .sorted { $0.range.location < $1.range.location }
        var merged: [Cursor] = []
        for cursor in clamped {
            if let last = merged.last, cursor.range.location < NSMaxRange(last.range) || cursor.range == last.range {
                merged[merged.count - 1] = Cursor(range: NSUnionRange(last.range, cursor.range))
            } else {
                merged.append(cursor)
            }
        }
        cursors = merged
        primary = merged.firstIndex { $0.head == primaryHead || NSLocationInRange(primaryHead, $0.range) || NSMaxRange($0.range) == primaryHead }
            ?? merged.count - 1

        let primaryRange = cursors[primary].range
        isSyncingSelection = true
        setSelectedRange(primaryRange)
        isSyncingSelection = false
        if cursors.count <= 1 { cursors = [] }
        scrollRangeToVisible(primaryRange)
        needsDisplay = true
    }

    // MARK: - 主カーソル以外の描画

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard isMultiCursor, !hasMarkedText(), let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        NSColor.selectedTextBackgroundColor.setFill()
        for (index, cursor) in cursors.enumerated() where index != primary && cursor.range.length > 0 {
            guard NSMaxRange(cursor.range) <= text.length else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: cursor.range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: textContainer
            ) { rect, _ in
                rect.offsetBy(dx: origin.x, dy: origin.y).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isMultiCursor, !hasMarkedText() else { return }
        (insertionPointColor ?? .textColor).setFill()
        for (index, cursor) in cursors.enumerated() where index != primary && cursor.head <= text.length {
            caretRect(at: cursor.head).fill()
        }
    }

    private func caretRect(at index: Int) -> NSRect {
        guard let layoutManager, let textContainer else { return .zero }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        let length = text.length
        let width: CGFloat = 1.5
        if length == 0 || (index == length && text.character(at: length - 1) == 10) {
            // 空の文章や改行で終わる文章の末尾は、最後の空行に置く
            let line = layoutManager.extraLineFragmentRect
            return NSRect(x: line.minX + textContainer.lineFragmentPadding + origin.x, y: line.minY + origin.y, width: width, height: line.height)
        }
        let charIndex = min(index, length - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: charIndex)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        let x = index == length ? glyphRect.maxX : glyphRect.minX
        return NSRect(x: x + origin.x, y: line.minY + origin.y, width: width, height: line.height)
    }
}
