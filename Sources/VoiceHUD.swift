import AppKit

final class VoiceHUD: NSObject, ThemeObserver {
    private let panel: NSPanel
    private let preview = CodeEditorTextView(usingTextLayoutManager: false)
    private lazy var scroll = preview.embedInScrollView(frame: NSRect(x: 16, y: 43, width: 528, height: 20))
    private let settings = NSButton()
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let microphone = NSPopUpButton()
    private let correction = RecordingToggle(title: L("補正", "Whisper"))
    private let speaker = RecordingToggle(title: L("スピーカー ON", "Speaker on"))
    var onSpeaker: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onMicrophone: ((String) -> Void)?
    var onCorrection: ((Bool) -> Void)?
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
    private let stop = NSButton()
    var onStop: (() -> Void)?

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 78),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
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
        settings.toolTip = L("設定を開く", "Open Settings")
        settings.setAccessibilityLabel(L("設定を開く", "Open Settings"))
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settings.imagePosition = .imageOnly
        settings.bezelStyle = .rounded
        settings.controlSize = .small
        settings.target = self
        settings.action = #selector(openSettings)
        status.font = .systemFont(ofSize: 12, weight: .semibold)
        status.textColor = .secondaryLabelColor
        elapsed.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        elapsed.textColor = .secondaryLabelColor
        stop.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: L("録音を停止", "Stop Recording"))
        stop.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 25, weight: .semibold)
        stop.contentTintColor = .systemRed
        stop.isBordered = false
        stop.target = self
        stop.action = #selector(stopRecording)
        stop.toolTip = L("録音を停止", "Stop Recording")
        for button in [cancel, microphone, correction, speaker] {
            button.controlSize = .small
            button.target = self
        }
        cancel.bezelStyle = .rounded
        cancel.action = #selector(cancelRecording)
        microphone.action = #selector(changeMicrophone)
        microphone.setAccessibilityLabel(L("入力マイク", "Microphone"))
        microphone.cell?.lineBreakMode = .byTruncatingTail
        speaker.action = #selector(changeSpeaker)
        correction.action = #selector(changeCorrection)
        correction.toolTip = L("オンで録音全体をWhisperで再認識します。オフではAppleの認識結果を使います。", "Enable Whisper to transcribe the full recording again. Turn it off to use the Apple transcript.")
        for view in [stop, wave, status, elapsed, scroll, settings, cancel, microphone, correction, speaker] {
            root.addSubview(view)
        }
        stop.frame = NSRect(x: 10, y: 6, width: 32, height: 32)
        wave.frame = NSRect(x: 50, y: 9, width: 110, height: 26)
        status.lineBreakMode = .byTruncatingTail
        Style.observe(self)
    }

    func applyTheme() {
        panel.contentView?.layer?.backgroundColor = Style.surface.withAlphaComponent(0.98).cgColor
        panel.contentView?.layer?.borderColor = Style.border.cgColor
        wave.needsDisplay = true
        correction.needsDisplay = true
        speaker.needsDisplay = true
    }

    func show(mode: VoicePreviewMode, items: Set<RecordingBarItem> = Set(RecordingBarItem.allCases)) {
        self.mode = mode
        barItems = items
        showingControls = false
        currentText = ""
        status.stringValue = L("準備中", "Preparing…")
        elapsed.stringValue = "0:00"
        stop.isEnabled = false
        wave.reset()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let frame = screen?.visibleFrame { visibleFrame = frame }
        maxHeight = visibleFrame.height - 106
        layoutRecordingControls()
        panel.orderFrontRegardless()
    }

    private func layoutRecordingControls() {
        let layout = RecordingBarLayout(items: barItems, mode: mode, availableWidth: visibleFrame.width - 32)
        inlineText = layout.inlineText
        let controls: [(RecordingBarItem, NSView)] = [
            (.wave, wave), (.elapsed, elapsed), (.cancel, cancel), (.correction, correction),
            (.speaker, speaker), (.microphone, microphone), (.preferences, settings)
        ]
        for (item, view) in controls {
            view.isHidden = !showingControls || layout.frames[item] == nil
            if let frame = layout.frames[item] { view.frame = frame }
        }
        let width = layout.width
        let symbol = barItems.isEmpty ? "mic.fill" : "stop.circle.fill"
        stop.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L("録音を停止", "Stop recording"))
        stop.frame = NSRect(x: layout.stopX, y: 6, width: 32, height: 32)
        status.isHidden = showingControls || width < 230 || inlineText
        status.frame = NSRect(x: stop.frame.maxX + 10, y: 13, width: max(0, width - stop.frame.maxX - 22), height: 18)
        panel.setFrame(NSRect(x: floor(visibleFrame.midX - width / 2), y: visibleFrame.minY + 24,
                              width: width, height: panel.frame.height), display: false)
        update(text: currentText)
    }

    func showRecording(microphoneUID: String, useWhisper: Bool) {
        showingControls = true
        stop.isEnabled = true
        correction.state = useWhisper ? .on : .off
        correction.isEnabled = !WhisperSetup.shared.running
        if !WhisperTranscriber.isInstalled {
            correction.toolTip = WhisperSetup.shared.title
            correction.title = WhisperSetup.shared.running ? L("準備中", "Setup…") : L("補正", "Whisper")
        } else {
            correction.title = L("補正", "Whisper")
            correction.toolTip = L("録音全体をWhisperで再認識します。", "Transcribe the full recording with Whisper.")
        }
        layoutRecordingControls()
        microphone.removeAllItems()
        for (uid, name) in [("", L("標準マイク", "Default mic"))] + AudioDevices.inputs().map({ ($0.uid, $0.name) }) {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = uid
            microphone.menu?.addItem(item)
            if uid == microphoneUID { microphone.select(item) }
        }
        microphone.toolTip = microphone.titleOfSelectedItem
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
            ? L("今回の録音だけスピーカー音を切り替えます。", "Toggle speaker audio for this recording only.")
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

    func deferCorrection() {
        correction.isEnabled = false
        correction.title = L("次回", "Next")
        correction.toolTip = L("次の録音から補正を利用できます。", "Whisper is available from the next recording.")
    }

    @objc private func cancelRecording() { onCancel?() }
    @objc private func changeCorrection() {
        if correction.state == .on && !WhisperTranscriber.isInstalled {
            correction.state = .off
            WhisperSetup.shared.offer(from: correction)
            return
        }
        onCorrection?(correction.state == .on)
    }
    @objc private func changeMicrophone() {
        if let uid = microphone.selectedItem?.representedObject as? String { onMicrophone?(uid) }
    }

    func setLayout(mode: VoicePreviewMode, items: Set<RecordingBarItem>) {
        guard self.mode != mode || barItems != items else { return }
        self.mode = mode
        barItems = items
        if panel.isVisible { layoutRecordingControls() }
    }

    func update(text: String) {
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
        let value = text.isEmpty ? L("話してください…", "Start speaking…") : text
        let follow = scroll.documentVisibleRect.maxY >= preview.bounds.height - 3 || mode != .full
        let oldOrigin = scroll.contentView.bounds.origin
        preview.string = mode == .full ? value : String(value.suffix(512))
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
        setHeight(inlineText ? max(44, height + 12) : height + 55)
        let y = inlineText ? floor((panel.frame.height - height) / 2) : 43
        scroll.frame = NSRect(x: left, y: y, width: width, height: height)
        preview.minSize = NSSize(width: 0, height: height)
        preview.setFrameSize(NSSize(width: width, height: max(height, ceil(bounds.height))))
        let bottom = max(0, preview.bounds.height - height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: follow ? bottom : min(oldOrigin.y, bottom)))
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
        elapsed.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    func setStatus(_ text: String) {
        status.stringValue = text
        stop.isEnabled = false
        wave.reset()
    }
    func hide() {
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
        for (index, sample) in samples.enumerated() {
            let height = 3 + CGFloat(sample) * (bounds.height - 3)
            let rect = NSRect(x: CGFloat(index) * spacing + 1, y: (bounds.height - height) / 2,
                              width: max(1, spacing - 2), height: height)
            Style.accent.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
