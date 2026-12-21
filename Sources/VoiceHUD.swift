import AppKit

final class VoiceHUD: NSObject, ThemeObserver {
    private let panel: DictationPanel
    private let preview = DictationTextView(usingTextLayoutManager: false)
    private lazy var scroll = preview.embedInScrollView(frame: NSRect(x: 16, y: 43, width: 528, height: 20))
    private let settings = RecordingButton(symbol: "gearshape", label: L("設定を開く", "Open Settings"))
    private let cancel = RecordingButton(title: RecordingBarItem.cancelTitle)
    private let microphone = RecordingPicker()
    private let aiPicker = RecordingPicker()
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
    var onPause: (() -> Bool)?
    var onResume: (() -> Void)?
    var onConfirm: (() -> Void)?
    private let resume = RecordingButton(title: "")
    private let confirm = RecordingButton(title: "", toggle: true)
    private var insertionIndex: Int?
    private var previewOffset: Int?
    private var lastSecond = 0
    private var isEditing: Bool { panel.editing }
    private var maxHeight: CGFloat = 500
    private var currentText = ""
    private var mode = VoicePreviewMode.three
    private var barItems = Set(RecordingBarItem.allCases)
    private var visibleFrame = NSRect(x: 0, y: 0, width: 960, height: 680)
    private var showingControls = false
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
        preview.font = .systemFont(ofSize: 15)
        preview.textColor = .labelColor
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
        resume.target = self
        resume.action = #selector(resumeRecording)
        confirm.target = self
        confirm.action = #selector(confirmEditing)
        for button in [resume, confirm] {
            button.isHidden = true
            root.addSubview(button)
        }
        preview.startEditing = { [weak self] in self?.beginEditing() ?? false }
        preview.selectionReady = { [weak self] in self?.expandEditor() }
        preview.confirm = { [weak self] in self?.onConfirm?() }
        NotificationCenter.default.addObserver(self, selector: #selector(updateEditorLabels),
            name: NSTextView.didChangeSelectionNotification, object: preview)
        refreshEditorHint()
        for view in [micIcon, wave, status, elapsed, scroll, settings, cancel, microphone, speaker, aiPicker] {
            root.addSubview(view)
        }
        root.addSubview(processing)
        status.lineBreakMode = .byTruncatingTail
        Style.observe(self)
    }

    func applyTheme() {
        processing.refresh()
        panel.contentView?.layer?.backgroundColor = Style.surface.withAlphaComponent(0.98).cgColor
        panel.contentView?.layer?.borderColor = Style.border.cgColor
        for view in [wave, cancel, speaker, microphone, aiPicker, settings] {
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
        self.mode = mode
        barItems = items
        insertionIndex = nil
        showingControls = false
        currentText = ""
        setAIChoices([])
        status.stringValue = L("準備中", "Preparing…")
        lastSecond = 0
        elapsed.stringValue = "0:00"
        micIcon.isEnabled = false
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
                                        hasAI: aiPicker.numberOfItems > 1)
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
        let width = layout.width
        micIcon.isHidden = showingControls && !barItems.isEmpty
        status.isHidden = showingControls || width < 230 || inlineText || (currentText.isEmpty && mode != .hidden)
        status.frame = NSRect(x: micIcon.frame.maxX + 10, y: 13, width: max(0, width - micIcon.frame.maxX - 22), height: 18)
        panel.setFrame(NSRect(x: floor(visibleFrame.midX - width / 2), y: visibleFrame.minY + 24,
                              width: width, height: panel.frame.height), display: false)
        update(text: currentText, insertion: insertionIndex, forceLayout: true)
    }

    func setAIChoices(_ choices: [AIChoice], selected: AIChoice? = nil) {
        aiPicker.removeAllItems()
        aiPicker.addItem(withTitle: L("AI補正 オフ", "AI correction off"))
        for (choice, title) in zip(choices, AIChoice.menuTitles(for: choices)) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = choice
            aiPicker.menu?.addItem(item)
        }
        let index = selected.flatMap { choices.firstIndex(of: $0) }
        aiPicker.selectItem(at: index.map { $0 + 1 } ?? 0)
        updateAIHint()
        if isEditing { layoutEditor() }
        else if showingControls { layoutRecordingControls() }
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
        updateEditorLabels()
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

    func showRecording(microphoneUID: String) {
        showingControls = true
        micIcon.isEnabled = true
        layoutRecordingControls()
        microphone.removeAllItems()
        for (uid, name) in [("", L("標準マイク", "Default mic"))] + AudioDevices.inputs().map({ ($0.uid, $0.name) }) {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = uid
            microphone.menu?.addItem(item)
            if uid == microphoneUID { microphone.select(item) }
        }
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
        preview.toolTip = L("クリックして一時停止し、文章を編集します。", "Click to pause recording and edit the transcript.")
        preview.setAccessibilityLabel(L("文字起こし", "Transcript"))
    }

    private func beginEditing() -> Bool {
        guard showingControls, !currentText.isEmpty, onPause?() == true else { return false }
        showingControls = false
        panel.editing = true
        preview.isEditable = true
        preview.isSelectable = true
        panel.makeKey()
        panel.makeFirstResponder(preview)
        return true
    }

    private func expandEditor() {
        guard isEditing else { return }
        let draft = DictationDraft.fromPreview(preview.string, selection: preview.selectedRange(), fullText: currentText, start: previewOffset)
        preview.resetCursors()
        preview.string = draft.text
        preview.undoManager?.removeAllActions()
        preview.insertionPointColor = Style.accent
        preview.toolTip = L("範囲を選ぶと、その部分だけ録り直せます。", "Select text to replace just that part by voice.")
        layoutEditor()
        preview.setSelectedRange(draft.selection)
        preview.scrollRangeToVisible(draft.selection)
        updateEditorLabels()
    }

    private func layoutEditor() {
        let width = min(visibleFrame.width - 32, max(620, panel.frame.width))
        let height = min(maxHeight, max(150, min(270, panel.frame.height)))
        panel.setFrame(NSRect(x: floor(visibleFrame.midX - width / 2), y: visibleFrame.minY + 24,
                              width: width, height: height), display: false)
        for control in [wave, elapsed, micIcon, settings, speaker, microphone] { control.isHidden = true }
        for control in [status, cancel, resume, confirm, scroll] { control.isHidden = false }
        aiPicker.isHidden = barItems.isEmpty || aiPicker.numberOfItems < 2
        cancel.frame = NSRect(x: 10, y: 8, width: RecordingBarItem.cancel.width, height: 28)
        confirm.frame = NSRect(x: width - 82, y: 8, width: 72, height: 28)
        resume.frame = NSRect(x: confirm.frame.minX - 138, y: 8, width: 132, height: 28)
        aiPicker.frame = NSRect(x: resume.frame.minX - 146, y: 8, width: 140, height: 28)
        let right = aiPicker.isHidden ? resume.frame.minX : aiPicker.frame.minX
        status.frame = NSRect(x: cancel.frame.maxX + 12, y: 13, width: max(0, right - cancel.frame.maxX - 20), height: 18)
        scroll.hasVerticalScroller = true
        scroll.frame = NSRect(x: 16, y: 47, width: width - 32, height: height - 61)
        preview.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        preview.setFrameSize(scroll.contentSize)
        preview.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        preview.sizeToFit()
        updateEditorLabels()
    }

    @objc private func updateEditorLabels() {
        guard isEditing else { return }
        status.stringValue = L("編集中・マイク停止", "Editing · Mic paused")
        resume.title = preview.selectedRange().length > 0
            ? L("選択部分を録り直す", "Replace selection") : L("ここから録音", "Record here")
        confirm.title = L("確定", "Finish")
        confirm.toolTip = L("編集を確定して入力（⌘Return）", "Finish dictation (⌘Return)")
        confirm.state = .on
    }

    @objc private func resumeRecording() { onResume?() }
    @objc private func confirmEditing() { onConfirm?() }

    func editedDraft() -> DictationDraft {
        preview.unmarkText()
        preview.collapseToPrimaryCursor()
        return DictationDraft(text: preview.string, selection: preview.selectedRange())
    }

    func showResumeError() {
        status.stringValue = L("マイクを再開できません", "Couldn’t resume mic")
    }

    func closeEditor() {
        guard isEditing else { return }
        panel.makeFirstResponder(nil)
        panel.resignKey()
        panel.editing = false
        preview.resetCursors()
        preview.undoManager?.removeAllActions()
        preview.isEditable = false
        preview.isSelectable = false
        currentText = preview.string
        refreshEditorHint()
        resume.isHidden = true
        confirm.isHidden = true
        layoutRecordingControls()
    }

    func setLayout(mode: VoicePreviewMode, items: Set<RecordingBarItem>) {
        guard self.mode != mode || barItems != items else { return }
        self.mode = mode
        barItems = items
        if panel.isVisible && !isEditing { layoutRecordingControls() }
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
        processing.show(choice, width: panel.frame.width, inline: inlineText)
    }

    func update(text: String, keepingHeight: Bool = false, insertion: Int? = nil, forceLayout: Bool = false) {
        guard !isEditing, forceLayout || insertion != insertionIndex || text != currentText else { return }
        insertionIndex = insertion
        currentText = text
        scroll.hasVerticalScroller = mode == .full
        scroll.isHidden = mode == .hidden
        if scroll.isHidden {
            setHeight(44)
            return
        }
        guard let layout = preview.layoutManager, let container = preview.textContainer else { return }
        let left: CGFloat = inlineText ? 46 : 16
        let width = panel.frame.width - left - 16
        let placeholder = showingControls ? L("話してください…", "Start speaking…") : L("マイクの準備中…", "Preparing microphone…")
        let value = text.isEmpty ? placeholder : text
        let follow = scroll.documentVisibleRect.maxY >= preview.bounds.height - 3 || mode != .full
        let oldOrigin = scroll.contentView.bounds.origin
        if mode == .full {
            previewOffset = nil
            preview.string = value
        } else {
            let fragment = TranscriptPreview(value, insertion: insertion)
            previewOffset = fragment.offset
            preview.string = fragment.text
        }
        preview.setFrameSize(NSSize(width: width, height: 1))
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let bounds = layout.usedRect(for: container)
        var height = min(maxHeight, ceil(bounds.height))
        if mode != .full {
            var lines: [CGFloat] = []
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, _, _ in
                lines.append(rect.minY)
            }
            let count = mode == .single ? 1 : 3
            height = ceil(bounds.maxY - (lines.suffix(count).first ?? 0))
        }
        if keepingHeight { height = scroll.frame.height }
        else { setHeight(inlineText ? max(44, height + 12) : height + 55) }
        let y = inlineText ? floor((panel.frame.height - height) / 2) : 43
        scroll.frame = NSRect(x: left, y: y, width: width, height: height)
        preview.minSize = NSSize(width: 0, height: height)
        preview.setFrameSize(NSSize(width: width, height: max(height, ceil(bounds.height))))
        let bottom = max(0, preview.bounds.height - height)
        var yOffset = follow ? bottom : min(oldOrigin.y, bottom)
        if let insertion, insertion > 0, insertion < value.utf16.count {
            let glyph = layout.glyphIndexForCharacter(at: insertion - (previewOffset ?? 0) - 1)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            yOffset = min(bottom, max(0, line.midY - height / 2))
        } else if insertion == 0 {
            yOffset = 0
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: yOffset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func setHeight(_ height: CGFloat) {
        var frame = panel.frame
        frame.size.height = height
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    @objc private func openSettings() { onSettings?() }

    func update(level: Float, duration: TimeInterval) {
        if !wave.isHidden { wave.push(level) }
        let seconds = Int(duration)
        guard !elapsed.isHidden, lastSecond != seconds else { return }
        lastSecond = seconds
        elapsed.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    func setStatus(_ text: String) {
        status.stringValue = text
        micIcon.isEnabled = false
        wave.reset()
    }
    func hide() {
        if isEditing { closeEditor() }
        processing.stop()
        panel.orderOut(nil)
        currentText = ""
        preview.string = ""
    }
    @objc private func stopRecording() { onStop?() }
}

private final class VoiceWaveform: NSView {
    private var samples = [Float](repeating: 0, count: 23)
    func push(_ value: Float) {
        samples.removeFirst()
        samples.append(value)
        needsDisplay = true
    }
    func reset() {
        samples = [Float](repeating: 0, count: samples.count)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let spacing = bounds.width / CGFloat(samples.count)
        let path = NSBezierPath()
        for (index, sample) in samples.enumerated() {
            let height = 3 + CGFloat(sample) * (bounds.height - 3)
            let rect = NSRect(x: CGFloat(index) * spacing + 1, y: (bounds.height - height) / 2,
                              width: max(1, spacing - 2), height: height)
            path.appendRoundedRect(rect, xRadius: 1.5, yRadius: 1.5)
        }
        Style.accent.setFill()
        path.fill()
    }
}
