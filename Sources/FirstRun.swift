import AppKit

final class FirstRun: NSView {
    private let store: VoiceStore
    private let recording = ShortcutCaptureButton()
    private let cancel = ShortcutCaptureButton()
    private let history = ShortcutCaptureButton()
    private let language = NSPopUpButton()
    private let speech = NSPopUpButton()
    private let error = Style.label("", size: 12, color: .systemOrange)
    private let saveHistory = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let models = VoiceModel.initialModels
    var onDone: (() -> Void)?

    init(store: VoiceStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Style.canvas.cgColor
        recording.shortcut = store.settings.recordingShortcut
        cancel.shortcut = store.settings.cancelShortcut
        history.shortcut = store.settings.historyShortcut
        recording.onChange = { _ in true }
        cancel.onChange = { _ in true }
        history.onChange = { _ in true }
        saveHistory.state = store.settings.saveHistory == false ? .off : .on
        language.target = self
        language.action = #selector(changeLanguage)
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changeLanguage() {
        UserDefaults.standard.set(language.indexOfSelectedItem == 1 ? "en" : "ja", forKey: "uiLanguage")
        render()
    }

    private func render() {
        for control in [language, speech, recording, cancel, history, saveHistory] { control.removeFromSuperview() }
        subviews.forEach { $0.removeFromSuperview() }
        error.removeFromSuperview()
        error.stringValue = ""
        language.removeAllItems()
        language.addItems(withTitles: interfaceLanguageNames)
        language.selectItem(at: L("ja", "en") == "ja" ? 0 : 1)
        let index = speech.indexOfSelectedItem
        let preferred = store.settings.liveModel
        speech.removeAllItems()
        speech.addItems(withTitles: models.map(\.title))
        speech.selectItem(at: models.indices.contains(index) ? index : (models.firstIndex(of: preferred) ?? 0))
        for button in [recording, cancel, history] { button.title = button.shortcut.title }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 68).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 68).isActive = true
        let tagline = Style.label(L("声を、作品のタネに。", "Every creation starts with a voice."),
                                  size: 13, color: Style.accent, weight: .medium)
        let name = NSStackView(views: [Style.label("KoeTane", size: 30, weight: .bold), tagline])
        name.orientation = .vertical
        name.alignment = .leading
        name.spacing = 3
        let brand = NSStackView(views: [icon, name])
        let locale = Style.card(L("言語", "Languages"), symbol: "globe", rows: [
            Style.row(L("表示言語", "Interface"), language),
            Style.row(L("リアルタイム認識", "Live recognition"), speech)
        ])
        let keys = Style.card(L("ショートカット", "Shortcuts"), symbol: "keyboard", rows: [
            Style.recordingRow(recording),
            Style.cancelRecordingRow(cancel),
            Style.row(L("履歴を開く", "Open history"), history)
        ])
        saveHistory.title = L("文字起こしの履歴をこのMacに保存する", "Save transcripts on this Mac")
        let button = NSButton(title: L("使い始める", "Get started"), target: self, action: #selector(save))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.bezelColor = Style.accent
        let stack = NSStackView(views: [brand, locale, keys, saveHistory, error, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 15
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            locale.widthAnchor.constraint(equalToConstant: 500),
            keys.widthAnchor.constraint(equalTo: locale.widthAnchor),
            button.widthAnchor.constraint(equalTo: locale.widthAnchor)
        ])
    }

    @objc private func save() {
        var settings = store.settings
        if models.indices.contains(speech.indexOfSelectedItem) {
            let chosen = models[speech.indexOfSelectedItem]
            if chosen != settings.liveModel { settings.modelBeforeLight = nil }
            settings.selectLiveModel(chosen)
        }
        settings.saveHistory = saveHistory.state == .on
        settings.recordingShortcut = recording.shortcut
        settings.cancelShortcut = cancel.shortcut
        settings.historyShortcut = history.shortcut
        if let message = settings.shortcutError {
            error.stringValue = message
            return
        }
        do {
            try store.saveSettings(settings)
            UserDefaults.standard.set(true, forKey: "configured")
            onDone?()
        } catch {
            self.error.stringValue = L("設定を保存できませんでした。", "Could not save settings.")
        }
    }
}
