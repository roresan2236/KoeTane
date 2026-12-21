import AppKit

enum Style {
    static let mint = NSColor(srgbRed: 0.44, green: 0.91, blue: 0.75, alpha: 1)
    static let canvas = NSColor(srgbRed: 0.065, green: 0.081, blue: 0.105, alpha: 1)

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

    static func card(_ name: String, symbol: String, rows: [NSView]) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = mint
        let heading = NSStackView(views: [icon, label(name, size: 14, color: mint, weight: .semibold)])
        heading.spacing = 7
        let panel = NSStackView()
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 8
        panel.edgeInsets = NSEdgeInsets(top: 15, left: 18, bottom: 15, right: 18)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 15
        panel.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.055).cgColor
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.white.withAlphaComponent(0.075).cgColor
        panel.addArrangedSubview(heading)
        for row in rows {
            panel.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: panel.widthAnchor, constant: -36).isActive = true
        }
        return panel
    }
}
