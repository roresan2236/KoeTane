import AppKit

/// 検索、辞書の編集などの入力欄にも KoeTane のエディタを使う。
final class VoiceField: CodeEditorTextView {
    var onNavigate: ((Int) -> Void)?
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if event.keyCode == 36 || event.keyCode == 76 {
                onSubmit?()
                return
            }
            if event.keyCode == 53, let onEscape { onEscape(); return }
            if event.modifierFlags.intersection(VoiceShortcut.modifierMask).isEmpty, let onNavigate {
                if event.keyCode == 125 { onNavigate(1); return }
                if event.keyCode == 126 { onNavigate(-1); return }
            }
        }
        super.keyDown(with: event)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if let text = insertString as? String {
            super.insertText(text.replacingOccurrences(of: "\n", with: " "), replacementRange: replacementRange)
        } else { super.insertText(insertString, replacementRange: replacementRange) }
    }

    func field(width: CGFloat = 180) -> NSScrollView {
        let scroll = embedInScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        font = .systemFont(ofSize: 13)
        textContainerInset = NSSize(width: 8, height: 6)
        scroll.hasVerticalScroller = false
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return scroll
    }
}

private final class SearchHint: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class HistorySplit: NSSplitView {
    override var dividerThickness: CGFloat { 14 }
    override func drawDivider(in rect: NSRect) {}
}

private final class HistoryRow: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 2)
        Style.accent.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        Style.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 3, y: bounds.midY - 12, width: 3, height: 24), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

private final class HistoryTable: NSTableView {
    var onCopy: (() -> Void)?
    @objc func copy(_ sender: Any?) { onCopy?() }
}

final class VoiceHistoryView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, ThemeObserver {
    private let store: VoiceStore
    private let compact: Bool
    private let table = HistoryTable()
    private let split = HistorySplit()
    private let search = VoiceField(usingTextLayoutManager: false)
    private let searchHint = SearchHint(labelWithString: L("履歴を検索", "Search history"))
    private let preview = CodeEditorTextView(usingTextLayoutManager: false)
    private let detail = Style.label("", size: 14, weight: .semibold)
    private let source = Style.label("", size: 12, color: .secondaryLabelColor)
    private let stats = Style.label("", size: 12, color: .secondaryLabelColor)
    private let heading = Style.label(L("音声入力履歴", "Dictation History"), size: 21, weight: .semibold)
    private let count = Style.label("", size: 12, weight: .medium)
    private let recordButton = NSButton()
    private let copyButton = NSButton()
    private let paste = NSButton()
    private let limit = NSPopUpButton()
    private let clear = NSButton()
    private var rows: [VoiceRecord] = []
    private var reloading = false
    private var needsRefresh = false
    private var observer: NSObjectProtocol?
    var onRecord: (() -> Void)?
    var onPaste: ((String) -> Void)?
    var onEscape: (() -> Void)?

