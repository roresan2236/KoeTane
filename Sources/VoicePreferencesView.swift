import AppKit

private final class VoiceFlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class ShortcutCaptureButton: NSButton {
    var shortcut = VoiceShortcut.recording { didSet { if !capturing { title = shortcut.title } } }
    var onChange: ((VoiceShortcut) -> Bool)?
    var onCapture: ((Bool) -> Void)?
    private var capturing = false
    private var gesture = VoiceShortcut.Gesture()
    private var pending: Timer?
    private var keyMonitor: Any?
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
        guard !capturing, let window, window.makeFirstResponder(self) else { return }
        capturing = true
        pending?.invalidate()
        gesture = VoiceShortcut.Gesture()
        title = L("キーを入力（2回押し可）", "Press keys or double-tap")
        onCapture?(true)
        // ⌘を含む組み合わせも、メニューのキー処理より先に受け取る。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.capturing, self.window?.isKeyWindow == true else { return event }
            self.keyDown(with: event)
            return nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(endCapture),
                                               name: NSWindow.didResignKeyNotification, object: window)
    }
    @objc private func endCapture() {
        if capturing { finish(nil) }
    }
    private func finish(_ value: VoiceShortcut?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        pending?.invalidate()
        pending = nil
        capturing = false
        onCapture?(false)
        if let value, onChange?(value) == true { shortcut = value }
        title = shortcut.title
    }
    override func resignFirstResponder() -> Bool {
        endCapture()
        return super.resignFirstResponder()
    }
    override func viewDidHide() {
        endCapture()
        super.viewDidHide()
    }
    override func keyDown(with event: NSEvent) {
        guard capturing else { super.keyDown(with: event); return }
        pending?.invalidate()
        gesture.interrupt()
        let flags = event.modifierFlags.intersection(VoiceShortcut.modifierMask)
        if event.keyCode == 53 && flags.isEmpty { finish(nil); return }
        let functionKeys: Set<UInt16> = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
        guard !flags.isEmpty || functionKeys.contains(event.keyCode) else {
            title = L("修飾キーまたはFキーを指定", "Use modifiers or a function key")
            return
        }
        finish(VoiceShortcut(keyCode: event.keyCode, modifiers: flags.rawValue))
    }
    override func flagsChanged(with event: NSEvent) {
        guard capturing else { super.flagsChanged(with: event); return }
        if !event.modifierFlags.intersection(VoiceShortcut.modifierMask).isEmpty {
            pending?.invalidate()
        }
        guard let tap = gesture.update(event.modifierFlags, at: event.timestamp) else { return }
        if tap.doubleTap == true {
            finish(tap)
            return
        }
        title = tap.title + L("（もう1回で2回押し）", " · tap again for × 2")
        pending = Timer.scheduledTimer(withTimeInterval: VoiceShortcut.Gesture.interval, repeats: false) { [weak self] _ in
            self?.finish(tap)
        }
    }
}

