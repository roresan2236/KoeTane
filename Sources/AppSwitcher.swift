import AppKit

/// KoeTane の窓を出す前に前面だったアプリを覚えておき、閉じるときにそのアプリへ戻す。
final class AppSwitcher {
    private(set) var previousApp: NSRunningApplication?

    func rememberFrontmost() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = frontmost
        }
    }

    func returnToPrevious() {
        // macOS 14 以降は、自分が前面を譲ってからでないと他のアプリを前面にできない
        guard let previousApp else {
            NSApp.hide(nil)
            return
        }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
    }

    /// 戻したアプリが前面になるのを待ってから action を呼ぶ。戻りきる前にキーを送ると KoeTane 自身に届いてしまう。
    func whenPreviousIsFrontmost(timeout: TimeInterval = 1.0, then action: @escaping () -> Void) {
        poll(deadline: Date().addingTimeInterval(timeout), action: action)
    }

    private func poll(deadline: Date, action: @escaping () -> Void) {
        let target = previousApp?.processIdentifier
        let isFront = target == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == target
        if isFront || Date() > deadline {
            // 前面に戻ってから入力欄がキーを受け取れるまで少し待つ
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: action)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            self?.poll(deadline: deadline, action: action)
        }
    }
}
