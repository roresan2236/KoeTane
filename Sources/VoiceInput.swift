import AppKit
import AVFoundation
import Speech

final class VoiceInput: NSObject {
    let name = "VoiceInput"
    let store = VoiceStore()
    private enum State { case idle, authorizing, recording, finishing }
    private var state = State.idle
    private lazy var hud = VoiceHUD()
    private let historySwitcher = AppSwitcher()
    private var historyTarget: NSRunningApplication?
    private weak var historyReturnWindow: NSWindow?
    private var historyPanel: NSPanel?
    private var floatingHistory: VoiceHistoryView?
    private var workspace: VoiceWorkspace?
    private var menuItem: NSStatusItem!
    private var recordMenu: NSMenuItem!
    private var historyMenu: NSMenuItem!
    private var capture: SpeechCapture?
    private var startedAt = Date()
    private var recordedDuration: TimeInterval = 0
    private var target: NSRunningApplication?
    private var recordingSettings = VoiceSettings()
    private var recordingModel = VoiceModel.appleJapanese
    private var timer: Timer?
    private var sound: NSSound?
    private let speaker = RecordingSpeaker()
    private var hotKeys: [String: UInt32] = [:]
    private var gesture = VoiceShortcut.Gesture()
    private var capturingShortcut = false {
        didSet { gesture = VoiceShortcut.Gesture() }
    }
    private var toastID = UUID()
    var onOpenSettings: (() -> Void)?
    private var canCorrect = false
    private var failedShortcut = false

