import AppKit
import AVFoundation
import Speech

@MainActor
final class VoiceInput: NSObject {
    let name = "VoiceInput"
    let store = VoiceStore()
    private enum State {
        case idle, authorizing, recording, finishing
        var canCancel: Bool { self == .recording || self == .authorizing }
    }
    var isBusy: Bool { state != .idle }
    var onIdle: (() -> Void)?
    private var state = State.idle {
        didSet {
            if oldValue.canCancel != state.canCancel { updateCancelShortcut() }
            if state == .idle {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isBusy else { return }
                    self.onIdle?()
                }
            }
        }
    }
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
    private var correctionTask: Task<Void, Never>?
    private var pendingAI: AIChoice?
    private var timer: Timer?
    private var sound: NSSound?
    private let speaker = RecordingSpeaker()
    private enum ShortcutAction { case recording, cancel, history }
    private var hotKeys: [ShortcutAction: UInt32] = [:]
    private var gesture = VoiceShortcut.Gesture()
    private var capturingShortcut = false
    private var sessionID = UUID()
    private let inputPreparation = MicrophonePreparation()
    var onOpenSettings: (() -> Void)?
    private var draft: DictationDraft?
    private var failedShortcut = false

    func start() {
        hud.onSettings = { [weak self] in
            if self?.state == .idle { self?.hud.hide() }
            self?.openSettings()
        }
        hud.onRetry = { [weak self] useDefault in
            guard let self, self.state == .idle else { return }
            self.beginRecording(useDefault: useDefault)
        }
        hud.onStop = { [weak self] in self?.toggleRecording() }
        hud.onCancel = { [weak self] in self?.cancelRecording() }
        hud.onAISelection = { AICorrection.shared.select($0) }
        speaker.onChange = { [weak self] in self?.refreshSpeaker() }
        hud.onSpeaker = { [weak self] enabled in self?.changeSpeaker(enabled: enabled) }
        hud.onStartEditing = { [weak self] in
            guard let self, self.state == .recording else { return false }
            self.target = NSWorkspace.shared.frontmostApplication
            self.capture?.beginNewPhrase()
            return true
        }
        hud.onManualEdit = { [weak self] in self?.capture?.beginNewPhrase() }
        hud.onMicrophone = { [weak self] uid in self?.changeMicrophone(uid) }
        menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        NotificationCenter.default.addObserver(self, selector: #selector(connectionsChanged),
                                               name: AICorrection.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                               name: AICorrection.selectionChanged, object: nil)
        rebuildStatusMenu()
        installShortcuts()
        #if KOETANE_HAAS
        HaasEngine.shared.configure(model: store.settings.liveModel, mode: store.settings.performance)
        #endif
        updateState()
    }

    private func rebuildStatusMenu() {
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
    }

    @objc private func selectionChanged() {
        guard state.canCancel, hud.selectedAI != AICorrection.shared.selection else { return }
        refreshAIChoices()
    }

    @objc private func connectionsChanged() {
        if state.canCancel { refreshAIChoices() }
        if correctionTask == nil, let pendingAI, !AICorrection.shared.choices.contains(pendingAI) {
            self.pendingAI = nil
            if state == .finishing { hud.hide() }
        }
    }

    private func refreshAIChoices() {
        let service = AICorrection.shared
        hud.setAIChoices(service.choices, selected: service.selection)
    }

    private func refreshLanguage() {
        NSApp.mainMenu = MainMenu.build()
        rebuildStatusMenu()
        if historyPanel?.isVisible == true { historyPanel?.orderOut(nil) }
        historyPanel = nil
        floatingHistory = nil
        workspace = nil
        hud.refreshLanguage()
        if state == .recording { refreshRecordingControls() }
        updateState()
        onOpenSettings?()
    }

    func makeWorkspace() -> VoiceWorkspace {
        if let workspace { return workspace }
        let view = VoiceWorkspace(store: store)
        view.history.onRecord = { [weak self] in self?.toggleRecording() }
        view.history.onPaste = { [weak self] text in self?.copy(text) }
        view.preferences.canRequestInputPermission = { [weak self] in self?.state == .idle }
        view.preferences.onLanguageChange = { [weak self] in self?.refreshLanguage() }
        view.preferences.onChange = { [weak self] settings in try self?.applySettings(settings) }
        view.preferences.onCapture = { [weak self] active in self?.setShortcutCapture(active) }
        view.preferences.onSound = { [weak self] value in self?.play(value) }
        if failedShortcut { view.preferences.warnShortcutConflict() }
        workspace = view
        updateState()
        return view
    }

    @objc private func openSettings() { onOpenSettings?() }

    private var activeShortcuts: [(ShortcutAction, KeyPath<VoiceSettings, VoiceShortcut>)] {
        var shortcuts: [(ShortcutAction, KeyPath<VoiceSettings, VoiceShortcut>)] = [
            (.recording, \.recordingShortcut), (.history, \.historyShortcut)
        ]
        if state.canCancel { shortcuts.append((.cancel, \.cancelShortcut)) }
        return shortcuts
    }

    private func installShortcuts() {
        failedShortcut = false
        for (key, path) in activeShortcuts {
            installShortcut(store.settings[keyPath: path], key: key)
        }
        updateModifierMonitoring()
    }

    private func installShortcut(_ shortcut: VoiceShortcut, key: ShortcutAction) {
        do { hotKeys[key] = try register(shortcut, key: key) }
        catch {
            failedShortcut = true
            workspace?.preferences.warnShortcutConflict()
            menuItem?.button?.toolTip = shortcut.title + "  " + error.localizedDescription
        }
    }

    private func updateCancelShortcut() {
        guard !capturingShortcut else { return }
        let shortcut = store.settings.cancelShortcut
        if state.canCancel {
            installShortcut(shortcut, key: .cancel)
        } else {
            KeyEventHub.shared.unregisterHotKey(hotKeys.removeValue(forKey: .cancel))
        }
        if shortcut.isModifierOnly { updateModifierMonitoring() }
    }

    private func setShortcutCapture(_ active: Bool) {
        capturingShortcut = active
        if active {
            // Carbon に奪われるキーも、設定中は入力欄に届くようにする。
            for id in hotKeys.values { KeyEventHub.shared.unregisterHotKey(id) }
            hotKeys.removeAll()
            KeyEventHub.shared.stopMonitoringModifiers()
        } else {
            installShortcuts()
        }
    }

    private func register(_ shortcut: VoiceShortcut, key: ShortcutAction) throws -> UInt32? {
        guard !shortcut.isModifierOnly else { return nil }
        guard !shortcut.isPlainEscape else { throw makeError(L("Esc は修飾キーと組み合わせてください。", "Combine Esc with a modifier.")) }
        return try KeyEventHub.shared.registerHotKey(keyCode: shortcut.keyCode, flags: shortcut.flags) { [weak self] in
            guard let self, !self.capturingShortcut else { return }
            self.gesture.interrupt()
            self.performShortcut(key)
        }
    }

    private func performShortcut(_ key: ShortcutAction) {
        switch key {
        case .recording: toggleRecording()
        case .cancel: cancelRecording()
        case .history: showHistory()
        }
    }

    private func updateModifierMonitoring() {
        let settings = store.settings
        let needed = activeShortcuts.contains { settings[keyPath: $0.1].isModifierOnly }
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
        for (key, path) in activeShortcuts {
            let shortcut = store.settings[keyPath: path]
            guard shortcut.conflicts(with: tap) else { continue }
            if shortcut.doubleTap == true && tap.doubleTap != true { return }
            gesture = VoiceShortcut.Gesture()
            performShortcut(key)
            return
        }
    }

    private func applySettings(_ settings: VoiceSettings) throws {
        let muteChanged = (settings.muteSpeakersDuringRecording == true) != (store.settings.muteSpeakersDuringRecording == true)
        if let message = settings.shortcutError { throw makeError(message) }
        var new: [ShortcutAction: UInt32] = [:]
        var changes: [ShortcutAction] = []
        do {
            for (key, path) in activeShortcuts {
                let before = store.settings[keyPath: path]
                let after = settings[keyPath: path]
                guard before != after || (!after.isModifierOnly && hotKeys[key] == nil) else { continue }
                changes.append(key)
                new[key] = try register(after, key: key)
            }
            try store.saveSettings(settings)
            capture?.microphoneGain = settings.microphoneGain(for: recordingModel)
            #if KOETANE_HAAS
            HaasEngine.shared.configure(model: settings.liveModel, mode: settings.performance)
            #endif
            if state.canCancel {
                hud.cancelShortcut = settings.cancelShortcut
                hud.setLayout(mode: settings.transcriptMode, items: settings.barItems)
                if state == .recording { scheduleMeter(for: settings.barItems) }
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
        case .authorizing: cancelRecording()
        case .finishing: break
        }
    }

    private func beginRecording(useDefault: Bool = false) {
        workspace?.preferences.dismissPermissionGuide()
        let id = UUID()
        sessionID = id
        recordedDuration = 0
        menuItem.button?.toolTip = nil
        target = NSWorkspace.shared.frontmostApplication
        recordingSettings = store.settings
        if useDefault { recordingSettings.microphoneUID = "" }
        draft = nil
        recordingModel = recordingSettings.liveModel
        state = .authorizing
        hud.cancelShortcut = recordingSettings.cancelShortcut
        hud.show(mode: recordingSettings.transcriptMode, items: recordingSettings.barItems)
        hud.setStatus(L("マイクの準備中", "Preparing microphone…"))
        updateState()
        #if KOETANE_HAAS
        if !recordingModel.usesAppleSpeech { HaasEngine.shared.prepareForRecording(model: recordingModel) }
        #endif
        SpeechCapture.authorize(model: recordingModel) { [weak self] error in
            guard let self, self.state == .authorizing, self.sessionID == id else { return }
            if let error { self.fail(error); return }
            self.inputPreparation.begin(self.recordingSettings.microphoneUID) { [weak self] result in
                guard let self, self.state == .authorizing, self.sessionID == id else { return }
                switch result {
                case .success(let input): self.startCapture(input: input, rememberDefault: useDefault)
                case .failure(let error): self.inputFailed(error)
                }
            }
        }
    }

    private func startCapture(input: AVAudioEngine, rememberDefault: Bool) {
        let engine = SpeechCapture(input: input)
        engine.microphoneGain = store.settings.microphoneGain(for: recordingModel)
        capture = engine
        do {
            try store.reloadDictionary()
        } catch { log(name, "dictionary read failure") }
        do {
            let mute = store.settings.muteSpeakersDuringRecording == true
            speaker.begin(mute: mute)
            let preview: ((String) -> Void)? = recordingSettings.transcriptMode == .hidden ? nil : { [weak self] text in
                guard let self, self.state == .recording else { return }
                self.hud.showPreview(text)
            }
            try engine.start(model: recordingModel,
                             vocabulary: recordingSettings.replacementsEnabled ? store.vocabulary : [],
                             onPreview: preview, onText: { [weak self] text in
                guard let self, self.state == .recording else { return }
                self.hud.recognize(text)
            }, onProcessing: { [weak self] in
                self?.beginFinishing()
                self?.speaker.end()
            }, onFinish: { [weak self] text, note in
                self?.finishRecording(text: text, note: note)
            })
            startedAt = Date()
            state = .recording
            if rememberDefault {
                var settings = store.settings
                settings.microphoneUID = ""
                saveRecordingPreferences(settings)
            }
            if !mute { play(recordingSettings.startSound) }
            refreshAIChoices()
            refreshRecordingControls()
            scheduleMeter(for: store.settings.barItems)
            updateState()
        } catch { inputFailed(error) }
    }

    private func inputFailed(_ error: Error) {
        let canUseDefault = !recordingSettings.microphoneUID.isEmpty && (error as NSError).code != 3
        log(name, "input start failed (code \((error as NSError).code))")
        fail(error.localizedDescription, offerDefault: canUseDefault)
    }

    private func scheduleMeter(for items: Set<RecordingBarItem>) {
        timer?.invalidate()
        timer = nil
        let waveform = items.contains(.wave)
        capture?.showsWaveform = waveform
        guard waveform || items.contains(.elapsed) else { return }
        let interval = waveform ? store.settings.performance.meterInterval : 1.0
        let meter = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let capture = self.capture else { return }
                let duration = self.recordedDuration + Date().timeIntervalSince(self.startedAt)
                self.hud.update(level: waveform ? capture.meterLevel() : 0, duration: duration, interval: interval)
            }
        }
        meter.tolerance = interval * 0.1
        RunLoop.main.add(meter, forMode: .common)
        timer = meter
        meter.fire()
    }

    private func endSegment() {
        recordedDuration += Date().timeIntervalSince(startedAt)
        timer?.invalidate()
        timer = nil
    }

    private func changeSpeaker(enabled: Bool) {
        guard state == .recording else { return }
        speaker.setMuted(!enabled)
        refreshSpeaker()
        // 録音バーでの明示的な操作だけを保存する。Mac の音量変更や機器の切り替えでは上書きしない。
        var settings = store.settings
        settings.muteSpeakersDuringRecording = !enabled
        do {
            try store.saveSettings(settings)
            workspace?.preferences.refreshSpeakerSetting()
        } catch {
            menuItem.button?.toolTip = L("スピーカーの設定を保存できませんでした。", "Couldn’t save the speaker setting.")
        }
    }

    private func refreshSpeaker() {
        guard state == .recording else { return }
        hud.updateSpeaker(muted: speaker.isMuted, available: speaker.isAvailable, partial: speaker.isPartial)
    }

    private func refreshRecordingControls() {
        guard state == .recording else { return }
        hud.showRecording(microphoneUID: recordingSettings.microphoneUID, usesAppleSpeech: recordingModel.usesAppleSpeech)
        refreshSpeaker()
    }

    private func changeMicrophone(_ uid: String) {
        guard state == .recording, let capture else { return }
        inputPreparation.cancel()
        guard uid != recordingSettings.microphoneUID else { return }
        inputPreparation.begin(uid) { [weak self, weak capture] result in
            guard let self, let capture, self.state == .recording, self.capture === capture else { return }
            do {
                try capture.switchMicrophone(to: result.get())
                self.recordingSettings.microphoneUID = uid
                var settings = self.store.settings
                settings.microphoneUID = uid
                self.saveRecordingPreferences(settings)
            } catch {
                self.refreshRecordingControls()
                if self.state == .recording { self.hud.showMicrophoneError() }
                self.menuItem.button?.toolTip = error.localizedDescription
            }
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
        inputPreparation.cancel()
        correctionTask?.cancel()
        capture?.cancel()
        speaker.end()
        hud.hide()
    }

    private func cancelRecording() {
        guard state.canCancel else { return }
        inputPreparation.cancel()
        state = .idle
        draft = nil
        pendingAI = nil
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
        inputPreparation.cancel()
        draft = hud.finishEditing()
        if draft == nil { target = NSWorkspace.shared.frontmostApplication }
        pendingAI = hud.selectedAI
        state = .finishing
        endSegment()
        if let pendingAI {
            hud.showProcessing(pendingAI)
        } else {
            hud.hide()
        }
        updateState()
    }

    private func finishRecording(text: String, note: String?) {
        guard state == .finishing else { return }
        timer?.invalidate()
        timer = nil
        capture = nil
        let merged = draft?.inserting(text) ?? text
        draft = nil
        let original = merged.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let choice = pendingAI, !original.isEmpty else {
            deliverTranscript(original, note: note)
            return
        }
        hud.showProcessing(choice, transcript: original)
        correctionTask = Task { [weak self] in
            do {
                let corrected = try await AICorrection.shared.correct(original, using: choice)
                guard !Task.isCancelled else { return }
                self?.deliverTranscript(corrected, note: note)
            } catch {
                guard !Task.isCancelled else { return }
                let fallback = L("AI補正前の文章を使いました。", "Used the original transcript. ")
                self?.deliverTranscript(original, note: fallback + AIError(error).localizedDescription)
            }
        }
        updateState()
    }

    // 辞書の語句は送信せず、最後にこの Mac で置換する。
    private func deliverTranscript(_ text: String, note: String?) {
        guard state == .finishing else { return }
        hud.hide()
        correctionTask = nil
        pendingAI = nil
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
            store.add(VoiceRecord(date: Date(), text: corrected, model: recordingModel.rawValue,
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

    private func fail(_ message: String, offerDefault: Bool = false) {
        inputPreparation.cancel()
        timer?.invalidate()
        timer = nil
        capture?.cancel()
        speaker.end()
        capture = nil
        state = .idle
        updateState()
        hud.hide()
        menuItem.button?.toolTip = message
        guard recordedDuration == 0 else { return }
        hud.showFailure(message, offerDefault: offerDefault)
        let id = sessionID
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.sessionID == id, self.state == .idle else { return }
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
        case .authorizing: title = L("録音の準備を取り消す", "Cancel preparation"); active = true
        case .finishing:
            title = pendingAI?.correctionTitle ?? L("文字起こし中", "Transcribing…")
            active = false
        }
        recordMenu?.title = title + "  " + store.settings.recordingShortcut.title
        recordMenu?.isEnabled = active
        historyMenu?.title = L("音声入力履歴  ", "Dictation History  ") + store.settings.historyShortcut.title
        menuItem?.length = correctionTask == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        menuItem?.button?.imagePosition = correctionTask == nil ? .imageOnly : .imageLeading
        menuItem?.button?.title = correctionTask == nil ? "" : " AI…"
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
    #if KOETANE_RELEASE
    private let updates = NSPopUpButton(frame: .zero, pullsDown: true)
    #endif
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
        #if KOETANE_RELEASE
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let menu = AppUpdates.shared.makeMenu()
        menu.insertItem(withTitle: "v" + version, action: nil, keyEquivalent: "", at: 0)
        updates.menu = menu
        updates.controlSize = .small
        updates.toolTip = L("アップデート", "Updates")
        updates.setAccessibilityLabel(updates.toolTip)
        updates.translatesAutoresizingMaskIntoConstraints = false
        addSubview(updates)
        NSLayoutConstraint.activate([
            updates.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            updates.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -30)
        ])
        #endif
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

    /// 初回表示では設定の実寸に合わせる。手動リサイズやタブの切り替えでは変更しない。
    func fitSettings(in window: NSWindow, visibleFrame: NSRect) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        func requiredHeight() -> CGFloat {
            window.layoutIfNeeded()
            layoutSubtreeIfNeeded()
            return ceil(window.frame.height + preferences.heightToFit)
        }
        var height = requiredHeight()
        if height > visibleFrame.height && frame.width < 840 && visibleFrame.width >= 840 {
            frame.size.width = min(960, visibleFrame.width)
            frame.origin.x = min(max(visibleFrame.minX, window.frame.midX - frame.width / 2), visibleFrame.maxX - frame.width)
            window.setFrame(frame, display: false)
            height = requiredHeight()
        }
        frame.size.height = min(height, visibleFrame.height)
        frame.origin.y = min(max(visibleFrame.minY, window.frame.midY - frame.height / 2), visibleFrame.maxY - frame.height)
        window.setFrame(frame.integral, display: true)
    }

    func select(_ index: Int) {
        tabs.selectedSegment = index
        history.isHidden = index != 0
        preferences.isHidden = index != 1
        #if KOETANE_RELEASE
        updates.isHidden = index != 1
        #endif
        dictionary.isHidden = index != 2
        if index == 0 { history.refreshIfNeeded() }
        if index == 1 { preferences.refresh() }
        if index == 2 { dictionary.refresh() }
    }
}
