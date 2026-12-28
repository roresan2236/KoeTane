#if KOETANE_HAAS
import AVFoundation

@main
struct HaasTests {
    static let engine = HaasEngine(idleTimeout: .milliseconds(500))

    static func audio(_ path: String) throws -> [AVAudioPCMBuffer] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        var chunks: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
            try file.read(into: chunk)
            chunks.append(chunk)
        }
        return chunks
    }

    static func silence(_ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(format.sampleRate * 1.25))!
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<Int(format.channelCount) {
            buffer.floatChannelData![channel].initialize(repeating: 0, count: Int(buffer.frameLength))
        }
        return buffer
    }

    @MainActor
    static func run(_ chunks: [AVAudioPCMBuffer], replacing previous: [AVAudioPCMBuffer] = [],
                    vocabulary: [String] = []) async -> String {
        let current = UUID()
        var partials = 0
        return await withCheckedContinuation { result in
            let recording = engine.record(vocabulary: vocabulary,
                                          phrase: previous.isEmpty ? current : UUID()) { update in
                switch update {
                case .failed: fatalError("Haas inference failed")
                case let .transcript(phrase, text, final):
                    guard phrase == current else { precondition(!final); return }
                    if final {
                        print("Updates", partials, "characters", text.count, text.prefix(46))
                        precondition(text.isEmpty || partials > 0)
                        result.resume(returning: text)
                    } else { partials += 1 }
                }
            }
            if !previous.isEmpty {
                previous.forEach(recording.append)
                recording.reset(phrase: UUID())
                previous.forEach(recording.append)
                recording.reset(phrase: current)
            }
            chunks.forEach(recording.append)
            recording.finish()
        }
    }

    @MainActor
    static func main() async throws {
        guard #available(macOS 15, *) else {
            precondition(!HaasEngine.isInstalled && VoiceModel.defaultJapanese == .appleJapanese)
            return
        }
        precondition(HaasEngine.isInstalled)
        precondition(VoiceModel.defaultJapanese == .haasJapanese)
        precondition(VoiceModel.initialModels.prefix(2) == [.haasJapanese, .appleJapanese])
        precondition(VoiceModel.availableLiveModels.contains(.haasJapanese))
        precondition(!VoiceModel.haasJapanese.usesAppleSpeech)
        let one = try audio(CommandLine.arguments[1])
        let two = try audio(CommandLine.arguments[2])
        let blank = silence(one[0].format)
        precondition(engine.status == .idle)
        engine.prepareForRecording()
        let silent = await run([blank])
        precondition(silent.isEmpty)
        let cancelled = engine.record(vocabulary: [], phrase: UUID()) { _ in fatalError("Stale result") }
        one.forEach(cancelled.append)
        cancelled.cancel()
        let text = await run(one + [blank] + two, vocabulary: ["図書館", "公園"])
        precondition(text.contains("公園") && text.contains("図書館"))
        let redo = await run(two, replacing: one)
        precondition(redo.contains("図書館") && !redo.contains("公園"))
        let draft = DictationDraft(text: "前文。旧文。後文。", selection: NSRange(location: 3, length: 3))
        precondition(draft.inserting(redo) == "前文。" + redo + "後文。")
        let count = 10
        let long = await run(Array(repeating: one + [blank], count: count).flatMap { $0 })
        precondition(long.components(separatedBy: "公園").count == count + 1)
        precondition(long.components(separatedBy: "買い物").count == count + 1)
        precondition(engine.status == .ready)
        try await Task.sleep(for: .seconds(1))
        precondition(engine.status == .idle)
        let restarted = await run(two)
        precondition(restarted.contains("図書館"))
        engine.unload()
        precondition(engine.status == .idle)
        print("Haas silence, cancel/restart, format change, editing, long speech and idle release OK")
    }
}
#endif
