import AppKit

final class VoiceHUD: NSObject, ThemeObserver {
    private let panel: DictationPanel
    private let preview = DictationTextView(usingTextLayoutManager: false)
    private let transcriptBackground = NSView()
    private lazy var scroll = preview.embedInScrollView(frame: NSRect(x: 16, y: 43, width: 528, height: 20))
    private let settings = RecordingButton(symbol: "gearshape", label: L("設定を開く", "Open Settings"))
    private let cancel = RecordingButton(title: RecordingBarItem.cancelTitle)
    private let microphone = RecordingPicker()
    private let closeError = RecordingButton(title: "")
    private let retryInput = RecordingButton(title: "")
    private let defaultInput = RecordingButton(title: "")
    var onRetry: ((Bool) -> Void)?
    private let aiPicker = RecordingPicker()
    private var aiChoices: [AIChoice] = []
    private var hasAIChoices = false
    private var microphoneNames: [String] = []
    private var microphoneUIDs: [String] = []
    var onAISelection: ((AIChoice?) -> Void)?
    var selectedAI: AIChoice? {
        guard !aiPicker.isHidden else { return nil }
        return aiPicker.selectedItem?.representedObject as? AIChoice
    }
    private let speaker = RecordingButton(title: L("スピーカー ON", "Speaker on"), toggle: true)
    var cancelShortcut: VoiceShortcut = .cancel {
        didSet { updateCancelLabel() }
    }
    var onSpeaker: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onMicrophone: ((String) -> Void)?
    var onStartEditing: (() -> Bool)?
    var onManualEdit: (() -> Void)?
    private var insertionIndex: Int?
    private var previewOffset: Int?
    private var lastSecond = 0
    private var isEditing: Bool { panel.editing }
    private var maxHeight: CGFloat = 500
    private var currentText = ""
    private var provisionalText: String?
    private var mode = VoicePreviewMode.full
    private var barItems = Set(RecordingBarItem.allCases)
    private var visibleFrame = NSRect(x: 0, y: 0, width: 960, height: 680)
    private var showingControls = false
    private var usesAppleSpeech = true
    private var inlineText = false
    var onSettings: (() -> Void)?
    private let status = NSTextField(labelWithString: "")
    private let elapsed = NSTextField(labelWithString: "0:00")
    private let wave = VoiceWaveform()
    private let micIcon = NSButton()
    private let processing = CorrectionProgressView()
    var onStop: (() -> Void)?