final class VoicePreferencesView: NSView, ThemeObserver {
    private let store: VoiceStore
    private let scroll = NSScrollView()
    var heightToFit: CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height }
    private let recording = ShortcutCaptureButton()
    private let cancel = ShortcutCaptureButton()
    private let history = ShortcutCaptureButton()
    private let microphone = NSPopUpButton()
    private let gain = NSPopUpButton()
    private let performance = NSPopUpButton()
    private let model = NSPopUpButton()
    #if KOETANE_HAAS
    private let modelStatus = Style.label("", size: 12, color: .secondaryLabelColor)
    #endif
    private let aiModel = NSPopUpButton()
    private let aiHint = Style.label("", size: 12, color: .secondaryLabelColor)
    private var pairedSections: [PreferencesPair] = []
    private var permissionGuide: InputPermissionGuide?
    private let startSound = NSPopUpButton()
    private let stopSound = NSPopUpButton()
    private let muteSpeakers = NSSwitch()
    private let permissions = NSButton()
    private let clipboard = NSSwitch()
    private let autoPaste = NSSwitch()
    private let saveHistory = NSSwitch()
    private let replacements = NSSwitch()
    private let message = NSTextField(wrappingLabelWithString: "")
    private var microphones: [VoiceMicrophone] = []
    private var models: [VoiceModel] = []
    private let sounds = ["", "Tink", "Pop", "Ping", "Glass", "Bottle", "Purr", "Submarine", "Hero", "Funk", "Morse"]
    var canRequestInputPermission: (() -> Bool)?
    var onLanguageChange: (() -> Void)?
    var onChange: ((VoiceSettings) throws -> Void)?
    var onCapture: ((Bool) -> Void)?
    var onSound: ((String) -> Void)?

    init(store: VoiceStore) {
        self.store = store
        super.init(frame: .zero)
        configureControls()
        let recordingPair = PreferencesPair(recordingSection(), shortcutSection())
        let outputPair = PreferencesPair(outputSection(), soundSection())
        pairedSections = [recordingPair, outputPair]
        installSections([recordingPair, correctionSection(), outputPair, appearanceSection()])
        refresh()
        Style.observe(self)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        for pair in pairedSections { pair.setCompact(bounds.width < 840) }
        super.layout()
    }

    private func configureControls() {
        for (button, key) in [(recording, \VoiceSettings.recordingShortcut),
                              (cancel, \VoiceSettings.cancelShortcut),
                              (history, \VoiceSettings.historyShortcut)] {
            button.onChange = { [weak self] value in
                guard let self else { return false }
                var settings = self.store.settings
                settings[keyPath: key] = value
                return self.apply(settings)
            }
            button.onCapture = { [weak self] value in self?.onCapture?(value) }
        }
        for item in [microphone, model, startSound, stopSound, muteSpeakers, autoPaste, clipboard, saveHistory, replacements] {
            item.target = self
            item.action = #selector(changed)
        }
        gain.addItems(withTitles: MicrophoneGain.allCases.map(\.title))
        gain.target = self
        gain.action = #selector(changeGain)
        performance.addItems(withTitles: PerformanceMode.allCases.map(\.title))
        performance.target = self
        performance.action = #selector(changePerformance)
        permissions.target = self
        permissions.action = #selector(openPermissions)
        permissions.bezelStyle = .rounded
        permissions.title = L("許可の設定方法…", "Permissions…")
        aiModel.target = self
        aiModel.action = #selector(selectAIModel)
        aiModel.setAccessibilityLabel(L("AI補正モデル", "AI correction model"))
        aiModel.widthAnchor.constraint(lessThanOrEqualToConstant: 188).isActive = true
        microphone.widthAnchor.constraint(lessThanOrEqualToConstant: 225).isActive = true
        for control in [microphone, aiModel] {
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            control.cell?.lineBreakMode = .byTruncatingTail
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAIConnections),
                                               name: AICorrection.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAISelection),
                                               name: AICorrection.selectionChanged, object: nil)
    }

    private func recognitionRow() -> NSView {
        let title = L("リアルタイム認識", "Live recognition")
        #if KOETANE_HAAS
        NotificationCenter.default.addObserver(self, selector: #selector(refreshModelStatus),
                                               name: HaasEngine.statusChanged, object: nil)
        refreshModelStatus()
        return PreferencesLayout.row(title, model, hint: modelStatus)
        #else
        return PreferencesLayout.row(title, model)
        #endif
    }

    #if KOETANE_HAAS
    @objc private func refreshModelStatus() {
        let state = HaasEngine.shared.status
        modelStatus.isHidden = state == .idle
        modelStatus.textColor = state == .unavailable ? .systemOrange : .secondaryLabelColor
        switch state {
        case .idle: modelStatus.stringValue = ""
        case .loading: modelStatus.stringValue = L("モデルを読み込み中…", "Loading model…")
        case .ready: modelStatus.stringValue = L("準備完了・このMacで認識", "Ready · On this Mac")
        case .unavailable: modelStatus.stringValue = L("認識できません。再選択してください", "Unavailable. Select again.")
        }
    }
    #endif

    private func recordingSection() -> NSView {
        let refreshMic = NSButton(title: L("再検出", "Refresh"), target: self, action: #selector(refresh))
        let customize = NSButton(title: L("録音バーのカスタマイズ…", "Customize Recording Bar…"),
                                 target: self, action: #selector(customizeBar))
        return PreferencesLayout.section(L("録音中", "Recording"), symbol: "waveform", rows: [
            PreferencesLayout.row(L("マイク", "Microphone"), microphone, refreshMic),
            PreferencesLayout.row(L("パフォーマンス", "Performance"), performance),
            recognitionRow(),
            PreferencesLayout.row(L("マイクゲイン", "Mic gain"), gain,
                                  detail: L("認識モデルごとに保存", "Saved per model")),
            PreferencesLayout.row(L("文字とボタン", "Text and controls"), customize)
        ])
    }

    private func shortcutSection() -> NSView {
        recording.toolTip = L("⌘、⌥、⌃ などをすばやく2回押すと登録できます。", "Double-tap a modifier such as ⌘, ⌥ or ⌃ to register it.")
        cancel.toolTip = L("録音を破棄します。", "Discard the recording.")
        return PreferencesLayout.section(L("ショートカット", "Shortcuts"), symbol: "keyboard", rows: [
            PreferencesLayout.row(L("録音開始・停止", "Start / stop"), recording,
                                  detail: L("修飾キーの2回押しも登録できます", "Double-tap a modifier to assign it")),
            PreferencesLayout.row(L("録音をキャンセル", "Cancel recording"), cancel),
            PreferencesLayout.row(L("履歴を開く", "Open history"), history)
        ])
    }

    private func correctionSection() -> NSView {
        let connect = NSButton(title: L("接続設定…", "Connections…"), target: self, action: #selector(openAIConnections))
        let ai = PreferencesLayout.row(L("AI文章補正", "AI text correction"), aiModel, connect, hint: aiHint)
        let dictionary = PreferencesLayout.row(L("単語置換辞書を適用する", "Apply word replacements"), replacements,
                                               detail: L("このMacで登録した単語に置き換えます", "Replace words using the dictionary on this Mac"))
        return PreferencesLayout.section(L("停止後の補正", "After recording"), symbol: "sparkles", rows: [ai, dictionary])
    }

    private func outputSection() -> NSView {
        let clear = NSButton(title: L("履歴を消去…", "Clear history…"), target: self, action: #selector(clearHistory))
        return PreferencesLayout.section(L("貼り付けと保存", "Paste & storage"), symbol: "doc.on.clipboard", rows: [
            PreferencesLayout.row(L("クリップボードにコピー", "Copy to clipboard"), clipboard,
                                  detail: L("⌘V で貼り付けられます", "Paste with ⌘V")),
            PreferencesLayout.row(L("自動で貼り付ける", "Paste automatically"), permissions, autoPaste,
                                  detail: L("他のアプリの操作許可が必要", "Requires app control access")),
            PreferencesLayout.row(L("履歴をこのMacに保存", "Save history locally"), clear, saveHistory)
        ])
    }

    private func soundSection() -> NSView {
        let start = NSButton(title: L("試聴", "Play"), target: self, action: #selector(playStart))
        let stop = NSButton(title: L("試聴", "Play"), target: self, action: #selector(playStop))
        return PreferencesLayout.section(L("サウンド", "Sounds"), symbol: "speaker.wave.2", rows: [
            PreferencesLayout.row(L("録音中にスピーカーを消音", "Mute speakers while recording"), muteSpeakers,
                                  detail: L("録音後は元の音量に戻ります", "Volume returns after recording")),
            PreferencesLayout.row(L("開始音", "Start sound"), startSound, start),
            PreferencesLayout.row(L("終了音", "Stop sound"), stopSound, stop)
        ])
    }

    private func appearanceSection() -> NSView {
        let language = NSPopUpButton()
        language.addItems(withTitles: interfaceLanguageNames)
        language.selectItem(at: L("ja", "en") == "ja" ? 0 : 1)
        language.target = self
        language.action = #selector(setLanguage(_:))
        let themes = ThemePicker()
        themes.translatesAutoresizingMaskIntoConstraints = false
        let palette = NSView()
        palette.addSubview(themes)
        NSLayoutConstraint.activate([
            themes.leadingAnchor.constraint(equalTo: palette.leadingAnchor),
            themes.trailingAnchor.constraint(equalTo: palette.trailingAnchor),
            themes.topAnchor.constraint(equalTo: palette.topAnchor),
            themes.bottomAnchor.constraint(equalTo: palette.bottomAnchor, constant: -8)
        ])
        return PreferencesLayout.section(L("アピアランス", "Appearance"), symbol: "paintpalette", rows: [
            palette,
            PreferencesLayout.row(L("表示言語", "Interface language"), language)
        ])
    }

    private func installSections(_ sections: [NSView]) {
        message.isHidden = true
        let stack = NSStackView(views: [message] + sections)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        for card in stack.arrangedSubviews { card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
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
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 30),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -30),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 15),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -15)
        ])
    }

    func applyTheme() {
        permissionGuide?.close()
        permissionGuide = nil
        refreshAISelection()
    }

    private func showMessage(_ text: String, color: NSColor = .systemOrange) {
        message.stringValue = text
        message.textColor = color
        message.isHidden = text.isEmpty
        if !text.isEmpty { message.scrollToVisible(message.bounds) }
    }

    func warnShortcutConflict() {
        showMessage(L("登録できないキーがあります。設定を変更してください。", "Shortcut unavailable. Choose another key combination."))
    }

    @objc private func setLanguage(_ sender: NSPopUpButton) {
        let language = sender.indexOfSelectedItem == 1 ? "en" : "ja"
        guard language != UserDefaults.standard.string(forKey: "uiLanguage") else { return }
        UserDefaults.standard.set(language, forKey: "uiLanguage")
        onLanguageChange?()
    }

    @objc private func openAIConnections() {
        if let window { AIConnectionSheet.present(on: window) }
    }

    @objc private func refreshAIConnections() {
        let choices = AICorrection.shared.choices
        aiModel.removeAllItems()
        aiModel.addItem(withTitle: L("AI補正 オフ", "AI correction off"))
        for (choice, title) in zip(choices, AIChoice.menuTitles(for: choices)) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = choice
            aiModel.menu?.addItem(item)
        }
        aiModel.isHidden = choices.isEmpty
        refreshAISelection()
    }

    @objc private func selectAIModel() {
        AICorrection.shared.select(aiModel.selectedItem?.representedObject as? AIChoice)
    }

    @objc private func refreshAISelection() {
        let service = AICorrection.shared
        if let choice = service.selection, let index = service.choices.firstIndex(of: choice) {
            aiModel.selectItem(at: index + 1)
            aiHint.stringValue = L("\(choice.provider.title) に文字だけを送信します", "Only text is sent to \(choice.provider.title)")
            aiHint.textColor = Style.accent
            aiModel.toolTip = choice.title
        } else {
            aiModel.selectItem(at: 0)
            aiHint.stringValue = service.choices.isEmpty
                ? L("未接続 · AI には文字起こしだけを送ります", "Not connected · Only the transcript is sent")
                : L("オフ · 文字起こしは送信されません", "Off · No transcripts are sent")
            aiHint.textColor = .secondaryLabelColor
            aiModel.toolTip = nil
        }
    }

    @objc private func customizeBar() {
        guard let window, window.attachedSheet == nil else { return }
        let editor = BarPreferences(settings: store.settings)
        window.beginSheet(editor) { [weak self] response in
            guard let self, response == .OK else { return }
            var settings = self.store.settings
            settings.previewMode = editor.selectedMode
            settings.barItems = editor.selectedItems
            _ = self.apply(settings)
        }
    }

    private func refreshPermission() {
        permissions.isHidden = !store.settings.autoPaste
        if !store.settings.autoPaste { dismissPermissionGuide() }
    }

    func dismissPermissionGuide() {
        permissionGuide?.orderOut(nil)
    }

    @objc private func openPermissions() {
        guard store.settings.autoPaste, let window, window.attachedSheet == nil else { return }
        guard canRequestInputPermission?() != false else {
            showMessage(L("録音終了後に「許可の設定方法」を開いてください。", "Open Permission Guide after recording."))
            return
        }
        if permissionGuide == nil { permissionGuide = InputPermissionGuide() }
        permissionGuide?.show(on: window.screen)
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = L("保存された文字起こしをすべて消去しますか？", "Clear all saved transcripts?")
        alert.informativeText = L("元に戻せません。辞書とクリップボードはそのまま残ります。", "This cannot be undone. Your dictionary and clipboard will stay unchanged.")
        alert.addButton(withTitle: L("キャンセル", "Cancel"))
        alert.addButton(withTitle: L("すべて消去", "Clear all"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try store.clearHistory(); showMessage(L("履歴を消去しました", "History cleared"), color: .secondaryLabelColor) }
        catch { showMessage(L("履歴を消去できませんでした", "Could not clear history")) }
    }

    func refreshSpeakerSetting() {
        muteSpeakers.state = store.settings.muteSpeakersDuringRecording == true ? .on : .off
    }

    @objc func refresh() {
        refreshAIConnections()
        refreshPermission()
        let settings = store.settings
        recording.shortcut = settings.recordingShortcut
        cancel.shortcut = settings.cancelShortcut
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
        gain.selectItem(withTitle: settings.microphoneGain(for: settings.liveModel).title)
        performance.selectItem(withTitle: settings.performance.title)
        models = VoiceModel.availableLiveModels
        model.removeAllItems()
        model.addItems(withTitles: models.map(\.title))
        model.selectItem(at: models.firstIndex(of: settings.liveModel) ?? -1)
        for (popup, sound) in [(startSound, settings.startSound), (stopSound, settings.stopSound)] {
            popup.removeAllItems()
            popup.addItems(withTitles: sounds.map { $0.isEmpty ? L("なし", "None") : $0 })
            popup.selectItem(at: sounds.firstIndex(of: sound) ?? 0)
        }
        refreshSpeakerSetting()
        saveHistory.state = settings.saveHistory == false ? .off : .on
        clipboard.state = settings.copyToClipboard == false ? .off : .on
        autoPaste.state = settings.autoPaste ? .on : .off
        replacements.state = settings.replacementsEnabled ? .on : .off
    }

    @objc private func changeGain() {
        let index = gain.indexOfSelectedItem
        guard MicrophoneGain.allCases.indices.contains(index) else { return }
        var settings = store.settings
        settings.setMicrophoneGain(MicrophoneGain.allCases[index], for: settings.liveModel)
        if !apply(settings) { refresh() }
    }

    @objc private func changePerformance() {
        let index = performance.indexOfSelectedItem
        guard PerformanceMode.allCases.indices.contains(index) else { return }
        var settings = store.settings
        settings.selectPerformance(PerformanceMode.allCases[index], available: models)
        _ = apply(settings)
        refresh()
    }

    @objc private func changed() {
        let enablingPaste = autoPaste.state == .on && !store.settings.autoPaste
        var settings = store.settings
        let micIndex = microphone.indexOfSelectedItem
        if micIndex == 0 { settings.microphoneUID = "" }
        else if microphones.indices.contains(micIndex - 1) { settings.microphoneUID = microphones[micIndex - 1].uid }
        if models.indices.contains(model.indexOfSelectedItem) {
            let selected = models[model.indexOfSelectedItem]
            if selected != settings.liveModel { settings.modelBeforeLight = nil }
            settings.selectLiveModel(selected)
        }
        settings.startSound = sounds[max(0, startSound.indexOfSelectedItem)]
        settings.stopSound = sounds[max(0, stopSound.indexOfSelectedItem)]
        settings.muteSpeakersDuringRecording = muteSpeakers.state == .on
        settings.saveHistory = saveHistory.state == .on
        settings.autoPaste = autoPaste.state == .on
        settings.copyToClipboard = clipboard.state == .on
        settings.replacementsEnabled = replacements.state == .on
        guard apply(settings) else { refresh(); return }
        gain.selectItem(withTitle: settings.microphoneGain(for: settings.liveModel).title)
        refreshPermission()
        if enablingPaste && !InputPermission.canPost { openPermissions() }
    }
    private func apply(_ settings: VoiceSettings) -> Bool {
        do {
            try onChange?(settings)
            showMessage("")
            return true
        } catch {
            showMessage(error.localizedDescription)
            return false
        }
    }
    @objc private func playStart() { onSound?(sounds[max(0, startSound.indexOfSelectedItem)]) }
    @objc private func playStop() { onSound?(sounds[max(0, stopSound.indexOfSelectedItem)]) }
}

