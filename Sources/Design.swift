import AppKit

private extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

enum AppTheme: String, CaseIterable {
    case mint, ocean, iris, amber, rose, carbon, pine, lagoon, violet, ember, olive, moon
    case snow, sage, latte, sakura, mist, lilac, lemon, peach, aqua, paper

    struct Palette {
        let title: String
        let light: Bool
        let canvas, surface, accent: NSColor
        init(_ title: String, light: Bool = false, _ canvas: Int, _ surface: Int, _ accent: Int) {
            self.title = title
            self.light = light
            self.canvas = NSColor(rgb: canvas)
            self.surface = NSColor(rgb: surface)
            self.accent = NSColor(rgb: accent)
        }
    }

    var palette: Palette {
        switch self {
        case .mint: return Palette(L("ミント", "Mint"), 0x10151B, 0x1A222A, 0x73E6BD)
        case .ocean: return Palette(L("ネイビー", "Ocean"), 0x0E192B, 0x192942, 0x84C7FF)
        case .iris: return Palette(L("すみれ", "Iris"), 0x1A1627, 0x28223B, 0xC4AEFF)
        case .amber: return Palette(L("琥珀", "Amber"), 0x1E1915, 0x312821, 0xFFC174)
        case .rose: return Palette(L("ローズ", "Rose"), 0x23161E, 0x382330, 0xFFA1BF)
        case .carbon: return Palette(L("墨", "Ink"), 0x08090B, 0x16171A, 0xEEEEF1)
        case .pine: return Palette(L("深緑", "Pine"), 0x0B1D16, 0x163125, 0x9AE99F)
        case .lagoon: return Palette(L("水面", "Sea"), 0x081E24, 0x12323B, 0x55DFEA)
        case .violet: return Palette(L("紫苑", "Violet"), 0x25142A, 0x3B2240, 0xF1AAFC)
        case .ember: return Palette(L("夕焼け", "Ember"), 0x291714, 0x402320, 0xFF9580)
        case .olive: return Palette(L("若草", "Lime"), 0x1A1D10, 0x2C311B, 0xD4E878)
        case .moon: return Palette(L("月夜", "Moon"), 0x13182C, 0x212A49, 0xA8B5FF)
        case .snow: return Palette(L("スノー", "Snow"), light: true, 0xEFF3FA, 0xFFFFFF, 0x245BC1)
        case .sage: return Palette(L("セージ", "Sage"), light: true, 0xE7F1EA, 0xFAFFFB, 0x06674D)
        case .latte: return Palette(L("ラテ", "Latte"), light: true, 0xF5EDE0, 0xFFFCF6, 0x91461E)
        case .sakura: return Palette(L("桜", "Sakura"), light: true, 0xFBE7EF, 0xFFF8FB, 0xA52A5F)
        case .mist: return Palette(L("空", "Sky"), light: true, 0xDDEFFD, 0xF7FCFF, 0x056297)
        case .lilac: return Palette(L("藤", "Lilac"), light: true, 0xEEE6FA, 0xFCF9FF, 0x7041A1)
        case .lemon: return Palette(L("レモン", "Lemon"), light: true, 0xFBF3CE, 0xFFFDF0, 0x805A00)
        case .peach: return Palette(L("桃", "Peach"), light: true, 0xFFE4D8, 0xFFF9F5, 0xA03824)
        case .aqua: return Palette(L("アクア", "Aqua"), light: true, 0xDCF3F1, 0xF6FFFD, 0x00676F)
        case .paper: return Palette(L("和紙", "Paper"), light: true, 0xF0F0EB, 0xFFFFFB, 0x4B5357)
        }
    }
}

@objc protocol ThemeObserver: NSObjectProtocol {
    func applyTheme()
}

enum Style {
    static private(set) var theme = AppTheme(rawValue: UserDefaults.standard.string(forKey: "colorTheme") ?? "") ?? .mint
    static var canvas: NSColor { theme.palette.canvas }
    static var surface: NSColor { theme.palette.surface }
    static var accent: NSColor { theme.palette.accent }
    static var border: NSColor { (theme.palette.light ? NSColor.black : .white).withAlphaComponent(0.10) }
    static var appearance: NSAppearance? { NSAppearance(named: theme.palette.light ? .aqua : .darkAqua) }
    private static let change = Notification.Name("KoeTaneThemeChanged")

    static func choose(_ value: AppTheme) {
        theme = value
        UserDefaults.standard.set(value.rawValue, forKey: "colorTheme")
        NSApp.appearance = appearance
        NotificationCenter.default.post(name: change, object: nil)
    }

