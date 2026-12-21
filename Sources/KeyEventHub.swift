import AppKit
import Carbon

/// キー入力の見張りを1か所にまとめる。機能ごとに見張りを足さず、ここに受け手を登録する。
/// 他のアプリでの入力を受け取るには、KoeTane のアクセシビリティの許可が要る。
final class KeyEventHub {
    static let shared = KeyEventHub()

    private var handlers: [(NSEvent) -> Void] = []
    private var started = false
    private var hotKeyHandler: EventHandlerRef?
    private var hotKeys: [UInt32: (EventHotKeyRef, () -> Void)] = [:]
    private var nextHotKey: UInt32 = 1
    private var localConsumers: [(NSEvent) -> Bool] = []

    func subscribe(_ handler: @escaping (NSEvent) -> Void) {
        handlers.append(handler)
        startIfNeeded()
    }

    func consumeLocal(_ handler: @escaping (NSEvent) -> Bool) {
        localConsumers.append(handler)
        startIfNeeded()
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
                guard status == noErr, id.signature == 0x4B54414E,
                      let callback = KeyEventHub.shared.hotKeys[id.id]?.1 else { return OSStatus(eventNotHandledErr) }
                DispatchQueue.main.async { callback() }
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

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.dispatch(event)
        }
        // 全体の見張りには KoeTane 自身の窓への入力が届かないので、別に見張る
        NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if self?.localConsumers.contains(where: { $0(event) }) == true { return nil }
            self?.dispatch(event)
            return event
        }
    }

    private func dispatch(_ event: NSEvent) {
        handlers.forEach { $0(event) }
    }
}
