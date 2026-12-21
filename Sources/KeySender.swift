import AppKit

/// 前面のアプリにキーを送る。送るには KoeTane のアクセシビリティの許可が要り、無いと macOS が黙って捨てる。
enum KeySender {
    private static let eventTag: Int64 = 0x4B54414E

    static func isGeneratedEvent(_ event: CGEvent?) -> Bool {
        event?.getIntegerValueField(.eventSourceUserData) == eventTag
    }

    static let vKeyCode: CGKeyCode = 9

    // 長文でも UTF-16 のサロゲートペアを途中で切らない。
    static func chunks(_ text: String) -> [[UniChar]] {
        var result: [[UniChar]] = []
        var chunk: [UniChar] = []
        for scalar in text.unicodeScalars {
            if chunk.count + scalar.utf16.count > 20 {
                result.append(chunk)
                chunk = []
            }
            chunk.append(contentsOf: scalar.utf16)
        }
        if !chunk.isEmpty { result.append(chunk) }
        return result
    }

    static func typeText(_ text: String, into pid: pid_t) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        for chunk in chunks(text) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.eventSourceUserData, value: eventTag)
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                event.postToPid(pid)
            }
        }
        return true
    }

    @discardableResult
    static func sendCommandV(to pid: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        // アプリ単位の許可では、全体の事前判定だけで入力可否を決められない。
        guard InputPermission.canPost || InputPermission.supportsPerAppAccess else { return false }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: eventTag)
            event.postToPid(pid)
        }
        return true
    }
}