    static func observe(_ object: ThemeObserver) {
        NotificationCenter.default.addObserver(object, selector: #selector(ThemeObserver.applyTheme), name: change, object: nil)
        object.applyTheme()
    }

    static func label(_ title: String, size: CGFloat = 13, color: NSColor = .labelColor,
                      weight: NSFont.Weight = .regular) -> NSTextField {
        let text = NSTextField(labelWithString: title)
        text.font = .systemFont(ofSize: size, weight: weight)
        text.textColor = color
        return text
    }

    static func row(_ title: String, _ controls: NSView...) -> NSStackView {
        let row = NSStackView(views: [label(title), NSView()] + controls)
        row.alignment = .centerY
        row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        return row
    }

    static func recordingRow(_ control: NSButton) -> NSStackView {
        control.toolTip = L("⌘、⌥、⌃ などをすばやく2回押すと登録できます。", "Double-tap a modifier such as ⌘, ⌥ or ⌃ to register it.")
        return row(L("録音開始・停止（シーケンスも登録可能）", "Start / stop (double-taps supported)"), control)
    }

    static func cancelRecordingRow(_ control: NSButton) -> NSStackView {
        let label = L("録音をキャンセル", "Cancel recording")
        control.setAccessibilityLabel(label)
        control.toolTip = L("録音中だけ有効です。入力内容は破棄されます。", "Only active during recording. Discards the transcript.")
        return row(label, control)
    }

    static func card(_ name: String, symbol: String, rows: [NSView]) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        let heading = NSStackView(views: [icon, label(name, size: 14, weight: .semibold)])
        heading.spacing = 7
        let panel = SurfaceStack()
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 8
        panel.edgeInsets = NSEdgeInsets(top: 15, left: 18, bottom: 15, right: 18)
        panel.addArrangedSubview(heading)
        for row in rows {
            panel.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: panel.widthAnchor, constant: -36).isActive = true
        }
        panel.heading = heading
        observe(panel)
        return panel
    }
}

final class SurfaceStack: NSStackView, ThemeObserver {
    weak var heading: NSStackView?

    func applyTheme() {
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.backgroundColor = Style.surface.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = Style.border.cgColor
        for view in heading?.arrangedSubviews ?? [] {
            (view as? NSImageView)?.contentTintColor = Style.accent
            (view as? NSTextField)?.textColor = Style.accent
        }
    }
}

private final class ThemeButton: NSButton {
    let theme: AppTheme
    init(_ theme: AppTheme) {
        self.theme = theme
        super.init(frame: .zero)
        isBordered = false
        title = theme.palette.title
        toolTip = title
        setAccessibilityRole(.radioButton)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let palette = theme.palette
        let selected = Style.theme == theme
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let tile = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        (isHighlighted ? palette.surface : palette.canvas).setFill()
        tile.fill()
        (selected ? palette.accent : Style.border).setStroke()
        tile.lineWidth = selected ? 2 : 1
        tile.stroke()
        palette.accent.setFill()
        if selected {
            let check = NSBezierPath()
            check.move(to: NSPoint(x: rect.midX - 4, y: 10))
            check.line(to: NSPoint(x: rect.midX - 1, y: 13))
            check.line(to: NSPoint(x: rect.midX + 5, y: 7))
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            palette.accent.setStroke()
            check.stroke()
        } else {
            NSBezierPath(roundedRect: NSRect(x: rect.midX - 9, y: 8, width: 18, height: 4),
                         xRadius: 2, yRadius: 2).fill()
        }
        let size: CGFloat = bounds.width < 46 ? 9 : 11
        let label = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: palette.accent
        ])
        label.draw(at: NSPoint(x: floor(rect.midX - label.size().width / 2),
                               y: floor(24 - label.size().height / 2)))
    }
}

final class ThemePicker: NSStackView, ThemeObserver {
    private var buttons = [ThemeButton]()
    convenience init() {
        self.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        for light in [false, true] {
            let row = group(light: light)
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        Style.observe(self)
    }

    private func group(light: Bool) -> NSStackView {
        let title = Style.label(light ? L("ライト", "Light") : L("ダーク", "Dark"),
                                size: 12, color: .secondaryLabelColor, weight: .medium)
        title.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let choices = NSStackView()
        choices.distribution = .fillEqually
        choices.spacing = 4
        choices.setHuggingPriority(.defaultLow, for: .horizontal)
        for theme in AppTheme.allCases where theme.palette.light == light {
            let button = ThemeButton(theme)
            button.target = self
            button.action = #selector(selectTheme(_:))
            button.heightAnchor.constraint(equalToConstant: 37).isActive = true
            button.setAccessibilityLabel(title.stringValue + " · " + button.title)
            choices.addArrangedSubview(button)
            buttons.append(button)
        }
        let row = NSStackView(views: [title, choices])
        row.spacing = 8
        row.distribution = .fill
        choices.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
        return row
    }

    @objc private func selectTheme(_ sender: ThemeButton) {
        Style.choose(sender.theme)
    }

    func applyTheme() {
        for button in buttons {
            button.setAccessibilityValue(button.theme == Style.theme ? 1 : 0)
            button.needsDisplay = true
        }
    }
}