final class VoiceDictionaryView: NSView, NSTableViewDataSource, NSTableViewDelegate, ThemeObserver {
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
        let title = NSTextField(labelWithString: L("単語置換辞書", "Word Replacements"))
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let prompt = NSButton(title: L("AIに辞書ファイルを自動で整えてもらうプロンプトをコピー", "Copy AI prompt to organize dictionary"),
                              target: self, action: #selector(copyPrompt))
        prompt.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        prompt.imagePosition = .imageLeading
        prompt.toolTip = L("端末内で動くAI向けの指示文だけをコピーします。履歴や辞書の内容は含みません。", "Copies instructions for a local AI tool. No transcripts or dictionary entries are copied.")
        let heading = NSStackView(views: [title, NSView(), prompt])
        let hint = NSTextField(wrappingLabelWithString: L("文字起こしのよくある誤変換を、指定した表記に自動で置き換えます。", "Automatically correct common transcription errors with your own replacements."))
        hint.textColor = .secondaryLabelColor
        let sourceLabel = NSTextField(labelWithString: L("置換元", "Original"))
        let destinationLabel = NSTextField(labelWithString: L("置換後", "Replace with"))
        let source = inputBox(original)
        let destination = inputBox(replacement)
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
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = .solidHorizontalGridLineMask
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
        let stack = NSStackView(views: [heading, hint, fields, scroll, footer])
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
            heading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            fields.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
        refresh()
        Style.observe(self)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func inputBox(_ field: VoiceField) -> NSView {
        let scroll = field.field()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 9
        box.layer?.cornerCurve = .continuous
        box.layer?.masksToBounds = true
        box.layer?.borderWidth = 1
        scroll.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 3),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -3),
            scroll.topAnchor.constraint(equalTo: box.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        ])
        field.drawsBackground = false
        field.textColor = .labelColor
        let height = field.layoutManager?.defaultLineHeight(for: field.font ?? .systemFont(ofSize: 13)) ?? 16
        field.textContainerInset = NSSize(width: 6, height: floor((32 - height) / 2))
        return box
    }

    func applyTheme() {
        table.backgroundColor = Style.surface
        table.gridColor = Style.border
        for field in [original, replacement] {
            field.enclosingScrollView?.superview?.layer?.backgroundColor = Style.surface.cgColor
            field.enclosingScrollView?.superview?.layer?.borderColor = Style.border.cgColor
            field.insertionPointColor = Style.accent
        }
    }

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
        guard let id = tableColumn?.identifier else { return nil }
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let label = Style.label("")
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3)
            ])
        }
        cell.textField?.stringValue = id.rawValue == "original" ? rule.original : rule.replacement
        return cell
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
    @objc private func copyPrompt() {
        message.stringValue = DictionaryPrompt.copy()
            ? L("指示文のみコピーしました。履歴や辞書は含まれません。", "Prompt copied without transcripts or entries.")
            : L("コピーできませんでした。", "Could not copy the prompt.")
    }

    @objc private func revealFile() { NSWorkspace.shared.activateFileViewerSelecting([VoiceFiles.dictionary]) }
}

