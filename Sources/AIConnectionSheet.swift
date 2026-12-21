import AppKit

@MainActor
final class AIConnectionSheet: NSPanel {
    private let service = AICorrection.shared
    private let providers = AIProvider.allCases
    private let tabs = NSSegmentedControl(labels: AIProvider.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let method = Style.label("", size: 14, weight: .semibold)
    private let status = Style.label("", size: 12, weight: .medium)
    private let details = NSTextField(wrappingLabelWithString: "")
    private let key = NSSecureTextField()
    private let spacer = NSView()
    private let change = NSButton()
    private let done = NSButton()
    private let progress = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    private var operation: Task<Void, Never>?
    private var provider: AIProvider { providers[tabs.selectedSegment] }

    static func present(on window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        let panel = AIConnectionSheet()
        window.beginSheet(panel) { _ in panel.clearKey() }
    }

    private init() {
        super.init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        title = L("AI文章補正の接続", "AI correction connections")
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = Style.canvas
        let heading = Style.label(title, size: 20, weight: .bold)
        tabs.segmentDistribution = .fillEqually
        tabs.controlSize = .large
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(switchProvider)
        tabs.setAccessibilityLabel(L("接続先", "Provider"))

        method.textColor = Style.accent
        let header = NSStackView(views: [method, NSView(), status])
        details.textColor = .secondaryLabelColor
        details.preferredMaxLayoutWidth = 444
        details.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        key.bezelStyle = .roundedBezel
        key.controlSize = .large
        key.placeholderString = L("APIキーを入力", "Enter API key")
        key.target = self
        key.action = #selector(changeConnection)
        key.setContentHuggingPriority(.defaultLow, for: .horizontal)
        key.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        change.bezelStyle = .rounded
        change.controlSize = .large
        change.target = self
        change.action = #selector(changeConnection)
        change.setContentCompressionResistancePriority(.required, for: .horizontal)
        let actionRow = NSStackView(views: [key, spacer, change])
        actionRow.alignment = .centerY
        let card = SurfaceStack()
        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 10
        card.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        for row in [header, details, actionRow] {
            card.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: 444).isActive = true
        }
        Style.observe(card)

        let privacy = NSTextField(wrappingLabelWithString: L(
            "AI補正がオンの間は、手入力を含む確定した文章を毎回送信します。\n音声や過去の履歴は送信しません。\n送信を止めるには録音バーで「AI補正 オフ」を選んでください。",
            "While AI correction is on, the selected model receives each finished transcript, including your edits. Audio and past transcripts are never sent. Choose “AI correction off” on the recording bar to stop sending text."))
        privacy.font = .systemFont(ofSize: 12)
        privacy.textColor = .secondaryLabelColor
        privacy.preferredMaxLayoutWidth = 450
        let shield = NSImageView(image: NSImage(systemSymbolName: "hand.raised", accessibilityDescription: nil) ?? NSImage())
        shield.contentTintColor = .secondaryLabelColor
        let notice = NSStackView(views: [shield, privacy])
        notice.alignment = .top
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        message.font = .systemFont(ofSize: 12)
        message.preferredMaxLayoutWidth = 345
        done.bezelStyle = .rounded
        done.keyEquivalent = "\u{1b}"
        done.target = self
        done.action = #selector(dismissSheet)
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        let footer = NSStackView(views: [progress, message, NSView(), done])
        footer.alignment = .centerY
        footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 16, right: 24)
        for row in [heading, tabs, card, notice, footer] {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: 480).isActive = true
        }
        refresh()
        setContentSize(stack.fittingSize)
        contentView = stack
    }

    private func refresh() {
        let busy = operation != nil
        let connected = service.isConnected(provider)
        for (index, item) in providers.enumerated() {
            let mark = service.isConnected(item) ? "✓ " : ""
            tabs.setLabel(mark + item.title, forSegment: index)
        }
        tabs.isEnabled = !busy
        method.stringValue = provider == .chatGPT ? L("ChatGPT の契約枠", "ChatGPT plan") : L("APIキー・別料金", "API key · billed separately")
        status.stringValue = connected ? L("接続済み", "Connected") : L("未接続", "Not connected")
        status.textColor = connected ? Style.accent : .secondaryLabelColor
        details.stringValue = provider == .chatGPT
            ? L("OpenAI の公式ログインを使います。\n対象のプランと利用権限が必要です。",
                "Sign in through OpenAI with an eligible ChatGPT plan and the required permissions.")
            : L("\(provider.title) の利用料はサブスクリプションとは別にかかります。\nキーはこのMacのキーチェーンに保存します。",
                "\(provider.title) usage is billed separately from your subscription. Your key is stored in this Mac’s Keychain.")
        key.isHidden = connected || provider == .chatGPT
        spacer.isHidden = !key.isHidden
        key.isEnabled = !busy
        key.setAccessibilityLabel(provider.title + L(" のAPIキー", " key"))
        change.title = connected ? L("接続を解除", "Disconnect") : (provider == .chatGPT ? L("ChatGPT でログイン", "Sign in with ChatGPT") : L("接続", "Connect"))
        change.bezelColor = connected ? nil : Style.accent
        change.isEnabled = !busy
        done.title = busy ? L("キャンセル", "Cancel") : L("完了", "Done")
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    private func clearKey() {
        key.abortEditing()
        key.stringValue = ""
    }

    @objc private func switchProvider() {
        clearKey()
        message.stringValue = ""
        refresh()
        if !key.isHidden { makeFirstResponder(key) }
    }

    @objc private func changeConnection() {
        guard operation == nil else { return }
        let selected = provider
        let disconnect = service.isConnected(selected)
        let credential = key.isHidden ? "" : key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isHidden && credential.isEmpty {
            message.textColor = .systemOrange
            message.stringValue = L("APIキーを入力してください。", "Enter your API key.")
            makeFirstResponder(key)
            return
        }
        clearKey()
        message.textColor = .secondaryLabelColor
        message.stringValue = disconnect ? L("解除中…", "Disconnecting…") : L("接続中…", "Connecting…")
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                self.operation = nil
                self.refresh()
            }
            do {
                try Task.checkCancellation()
                if disconnect {
                    guard try await self.service.disconnect(selected) else {
                        self.message.textColor = .systemOrange
                        self.message.stringValue = L("このMacから削除しました。ChatGPT 側の接続もご確認ください。",
                                                     "Removed from this Mac. Check the connection in ChatGPT.")
                        return
                    }
                } else {
                    try await self.service.connect(selected, key: credential)
                }
                self.message.stringValue = disconnect ? L("接続を解除しました。", "Disconnected.") : L("接続しました。", "Connected.")
            } catch {
                self.message.textColor = .systemOrange
                self.message.stringValue = Task.isCancelled ? "" : error.localizedDescription
            }
        }
        refresh()
    }

    @objc private func dismissSheet() {
        operation?.cancel()
        sheetParent?.endSheet(self)
    }

    override func performClose(_ sender: Any?) { dismissSheet() }
}
