import AppKit

enum InputPermission {
    static var supportsPerAppAccess: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    static var canPost: Bool { CGPreflightPostEventAccess() }

    static var paneName: String {
        if supportsPerAppAccess {
            return L("システムとアプリの保護の上書き", "System & App Protection Override")
        }
        if #available(macOS 27, *) {
            return L("デバイス制御とデータアクセス", "Device Control and Data Access")
        }
        return L("アクセシビリティ", "Accessibility")
    }

    static var steps: [String] {
        if supportsPerAppAccess {
            return [
                L("「＋」で KoeTane を追加します。\n一覧になければ「アプリケーション」から選びます。",
                  "Click + below the list and select KoeTane. If it isn’t listed, choose it from Applications."),
                L("「アプリを選択」を押します。\n貼り付け先のアプリだけを選びます。",
                  "Click Choose Apps and select only the apps you want to paste into."),
                L("毎回の確認を省くには、アプリ名の横で「いつでも」を選びます。",
                  "To skip confirmation, choose Always next to each selected app.")
            ]
        }
        return [
            L("一覧で KoeTane を探します。見つからない場合は「＋」から「アプリケーション」の KoeTane を追加します。",
              "Find KoeTane in the list. If it isn’t listed, click + and select KoeTane in Applications."),
            L("KoeTane のスイッチをオンにして、Mac の認証画面に従います。",
              "Turn on the switch next to KoeTane and authenticate if your Mac asks.")
        ]
    }
}

/// システム設定を操作しながら読める案内。許可の選択はユーザーがシステム設定で行う。
final class InputPermissionGuide: NSPanel, ThemeObserver {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
                   styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = L("KoeTane の自動貼り付け", "KoeTane · Automatic paste")
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        Style.observe(self)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 16, right: 18)
        stack.addArrangedSubview(Style.label(L("システム設定  ›  プライバシーとセキュリティ",
                                               "System Settings  ›  Privacy & Security"), size: 12, color: .secondaryLabelColor))
        stack.addArrangedSubview(Style.label(InputPermission.paneName, size: 16, color: Style.accent, weight: .semibold))
        for (index, text) in InputPermission.steps.enumerated() {
            let count = Style.label(String(index + 1), size: 14, color: Style.accent, weight: .bold)
            let body = NSTextField(wrappingLabelWithString: text)
            body.preferredMaxLayoutWidth = 296
            body.widthAnchor.constraint(equalToConstant: 296).isActive = true
            let row = NSStackView(views: [count, body])
            row.alignment = .firstBaseline
            row.spacing = 10
            stack.addArrangedSubview(row)
        }

        let reopen = NSButton(title: L("設定を開く", "Open Settings"), target: self, action: #selector(openPane))
        let dismiss = NSButton(title: L("閉じる", "Close"), target: self, action: #selector(performClose(_:)))
        let controls = NSStackView(views: [reopen, NSView(), dismiss])
        controls.widthAnchor.constraint(equalToConstant: 324).isActive = true
        stack.addArrangedSubview(controls)
        setContentSize(NSSize(width: 360, height: stack.fittingSize.height))
        contentView = stack
    }

    func applyTheme() { backgroundColor = Style.canvas }

    func show(on screen: NSScreen?) {
        if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            setFrameTopLeftPoint(NSPoint(x: frame.maxX - self.frame.width - 18, y: frame.maxY - 18))
        }
        orderFrontRegardless()
        openPane()
    }

    @objc private func openPane() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
