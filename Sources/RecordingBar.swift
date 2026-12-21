import AppKit

enum RecordingBarItem: String, CaseIterable {
    case wave, elapsed, cancel, correction, speaker, microphone, preferences

    var title: String {
        switch self {
        case .wave: return L("音声の波形", "Waveform")
        case .elapsed: return L("経過時間", "Elapsed time")
        case .cancel: return L("キャンセルボタン", "Cancel button")
        case .correction: return L("Whisper 補正", "Whisper correction")
        case .speaker: return L("スピーカー音", "Speaker audio")
        case .microphone: return L("マイク選択", "Microphone picker")
        case .preferences: return L("設定ボタン", "Settings button")
        }
    }

    var width: CGFloat {
        switch self {
        case .wave: return 110
        case .elapsed: return 42
        case .cancel: return 62
        case .correction: return L("ja", "en") == "ja" ? 48 : 66
        case .speaker: return L("ja", "en") == "ja" ? 92 : 80
        case .microphone: return L("ja", "en") == "ja" ? 114 : 108
        case .preferences: return 38
        }
    }
}

struct RecordingBarLayout {
    let width: CGFloat
    let stopX: CGFloat
    let frames: [RecordingBarItem: NSRect]
    let inlineText: Bool

    init(items: Set<RecordingBarItem>, mode: VoicePreviewMode, availableWidth: CGFloat) {
        let visible = RecordingBarItem.allCases.filter(items.contains)
        let gap: CGFloat = 6
        let controls = visible.reduce(CGFloat(32)) { $0 + gap + $1.width }
        let minimum: CGFloat = mode == .hidden ? 44 : (mode == .single ? 300 : 360)
        let desired = items.isEmpty ? minimum : max(minimum, controls + 20)
        width = min(desired, availableWidth)
        inlineText = items.isEmpty && mode == .single
        let scale = min(1, (width - 12) / controls)
        stopX = inlineText ? 6 : floor((width - controls * scale) / 2)
        var x = stopX + 32
        var result = [RecordingBarItem: NSRect]()
        for item in visible {
            let height: CGFloat
            switch item {
            case .elapsed: height = 18
            case .correction, .speaker: height = 24
            case .wave: height = 26
            default: height = 30
            }
            x += gap * scale
            result[item] = NSRect(x: x.rounded(), y: (44 - height) / 2,
                                  width: (item.width * scale).rounded(), height: height)
            x += item.width * scale
        }
        frames = result
    }
}

final class RecordingToggle: NSButton {
    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        setButtonType(.pushOnPushOff)
        isBordered = false
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let active = state == .on
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        let fill = active ? Style.accent : Style.canvas
        fill.withAlphaComponent(isHighlighted ? 0.65 : 1).setFill()
        shape.fill()
        (active ? Style.accent : Style.border).setStroke()
        shape.stroke()
        let color = active ? Style.canvas : NSColor.labelColor
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: isEnabled ? color : NSColor.disabledControlTextColor
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: floor((bounds.width - size.width) / 2),
                              y: floor((bounds.height - size.height) / 2)))
    }
}
