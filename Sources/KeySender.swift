import CoreGraphics

/// 前面のアプリにキーを送る。送るには KoeTane のアクセシビリティの許可が要り、無いと macOS が黙って捨てる。
enum KeySender {
    private static let eventTag: Int64 = 0x4B54414E

    static func isGeneratedEvent(_ event: CGEvent?) -> Bool {
        event?.getIntegerValueField(.eventSourceUserData) == eventTag
    }

    static let vKeyCode: CGKeyCode = 9

    static func sendCommandV() {
        send(keyCode: vKeyCode, flags: .maskCommand)
    }

    static func send(keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        for event in [down, up] {
            event?.flags = flags
            event?.setIntegerValueField(.eventSourceUserData, value: eventTag)
        }
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