    func start() {
        WhisperSetup.shared.onChange = { [weak self] in
            guard let self else { return }
            self.workspace?.preferences.refresh()
            let setup = WhisperSetup.shared
            self.menuItem.button?.toolTip = "Whisper · " + setup.title
            if self.state == .recording {
                self.refreshRecordingControls()
            } else if !setup.running && self.state == .idle {
                let text = setup.failed
                    ? L("Whisper の準備に失敗しました。設定から再試行できます。", "Whisper setup failed. Retry in Settings.")
                    : L("Whisper の準備ができました。録音バーの「補正」で使えます。", "Whisper is ready. Enable it on the recording bar.")
                self.showToast(text, text: "")
            }
        }
        hud.onSettings = { [weak self] in self?.openSettings() }
        hud.onStop = { [weak self] in self?.toggleRecording() }
        hud.onCancel = { [weak self] in self?.cancelRecording() }
        speaker.onChange = { [weak self] in self?.refreshSpeaker() }
        hud.onSpeaker = { [weak self] enabled in
            guard let self, self.state == .recording else { return }
            self.speaker.setMuted(!enabled)
            self.refreshSpeaker()
        }
        hud.onCorrection = { [weak self] enabled in self?.changeCorrection(enabled) }
        hud.onMicrophone = { [weak self] uid in self?.changeMicrophone(uid) }
        menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menuItem.button?.image = NSImage(systemSymbolName: "mic", accessibilityDescription: L("音声入力", "Dictation"))
        let menu = NSMenu()
        recordMenu = NSMenuItem(title: L("録音を開始", "Start Recording"), action: #selector(toggleRecording), keyEquivalent: "")
        recordMenu.target = self
        menu.addItem(recordMenu)
        historyMenu = NSMenuItem(title: L("音声入力履歴", "Dictation History"), action: #selector(showHistory), keyEquivalent: "")
        historyMenu.target = self
        menu.addItem(historyMenu)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: L("音声入力の設定…", "Dictation Settings…"), action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("KoeTane を終了", "Quit KoeTane"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menuItem.menu = menu
        for (key, shortcut) in [("recording", store.settings.recordingShortcut), ("history", store.settings.historyShortcut)] {
            do { hotKeys[key] = try register(shortcut, key: key) }
            catch { failedShortcut = true }
        }
        updateModifierMonitoring()
        updateState()
    }

    func makeWorkspace() -> VoiceWorkspace {
        if let workspace { return workspace }
        let view = VoiceWorkspace(store: store)
        view.history.onRecord = { [weak self] in self?.toggleRecording() }
        view.history.onPaste = { [weak self] text in self?.copy(text) }
        view.preferences.canRequestInputPermission = { [weak self] in self?.state == .idle }
        view.preferences.onChange = { [weak self] settings in try self?.applySettings(settings) }
        view.preferences.onCapture = { [weak self] active in self?.capturingShortcut = active }
        view.preferences.onSound = { [weak self] value in self?.play(value) }
        if failedShortcut { view.preferences.warnShortcutConflict() }
        workspace = view
        updateState()
        return view
    }

    @objc private func openSettings() { onOpenSettings?() }

    private func register(_ shortcut: VoiceShortcut, key: String) throws -> UInt32? {
        guard !shortcut.isModifierOnly else { return nil }
        return try KeyEventHub.shared.registerHotKey(keyCode: shortcut.keyCode, flags: shortcut.flags) { [weak self] in
            guard let self, !self.capturingShortcut else { return }
            self.gesture.interrupt()
            self.performShortcut(key)
        }
    }

    private func performShortcut(_ key: String) {
        if key == "recording" { toggleRecording() }
        else { showHistory() }
    }

    private func updateModifierMonitoring() {
        let settings = store.settings
        let needed = settings.recordingShortcut.isModifierOnly || settings.historyShortcut.isModifierOnly
        gesture = VoiceShortcut.Gesture()
        if needed {
            KeyEventHub.shared.monitorModifiers { [weak self] event in self?.handleModifierGesture(event) }
        } else {
            KeyEventHub.shared.stopMonitoringModifiers()
        }
    }

    private func handleModifierGesture(_ event: NSEvent) {
        guard !capturingShortcut else { return }
        if event.type == .keyDown {
            if !KeySender.isGeneratedEvent(event.cgEvent) { gesture.interrupt() }
            return
        }
        guard event.type == .flagsChanged,
              let tap = gesture.update(event.modifierFlags, at: event.timestamp) else { return }
        for (key, shortcut) in [("recording", store.settings.recordingShortcut), ("history", store.settings.historyShortcut)] {
            guard shortcut.conflicts(with: tap) else { continue }
            if shortcut.doubleTap == true && tap.doubleTap != true { return }
            gesture = VoiceShortcut.Gesture()
            performShortcut(key)
            return
        }
    }

    private func applySettings(_ settings: VoiceSettings) throws {
        let previousModel = store.settings.model
        let muteChanged = (settings.muteSpeakersDuringRecording == true) != (store.settings.muteSpeakersDuringRecording == true)
        let record = settings.recordingShortcut, history = settings.historyShortcut
        guard !record.conflicts(with: history) else { throw makeError(L("録音と履歴には異なるショートカットを設定してください。", "Choose different shortcuts for recording and history.")) }
        for shortcut in [record, history] {
            if shortcut.isSingleCommand {
                throw makeError(L("⌘ は2回押すか、ほかのキーと組み合わせてください。", "Double-tap ⌘ or combine it with another key."))
            }
        }
        var new: [String: UInt32] = [:]
        var changes: [String] = []
        do {
            for (key, before, after) in [
                ("recording", store.settings.recordingShortcut, record),
                ("history", store.settings.historyShortcut, history)
            ] {
                guard before != after || (!after.isModifierOnly && hotKeys[key] == nil) else { continue }
                changes.append(key)
                new[key] = try register(after, key: key)
            }
            try store.saveSettings(settings)
            if state == .recording || state == .authorizing {
                hud.setLayout(mode: settings.previewMode ?? .three, items: settings.barItems)
            }
        } catch {
            for id in new.values { KeyEventHub.shared.unregisterHotKey(id) }
            throw error
        }
        for key in changes {
            KeyEventHub.shared.unregisterHotKey(hotKeys[key])
            hotKeys[key] = new[key]
        }
        if !changes.isEmpty { updateModifierMonitoring() }
        if muteChanged && state == .recording {
            speaker.setMuted(settings.muteSpeakersDuringRecording == true)
            refreshSpeaker()
        }
        if previousModel != settings.model, state == .recording, canCorrect,
           let next = VoiceModel(rawValue: settings.model), next.usesWhisper != recordingModel.usesWhisper {
            // 録音中のプレビュー言語を変えずに、停止時の補正だけを切り替える。
            var current = settings
            recordingModel = current.setCorrection(next.usesWhisper, for: recordingModel)
            capture?.setModel(recordingModel)
            refreshRecordingControls()
        }
        updateState()
    }

    private func makeError(_ message: String) -> NSError {
        NSError(domain: name, code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    @objc func toggleRecording() {
        switch state {
        case .idle:
            guard !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
            beginRecording()
        case .recording: endRecording()
        case .authorizing, .finishing: break
        }
    }

    private func beginRecording() {
        workspace?.preferences.dismissPermissionGuide()
        toastID = UUID()
        recordedDuration = 0
        menuItem.button?.toolTip = nil
        target = NSWorkspace.shared.frontmostApplication
        recordingSettings = store.settings
        recordingModel = VoiceModel(rawValue: recordingSettings.model) ?? .appleJapanese
        canCorrect = WhisperTranscriber.isInstalled
        if !canCorrect && recordingModel.usesWhisper {
            recordingModel = recordingModel == .whisperEnglish ? .appleEnglish : .appleJapanese
        }
        state = .authorizing
        hud.show(mode: recordingSettings.previewMode ?? .three, items: recordingSettings.barItems)
        hud.setStatus(L("マイクの準備中", "Preparing microphone…"))
        updateState()
        SpeechCapture.authorize { [weak self] error in
            guard let self, self.state == .authorizing else { return }
            if let error { self.fail(error); return }
            self.startCapture()
        }
    }

    private func startCapture() {
        let engine = SpeechCapture()
        capture = engine
        do {
            try store.reloadDictionary()
        } catch { log(name, "dictionary read failure") }
        let vocabulary = store.replacements.map(\.replacement).filter { !$0.isEmpty }
        do {
            let mute = store.settings.muteSpeakersDuringRecording == true
            speaker.begin(mute: mute)
            if !mute { play(recordingSettings.startSound) }
            try engine.start(model: recordingModel, microphone: recordingSettings.microphoneUID,
                             vocabulary: vocabulary, onText: { [weak self] text in
                guard let self, self.state == .recording else { return }
                self.hud.update(text: text)
            }, onProcessing: { [weak self] in
                self?.beginFinishing()
                self?.speaker.end()
            }, onFinish: { [weak self] text, note in
                self?.finishRecording(text: text, note: note)
            })
            startedAt = Date()
            state = .recording
            refreshRecordingControls()
            timer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
                guard let self, let capture = self.capture else { return }
                self.hud.update(level: capture.level, duration: Date().timeIntervalSince(self.startedAt))
            }
            updateState()
        } catch { fail(error.localizedDescription) }
    }

    private func refreshSpeaker() {
        guard state == .recording else { return }
        hud.updateSpeaker(muted: speaker.isMuted, available: speaker.isAvailable, partial: speaker.isPartial)
    }

    private func refreshRecordingControls() {
        guard state == .recording else { return }
        hud.showRecording(microphoneUID: recordingSettings.microphoneUID, useWhisper: recordingModel.usesWhisper)
        refreshSpeaker()
        if !canCorrect && WhisperTranscriber.isInstalled { hud.deferCorrection() }
    }

    private func changeCorrection(_ enabled: Bool) {
        guard state == .recording else { return }
        var settings = store.settings
        recordingModel = settings.setCorrection(enabled, for: recordingModel)
        capture?.setModel(recordingModel)
        saveRecordingPreferences(settings)
    }

    private func changeMicrophone(_ uid: String) {
        guard state == .recording, uid != recordingSettings.microphoneUID else { return }
        do {
            try capture?.switchMicrophone(to: uid)
            recordingSettings.microphoneUID = uid
            var settings = store.settings
            settings.microphoneUID = uid
            saveRecordingPreferences(settings)
        } catch {
            refreshRecordingControls()
            if state == .recording { hud.showMicrophoneError() }
            menuItem.button?.toolTip = error.localizedDescription
        }
    }

    private func saveRecordingPreferences(_ settings: VoiceSettings) {
        do {
            try store.saveSettings(settings)
            workspace?.preferences.refresh()
        } catch { menuItem.button?.toolTip = error.localizedDescription }
        refreshRecordingControls()
    }

    func prepareForTermination() {
        capture?.cancel()
        speaker.end()
    }

    private func cancelRecording() {
        guard state == .recording else { return }
        state = .idle
        timer?.invalidate()
        timer = nil
        hud.hide()
        capture?.cancel()
        speaker.end()
        capture = nil
        updateState()
    }

    private func endRecording() {
        guard state == .recording else { return }
        beginFinishing()
        capture?.stop()
        speaker.end()
        play(recordingSettings.stopSound)
    }

    private func beginFinishing() {
        guard state == .recording else { return }
        target = NSWorkspace.shared.frontmostApplication
        state = .finishing
        recordedDuration = Date().timeIntervalSince(startedAt)
        timer?.invalidate()
        timer = nil
        hud.hide()
        updateState()
    }

    private func finishRecording(text: String, note: String?) {
        guard state == .finishing else { return }
        timer?.invalidate()
        timer = nil
        capture = nil
        let corrected = store.corrected(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !corrected.isEmpty else {
            state = .idle
            updateState()
            menuItem.button?.toolTip = note ?? L("発話がないため入力しませんでした", "No speech detected")
            return
        }
        let delivered = DictationOutput(settings: store.settings).deliver(
            corrected, copy: copy, paste: pasteAtCursor, insert: { DictationOutput.insert($0, into: self.target) }
        )
        let source = target?.localizedName ?? "KoeTane"
        if store.settings.saveHistory != false {
            store.add(VoiceRecord(date: Date(), text: corrected, model: recordingModel.title,
                                  source: source, duration: recordedDuration))
        }
        state = .idle
        updateState()
        menuItem.button?.toolTip = delivered ? note : L("入力先とアクセシビリティの許可を確認してください。", "Check the focused field and Accessibility access.")
    }

    private func pasteAtCursor() -> Bool {
        guard let target, target.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return false
        }
        if target.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        }
        return KeySender.sendCommandV(to: target.processIdentifier)
    }

    private func fail(_ message: String) {
        timer?.invalidate()
        timer = nil
        capture?.cancel()
        speaker.end()
        capture = nil
        state = .idle
        updateState()
        hud.hide()
        menuItem.button?.toolTip = message
        if recordedDuration == 0 { showToast(message, text: "") }
        log(name, "recording could not finish")
    }

    private func showToast(_ message: String, text: String) {
        guard state == .idle else { return }
        let token = UUID()
        toastID = token
        hud.show(mode: .three)
        hud.update(text: text.isEmpty ? message : text)
        hud.setStatus(text.isEmpty ? L("音声入力", "Dictation") : message)
        DispatchQueue.main.asyncAfter(deadline: .now() + (text.isEmpty ? 5 : 2)) { [weak self] in
            guard let self, self.toastID == token, self.state == .idle else { return }
            self.hud.hide()
        }
    }

    @discardableResult private func copy(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    private func play(_ name: String) {
        guard !name.isEmpty else { return }
        sound = NSSound(contentsOfFile: "/System/Library/Sounds/" + name + ".aiff", byReference: true)
        sound?.play()
    }

    private func updateState() {
        let title: String
        let active: Bool
        switch state {
        case .idle: title = L("録音開始", "Start Recording"); active = true
        case .recording: title = L("録音停止", "Stop Recording"); active = true
        case .authorizing: title = L("準備中", "Preparing…"); active = false
        case .finishing: title = L("文字起こし中", "Transcribing…"); active = false
        }
        recordMenu?.title = title + "  " + store.settings.recordingShortcut.title
        recordMenu?.isEnabled = active
        historyMenu?.title = L("音声入力履歴  ", "Dictation History  ") + store.settings.historyShortcut.title
        menuItem?.button?.image = NSImage(systemSymbolName: state == .finishing ? "ellipsis.circle" : (state == .recording ? "mic.fill" : "mic"),
                                           accessibilityDescription: title)
        menuItem?.button?.contentTintColor = state == .recording ? .systemRed : nil
        workspace?.history.setRecording(title, enabled: active)
        floatingHistory?.setRecording(title, enabled: active)
    }

    @objc private func showHistory() {
        if let panel = historyPanel, panel.isVisible {
            dismissHistory()
            return
        }
        historyTarget = NSWorkspace.shared.frontmostApplication
        historyReturnWindow = historyTarget?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? NSApp.keyWindow : nil
        historySwitcher.rememberFrontmost()
        if historyPanel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            panel.title = L("音声入力履歴", "Dictation History")
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.contentMinSize = NSSize(width: 650, height: 390)
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = true
            panel.isReleasedWhenClosed = false
            let history = VoiceHistoryView(store: store, compact: true)
            history.onEscape = { [weak self] in self?.dismissHistory() }
            history.onRecord = { [weak self] in
                guard let self else { return }
                self.dismissHistory()
                if self.historyTarget?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    self.toggleRecording()
                } else {
                    self.historySwitcher.whenPreviousIsFrontmost { [weak self] in self?.toggleRecording() }
                }
            }
            history.onPaste = { [weak self] text in
                guard let self else { return }
                guard self.copy(text) else { return }
                self.dismissHistory()
                guard self.store.settings.autoPaste else { return }
                if self.historyTarget?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    if self.historyReturnWindow is NSPanel { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) }
                } else {
                    self.historySwitcher.whenPreviousIsFrontmost { [weak self] in
                        guard let pid = self?.historyTarget?.processIdentifier else { return }
                        KeySender.sendCommandV(to: pid)
                    }
                }
            }
            panel.contentView = history
            floatingHistory = history
            historyPanel = panel
        }
        guard let panel = historyPanel else { return }
        let mouse = NSEvent.mouseLocation
        if let frame = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
            let width = min(800, frame.width - 30), height = min(500, frame.height - 30)
            panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height), display: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        floatingHistory?.focusSearch()
        updateState()
    }

    private func dismissHistory() {
        historyPanel?.orderOut(nil)
        if historyTarget?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            historyReturnWindow?.makeKeyAndOrderFront(nil)
        } else {
            historySwitcher.returnToPrevious()
        }
    }
}

