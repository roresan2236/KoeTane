import AppKit

final class VoiceHUD: NSObject {
    private let panel: NSPanel
    private let preview = CodeEditorTextView(usingTextLayoutManager: false)
    private lazy var scroll = preview.embedInScrollView(frame: NSRect(x: 16, y: 43, width: 528, height: 20))
    private let settings = NSButton()
    private let cancel = NSButton(title: L("キャンセル", "Cancel"), target: nil, action: nil)
    private let microphone = NSPopUpButton()
    private let correction = NSButton(checkboxWithTitle: L("補正", "Whisper"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var processing = false
    var onCancel: (() -> Void)?
    var onMicrophone: ((String) -> Void)?
    var onCorrection: ((Bool) -> Void)?
    private var maxHeight: CGFloat = 500
    private var currentText = ""
    private var mode = VoicePreviewMode.three
    var onSettings: (() -> Void)?
    private let status = NSTextField(labelWithString: "")
    private let elapsed = NSTextField(labelWithString: "0:00")
    private let wave = VoiceWaveform()
    private let stop = NSButton()
    var onStop: (() -> Void)?

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 78),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = NSAppearance(named: .darkAqua)
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.97).cgColor
        root.layer?.cornerRadius = 20
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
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
        for button in [cancel, microphone, correction] {
            button.controlSize = .small
            button.target = self
        }
        cancel.bezelStyle = .rounded
        cancel.action = #selector(cancelRecording)
        microphone.action = #selector(changeMicrophone)
        microphone.setAccessibilityLabel(L("入力マイク", "Microphone"))
        microphone.cell?.lineBreakMode = .byTruncatingTail
        correction.action = #selector(changeCorrection)
        correction.toolTip = L("オンで録音全体をWhisperで再認識します。オフではAppleの認識結果を使います。", "Enable Whisper to transcribe the full recording again. Turn it off to use the Apple transcript.")
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: 15, y: 14, width: 16, height: 16)
        for view in [stop, wave, status, elapsed, scroll, settings, cancel, microphone, correction, spinner] {
            root.addSubview(view)
        }
        stop.frame = NSRect(x: 10, y: 6, width: 32, height: 32)
        wave.frame = NSRect(x: 50, y: 9, width: 110, height: 26)
        status.lineBreakMode = .byTruncatingTail
    }

    func show(mode: VoicePreviewMode) {
        processing = false
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        panel.ignoresMouseEvents = false
        for view in [stop, wave, settings] { view.isHidden = false }
        for view in [cancel, microphone, correction] { view.isHidden = true }
        self.mode = mode
        status.stringValue = L("準備中", "Preparing…")
        elapsed.isHidden = false
        elapsed.stringValue = "0:00"
        stop.isEnabled = true
        wave.reset()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            maxHeight = frame.height - 106
            let width = min(560, frame.width - 32)
            panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.minY + 24, width: width, height: 78), display: true)
        }
        let width = panel.frame.width
        status.frame = NSRect(x: 174, y: 13, width: max(0, width - 358), height: 18)
        settings.frame = NSRect(x: width - 178, y: 7, width: 108, height: 30)
        elapsed.frame = NSRect(x: width - 62, y: 13, width: 50, height: 18)
        update(text: "")
        panel.orderFrontRegardless()
    }

    func showRecording(microphoneUID: String, useWhisper: Bool) {
        setStatus(L("録音中", "Recording"), canStop: true)
        let width = panel.frame.width
        let extra: CGFloat = UserDefaults.standard.string(forKey: "uiLanguage") == "en" ? 28 : 0
        status.frame = NSRect(x: 165, y: 13, width: 44 + extra, height: 18)
        cancel.frame = NSRect(x: 207 + extra, y: 7, width: 82 - extra / 2, height: 30)
        correction.frame = NSRect(x: 290 + extra / 2, y: 11, width: 52 + extra, height: 22)
        microphone.frame = NSRect(x: 343 + 1.5 * extra, y: 8, width: max(1, width - 437 - 1.5 * extra), height: 28)
        settings.frame = NSRect(x: width - 92, y: 7, width: 38, height: 30)
        elapsed.frame = NSRect(x: width - 51, y: 13, width: 47, height: 18)
        correction.state = useWhisper ? .on : .off
        correction.isEnabled = !WhisperSetup.shared.running
        if !WhisperTranscriber.isInstalled {
            correction.toolTip = WhisperSetup.shared.title
            correction.title = WhisperSetup.shared.running ? L("準備中", "Setup…") : L("補正", "Whisper")
        } else {
            correction.title = L("補正", "Whisper")
            correction.toolTip = L("録音全体をWhisperで再認識します。", "Transcribe the full recording with Whisper.")
        }
        microphone.removeAllItems()
        for (uid, name) in [("", L("標準マイク", "Default mic"))] + AudioDevices.inputs().map({ ($0.uid, $0.name) }) {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = uid
            microphone.menu?.addItem(item)
            if uid == microphoneUID { microphone.select(item) }
        }
        microphone.toolTip = microphone.titleOfSelectedItem
        for view in [cancel, microphone, correction] { view.isHidden = false }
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

    func showProcessing(useWhisper: Bool) {
        processing = true
        panel.ignoresMouseEvents = true
        for view in [stop, wave, scroll, settings, cancel, microphone, correction] { view.isHidden = true }
        let frame = panel.frame
        panel.setFrame(NSRect(x: frame.midX - 105, y: frame.minY, width: 210, height: 44), display: true)
        status.stringValue = useWhisper ? L("Whisperで文字起こし中…", "Whisper is transcribing…") : L("文字起こしを確定中…", "Finalizing transcript…")
        status.frame = NSRect(x: 40, y: 13, width: 162, height: 18)
        elapsed.isHidden = true
        spinner.isHidden = false
        spinner.startAnimation(nil)
    }

    func setMode(_ mode: VoicePreviewMode) {
        self.mode = mode
        if panel.isVisible && !processing { update(text: currentText) }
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
        let width = panel.frame.width - 32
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
        setHeight(height + 55)
        scroll.frame = NSRect(x: 16, y: 43, width: width, height: height)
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
        wave.push(level)
        let seconds = Int(duration)
        elapsed.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    func setStatus(_ text: String, canStop: Bool) {
        status.stringValue = text
        stop.isEnabled = canStop
        if !canStop { wave.reset() }
    }
    func hide() {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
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
            NSColor(srgbRed: 0.65, green: 0.82, blue: 0.98, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
