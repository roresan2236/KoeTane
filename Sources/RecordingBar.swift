import AppKit

enum RecordingBarItem: String, CaseIterable {
    case cancel, wave, elapsed, speaker, microphone, preferences

    static var cancelTitle: String { L("取消", "Cancel") }

    var title: String {
        switch self {
        case .wave: return L("音声の波形", "Waveform")
        case .elapsed: return L("経過時間", "Elapsed time")
        case .cancel: return L("キャンセルボタン", "Cancel button")
        case .speaker: return L("スピーカー音", "Speaker audio")
        case .microphone: return L("マイク選択", "Microphone picker")
        case .preferences: return L("設定ボタン", "Settings button")
        }
    }

    var width: CGFloat {
        switch self {
        case .wave: return 130
        case .elapsed: return 42
        case .preferences: return RecordingBarLayout.buttonHeight
        case .cancel:
            let label = (Self.cancelTitle as NSString).size(withAttributes: [.font: BarStyle.labelFont])
            return ceil(label.width) + 14
        case .speaker: return 94
        case .microphone: return 202
        }
    }
}

struct RecordingBarLayout {
    static let buttonHeight: CGFloat = 28
    let width: CGFloat
    let frames: [RecordingBarItem: NSRect]
    let inlineText: Bool
    let aiFrame: NSRect?

    init(items: Set<RecordingBarItem>, mode: VoicePreviewMode, availableWidth: CGFloat, hasAI: Bool = false) {
        let visible = RecordingBarItem.allCases.filter(items.contains)
        let gap: CGFloat = 6
        let modelWidth: CGFloat = hasAI && !items.isEmpty ? 140 : 0
        let controls = visible.reduce(CGFloat(0)) { $0 + $1.width }
            + gap * CGFloat(max(0, visible.count - 1)) + (modelWidth > 0 ? gap + modelWidth : 0)
        let minimum: CGFloat = mode == .hidden ? 44 : (mode == .single ? 300 : 360)
        let desired = items.isEmpty ? minimum : max(minimum, controls + 20)
        width = min(desired, availableWidth)
        inlineText = items.isEmpty && mode == .single
        let scale = min(1, max(0, width - 12) / max(1, controls))
        var x = floor((width - controls * scale) / 2)
        var result = [RecordingBarItem: NSRect]()
        var picker: NSRect?
        func place(width: CGFloat, height: CGFloat) -> NSRect {
            defer { x += (width + gap) * scale }
            return NSRect(x: x.rounded(), y: (44 - height) / 2,
                          width: (width * scale).rounded(), height: height)
        }
        for item in visible {
            if modelWidth > 0, picker == nil, item == .microphone || item == .preferences {
                picker = place(width: modelWidth, height: Self.buttonHeight)
            }
            let height: CGFloat
            switch item {
            case .elapsed: height = 18
            case .wave: height = 26
            default: height = Self.buttonHeight
            }
            result[item] = place(width: item.width, height: height)
        }
        if modelWidth > 0 && picker == nil { picker = place(width: modelWidth, height: Self.buttonHeight) }
        aiFrame = picker
        frames = result
    }
}

// 標準ベゼルの余白や押下時の位置補正を使わず、ポップアップも同じ枠に描く。
private enum BarStyle {
    static let labelFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    static func drawCancel(_ button: NSButton) {
        let tint = Style.theme.palette.light
            ? NSColor(srgbRed: 0.69, green: 0.12, blue: 0.17, alpha: 1)
            : NSColor(srgbRed: 1, green: 0.51, blue: 0.5, alpha: 1)
        let outline = NSBezierPath(roundedRect: button.bounds.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: 6.5, yRadius: 6.5)
        tint.withAlphaComponent(button.isHighlighted ? 0.21 : 0.09).setFill()
        outline.fill()
        tint.withAlphaComponent(button.isHighlighted ? 0.55 : 0.32).setStroke()
        outline.stroke()
        drawLabel(button.title, in: button.bounds, color: tint)
    }

    static func drawBackground(_ button: NSButton, active: Bool = false) {
        // 外周は全状態で共通。内側だけを塗り替えて色の境界を揃える。
        let outer = NSBezierPath(roundedRect: button.bounds, xRadius: 7, yRadius: 7)
        let edge = Style.theme.palette.light ? NSColor.black : NSColor.white
        edge.withAlphaComponent(0.22).setFill()
        outer.fill()
        let face = NSBezierPath(roundedRect: button.bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        let base = active ? Style.accent : Style.canvas
        let fill = button.isHighlighted ? base.blended(withFraction: 0.22, of: Style.surface) : base
        (fill ?? base).setFill()
        face.fill()
    }

    static func drawLabel(_ title: String, in rect: NSRect, color: NSColor, centered: Bool = true) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = centered ? .center : .left
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: title, attributes: [
            .font: labelFont,
            .foregroundColor: color, .paragraphStyle: paragraph
        ])
        let height = ceil(text.size().height)
        text.draw(in: NSRect(x: rect.minX, y: floor(rect.midY - height / 2),
                             width: max(0, rect.width), height: height))
    }

    static func drawIcon(_ image: NSImage?, at center: NSPoint, color: NSColor) {
        guard let icon = image?.withSymbolConfiguration(.init(paletteColors: [color])) else { return }
        let origin = NSPoint(x: (center.x - icon.size.width / 2).rounded(),
                             y: (center.y - icon.size.height / 2).rounded())
        icon.draw(in: NSRect(origin: origin, size: icon.size), from: .zero,
                  operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

final class RecordingButton: NSButton {
    private let isToggle: Bool
    var isCancel = false

    init(title: String, toggle: Bool = false) {
        isToggle = toggle
        super.init(frame: .zero)
        self.title = title
        setButtonType(toggle ? .pushOnPushOff : .momentaryChange)
        isBordered = false
        setAccessibilityRole(.button)
    }

    init(symbol: String, label: String) {
        isToggle = false
        super.init(frame: .zero)
        setButtonType(.momentaryChange)
        isBordered = false
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        imagePosition = .imageOnly
        toolTip = label
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        if isCancel {
            BarStyle.drawCancel(self)
            return
        }
        let active = isToggle && state == .on
        BarStyle.drawBackground(self, active: active)
        if let image {
            BarStyle.drawIcon(image, at: NSPoint(x: bounds.midX, y: bounds.midY),
                              color: .labelColor)
        } else {
            let color = active ? Style.canvas : NSColor.labelColor
            BarStyle.drawLabel(title, in: bounds.insetBy(dx: 3, dy: 0),
                               color: isEnabled ? color : .disabledControlTextColor)
        }
    }
}

final class RecordingPicker: NSPopUpButton {
    var highlightSelection = false
    var displayTitle: String?
    private let arrow = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))

    override func draw(_ dirtyRect: NSRect) {
        let active = highlightSelection && indexOfSelectedItem > 0
        BarStyle.drawBackground(self, active: active)
        let label = NSRect(x: 9, y: 0, width: bounds.width - 33, height: bounds.height)
        BarStyle.drawLabel(displayTitle ?? titleOfSelectedItem ?? "", in: label,
                           color: active ? Style.canvas : .labelColor, centered: false)
        BarStyle.drawIcon(arrow, at: NSPoint(x: bounds.maxX - 13, y: bounds.midY), color: active ? Style.canvas : .secondaryLabelColor)
    }
}
