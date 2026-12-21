import AppKit

final class FirstRun: NSView {
    private let store: VoiceStore
    private let recording = ShortcutCaptureButton()
    private let history = ShortcutCaptureButton()
    private let language = NSPopUpButton()
    private let speech = NSPopUpButton()
    private let error = Style.label("", size: 12, color: .systemOrange)
    private let saveHistory = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let models = VoiceModel.allCases.filter { !$0.usesWhisper }
    var onDone: (() -> Void)?

    init(store: VoiceStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Style.canvas.cgColor
        recording.shortcut = store.settings.recordingShortcut
        history.shortcut = store.settings.historyShortcut
        recording.onChange = { _ in true }
        history.onChange = { _ in true }
        saveHistory.state = store.settings.saveHistory == false ? .off : .on
        language.addItems(withTitles: ["日本語", "English"])
        language.selectItem(at: L("ja", "en") == "ja" ? 0 : 1)
        language.target = self
        language.action = #selector(changeLanguage)
        speech.addItems(withTitles: models.map { $0.languageName })
        let preferred = VoiceModel(rawValue: store.settings.model) ?? .appleJapanese
        if let i = models.firstIndex(where: { $0.locale == preferred.locale }) { speech.selectItem(at: i) }
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changeLanguage() {
        UserDefaults.standard.set(language.indexOfSelectedItem == 1 ? "en" : "ja", forKey: "uiLanguage")
        render()
    }

    private func render() {
        for control in [language, speech, recording, history, saveHistory] { control.removeFromSuperview() }
        subviews.forEach { $0.removeFromSuperview() }
        error.removeFromSuperview()
        error.stringValue = ""
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 68).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 68).isActive = true
        let tagline = Style.label(L("声を、作品のタネに。", "Every creation starts with a voice."),
                                  size: 13, color: Style.mint, weight: .medium)
        let name = NSStackView(views: [Style.label("KoeTane", size: 30, weight: .bold), tagline])
        name.orientation = .vertical
        name.alignment = .leading
        name.spacing = 3
        let brand = NSStackView(views: [icon, name])
        let locale = Style.card(L("言語", "Languages"), symbol: "globe", rows: [
            Style.row(L("表示言語", "Interface"), language),
            Style.row(L("話す言語", "Dictation"), speech)
        ])
        let keys = Style.card(L("ショートカット", "Shortcuts"), symbol: "keyboard", rows: [
            Style.row(L("録音開始・停止", "Start / stop recording"), recording),
            Style.row(L("履歴を開く", "Open history"), history)
        ])
        saveHistory.title = L("文字起こしの履歴をこのMacに保存する", "Save transcripts on this Mac")
        let button = NSButton(title: L("使い始める", "Get started"), target: self, action: #selector(save))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.bezelColor = .systemTeal
        let stack = NSStackView(views: [brand, locale, keys, saveHistory, error, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 15
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            locale.widthAnchor.constraint(equalToConstant: 450),
            keys.widthAnchor.constraint(equalTo: locale.widthAnchor),
            button.widthAnchor.constraint(equalTo: locale.widthAnchor)
        ])
    }

    @objc private func save() {
        guard recording.shortcut != history.shortcut else {
            error.stringValue = L("異なるキーを設定してください。", "Choose two different shortcuts.")
            return
        }
        guard ![recording, history].contains(where: { $0.shortcut.isModifierOnly && $0.shortcut.flags == .command }) else {
            error.stringValue = L("⌘ とほかのキーを組み合わせてください。", "Combine Command with another key.")
            return
        }
        var settings = store.settings
        if models.indices.contains(speech.indexOfSelectedItem) {
            let chosen = models[speech.indexOfSelectedItem]
            if VoiceModel(rawValue: settings.model)?.locale != chosen.locale { settings.model = chosen.rawValue }
        }
        settings.saveHistory = saveHistory.state == .on
        settings.recordingShortcut = recording.shortcut
        settings.historyShortcut = history.shortcut
        do {
            try store.saveSettings(settings)
            UserDefaults.standard.set(true, forKey: "configured")
            onDone?()
        } catch {
            self.error.stringValue = L("設定を保存できませんでした。", "Could not save settings.")
        }
    }
}