final class BarPreferences: NSPanel {
    private static let modes: [VoicePreviewMode] = [.full, .three, .single, .hidden]
    private let mode = NSSegmentedControl(labels: BarPreferences.modes.map(\.title), trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let hint = NSTextField(wrappingLabelWithString: "")
    private var toggles = [RecordingBarItem: NSSwitch]()

    var selectedMode: VoicePreviewMode { Self.modes[mode.selectedSegment] }
    var selectedItems: Set<RecordingBarItem> {
        Set(RecordingBarItem.allCases.filter { toggles[$0]?.state == .on })
    }

    init(settings: VoiceSettings) {
        super.init(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        title = L("録音バーのカスタマイズ", "Customize Recording Bar")
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = Style.canvas
        let heading = Style.label(title, size: 20, weight: .bold)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 18, right: 24)
        stack.spacing = 16
        for row in [heading, transcriptSection(), controlsSection(), footer()] {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: 480).isActive = true
        }
        select(mode: settings.transcriptMode, items: settings.barItems)
        setContentSize(stack.fittingSize)
        contentView = stack
    }

    private func transcriptSection() -> NSView {
        let title = L("文字起こしの表示行数", "Visible transcript lines")
        mode.segmentDistribution = .fillEqually
        mode.controlSize = .large
        mode.setAccessibilityLabel(title)
        mode.target = self
        mode.action = #selector(updateHint)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 444
        hint.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        return Style.card(title, symbol: "text.alignleft", rows: [mode, hint])
    }

