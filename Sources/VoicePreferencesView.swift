import AppKit

private final class VoiceFlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class ShortcutCaptureButton: NSButton {
    var shortcut = VoiceShortcut.recording { didSet { if !capturing { title = shortcut.title } } }
    var onChange: ((VoiceShortcut) -> Bool)?
    var onCapture: ((Bool) -> Void)?
    private var capturing = false
    private var modifiers: NSEvent.ModifierFlags = []
    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(beginCapture)
        title = shortcut.title
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func beginCapture() {
        capturing = true
        modifiers = []
        title = L("キーを押してください（Escで取消）", "Press keys (Esc cancels)")
        window?.makeFirstResponder(self)
        onCapture?(true)
    }
    private func finish(_ value: VoiceShortcut?) {
        capturing = false
        onCapture?(false)
        if let value, onChange?(value) == true { shortcut = value }
        title = shortcut.title
    }
    override func resignFirstResponder() -> Bool {
        if capturing { finish(nil) }
        return super.resignFirstResponder()
    }
    override func keyDown(with event: NSEvent) {
        guard capturing else { super.keyDown(with: event); return }
        if event.keyCode == 53 { finish(nil); return }
        let flags = event.modifierFlags.intersection(VoiceShortcut.modifierMask)
        let functionKeys: Set<UInt16> = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
        guard !flags.isEmpty || functionKeys.contains(event.keyCode) else {
            title = L("修飾キーまたはFキーを指定", "Use modifiers or a function key")
            return
        }
        finish(VoiceShortcut(keyCode: event.keyCode, modifiers: flags.rawValue))
    }
    override func flagsChanged(with event: NSEvent) {
        guard capturing else { super.flagsChanged(with: event); return }
        let current = event.modifierFlags.intersection(VoiceShortcut.modifierMask)
        if current.isEmpty, !modifiers.isEmpty {
            finish(VoiceShortcut(keyCode: UInt16.max, modifiers: modifiers.rawValue))
        } else if current.rawValue.nonzeroBitCount > modifiers.rawValue.nonzeroBitCount {
            modifiers = current
        }
    }
}

