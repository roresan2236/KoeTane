import AppKit

extension AIChoice {
    var correctionTitle: String {
        L("AI補正中…", "Editing text…") + "  ·  " + model.name
    }
}

/// 録音バーの下段に、補正が終わるまで1本の不定進捗バーを表示する。
final class CorrectionProgressView: NSView {
    private let icon = NSImageView()
    private let label = Style.label("", size: 12, weight: .semibold)
    private let spinner = NSProgressIndicator()
    private let track = CorrectionTrack()
    private var choice: AIChoice?

    init() {
        super.init(frame: .zero)
        isHidden = true
        label.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        for view in [icon, label, spinner, track] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ choice: AIChoice, width: CGFloat, inline: Bool) {
        if self.choice == choice, !isHidden, frame.width == (inline ? 44 : width) { return }
        self.choice = choice
        frame = NSRect(x: 0, y: 0, width: inline ? 44 : width, height: 44)
        refresh()
        isHidden = false
    }

    func refresh() {
        guard let choice else { return }
        let title = choice.correctionTitle
        label.stringValue = title
        let detail = title + "  ·  " + choice.provider.title
        toolTip = detail
        spinner.setAccessibilityLabel(detail)
        track.setAccessibilityLabel(detail)
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        icon.contentTintColor = Style.accent
        let compact = bounds.width < 220
        label.isHidden = compact
        icon.isHidden = compact
        spinner.isHidden = !compact
        track.isHidden = compact
        if compact {
            track.stop()
            spinner.frame = NSRect(x: floor(bounds.midX - 8), y: 14, width: 16, height: 16)
            spinner.startAnimation(nil)
            return
        }
        spinner.stopAnimation(nil)
        icon.frame = NSRect(x: 16, y: 13, width: 18, height: 18)
        let right = bounds.width - 16
        let labelWidth = min(ceil(label.intrinsicContentSize.width) + 16, right - 115)
        label.frame = NSRect(x: 41, y: 13, width: labelWidth, height: 18)
        let left = label.frame.maxX + 8
        track.frame = NSRect(x: left, y: 20, width: right - left, height: 5)
        track.start()
    }

    func stop() {
        spinner.stopAnimation(nil)
        track.stop()
        isHidden = true
        choice = nil
    }
}

private final class CorrectionTrack: NSView {
    private let highlight = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 2.5
        layer?.masksToBounds = true
        highlight.startPoint = CGPoint(x: 0, y: 0.5)
        highlight.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(highlight)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    required init?(coder: NSCoder) { fatalError() }

    func start() {
        stop()
        let width = bounds.width
        let length = width * 0.8
        let accent = Style.accent
        let fade = accent.withAlphaComponent(0).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = accent.withAlphaComponent(0.20).cgColor
        highlight.colors = [fade, accent.cgColor, fade]
        highlight.frame = NSRect(x: (width - length) / 2, y: 0, width: length, height: bounds.height)
        CATransaction.commit()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let movement = CABasicAnimation(keyPath: "position.x")
        movement.fromValue = -length / 2
        movement.toValue = width + length / 2
        movement.timingFunction = CAMediaTimingFunction(name: .linear)
        movement.duration = 1.55
        movement.repeatCount = .infinity
        highlight.add(movement, forKey: "progress")
    }

    func stop() {
        highlight.removeAnimation(forKey: "progress")
    }
}
