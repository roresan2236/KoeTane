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

final class VoiceHistoryView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
    private let store: VoiceStore
    private let table = NSTableView()
    private let split = NSSplitView()
    private var laidOutSplit = false
    private let search = VoiceField(usingTextLayoutManager: false)
    private let preview = CodeEditorTextView(usingTextLayoutManager: false)
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let caption = NSTextField(labelWithString: "")
    private let recordButton = NSButton()
    private let copy = NSButton()
    private let paste = NSButton()
    private var rows: [VoiceRecord] = []
    private var observer: NSObjectProtocol?
    var onRecord: (() -> Void)?
    var onPaste: ((VoiceRecord) -> Void)?
    var onEscape: (() -> Void)?

    init(store: VoiceStore, compact: Bool = false) {
        self.store = store
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 1).cgColor
        let heading = NSTextField(labelWithString: L("音声入力履歴", "Dictation History"))
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let searchLabel = NSTextField(labelWithString: L("検索", "Search"))
        searchLabel.textColor = .secondaryLabelColor
        let searchScroll = search.field(width: 200)
        search.delegate = self
        search.onNavigate = { [weak self] step in self?.moveSelection(step) }
        search.onSubmit = { [weak self] in
            if compact { self?.pasteSelected() } else { self?.copySelected() }
        }
        search.onEscape = { [weak self] in self?.onEscape?() }
        recordButton.title = L("録音開始", "Start Recording")
        recordButton.bezelStyle = .rounded
        recordButton.target = self
        recordButton.action = #selector(record)
        let header = NSStackView(views: [heading, NSView(), recordButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        let searchBar = NSStackView(views: [searchLabel, searchScroll])
        searchBar.orientation = .horizontal
        searchBar.alignment = .centerY
        searchBar.spacing = 10
        caption.textColor = .secondaryLabelColor
        caption.font = .systemFont(ofSize: 11)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 58
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = compact ? #selector(pasteSelected) : #selector(copySelected)
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.drawsBackground = false
        list.borderType = .noBorder
        let previewScroll = preview.embedInScrollView(frame: NSRect(x: 0, y: 0, width: 350, height: 300))
        preview.isEditable = false
        preview.isSelectable = true
        preview.font = .systemFont(ofSize: 15)
        preview.textContainerInset = NSSize(width: 12, height: 10)
        preview.backgroundColor = NSColor(srgbRed: 0.09, green: 0.105, blue: 0.13, alpha: 1)
        preview.textColor = .labelColor
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        let previewLayout = NSStackView(views: [detail, previewScroll])
        previewLayout.orientation = .vertical
        previewLayout.alignment = .leading
        previewLayout.spacing = 12
        detail.widthAnchor.constraint(equalTo: previewLayout.widthAnchor).isActive = true
        previewScroll.widthAnchor.constraint(equalTo: previewLayout.widthAnchor).isActive = true
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(list)
        split.addArrangedSubview(previewLayout)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        list.widthAnchor.constraint(greaterThanOrEqualToConstant: 145).isActive = true
        previewLayout.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        copy.title = L("コピー", "Copy")
        copy.target = self
        copy.action = #selector(copySelected)
        paste.title = L("貼り付け ↵", "Paste ↵")
        paste.target = self
        paste.action = #selector(pasteSelected)
        let footer = NSStackView(views: compact ? [caption, NSView(), copy, paste] : [caption, NSView(), copy])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        let stack = NSStackView(views: [header, searchBar, split, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            searchBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            split.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            split.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
        split.setContentHuggingPriority(.defaultLow, for: .vertical)
        observer = NotificationCenter.default.addObserver(forName: VoiceStore.changed, object: store, queue: .main) { [weak self] _ in self?.reload() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func layout() {
        super.layout()
        if !laidOutSplit, split.bounds.width >= 420 {
            laidOutSplit = true
            split.setPosition(split.bounds.width * 0.36, ofDividerAt: 0)
        }
    }

    func focusSearch() {
        window?.makeFirstResponder(search)
        search.setSelectedRange(NSRange(location: 0, length: (search.string as NSString).length))
    }

    func setRecording(_ title: String, enabled: Bool) {
        recordButton.title = title
        recordButton.isEnabled = enabled
    }

    private func reload() {
        let selected = selectedRecord?.id
        rows = store.search(search.string)
        table.reloadData()
        if !rows.isEmpty {
            let index = selected.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        caption.stringValue = store.storageError.map { L("保存エラー: ", "Storage error: ") + $0 } ?? L("\(rows.count) 件", "Entries · \(rows.count)")
        updatePreview()
    }

    func textDidChange(_ notification: Notification) { reload() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let record = rows[row]
        let title = NSTextField(labelWithString: record.text.components(separatedBy: .newlines).joined(separator: " "))
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let sub = NSTextField(labelWithString: record.date.formatted(.dateTime.month().day().hour().minute()) + "  ·  " + record.source)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [title, sub])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        let cell = NSTableCellView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            sub.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePreview() }
    private var selectedRecord: VoiceRecord? {
        let row = table.selectedRow
        return rows.indices.contains(row) ? rows[row] : nil
    }
    private func updatePreview() {
        guard let record = selectedRecord else {
            detail.stringValue = L("録音した文章がここに表示されます。", "Your transcripts will appear here.")
            preview.string = ""
            copy.isEnabled = false
            paste.isEnabled = false
            return
        }
        detail.stringValue = record.date.formatted(date: .abbreviated, time: .shortened) +
            L("  ·  \(record.text.count) 文字  ·  \(Int(record.duration)) 秒\n", "  ·  \(record.text.count) chars  ·  \(Int(record.duration)) s\n") + record.model + "  ·  " + record.source
        preview.string = record.text
        copy.isEnabled = true
        paste.isEnabled = true
    }
    private func moveSelection(_ step: Int) {
        guard !rows.isEmpty else { return }
        let row = max(0, min(rows.count - 1, table.selectedRow + step))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
    @objc private func record() { onRecord?() }
    @objc private func copySelected() {
        guard let record = selectedRecord else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.text, forType: .string)
        caption.stringValue = L("コピーしました", "Copied")
    }
    @objc private func pasteSelected() {
        guard let record = selectedRecord else { return }
        onPaste?(record)
    }
}
