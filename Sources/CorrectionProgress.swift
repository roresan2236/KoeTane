import AppKit

enum CorrectionPhase: Equatable {
    case apple
    case ai(AIChoice)

    var title: String {
        switch self {
        case .apple: return L("Appleで文字起こし中…", "Transcribing with Apple…")
        case .ai(let choice):
            return L("AI補正中…", "Editing text…") + "  ·  " + choice.model.name
        }
    }

    var isAI: Bool {
        if case .ai = self { return true }
        return false
    }
}

/// 録音バーの下段だけを置き換える。進捗率が取得できない工程には不定表示を使う。
final class CorrectionProgressView: NSView {
    private let icon = NSImageView()
    private let label = Style.label("", size: 12, weight: .semibold)
    private let step = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let track = CorrectionTrack()
    private var phase: CorrectionPhase?
    private var twoSteps = false

    init() {
        super.init(frame: .zero)
        isHidden = true
        step.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        step.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        for view in [icon, label, spinner, track, step] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ phase: CorrectionPhase, twoSteps: Bool, width: CGFloat, inline: Bool) {
        self.phase = phase
        self.twoSteps = twoSteps
        frame = NSRect(x: 0, y: 0, width: inline ? 44 : width, height: 44)
        refresh()
        isHidden = false
    }

    func refresh() {
        guard let phase else { return }
        let title = phase.title
        label.stringValue = title
        step.stringValue = twoSteps ? (phase.isAI ? "2 / 2" : "1 / 2") : ""
        let detail: String
        if case .ai(let choice) = phase { detail = title + "  ·  " + choice.provider.title }
        else { detail = title }
        toolTip = detail
        spinner.setAccessibilityLabel(detail)
        track.setAccessibilityLabel(detail)
        icon.image = NSImage(systemSymbolName: phase.isAI ? "sparkles" : "waveform", accessibilityDescription: nil)
        icon.contentTintColor = Style.accent
        let compact = bounds.width < 220
        label.isHidden = compact
        icon.isHidden = compact
        step.isHidden = compact || !twoSteps || bounds.width < 310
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
        let trailing = bounds.width - 16
        let stepWidth = ceil(step.intrinsicContentSize.width)
        step.frame = NSRect(x: trailing - stepWidth, y: 13, width: stepWidth, height: 18)
        let right = step.isHidden ? trailing : step.frame.minX - 12
        let labelWidth = min(ceil(label.intrinsicContentSize.width) + 16, right - 115)
        label.frame = NSRect(x: 41, y: 13, width: labelWidth, height: 18)
        let left = label.frame.maxX + 8
        track.frame = NSRect(x: left, y: 20, width: right - left, height: 5)
        track.start(twoSteps: twoSteps, secondStep: phase.isAI)
    }

    func stop() {
        spinner.stopAnimation(nil)
        track.stop()
        isHidden = true
        phase = nil
    }
}

/// 完了した工程を塗り、実行中の工程だけに光を往復させる。
private final class CorrectionTrack: NSView {
    private let completed = CALayer()
    private let highlight = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 2.5
        layer?.masksToBounds = true
        for part in [completed, highlight] {
            part.cornerRadius = 2.5
            layer?.addSublayer(part)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    required init?(coder: NSCoder) { fatalError() }

    func start(twoSteps: Bool, secondStep: Bool) {
        stop()
        let width = twoSteps ? floor(bounds.width / 2) : bounds.width
        let start = twoSteps && secondStep ? width : 0
        let length = max(12, width * 0.3)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = Style.accent.withAlphaComponent(0.16).cgColor
        completed.backgroundColor = Style.accent.withAlphaComponent(0.65).cgColor
        completed.frame = NSRect(x: 0, y: 0, width: start, height: bounds.height)
        highlight.backgroundColor = Style.accent.cgColor
        highlight.frame = NSRect(x: start, y: 0, width: length, height: bounds.height)
        CATransaction.commit()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let movement = CABasicAnimation(keyPath: "position.x")
        movement.fromValue = start + length / 2
        movement.toValue = start + width - length / 2
        movement.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        movement.duration = 1.05
        movement.autoreverses = true
        movement.repeatCount = .infinity
        highlight.add(movement, forKey: "progress")
    }

    func stop() {
        highlight.removeAnimation(forKey: "progress")
    }
}
