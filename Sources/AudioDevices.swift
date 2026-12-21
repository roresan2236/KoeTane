import AVFoundation
import AudioToolbox
import CoreAudio

struct VoiceMicrophone {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    static func inputs() -> [VoiceMicrophone] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return VoiceMicrophone(id: id, uid: uid, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func string(_ id: AudioDeviceID, _ property: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: property, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    // 既に選んだマイクは UID から直接解決し、全機器の名前とストリームを列挙しない。
    static func inputID(_ uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var identifier = uid as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var bytes = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &identifier) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), pointer, &bytes, &id)
        }
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func select(_ uid: String, on node: AVAudioInputNode) throws {
        guard !uid.isEmpty else { return }
        guard var id = inputID(uid),
              let unit = node.audioUnit else {
            throw NSError(domain: "VoiceInput", code: 2, userInfo: [NSLocalizedDescriptionKey: L("選択したマイクに接続できません。", "Cannot connect to the selected microphone.")])
        }
        // 現在の入力と一致する場合はデバイスを再設定しない。
        var current = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        if AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                kAudioUnitScope_Global, 0, &current, &size) == noErr, current == id {
            return
        }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            throw NSError(domain: "CoreAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: L("マイクを切り替えられませんでした。", "Could not switch microphones.")])
        }
    }
}

/// デバイスの応答待ちで録音バーを止めない。取消後や期限を過ぎた結果は採用しない。
@MainActor
final class MicrophonePreparation {
    private var pending: UUID?
    typealias Open = (String) throws -> AVAudioEngine

    func cancel() { pending = nil }

    func begin(_ uid: String, timeout: TimeInterval = 8, open: @escaping Open = AudioDevices.prepare,
               completion: @escaping (Result<AVAudioEngine, Error>) -> Void) {
        let id = UUID()
        pending = id
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.pending == id else { return }
            self.pending = nil
            let message = L("マイクが応答しません。", "The microphone is not responding.")
            completion(.failure(NSError(domain: "VoiceInput", code: 6, userInfo: [NSLocalizedDescriptionKey: message])))
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try open(uid) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pending == id else { return }
                self.pending = nil
                completion(result)
            }
        }
    }
}

extension AudioDevices {
    static func prepare(_ uid: String) throws -> AVAudioEngine {
        let candidate = AVAudioEngine()
        let input = candidate.inputNode
        try select(uid, on: input)
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw NSError(domain: "VoiceInput", code: 4, userInfo: [NSLocalizedDescriptionKey: L("マイクから音声を取得できません。", "No audio from the selected microphone.")])
        }
        return candidate
    }
}
