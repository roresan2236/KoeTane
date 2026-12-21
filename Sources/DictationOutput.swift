import AppKit

/// 録音完了時の出力。履歴からの手動コピーはこの設定に影響されない。
struct DictationOutput {
    let settings: VoiceSettings

    func deliver(_ text: String, copy: (String) -> Bool, paste: () -> Bool,
                 insert: (String) -> Bool) -> Bool {
        let copied = settings.copyToClipboard != false && copy(text)
        guard settings.autoPaste else { return settings.copyToClipboard == false || copied }
        return copied ? paste() : insert(text)
    }

    static func insert(_ text: String, into target: NSRunningApplication?) -> Bool {
        guard let pid = target?.processIdentifier,
              pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return false }
            editor.insertText(text, replacementRange: editor.selectedRange())
            return true
        }
        if !AXIsProcessTrusted() {
            guard InputPermission.canPost || InputPermission.supportsPerAppAccess else { return false }
            return KeySender.typeText(text, into: pid)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var object: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &object) == .success,
           let object, CFGetTypeID(object) == AXUIElementGetTypeID() {
            let field = object as! AXUIElement
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
            if subrole as? String == kAXSecureTextFieldSubrole { return false }
            var writable = DarwinBoolean(false)
            let attribute = kAXSelectedTextAttribute as CFString
            if AXUIElementIsAttributeSettable(field, attribute, &writable) == .success && writable.boolValue {
                let result = AXUIElementSetAttributeValue(field, attribute, text as CFString)
                if result == .success { return true }
                if result == .cannotComplete { return false } // タイムアウト後の二重入力を避ける
            }
        }
        return KeySender.typeText(text, into: pid)
    }
}
