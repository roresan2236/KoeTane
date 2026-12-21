import AppKit

private extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

enum AppTheme: String, CaseIterable {
    case mint, ocean, iris, amber, rose, snow, sage, latte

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
        case .snow: return Palette(L("スノー", "Snow"), light: true, 0xEFF3FA, 0xFFFFFF, 0x245BC1)
        case .sage: return Palette(L("セージ", "Sage"), light: true, 0xE7F1EA, 0xFAFFFB, 0x06674D)
        case .latte: return Palette(L("ラテ", "Latte"), light: true, 0xF5EDE0, 0xFFFCF6, 0x91461E)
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

final class ThemePicker: NSStackView, ThemeObserver {
    private var buttons = [AppTheme: NSButton]()

    convenience init() {
        self.init(frame: .zero)
        orientation = .horizontal
        spacing = 18
        let dark = group(light: false)
        let light = group(light: true)
        addArrangedSubview(dark)
        addArrangedSubview(light)
        dark.widthAnchor.constraint(equalTo: light.widthAnchor, multiplier: 5.0 / 3).isActive = true
        Style.observe(self)
    }

    private func group(light: Bool) -> NSStackView {
        let title = Style.label(light ? L("ライト", "Light") : L("ダーク", "Dark"), size: 12, color: .secondaryLabelColor)
        let choices = NSStackView()
        choices.distribution = .fillEqually
        choices.spacing = 4
        for theme in AppTheme.allCases where theme.palette.light == light {
            let button = NSButton(title: theme.palette.title, target: self, action: #selector(selectTheme(_:)))
            button.isBordered = false
            button.imagePosition = .imageAbove
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.heightAnchor.constraint(equalToConstant: 54).isActive = true
            button.setAccessibilityLabel(title.stringValue + " · " + theme.palette.title)
            buttons[theme] = button
            choices.addArrangedSubview(button)
        }
        let column = NSStackView(views: [title, choices])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        choices.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    @objc private func selectTheme(_ sender: NSButton) {
        if let theme = buttons.first(where: { $0.value === sender })?.key { Style.choose(theme) }
    }

    func applyTheme() {
        for (value, button) in buttons {
            let selected = value == Style.theme
            let palette = value.palette
            button.setAccessibilityValue(selected ? 1 : 0)
            button.image = NSImage(size: NSSize(width: 54, height: 36), flipped: false) { _ in
                let tile = NSBezierPath(roundedRect: NSRect(x: 2, y: 3, width: 50, height: 30), xRadius: 7, yRadius: 7)
                palette.canvas.setFill()
                tile.fill()
                (selected ? Style.accent : Style.border).setStroke()
                tile.lineWidth = selected ? 2 : 1
                tile.stroke()
                palette.accent.setFill()
                NSBezierPath(roundedRect: NSRect(x: 8, y: 20, width: 18, height: 4), xRadius: 2, yRadius: 2).fill()
                palette.accent.withAlphaComponent(0.4).setFill()
                NSBezierPath(roundedRect: NSRect(x: 8, y: 12, width: 24, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
                if selected {
                    let check = NSBezierPath()
                    check.move(to: NSPoint(x: 34, y: 19))
                    check.line(to: NSPoint(x: 38, y: 15))
                    check.line(to: NSPoint(x: 45, y: 23))
                    check.lineWidth = 2.25
                    check.lineCapStyle = .round
                    palette.accent.setStroke()
                    check.stroke()
                }
                return true
            }
        }
    }
}