final class VoiceWorkspace: NSView {
    let history: VoiceHistoryView
    let preferences: VoicePreferencesView
    private let dictionary: VoiceDictionaryView
    private let tabs = NSSegmentedControl(labels: [L("履歴", "History"), L("設定", "Settings"), L("辞書", "Dictionary")], trackingMode: .selectOne, target: nil, action: nil)

    init(store: VoiceStore) {
        history = VoiceHistoryView(store: store)
        preferences = VoicePreferencesView(store: store)
        dictionary = VoiceDictionaryView(store: store)
        super.init(frame: .zero)
        tabs.segmentStyle = .rounded
        tabs.controlSize = .large
        for i in 0..<3 { tabs.setWidth(104, forSegment: i) }
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0
        let content = NSView()
        for view in [history as NSView, preferences, dictionary] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: content.topAnchor),
                view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor)
            ])
        }
        tabs.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabs)
        addSubview(content)
        NSLayoutConstraint.activate([
            tabs.centerXAnchor.constraint(equalTo: centerXAnchor),
            tabs.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            content.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        select(0)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func tabChanged() { select(tabs.selectedSegment) }
    func select(_ index: Int) {
        tabs.selectedSegment = index
        history.isHidden = index != 0
        preferences.isHidden = index != 1
        dictionary.isHidden = index != 2
        if index == 1 { preferences.refresh() }
        if index == 2 { dictionary.refresh() }
    }
}