    override init() {
        panel = DictationPanel(contentRect: NSRect(x: 0, y: 0, width: 698, height: 78),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 20
        root.layer?.borderWidth = 1
        panel.contentView = root

        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.autoresizingMask = []
        preview.drawsBackground = false
        preview.isEditable = false
        preview.isSelectable = false
        preview.textContainer?.lineFragmentPadding = 0
        preview.configureTranscript()
        transcriptBackground.wantsLayer = true
        transcriptBackground.layer?.cornerRadius = 9
        root.addSubview(transcriptBackground)
        settings.target = self
        settings.action = #selector(openSettings)
        status.font = .systemFont(ofSize: 12, weight: .semibold)
        status.textColor = .secondaryLabelColor
        elapsed.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        elapsed.textColor = .secondaryLabelColor
        micIcon.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: L("録音を停止", "Stop recording"))
        micIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        micIcon.contentTintColor = .systemRed
        micIcon.isBordered = false
        micIcon.target = self
        micIcon.action = #selector(stopRecording)
        micIcon.toolTip = L("録音を停止", "Stop recording")
        micIcon.frame = NSRect(x: 6, y: 6, width: 32, height: 32)
        updateCancelLabel()
        for button in [cancel, microphone, speaker] {
            button.controlSize = .small
            button.target = self
        }
        aiPicker.highlightSelection = true
        aiPicker.target = self
        aiPicker.action = #selector(changeAI)
        aiPicker.isBordered = false
        aiPicker.setAccessibilityLabel(L("AI文章補正", "AI text correction"))
        microphone.isBordered = false
        cancel.isCancel = true
        cancel.action = #selector(cancelRecording)
        microphone.action = #selector(changeMicrophone)
        microphone.setAccessibilityLabel(L("入力マイク", "Microphone"))
        microphone.cell?.lineBreakMode = .byTruncatingTail
        speaker.action = #selector(changeSpeaker)
        preview.startEditing = { [weak self] in self?.beginEditing() ?? false }
        preview.selectionReady = { [weak self] in self?.expandEditor() }
        preview.onManualEdit = { [weak self] in self?.onManualEdit?() }
        preview.onLayoutChange = { [weak self] in self?.resizeEditor() }
        preview.confirm = { [weak self] in self?.onStop?() }
        refreshEditorHint()
        for view in [micIcon, wave, status, elapsed, scroll, settings, cancel, microphone, speaker, aiPicker] {
            root.addSubview(view)
        }
        for button in [closeError, retryInput, defaultInput] {
            button.target = self
            button.isHidden = true
            root.addSubview(button)
        }
        closeError.action = #selector(dismissError)
        retryInput.action = #selector(retryRecording)
        defaultInput.action = #selector(useDefaultInput)
        root.addSubview(processing)
        status.lineBreakMode = .byTruncatingTail
        #if KOETANE_HAAS
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPlaceholder),
                                               name: HaasEngine.statusChanged, object: nil)
        #endif
        Style.observe(self)
    }

    func applyTheme() {
        processing.refresh()
        panel.contentView?.layer?.backgroundColor = Style.surface.withAlphaComponent(0.98).cgColor
        panel.contentView?.layer?.borderColor = Style.border.cgColor
        transcriptBackground.layer?.backgroundColor = Style.accent.blended(withFraction: 0.68, of: .black)?.cgColor
        transcriptBackground.isHidden = !Style.theme.palette.light || scroll.isHidden
        wave.refreshColor()
        for view in [cancel, speaker, microphone, aiPicker, settings] {
            view.needsDisplay = true
        }
    }

    private func updateCancelLabel() {
        let title = L("録音をキャンセル", "Cancel recording")
        cancel.setAccessibilityLabel(title)
        cancel.toolTip = "\(title) (\(cancelShortcut.title))"
        cancel.setAccessibilityHelp(cancel.toolTip)
    }

    func show(mode: VoicePreviewMode, items: Set<RecordingBarItem> = Set(RecordingBarItem.allCases)) {
        processing.stop()
        for button in [closeError, retryInput, defaultInput] { button.isHidden = true }
        self.mode = mode
        barItems = items
        insertionIndex = nil
        showingControls = false
        currentText = ""
        provisionalText = nil
        hasAIChoices = false
        aiPicker.selectItem(at: 0)
        status.stringValue = L("準備中", "Preparing…")
        lastSecond = 0
        elapsed.stringValue = "0:00"
        micIcon.isEnabled = true
        micIcon.toolTip = L("準備を取り消す", "Cancel preparation")
        micIcon.setAccessibilityLabel(micIcon.toolTip)
        wave.reset()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let frame = screen?.visibleFrame { visibleFrame = frame }
        maxHeight = visibleFrame.height - 106
        layoutRecordingControls()
        panel.orderFrontRegardless()
    }

    private func layoutRecordingControls() {
        let layout = RecordingBarLayout(items: barItems, mode: mode, availableWidth: visibleFrame.width - 32,
                                        hasAI: hasAIChoices)
        aiPicker.isHidden = !showingControls || layout.aiFrame == nil
        if let frame = layout.aiFrame { aiPicker.frame = frame }
        inlineText = layout.inlineText
        let controls: [(RecordingBarItem, NSView)] = [
            (.cancel, cancel), (.wave, wave), (.elapsed, elapsed),
            (.speaker, speaker), (.microphone, microphone), (.preferences, settings)
        ]
        for (item, view) in controls {
            view.isHidden = !showingControls || layout.frames[item] == nil
            if let frame = layout.frames[item] { view.frame = frame }
        }
        if wave.isHidden { wave.reset() }
        let width = layout.width
        micIcon.isHidden = showingControls && !barItems.isEmpty
        status.isHidden = showingControls || width < 230 || inlineText || (currentText.isEmpty && mode != .hidden)
        status.frame = NSRect(x: micIcon.frame.maxX + 10, y: 13, width: max(0, width - micIcon.frame.maxX - 22), height: 18)
        panel.setFrame(NSRect(x: floor(visibleFrame.midX - width / 2), y: visibleFrame.minY + 24,
                              width: width, height: panel.frame.height), display: false)
        if isEditing {
            resizeEditor()
        } else {
            update(text: currentText, insertion: insertionIndex, forceLayout: true)
        }
    }

    func setAIChoices(_ choices: [AIChoice], selected: AIChoice? = nil) {
        let layoutChanged = hasAIChoices != !choices.isEmpty
        hasAIChoices = !choices.isEmpty
        if choices != aiChoices || aiPicker.numberOfItems == 0 {
            aiChoices = choices
            aiPicker.removeAllItems()
            aiPicker.addItem(withTitle: L("AI補正 オフ", "AI correction off"))
            for (choice, title) in zip(choices, AIChoice.menuTitles(for: choices)) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = choice
                aiPicker.menu?.addItem(item)
            }
        }
        let index = selected.flatMap { choices.firstIndex(of: $0) }
        aiPicker.selectItem(at: index.map { $0 + 1 } ?? 0)
        updateAIHint()
        guard layoutChanged else { return }
        if showingControls { layoutRecordingControls() }
    }

    @objc private func changeAI() {
        guard showingControls || isEditing, !aiPicker.isHidden else { return }
        onAISelection?(selectedAI)
        updateAIHint()
    }

    private func updateAIHint() {
        let choice = aiPicker.selectedItem?.representedObject as? AIChoice
        aiPicker.displayTitle = choice?.model.name
        aiPicker.toolTip = choice.map { $0.title + L("・次回も使用します", " · Also used for future recordings") }
            ?? L("選んだモデルは次回の録音にも使います。", "The selected model will also be used for future recordings.")
        aiPicker.needsDisplay = true
    }

    func refreshLanguage() {
        processing.refresh()
        refreshEditorHint()
        cancel.title = RecordingBarItem.cancelTitle
        updateCancelLabel()
        micIcon.toolTip = L("録音を停止", "Stop recording")
        micIcon.setAccessibilityLabel(micIcon.toolTip)
        microphone.setAccessibilityLabel(L("入力マイク", "Microphone"))
        settings.toolTip = L("設定を開く", "Open Settings")
        settings.setAccessibilityLabel(settings.toolTip)
        aiPicker.setAccessibilityLabel(L("AI文章補正", "AI text correction"))
        if aiPicker.numberOfItems > 0 { aiPicker.item(at: 0)?.title = L("AI補正 オフ", "AI correction off") }
        updateAIHint()
    }

    func showRecording(microphoneUID: String, usesAppleSpeech: Bool) {
        self.usesAppleSpeech = usesAppleSpeech
        showingControls = true
        micIcon.isEnabled = true
        micIcon.toolTip = L("録音を停止", "Stop recording")
        micIcon.setAccessibilityLabel(micIcon.toolTip)
        layoutRecordingControls()
        let devices = AudioDevices.inputs()
        let names = [L("標準マイク", "Default mic")] + devices.map(\.name)
        let uids = [""] + devices.map(\.uid)
        if names != microphoneNames || uids != microphoneUIDs {
            microphoneNames = names
            microphoneUIDs = uids
            microphone.removeAllItems()
            for (uid, name) in zip(uids, names) {
                let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                item.representedObject = uid
                microphone.menu?.addItem(item)
            }
        }
        let selected = uids.firstIndex(of: microphoneUID) ?? 0
        microphone.selectItem(at: selected)
        microphone.selectedItem?.title = names[selected]
        microphone.toolTip = microphone.titleOfSelectedItem
        microphone.needsDisplay = true
    }

    func updateSpeaker(muted: Bool, available: Bool, partial: Bool = false) {
        speaker.isEnabled = available
        if !available {
            speaker.title = L("操作不可", "Unavailable")
        } else if muted {
            speaker.title = partial ? L("一部消音", "Partial") : L("スピーカー OFF", "Speaker off")
        } else {
            speaker.title = L("スピーカー ON", "Speaker on")
        }
        speaker.allowsMixedState = muted && partial
        speaker.state = muted ? (partial ? .mixed : .off) : .on
        if partial {
            speaker.toolTip = L("消音できない出力装置があります。", "Some audio outputs cannot be muted.")
            return
        }
        speaker.toolTip = available
            ? L("スピーカー音を切り替え、次回以降の録音にも適用します。", "Toggle speaker audio for this and future recordings.")
            : L("この出力装置は消音に対応していません。", "This output device does not support muting.")
    }

    @objc private func changeSpeaker() { onSpeaker?(speaker.allowsMixedState || speaker.state == .on) }

    func showMicrophoneError() {
        microphone.selectedItem?.title = L("切替失敗", "Mic error")
        let item = microphone.selectedItem
        let name = microphone.toolTip
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak item] in
            if let name { item?.title = name }
        }
    }

    @objc private func cancelRecording() { onCancel?() }
    @objc private func changeMicrophone() {
        microphone.toolTip = microphone.titleOfSelectedItem
        if let uid = microphone.selectedItem?.representedObject as? String { onMicrophone?(uid) }
    }

    private func refreshEditorHint() {
        preview.toolTip = L("録音したまま編集できます。範囲を選んで話すと、その部分を置き換えます。",
                            "Edit while recording. Select text and speak to replace it.")
        preview.setAccessibilityLabel(L("文字起こし", "Transcript"))
    }

    private func beginEditing() -> Bool {
        guard showingControls, provisionalText == nil, !scroll.isHidden, onStartEditing?() == true else { return false }
        panel.editing = true
        if currentText.isEmpty { preview.string = "" }
        preview.isEditable = true
        preview.isSelectable = true
        panel.makeKey()
        panel.makeFirstResponder(preview)
        return true
    }

    private func expandEditor() {
        guard isEditing else { return }
        let draft = DictationDraft.fromPreview(preview.string, selection: preview.selectedRange(),
                                               fullText: currentText, start: previewOffset)
        preview.resetSpeech()
        if preview.string != draft.text { preview.string = draft.text }
        preview.setSelectedRange(draft.selection)
        resizeEditor()
    }

    /// 先頭の仮表示は編集や貼り付けに使う本文に含めない。
    func showPreview(_ text: String) {
        guard showingControls, !isEditing, currentText.isEmpty, mode != .hidden else { return }
        provisionalText = text
        update(text: "", forceLayout: true)
    }

    func recognize(_ text: String) {
        if isEditing { preview.applySpeech(text) }
        else { update(text: text) }
    }

    func finishEditing() -> DictationDraft? {
        guard isEditing else { return nil }
        let draft = preview.finalDraft()
        closeEditor()
        return draft
    }

    private func closeEditor() {
        preview.resetSpeech()
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow { panel.resignKey() }
        panel.editing = false
        preview.isEditable = false
        preview.isSelectable = false
        currentText = preview.string
    }

    func setLayout(mode: VoicePreviewMode, items: Set<RecordingBarItem>) {
        guard self.mode != mode || barItems != items else { return }
        self.mode = mode
        barItems = items
        if panel.isVisible { layoutRecordingControls() }
    }

    func showProcessing(_ choice: AIChoice, transcript: String? = nil) {
        showingControls = false
        for view in [micIcon, wave, status, elapsed, settings, cancel, microphone, speaker, aiPicker] {
            view.isHidden = true
        }
        // 補正結果の行数が変わっても、録音停止時の位置と高さを保つ。
        if let transcript, transcript != currentText {
            update(text: transcript, keepingHeight: true)
        } else if currentText.isEmpty {
            preview.string = ""
        }
        wave.reset()
        processing.show(choice, width: panel.frame.width, inline: inlineText)
    }

    @objc private func refreshPlaceholder() {
        guard showingControls, !usesAppleSpeech, currentText.isEmpty, panel.isVisible else { return }
        update(text: "", forceLayout: true)
    }

    private var placeholder: String {
        if !showingControls { return L("マイクの準備中…", "Preparing microphone…") }
        #if KOETANE_HAAS
        if !usesAppleSpeech && HaasEngine.shared.status == .loading {
            return L("録音中 · Haasを準備しています…", "Recording · Preparing Haas…")
        }
        #endif
        return L("話してください…", "Start speaking…")
    }

    func update(text: String, keepingHeight: Bool = false, insertion: Int? = nil, forceLayout: Bool = false) {
        guard !isEditing, forceLayout || insertion != insertionIndex || text != currentText else { return }
        insertionIndex = insertion
        currentText = text
        if !text.isEmpty { provisionalText = nil }
        guard showTranscript() else { return }
        let value = text.isEmpty ? (provisionalText ?? placeholder) : text
        let follow = scroll.documentVisibleRect.maxY >= preview.bounds.height - 3 || mode != .full
        let oldOrigin = scroll.contentView.bounds.origin
        if mode == .full {
            previewOffset = nil
            preview.updateFullPreview(value)
        } else {
            let fragment = TranscriptPreview(value, insertion: insertion)
            previewOffset = fragment.offset
            preview.string = fragment.text
        }
        fitTranscript(keepingHeight: keepingHeight)
        guard let layout = preview.layoutManager else { return }
        let height = scroll.contentSize.height
        let bottom = max(0, preview.bounds.height - height)
        var yOffset = follow ? bottom : min(oldOrigin.y, bottom)
        if let insertion, insertion > 0, insertion < value.utf16.count {
            let glyph = layout.glyphIndexForCharacter(at: insertion - (previewOffset ?? 0) - 1)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            yOffset = min(bottom, max(0, line.midY - height / 2))
        } else if insertion == 0 {
            yOffset = 0
        }
        let origin = NSPoint(x: 0, y: yOffset)
        guard scroll.contentView.bounds.origin != origin else { return }
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func showTranscript() -> Bool {
        scroll.isHidden = mode == .hidden
        transcriptBackground.isHidden = !Style.theme.palette.light || scroll.isHidden
        if scroll.isHidden {
            if panel.firstResponder === preview { panel.makeFirstResponder(nil) }
            setHeight(44)
            return false
        }
        scroll.hasVerticalScroller = mode == .full
        return true
    }

    private func resizeEditor() {
        guard isEditing, showTranscript() else { return }
        fitTranscript(keepingHeight: false)
        preview.scrollRangeToVisible(preview.selectedRange())
    }

    // 編集中は文字列や選択範囲を入れ直さず、表示領域だけを伸縮する。
    private func fitTranscript(keepingHeight: Bool) {
        let left: CGFloat = inlineText ? 46 : 16
        let width = panel.frame.width - left - 16
        if scroll.frame.width != width { scroll.frame.size.width = width }
        let textWidth = scroll.contentSize.width
        if preview.frame.width != textWidth { preview.setFrameSize(NSSize(width: textWidth, height: preview.frame.height)) }
        let size = preview.transcriptHeights(lineLimit: mode.lineLimit, maxHeight: maxHeight)
        let height = keepingHeight ? scroll.frame.height : size.visible
        let bottom: CGFloat = Style.theme.palette.light ? 47 : 43
        if !keepingHeight { setHeight(inlineText ? max(44, height + 12) : height + bottom + 12) }
        let y = inlineText ? floor((panel.frame.height - height) / 2) : bottom
        // 同じ行に文字が増えただけなら、録音バーの再配置とテキストの再レイアウトを避ける。
        let frame = NSRect(x: left, y: y, width: width, height: height)
        if scroll.frame != frame { scroll.frame = frame }
        let background = frame.insetBy(dx: -7, dy: -5)
        if transcriptBackground.frame != background { transcriptBackground.frame = background }
        if preview.minSize.height != height { preview.minSize = NSSize(width: 0, height: height) }
        let documentSize = NSSize(width: textWidth, height: max(height, size.document))
        if preview.frame.size != documentSize { preview.setFrameSize(documentSize) }
    }

    private func setHeight(_ height: CGFloat) {
        var frame = panel.frame
        frame.size.height = height
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    @objc private func openSettings() { onSettings?() }

    func update(level: Float, duration: TimeInterval, interval: TimeInterval) {
        if !wave.isHidden { wave.push(level, interval: interval) }
        let seconds = Int(duration)
        guard !elapsed.isHidden, lastSecond != seconds else { return }
        lastSecond = seconds
        elapsed.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    func setStatus(_ text: String) {
        status.stringValue = text
        micIcon.isEnabled = true
        micIcon.toolTip = L("準備を取り消す", "Cancel preparation")
        micIcon.setAccessibilityLabel(micIcon.toolTip)
        wave.reset()
    }
    func hide() {
        if isEditing { closeEditor() }
        processing.stop()
        wave.reset()
        panel.orderOut(nil)
        currentText = ""
        provisionalText = nil
        preview.string = ""
    }
    func showFailure(_ message: String, offerDefault: Bool) {
        show(mode: .three)
        update(text: message)
        micIcon.isHidden = true
        status.isHidden = true
        closeError.title = L("閉じる", "Close")
        retryInput.title = L("再試行", "Retry")
        defaultInput.title = L("標準マイクで開始", "Use default mic")
        defaultInput.toolTip = L("録音が始まったら標準マイクを次回からも使います。",
                                 "Remember the default mic once recording starts.")
        let actions: [(RecordingButton, CGFloat)] = [(settings, 28), (retryInput, 68), (defaultInput, 122)]
        var right = panel.frame.width - 14
        for (button, width) in actions where button !== defaultInput || offerDefault {
            button.isHidden = false
            button.frame = NSRect(x: right - width, y: 8, width: width, height: 28)
            right -= width + 6
        }
        closeError.frame = NSRect(x: 14, y: 8, width: 66, height: 28)
        closeError.isHidden = false
    }

    @objc private func dismissError() { hide() }
    @objc private func retryRecording() { onRetry?(false) }
    @objc private func useDefaultInput() { onRetry?(true) }
    @objc private func stopRecording() {
        if showingControls { onStop?() } else { onCancel?() }
    }
}

/// 中央が現在の音量。左右に向かって過去の音量を並べる。
private final class VoiceWaveform: NSView {
    private let tint = CAGradientLayer()
    private let strokes = CAShapeLayer()
    private var levels = [CGFloat](repeating: 0, count: 8)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        strokes.lineCap = .round
        strokes.strokeColor = NSColor.black.cgColor
        strokes.fillColor = nil
        tint.mask = strokes
        tint.startPoint = CGPoint(x: 0, y: 0.5)
        tint.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(tint)
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshColor() {
        let color = Style.accent
        let edge = color.withAlphaComponent(0.35).cgColor
        tint.colors = [edge, color.cgColor, color.cgColor, edge]
    }

    override func layout() {
        super.layout()
        guard tint.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        strokes.frame = tint.bounds
        strokes.lineWidth = min(2.6, bounds.width / 45)
        strokes.removeAllAnimations()
        strokes.path = waveformPath()
        CATransaction.commit()
    }

    func reset() {
        strokes.removeAllAnimations()
        levels = Array(repeating: 0, count: levels.count)
        strokes.path = waveformPath()
    }

    func push(_ value: Float, interval: TimeInterval) {
        let level = CGFloat(value)
        guard !levels.allSatisfy({ $0 == level }) else { return }
        levels.removeLast()
        levels.insert(level, at: 0)
        let path = waveformPath()
        // 音量を読む間隔のまま、描画の中間フレームは Core Animation に任せる。
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // 棒の長さをアニメーションさせず、前後の波形を短く重ねる。
            let fade = CATransition()
            fade.type = .fade
            fade.duration = min(0.1, interval * 0.85)
            strokes.add(fade, forKey: "transition")
        } else {
            let motion = CABasicAnimation(keyPath: "path")
            motion.fromValue = strokes.presentation()?.path ?? strokes.path
            motion.toValue = path
            motion.duration = interval * 1.2
            motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
            strokes.add(motion, forKey: "level")
        }
        strokes.path = path
    }

    private func waveformPath() -> CGPath {
        let path = CGMutablePath()
        let radius = (levels.count - 1) * 2
        let spacing = bounds.width / CGFloat(2 * radius + 1)
        let amplitude = max(0, (bounds.height - strokes.lineWidth) / 2)
        for index in -radius...radius {
            let distance = abs(index)
            let sample = distance / 2
            let level = (levels[sample] + levels[(distance + 1) / 2]) / 2
            let taper = 1 - 0.82 * pow(CGFloat(distance) / CGFloat(radius), 2)
            let halfHeight = max(0.05, amplitude * level * taper)
            let x = bounds.midX + CGFloat(index) * spacing
            path.move(to: CGPoint(x: x, y: bounds.midY - halfHeight))
            path.addLine(to: CGPoint(x: x, y: bounds.midY + halfHeight))
        }
        return path
    }
}