    private func controlsSection() -> NSView {
        let fields = RecordingBarItem.allCases.map { item in
            let control = NSSwitch()
            control.setAccessibilityLabel(item.title)
            control.target = self
            control.action = #selector(updateHint)
            toggles[item] = control
            return Style.row(item.title, control)
        }
        let rows = stride(from: 0, to: fields.count, by: 2).map { index in
            let row = NSStackView(views: Array(fields[index...].prefix(2)))
            row.distribution = .fillEqually
            row.spacing = 28
            return row
        }
        return Style.card(L("表示する項目", "Visible controls"), symbol: "slider.horizontal.3", rows: rows)
    }

    private func footer() -> NSView {
        let mic = NSButton(title: L("マイクのみ", "Mic only"), target: self, action: #selector(iconOnly))
        let reset = NSButton(title: L("標準に戻す", "Restore defaults"), target: self, action: #selector(restore))
        let cancel = NSButton(title: L("キャンセル", "Cancel"), target: self, action: #selector(cancelChanges))
        let save = NSButton(title: L("保存", "Save"), target: self, action: #selector(saveChanges))
        cancel.keyEquivalent = "\u{1b}"
        save.keyEquivalent = "\r"
        return NSStackView(views: [mic, reset, NSView(), cancel, save])
    }

    private func select(mode value: VoicePreviewMode, items: Set<RecordingBarItem>) {
        mode.selectedSegment = Self.modes.firstIndex(of: value) ?? 0
        for (item, control) in toggles { control.state = items.contains(item) ? .on : .off }
        updateHint()
    }

    @objc private func updateHint() {
        switch selectedMode {
        case .full:
            hint.stringValue = L("改行や入力に合わせてバーが広がります。画面に収まらない部分はスクロールできます。",
                                 "The bar grows as you type or speak. Scroll to read text that no longer fits on screen.")
        case .three, .single:
            hint.stringValue = L("表示する行数だけを制限します。画面に収まらない文章もすべて入力されます。",
                                 "This only limits how many lines you see. The entire transcript is still entered.")
        case .hidden where selectedItems.isEmpty:
            hint.stringValue = L("マイクだけを表示します。マイクをクリックすると録音を停止できます。",
                                 "Only the microphone is visible. Click it to stop recording.")
        case .hidden:
            hint.stringValue = L("録音中の文章を非表示にします。バーで文章を編集するには、表示行数を選んでください。",
                                 "The transcript is hidden. Select a line count or Full text to edit while recording.")
        }
    }

    @objc private func iconOnly() { select(mode: .hidden, items: []) }
    @objc private func restore() { select(mode: .full, items: Set(RecordingBarItem.allCases)) }
    @objc private func cancelChanges() { sheetParent?.endSheet(self, returnCode: .cancel) }
    @objc private func saveChanges() { sheetParent?.endSheet(self, returnCode: .OK) }
}
