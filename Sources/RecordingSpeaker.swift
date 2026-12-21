import AudioToolbox
import CoreAudio
import Foundation

/// 録音中だけ出力を制御する。呼び出しと Core Audio の通知はメインスレッドに揃える。
final class RecordingSpeaker {
    var onChange: (() -> Void)?
    private(set) var isMuted = false
    private(set) var isAvailable = false
    private(set) var isPartial = false

    private let audio: SpeakerAudio
    private var observingRoutes: (() -> Void)?
    private var wantsMute = false
    private var outputs: Set<AudioDeviceID> = []
    private var controls: [AudioDeviceID: SpeakerControl] = [:]
    private var saved: [AudioDeviceID: Float32] = [:]
    private var observers: [AudioDeviceID: () -> Void] = [:]

    init(audio: SpeakerAudio = SystemSpeakerAudio()) { self.audio = audio }

    deinit {
        onChange = nil
        end()
    }

    func begin(mute: Bool) {
        if observingRoutes != nil {
            setMuted(mute)
            return
        }
        wantsMute = mute
        observingRoutes = audio.observeRoutes { [weak self] in self?.refreshRoutes() }
        refreshRoutes()
    }

    func setMuted(_ muted: Bool) {
        guard observingRoutes != nil else { return }
        wantsMute = muted
        if !muted {
            for id in Array(saved.keys) { restore(id) }
        }
        refreshRoutes()
    }

    func end() {
        observingRoutes?()
        observingRoutes = nil
        for stop in observers.values { stop() }
        observers.removeAll()
        for id in Array(saved.keys) { restore(id) }
        outputs.removeAll()
        controls.removeAll()
        wantsMute = false
        publish()
    }

    private func refreshRoutes() {
        guard observingRoutes != nil else { return }
        let current = audio.outputs()
        for id in outputs.subtracting(current) {
            observers.removeValue(forKey: id)?()
            restore(id)
            controls[id] = nil
        }
        outputs = current
        for id in current where controls[id] == nil {
            guard let control = audio.control(for: id) else { continue }
            controls[id] = control
            observers[id] = audio.observe(control) { [weak self] in self?.changed(id) }
        }
        if wantsMute {
            for (id, control) in controls where saved[id] == nil {
                guard let value = audio.read(control), value != control.silent else { continue }
                if audio.write(control.silent, to: control) { saved[id] = value }
            }
        }
        publish()
    }

    private func changed(_ id: AudioDeviceID) {
        guard wantsMute, let control = controls[id], let current = audio.read(control),
              current != control.silent else { return }
        // ユーザーが音を戻したら、その操作を優先して他の出力も解放する。
        saved[id] = nil
        setMuted(false)
    }

    private func restore(_ id: AudioDeviceID) {
        guard let original = saved.removeValue(forKey: id), let control = controls[id],
              audio.read(control) == control.silent else { return }
        _ = audio.write(original, to: control)
    }

    private func publish() {
        let available = !controls.isEmpty
        // 非対応の出力が混在しても、制御できた機器はボタンから解除できる。
        let silentCount = wantsMute ? controls.values.filter { saved[$0.id] != nil || audio.read($0) == $0.silent }.count : 0
        let muted = silentCount > 0
        let partial = available && (controls.count < outputs.count || (wantsMute && silentCount < outputs.count))
        guard available != isAvailable || muted != isMuted || partial != isPartial else { return }
        isPartial = partial
        isAvailable = available
        isMuted = muted
        onChange?()
    }
}

struct SpeakerControl {
    let id: AudioDeviceID
    let selector: AudioObjectPropertySelector
    var isSwitch: Bool { selector == kAudioDevicePropertyMute }
    var silent: Float32 { isSwitch ? 1 : 0 }
}

protocol SpeakerAudio {
    func outputs() -> Set<AudioDeviceID>
    func control(for id: AudioDeviceID) -> SpeakerControl?
    func read(_ control: SpeakerControl) -> Float32?
    func write(_ value: Float32, to control: SpeakerControl) -> Bool
    func observeRoutes(_ change: @escaping () -> Void) -> () -> Void
    func observe(_ control: SpeakerControl, _ change: @escaping () -> Void) -> () -> Void
}

private struct SystemSpeakerAudio: SpeakerAudio {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let routes = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]

    private func address(_ selector: AudioObjectPropertySelector, global: Bool = false) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: global ? kAudioObjectPropertyScopeGlobal : kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    func outputs() -> Set<AudioDeviceID> {
        Set(routes.compactMap { selector in
            var property = address(selector, global: true)
            var id = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout.size(ofValue: id))
            guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &id) == noErr,
                  id != kAudioObjectUnknown else { return nil }
            return id
        })
    }

    func control(for id: AudioDeviceID) -> SpeakerControl? {
        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar,
                         kAudioHardwareServiceDeviceProperty_VirtualMainVolume] {
            let control = SpeakerControl(id: id, selector: selector)
            var property = address(selector)
            var writable = DarwinBoolean(false)
            if AudioObjectIsPropertySettable(id, &property, &writable) == noErr,
               writable.boolValue, read(control) != nil { return control }
        }
        return nil
    }

    func read(_ control: SpeakerControl) -> Float32? {
        var property = address(control.selector)
        var bits: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: bits))
        guard AudioObjectGetPropertyData(control.id, &property, 0, nil, &size, &bits) == noErr else { return nil }
        if control.isSwitch { return bits == 0 ? 0 : 1 }
        let volume = Float32(bitPattern: bits)
        return (0...1).contains(volume) ? volume : nil
    }

    func write(_ value: Float32, to control: SpeakerControl) -> Bool {
        var property = address(control.selector)
        var bits = control.isSwitch ? UInt32(value) : value.bitPattern
        return AudioObjectSetPropertyData(control.id, &property, 0, nil, UInt32(MemoryLayout.size(ofValue: bits)), &bits) == noErr
    }

    func observeRoutes(_ change: @escaping () -> Void) -> () -> Void {
        let stops = routes.map { listen(system, address($0, global: true), change) }
        return { stops.forEach { $0() } }
    }

    func observe(_ control: SpeakerControl, _ change: @escaping () -> Void) -> () -> Void {
        listen(control.id, address(control.selector), change)
    }

    private func listen(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress,
                        _ change: @escaping () -> Void) -> () -> Void {
        var key = property
        let listener: AudioObjectPropertyListenerBlock = { _, _ in change() }
        guard AudioObjectAddPropertyListenerBlock(id, &key, .main, listener) == noErr else { return {} }
        return { _ = AudioObjectRemovePropertyListenerBlock(id, &key, .main, listener) }
    }
}