final class VoicePreferencesView: NSView {
    private let store: VoiceStore
    private let recording = ShortcutCaptureButton()
    private let history = ShortcutCaptureButton()
    private let microphone = NSPopUpButton()
    private let model = NSPopUpButton()
    private let setup = NSButton()
    private let previewMode = NSPopUpButton()
    private let startSound = NSPopUpButton()
    private let stopSound = NSPopUpButton()
    private let autoPaste = NSButton(checkboxWithTitle: L("音声入力の完了時に入力先へ貼り付ける", "Paste automatically after dictation"), target: nil, action: nil)
    private let saveHistory = NSButton(checkboxWithTitle: L("文字起こしをこのMacに保存する", "Save transcripts on this Mac"), target: nil, action: nil)
    private let replacements = NSButton(checkboxWithTitle: L("単語置換辞書を適用する", "Apply word replacements"), target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private var microphones: [VoiceMicrophone] = []
    private var models: [VoiceModel] = []
    private let sounds = ["", "Tink", "Pop", "Ping", "Glass", "Bottle", "Purr", "Submarine", "Hero", "Funk", "Morse"]
    var onChange: ((VoiceSettings) throws -> Void)?
    var onCapture: ((Bool) -> Void)?
    var onSound: ((String) -> Void)?

    init(store: VoiceStore) {
        self.store = store
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        let title = Style.label(L("音声入力", "Dictation"), size: 24, weight: .bold)
        message.textColor = .secondaryLabelColor
        let language = NSPopUpButton()
        language.addItems(withTitles: ["日本語", "English"])
        language.selectItem(at: L("ja","en") == "ja" ? 0 : 1)
        language.target = self
        language.action = #selector(setLanguage(_:))
        recording.onChange = { [weak self] value in
            guard let self else { return false }
            var settings = self.store.settings
            settings.recordingShortcut = value
            return self.apply(settings)
        }
        history.onChange = { [weak self] value in
            guard let self else { return false }
            var settings = self.store.settings
            settings.historyShortcut = value
            return self.apply(settings)
        }
        recording.onCapture = { [weak self] value in self?.onCapture?(value) }
        history.onCapture = { [weak self] value in self?.onCapture?(value) }
        previewMode.addItems(withTitles: VoicePreviewMode.allCases.map(\.title))
        for item in [microphone, model, previewMode, startSound, stopSound, autoPaste, saveHistory, replacements] {
            item.target = self
            item.action = #selector(changed)
        }
        let refreshMic = NSButton(title: L("再検出", "Refresh"), target: self, action: #selector(refresh))
        let micRow = NSStackView(views: [microphone, refreshMic])
        micRow.orientation = .horizontal
        let startPreview = NSButton(title: L("試聴", "Play"), target: self, action: #selector(playStart))
        let stopPreview = NSButton(title: L("試聴", "Play"), target: self, action: #selector(playStop))
        let startRow = NSStackView(views: [startSound, startPreview])
        let stopRow = NSStackView(views: [stopSound, stopPreview])
        let permissions = NSButton(title: L("アクセシビリティを設定…", "Accessibility access…"), target: self, action: #selector(openPermissions))
        let clear = NSButton(title: L("履歴をすべて消去…", "Clear history…"), target: self, action: #selector(clearHistory))
        let keys = Style.card(L("ショートカット", "Shortcuts"), symbol: "keyboard", rows: [
            Style.row(L("録音開始・停止", "Start / stop recording"), recording),
            Style.row(L("履歴を開く", "Open history"), history)
        ])
        setup.target = self
        setup.action = #selector(installWhisper)
        setup.bezelStyle = .rounded
        let audio = Style.card(L("入力と表示", "Input & display"), symbol: "waveform", rows: [
            Style.row(L("マイク", "Microphone"), micRow),
            Style.row(L("認識モデル・言語", "Model & language"), model),
            Style.row(L("Whisper 補正", "Whisper"), setup),
            Style.row(L("録音中の文字表示", "Live transcript"), previewMode),
            Style.row(L("表示言語", "Interface language"), language)
        ])
        let sounds = Style.card(L("サウンド", "Sounds"), symbol: "speaker.wave.2", rows: [
            Style.row(L("開始音", "Start sound"), startRow),
            Style.row(L("終了音", "Stop sound"), stopRow)
        ])
        let privacy = Style.card(L("貼り付けと保存", "Paste & storage"), symbol: "lock.shield", rows: [
            autoPaste, replacements, saveHistory, NSStackView(views: [permissions, clear, NSView()])
        ])
        let heading = NSStackView(views: [title, NSView(), message])
        let cards = [heading, keys, audio, privacy, sounds]
        let stack = NSStackView(views: cards)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        for card in cards { card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let document = VoiceFlippedView(frame: NSRect(x: 0, y: 0, width: 660, height: 760))
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(stack)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            microphone.widthAnchor.constraint(lessThanOrEqualToConstant: 295),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -30),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 15),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -25)
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func warnShortcutConflict() {
        message.textColor = .systemOrange
        message.stringValue = L("登録できないキーがあります。設定を変更してください。", "Shortcut unavailable. Choose another key combination.")
    }

    @objc private func setLanguage(_ sender: NSPopUpButton) {
        UserDefaults.standard.set(sender.indexOfSelectedItem == 1 ? "en" : "ja", forKey: "uiLanguage")
        message.stringValue = L("再起動後に反映されます", "Restart to apply")
    }

    @objc private func openPermissions() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if AXIsProcessTrusted() {
            message.stringValue = L("アクセシビリティは許可されています", "Accessibility access granted")
        } else {
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = L("保存された文字起こしをすべて消去しますか？", "Clear all saved transcripts?")
        alert.informativeText = L("元に戻せません。辞書とクリップボードはそのまま残ります。", "This cannot be undone. Your dictionary and clipboard will stay unchanged.")
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        alert.addButton(withTitle: L("すべて消去", "Clear all"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try store.clearHistory(); message.stringValue = L("履歴を消去しました", "History cleared") }
        catch { message.stringValue = L("履歴を消去できませんでした", "Could not clear history") }
    }

    @objc private func installWhisper() {
        WhisperSetup.shared.offer(from: setup)
    }

    @objc func refresh() {
        setup.title = WhisperSetup.shared.title
        setup.isEnabled = !WhisperSetup.shared.running && !WhisperTranscriber.isInstalled
        let settings = store.settings
        recording.shortcut = settings.recordingShortcut
        history.shortcut = settings.historyShortcut
        microphones = AudioDevices.inputs()
        microphone.removeAllItems()
        microphone.addItem(withTitle: L("システムのデフォルト", "System default"))
        microphone.addItems(withTitles: microphones.map(\.name))
        if let index = microphones.firstIndex(where: { $0.uid == settings.microphoneUID }) {
            microphone.selectItem(at: index + 1)
        } else if !settings.microphoneUID.isEmpty {
            microphone.addItem(withTitle: L("未接続のマイク", "Disconnected microphone"))
            microphone.selectItem(at: microphone.numberOfItems - 1)
        } else { microphone.selectItem(at: 0) }
        previewMode.selectItem(withTitle: (settings.previewMode ?? .three).title)
        models = VoiceModel.available
        model.removeAllItems()
        model.addItems(withTitles: models.map(\.title))
        if let index = models.firstIndex(where: { $0.rawValue == settings.model }) { model.selectItem(at: index) }
        for (popup, sound) in [(startSound, settings.startSound), (stopSound, settings.stopSound)] {
            popup.removeAllItems()
            popup.addItems(withTitles: sounds.map { $0.isEmpty ? L("なし", "None") : $0 })
            popup.selectItem(at: sounds.firstIndex(of: sound) ?? 0)
        }
        saveHistory.state = settings.saveHistory == false ? .off : .on
        autoPaste.state = settings.autoPaste ? .on : .off
        replacements.state = settings.replacementsEnabled ? .on : .off
    }

    @objc private func changed() {
        var settings = store.settings
        settings.previewMode = VoicePreviewMode.allCases[previewMode.indexOfSelectedItem]
        let micIndex = microphone.indexOfSelectedItem
        if micIndex == 0 { settings.microphoneUID = "" }
        else if microphones.indices.contains(micIndex - 1) { settings.microphoneUID = microphones[micIndex - 1].uid }
        if models.indices.contains(model.indexOfSelectedItem) { settings.model = models[model.indexOfSelectedItem].rawValue }
        settings.startSound = sounds[max(0, startSound.indexOfSelectedItem)]
        settings.stopSound = sounds[max(0, stopSound.indexOfSelectedItem)]
        settings.saveHistory = saveHistory.state == .on
        settings.autoPaste = autoPaste.state == .on
        settings.replacementsEnabled = replacements.state == .on
        if !apply(settings) { refresh() }
    }
    private func apply(_ settings: VoiceSettings) -> Bool {
        do {
            try onChange?(settings)
            message.stringValue = L("設定を保存しました", "Settings saved")
            message.textColor = .secondaryLabelColor
            return true
        } catch {
            message.stringValue = error.localizedDescription
            message.textColor = .systemOrange
            return false
        }
    }
    @objc private func playStart() { onSound?(sounds[max(0, startSound.indexOfSelectedItem)]) }
    @objc private func playStop() { onSound?(sounds[max(0, stopSound.indexOfSelectedItem)]) }
}

final class VoiceDictionaryView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let store: VoiceStore
    private let table = NSTableView()
    private let original = VoiceField(usingTextLayoutManager: false)
    private let replacement = VoiceField(usingTextLayoutManager: false)
    private let save = NSButton()
    private let message = NSTextField(wrappingLabelWithString: "")
    private var editing: VoiceReplacement?

    init(store: VoiceStore) {
        self.store = store
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        let title = NSTextField(labelWithString: L("単語置換辞書", "Word Replacements"))
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: L("文字起こしのよくある誤変換を、指定した表記に自動で置き換えます。", "Automatically correct common transcription errors with your own replacements."))
        hint.textColor = .secondaryLabelColor
        let sourceLabel = NSTextField(labelWithString: L("置換元", "Original"))
        let destinationLabel = NSTextField(labelWithString: L("置換後", "Replace with"))
        let source = original.field()
        let destination = replacement.field()
        save.title = L("追加", "Add")
        save.target = self
        save.action = #selector(saveEntry)
        replacement.onSubmit = { [weak self] in self?.saveEntry() }
        let clear = NSButton(title: L("新規", "New"), target: self, action: #selector(clearEntry))
        let remove = NSButton(title: L("削除", "Delete"), target: self, action: #selector(deleteEntry))
        source.setContentHuggingPriority(.defaultLow, for: .horizontal)
        destination.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let fields = NSStackView(views: [sourceLabel, source, destinationLabel, destination, save, clear, remove])
        source.widthAnchor.constraint(equalTo: destination.widthAnchor).isActive = true
        fields.orientation = .horizontal
        fields.alignment = .centerY
        fields.spacing = 8
        for (id, title) in [("original",L("置換元", "Original")), ("replacement",L("置換後", "Replace with"))] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = 300
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 32
        table.usesAlternatingRowBackgroundColors = true
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let reveal = NSButton(title: L("辞書ファイルを表示", "Show in Finder"), target: self, action: #selector(revealFile))
        let reload = NSButton(title: L("再読み込み", "Reload"), target: self, action: #selector(refresh))
        let footer = NSStackView(views: [message, NSView(), reveal, reload])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 12)
        let stack = NSStackView(views: [title, hint, fields, scroll, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            fields.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func refresh() {
        do {
            try store.reloadDictionary()
            table.reloadData()
            clearEntry()
            message.stringValue = L("\(store.replacements.count) 件 · JSON形式でAIからも編集できます", "Rules · \(store.replacements.count) · Edit the JSON file with an AI tool")
        } catch { message.stringValue = error.localizedDescription }
    }
    @objc private func clearEntry() {
        editing = nil
        original.string = ""
        replacement.string = ""
        table.deselectAll(nil)
        save.title = L("追加", "Add")
    }
    func numberOfRows(in tableView: NSTableView) -> Int { store.replacements.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let rule = store.replacements[row]
        let label = NSTextField(labelWithString: tableColumn?.identifier.rawValue == "original" ? rule.original : rule.replacement)
        label.lineBreakMode = .byTruncatingTail
        return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard store.replacements.indices.contains(table.selectedRow) else { return }
        let selected = store.replacements[table.selectedRow]
        editing = selected
        original.string = selected.original
        replacement.string = selected.replacement
        save.title = L("更新", "Update")
    }
    @objc private func saveEntry() {
        let sources = original.string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !sources.isEmpty else { message.stringValue = L("置換元を入力してください", "Enter the original word or phrase."); return }
        let target = replacement.string
        do {
            try store.reloadDictionary()
            var entries = store.replacements
            if let editing { entries.removeAll { $0 == editing } }
            for source in sources {
                entries.removeAll { $0.original == source }
                entries.append(VoiceReplacement(original: source, replacement: target))
            }
            try store.saveDictionary(entries.sorted { $0.original.localizedStandardCompare($1.original) == .orderedAscending })
            refresh()
            message.stringValue = L("保存しました", "Saved")
        } catch { message.stringValue = error.localizedDescription }
    }
    @objc private func deleteEntry() {
        guard let editing else { return }
        let alert = NSAlert()
        alert.messageText = L("この置換ルールを削除しますか？", "Delete this replacement?")
        alert.informativeText = editing.original + " → " + editing.replacement
        alert.addButton(withTitle: L("削除", "Delete"))
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            do {
                try self.store.reloadDictionary()
                try self.store.saveDictionary(self.store.replacements.filter { $0 != editing })
                self.refresh()
            } catch { self.message.stringValue = error.localizedDescription }
        }
    }
    @objc private func revealFile() { NSWorkspace.shared.activateFileViewerSelecting([VoiceFiles.dictionary]) }
}