    init(store: VoiceStore, compact: Bool = false) {
        self.store = store
        self.compact = compact
        super.init(frame: .zero)
        wantsLayer = true
        let header = makeHeader()
        let list = makeList()
        let reader = makeReader()
        split.isVertical = true
        split.addArrangedSubview(list)
        split.addArrangedSubview(reader)
        let initialWidth = list.widthAnchor.constraint(equalTo: split.widthAnchor, multiplier: 0.36)
        initialWidth.priority = NSLayoutConstraint.Priority(260)
        initialWidth.isActive = true
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        header.translatesAutoresizingMaskIntoConstraints = false
        split.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(split)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: compact ? 12 : 16),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            split.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 18),
            split.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -22),
            list.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),
            reader.widthAnchor.constraint(greaterThanOrEqualToConstant: 345)
        ])
        observer = NotificationCenter.default.addObserver(forName: VoiceStore.changed, object: store, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.needsRefresh = true
            if self.store.records.isEmpty || (!self.isHidden && (!self.compact || self.window?.isVisible == true)) {
                self.refreshIfNeeded()
            }
        }
        Style.observe(self)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func applyTheme() {
        layer?.backgroundColor = Style.canvas.cgColor
        count.textColor = Style.accent
        if compact { window?.backgroundColor = Style.canvas }
        table.setNeedsDisplay(table.bounds)
        table.enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
        search.insertionPointColor = Style.accent
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if compact { window?.backgroundColor = Style.canvas }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let text = newSize.width < 710 ? L("履歴", "History") : L("音声入力履歴", "Dictation History")
        if heading.stringValue != text { heading.stringValue = text }
    }

    private func makeHeader() -> NSStackView {
        count.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.lineBreakMode = .byTruncatingTail
        let limitTitle = Style.label(L("保存上限", "Keep"), size: 12, color: .secondaryLabelColor)
        limit.target = self
        limit.action = #selector(changeLimit)
        limit.setAccessibilityLabel(limitTitle.stringValue)
        for n in [50, 100, 300, 500, 1000, 0] {
            limit.addItem(withTitle: n == 0 ? L("無制限", "All") : L("\(n) 件", "\(n)"))
            limit.lastItem?.tag = n
        }
        clear.title = L("全消去…", "Clear All…")
        clear.bezelStyle = .rounded
        clear.target = self
        clear.action = #selector(clearAll)
        recordButton.title = L("録音開始", "Start Recording")
        recordButton.bezelStyle = .rounded
        recordButton.target = self
        recordButton.action = #selector(record)
        recordButton.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)
        recordButton.imagePosition = .imageLeading
        let bar = NSStackView(views: [heading, count, NSView(), limitTitle, limit, clear, recordButton])
        bar.alignment = .centerY
        bar.spacing = 8
        return bar
    }

    private func container(_ views: [NSView], inset: CGFloat, spacing: CGFloat) -> SurfaceStack {
        let box = SurfaceStack()
        box.orientation = .vertical
        box.alignment = .leading
        box.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        box.spacing = spacing
        for view in views {
            box.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -2 * inset).isActive = true
        }
        Style.observe(box)
        return box
    }

    private func makeList() -> NSView {
        let searchScroll = search.field(width: 150)
        searchScroll.drawsBackground = false
        searchScroll.borderType = .noBorder
        search.drawsBackground = false
        search.textContainerInset = NSSize(width: 0, height: 7)
        search.textColor = .labelColor
        search.setAccessibilityLabel(L("履歴を検索", "Search history"))
        search.delegate = self
        search.onNavigate = { [weak self] step in self?.moveSelection(step) }
        search.onSubmit = { [weak self] in self?.useSelection() }
        search.onEscape = { [weak self] in self?.onEscape?() }
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        searchHint.textColor = .secondaryLabelColor
        let searchBar = NSStackView(views: [icon, searchScroll])
        searchBar.edgeInsets = NSEdgeInsets(top: 2, left: 10, bottom: 0, right: 6)
        searchBar.spacing = 3
        searchBar.alignment = .centerY
        searchHint.translatesAutoresizingMaskIntoConstraints = false
        searchBar.addSubview(searchHint)
        searchHint.leadingAnchor.constraint(equalTo: searchScroll.leadingAnchor, constant: 5).isActive = true
        searchHint.centerYAnchor.constraint(equalTo: searchScroll.centerYAnchor).isActive = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 62
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(useSelection)
        table.onCopy = { [weak self] in self?.copySelected() }
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        list.borderType = .noBorder
        return container([searchBar, separator(), list], inset: 10, spacing: 8)
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    private func makeReader() -> NSView {
        let scroll = preview.embedInScrollView(frame: NSRect(x: 0, y: 0, width: 310, height: 90))
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        preview.isEditable = false
        preview.isSelectable = true
        preview.drawsBackground = false
        preview.textContainer?.lineFragmentPadding = 0
        preview.textContainerInset = NSSize(width: 0, height: 2)
        detail.lineBreakMode = .byTruncatingTail
        source.lineBreakMode = .byTruncatingTail
        stats.lineBreakMode = .byTruncatingTail
        stats.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let metadata = NSStackView(views: [detail, source])
        metadata.orientation = .vertical
        metadata.spacing = 7
        metadata.alignment = .leading
        for label in [detail, source] { label.widthAnchor.constraint(equalTo: metadata.widthAnchor).isActive = true }
        copyButton.title = L("コピー", "Copy")
        copyButton.target = self
        copyButton.action = #selector(copySelected)
        paste.target = self
        paste.action = #selector(pasteSelected)
        let footer = NSStackView(views: compact ? [stats, NSView(), copyButton, paste] : [stats, NSView(), copyButton])
        footer.alignment = .centerY
        return container([metadata, separator(), scroll, separator(), footer], inset: 20, spacing: 14)
    }

    func refreshIfNeeded() {
        if needsRefresh { reload() }
    }

    func focusSearch() {
        refreshIfNeeded()
        window?.makeFirstResponder(search)
        search.setSelectedRange(NSRange(location: 0, length: (search.string as NSString).length))
    }

    func setRecording(_ title: String, enabled: Bool) {
        recordButton.title = title
        recordButton.isEnabled = enabled
    }

    private func reload() {
        needsRefresh = false
        let selected = Set(selection.map(\.id))
        reloading = true
        rows = store.search(search.string)
        table.reloadData()
        var indexes = IndexSet(rows.indices.filter { selected.contains(rows[$0].id) })
        if indexes.isEmpty && !rows.isEmpty { indexes.insert(0) }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        if let first = indexes.first { table.scrollRowToVisible(first) }
        reloading = false
        let total = store.records.count
        count.stringValue = search.string.isEmpty ? L("\(total) 件", "\(total) saved") : "\(rows.count) / \(total)"
        clear.isEnabled = total > 0
        limit.selectItem(withTag: store.settings.historyLimit ?? 0)
        paste.title = store.settings.autoPaste ? L("貼り付け ↵", "Paste ↵") : L("コピーして戻る ↵", "Copy & return ↵")
        updatePreview()
    }

    func textDidChange(_ notification: Notification) {
        searchHint.isHidden = !search.string.isEmpty
        reload()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HistoryRow() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let record = rows[row]
        let title = Style.label(String(record.text.prefix(150)).components(separatedBy: .newlines).joined(separator: " "), weight: .medium)
        let sub = Style.label(record.date.formatted(.dateTime.month().day().hour().minute().locale(.koeTaneUI)) + "   ·   " + record.source,
                              size: 11, color: .secondaryLabelColor)
        let stack = NSStackView(views: [title, sub])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let cell = NSTableCellView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        for label in [title, sub] {
            label.lineBreakMode = .byTruncatingTail
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !reloading { updatePreview() }
    }

    private var selection: [VoiceRecord] {
        table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    private func updatePreview() {
        let chosen = selection
        copyButton.isEnabled = !chosen.isEmpty
        paste.isEnabled = !chosen.isEmpty
        guard let first = chosen.first else {
            detail.stringValue = rows.isEmpty && !search.string.isEmpty ? L("該当する履歴がありません", "No matching transcripts") : L("音声入力履歴", "Dictation History")
            source.stringValue = store.records.isEmpty ? L("録音した文章がここに表示されます。", "Your transcripts will appear here.") : L("左の一覧から履歴を選択してください。", "Select an entry from the list.")
            preview.string = ""
            stats.stringValue = store.storageError ?? ""
            return
        }
        if chosen.count == 1 {
            detail.stringValue = first.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .koeTaneUI))
            source.stringValue = first.source + "    ·    " + VoiceModel.historyTitle(first.model)
        } else {
            detail.stringValue = L("\(chosen.count) 件を選択中", "\(chosen.count) selected")
            source.stringValue = L("⌘C で上から順にまとめてコピー", "⌘C copies these entries from top to bottom")
        }
        let text = chosen.transcriptText
        let duration = Int(chosen.reduce(0) { $0 + $1.duration })
        let seconds = String(format: "%d:%02d", duration / 60, duration % 60)
        let total = chosen.reduce(0) { $0 + $1.text.count }
        stats.stringValue = store.storageError ?? L("\(total) 文字   ·   \(seconds)", "\(total) chars   ·   \(seconds)")
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 6
        preview.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]))
        preview.setSelectedRange(NSRange(location: 0, length: 0))
        preview.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    private func moveSelection(_ step: Int) {
        guard !rows.isEmpty else { return }
        let row = max(0, min(rows.count - 1, table.selectedRow + step))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func record() { onRecord?() }
    @objc private func copySelected() {
        let text = selection.transcriptText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
            stats.stringValue = L("\(selection.count) 件コピー済み", "Copied · \(selection.count)")
        }
    }
    @objc private func useSelection() {
        if compact { pasteSelected() } else { copySelected() }
    }
    @objc private func pasteSelected() {
        let text = selection.transcriptText
        if !text.isEmpty { onPaste?(text) }
    }

    @objc private func changeLimit() {
        let tag = limit.selectedTag()
        let newLimit = tag == 0 ? nil : tag
        limit.selectItem(withTag: store.settings.historyLimit ?? 0)
        let removed = max(0, store.records.count - (newLimit ?? store.records.count))
        let save = { [weak self] in
            do { try self?.store.setHistoryLimit(newLimit) }
            catch { self?.stats.stringValue = error.localizedDescription }
        }
        if removed == 0 { save(); return }
        confirm(L("古い履歴を \(removed) 件消去しますか？", "Delete the \(removed) oldest entries?"),
                info: L("最新の \(tag) 件を残します。消去した履歴は元に戻せません。", "Only the \(tag) newest entries will remain. This cannot be undone."), action: save)
    }

    @objc private func clearAll() {
        let n = store.records.count
        confirm(L("履歴 \(n) 件をすべて消去しますか？", "Delete all \(n) entries?"),
                info: L("検索結果以外の履歴も消去します。元に戻せません。", "This includes entries outside the search results. This cannot be undone.")) { [weak self] in
            do { try self?.store.clearHistory() }
            catch { self?.stats.stringValue = error.localizedDescription }
        }
    }

    private func confirm(_ title: String, info: String, action: @escaping () -> Void) {
        guard let window else { return }
        let ids = store.records.map(\.id)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        alert.addButton(withTitle: L("消去", "Delete")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .alertSecondButtonReturn else { return }
            guard ids == self.store.records.map(\.id) else {
                self.stats.stringValue = L("履歴が変わりました。もう一度お試しください。", "History changed. Please try again.")
                return
            }
            action()
        }
    }
}
