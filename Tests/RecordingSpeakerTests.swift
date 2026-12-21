import CoreAudio
import Foundation

private final class TestSpeakerAudio: SpeakerAudio {
    var ids: Set<AudioDeviceID> = [2, 3]
    var values: [AudioDeviceID: Float32] = [2: 0, 3: 1, 4: 0.54]
    var writes = 0
    var onRouteChange: (() -> Void)?
    var observers: [AudioDeviceID: () -> Void] = [:]

    func outputs() -> Set<AudioDeviceID> { ids }
    func control(for id: AudioDeviceID) -> SpeakerControl? {
        guard values[id] != nil else { return nil }
        return SpeakerControl(id: id, selector: id == 4 ? kAudioDevicePropertyVolumeScalar : kAudioDevicePropertyMute)
    }

    func read(_ control: SpeakerControl) -> Float32? { values[control.id] }
    func write(_ value: Float32, to control: SpeakerControl) -> Bool {
        writes += 1
        values[control.id] = value
        return true
    }

    func observeRoutes(_ change: @escaping () -> Void) -> () -> Void {
        onRouteChange = change
        return { self.onRouteChange = nil }
    }

    func observe(_ control: SpeakerControl, _ change: @escaping () -> Void) -> () -> Void {
        observers[control.id] = change
        return { self.observers[control.id] = nil }
    }
}

func checkRecordingSpeaker() throws {
    let audio = TestSpeakerAudio()
    let speaker = RecordingSpeaker(audio: audio)
    speaker.begin(mute: false)
    precondition(audio.writes == 0 && speaker.isAvailable && !speaker.isMuted)
    speaker.setMuted(true)
    precondition(audio.writes == 1 && audio.values[2] == 1 && speaker.isMuted)
    speaker.setMuted(false)
    precondition(audio.writes == 2 && audio.values[2] == 0 && audio.values[3] == 1)
    speaker.setMuted(true)
    audio.ids = [3, 4]
    audio.onRouteChange?()
    precondition(audio.values[2] == 0 && audio.values[3] == 1 && audio.values[4] == 0 && speaker.isMuted)
    speaker.end()
    speaker.end()
    precondition(audio.values[3] == 1 && audio.values[4] == 0.54 && !speaker.isAvailable && audio.observers.isEmpty)

    speaker.begin(mute: true)
    audio.values[4] = 0.3
    audio.observers[4]?()
    precondition(!speaker.isMuted && audio.values[4] == 0.3)
    speaker.setMuted(true)
    audio.values[4] = 0.27
    speaker.end()
    precondition(audio.values[4] == 0.27)

    audio.ids = [99]
    speaker.begin(mute: true)
    precondition(!speaker.isMuted && !speaker.isAvailable)
    audio.ids = [4, 99]
    audio.onRouteChange?()
    precondition(speaker.isMuted && speaker.isAvailable && speaker.isPartial && audio.values[4] == 0)
    speaker.end()
    precondition(audio.values[4] == 0.27)

    var settings = VoiceSettings()
    precondition(settings.muteSpeakersDuringRecording != true)
    settings.muteSpeakersDuringRecording = true
    let restored = try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(settings))
    precondition(restored.muteSpeakersDuringRecording == true)
    print("Recording speaker, routing and restoration OK")
}
