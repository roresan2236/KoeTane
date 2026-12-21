import AppKit

@MainActor
enum PreferencesLayout {
    static func section(_ name: String, symbol: String, rows: [NSView]) -> NSView {
        var contents: [NSView] = []
        for row in rows {
            if !contents.isEmpty {
                let line = NSBox()
                line.boxType = .separator
                contents.append(line)
            }
            contents.append(row)
        }
        let card = Style.card(name, symbol: symbol, rows: contents)
        card.setHuggingPriority(.init(rawValue: 1), for: .horizontal)
        card.spacing = 0
        card.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 8, right: 18)
        if let heading = card.arrangedSubviews.first {
            card.setCustomSpacing(7, after: heading)
        }
        return card
    }

    static func row(_ title: String, _ controls: NSControl..., detail: String? = nil, hint: NSTextField? = nil) -> NSView {
        let heading = Style.label(title, weight: .medium)
        let text = NSStackView(views: [heading])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let hint = hint ?? detail.map({ Style.label($0, size: 12, color: .secondaryLabelColor) }) {
            hint.lineBreakMode = .byTruncatingTail
            hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.addArrangedSubview(hint)
        }
        for control in controls where control is NSSwitch || control is NSPopUpButton || control is ShortcutCaptureButton {
            if control.accessibilityLabel() == nil { control.setAccessibilityLabel(title) }
        }
        let row = NSStackView(views: [text, NSView()] + controls)
        row.setHuggingPriority(.init(rawValue: 1), for: .horizontal)
        row.spacing = 8
        row.alignment = .centerY
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 51).isActive = true
        return row
    }
}

/// コンパクトなウィンドウでは、同じ設定項目を順序を保ったまま縦に並べる。
final class PreferencesPair: NSView {
    private var sideBySide: [NSLayoutConstraint] = []
    private var stacked: [NSLayoutConstraint] = []
    private var compact = false

    init(_ first: NSView, _ second: NSView) {
        super.init(frame: .zero)
        for card in [first, second] {
            card.translatesAutoresizingMaskIntoConstraints = false
            addSubview(card)
        }
        sideBySide = [
            second.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: 14),
            first.bottomAnchor.constraint(equalTo: bottomAnchor),
            second.topAnchor.constraint(equalTo: topAnchor)
        ]
        stacked = [
            second.topAnchor.constraint(equalTo: first.bottomAnchor, constant: 14),
            first.trailingAnchor.constraint(equalTo: trailingAnchor)
        ]
        NSLayoutConstraint.activate([
            first.leadingAnchor.constraint(equalTo: leadingAnchor),
            first.topAnchor.constraint(equalTo: topAnchor),
            second.trailingAnchor.constraint(equalTo: trailingAnchor),
            second.bottomAnchor.constraint(equalTo: bottomAnchor),
            first.widthAnchor.constraint(equalTo: second.widthAnchor)
        ] + sideBySide)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCompact(_ enabled: Bool) {
        guard compact != enabled else { return }
        compact = enabled
        NSLayoutConstraint.deactivate(enabled ? sideBySide : stacked)
        NSLayoutConstraint.activate(enabled ? stacked : sideBySide)
    }
}
