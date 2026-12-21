import AppKit
import Carbon

final class KeyEventHub {
    static let shared = KeyEventHub()

    private var monitors: [Any] = []
    private var hotKeyHandler: EventHandlerRef?
    private var hotKeys: [UInt32: (EventHotKeyRef, () -> Void)] = [:]
    private var nextHotKey: UInt32 = 1

    func monitorModifiers(_ handler: @escaping (NSEvent) -> Void) {
        stopMonitoringModifiers()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    func stopMonitoringModifiers() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    /// OS に登録するショートカットは、別のアプリに文字を送らずに使える。
    func registerHotKey(keyCode: UInt16, flags: NSEvent.ModifierFlags, action: @escaping () -> Void) throws -> UInt32 {
        if hotKeyHandler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &id)
                let key = id.id
                guard status == noErr, id.signature == 0x4B54414E,
                      KeyEventHub.shared.hotKeys[key] != nil else { return OSStatus(eventNotHandledErr) }
                // 録音終了や設定の変更で解除されたキーを次の録音に持ち越さない。
                DispatchQueue.main.async { KeyEventHub.shared.hotKeys[key]?.1() }
                return noErr
            }, 1, &type, nil, &hotKeyHandler)
            guard status == noErr else { throw shortcutError(status) }
        }
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        let id = nextHotKey
        nextHotKey += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), modifiers,
                                         EventHotKeyID(signature: 0x4B54414E, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { throw shortcutError(status) }
        hotKeys[id] = (ref, action)
        return id
    }

    func unregisterHotKey(_ id: UInt32?) {
        guard let id, let (ref, _) = hotKeys.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(ref)
    }

    private func shortcutError(_ status: OSStatus) -> NSError {
        NSError(domain: "KoeTaneHotKey", code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: L("ショートカットを登録できません。他のアプリで使用されている可能性があります。", "Shortcut unavailable. Another application may be using it.")])
    }
}
