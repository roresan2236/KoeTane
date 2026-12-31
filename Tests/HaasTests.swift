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
                    vocabulary: [String] = [], model: VoiceModel = .haasJapanese) async -> String {
        let current = UUID()
        var partials = 0
        return await withCheckedContinuation { result in
            let recording = engine.record(model: model, vocabulary: vocabulary,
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
    static func checkPreview(_ chunks: [AVAudioPCMBuffer], replacing replacement: [AVAudioPCMBuffer]) async {
        let initial = UUID(), second = UUID()
        let (events, output) = AsyncStream<UUID>.makeStream()
        var preview = ""
        var final = ""
        let recording = engine.record(vocabulary: [], phrase: initial, preview: { id, text in
            precondition(id == initial && preview.isEmpty && !text.isEmpty)
            preview = text
            output.yield(id)
        }) { update in
            switch update {
            case .failed: fatalError("Haas inference failed")
            case let .transcript(id, text, done):
                if id == initial { precondition(!preview.isEmpty && !done) }
                if done {
                    precondition(id == second)
                    final = text
                    output.finish()
                }
            }
        }
        chunks.forEach(recording.append)
        for await _ in events {
            recording.reset(phrase: second)
            replacement.forEach(recording.append)
            recording.finish()
        }
        precondition(final.contains("図書館") && !final.contains("公園"))
    }

    @MainActor
    static func main() async throws {
        HaasWorker.runIfNeeded()
        guard #available(macOS 15, *) else {
            precondition(!HaasEngine.isInstalled && VoiceModel.defaultJapanese == .appleJapanese)
            return
        }
        precondition(HaasEngine.isInstalled)
        precondition(VoiceModel.defaultJapanese == .haasJapanese)
        precondition(VoiceModel.initialModels.prefix(2) == [.haasJapanese, .appleJapanese])
        precondition(VoiceModel.availableLiveModels.contains(.haasJapanese))
        precondition(!VoiceModel.haasJapanese.usesAppleSpeech)
        precondition(VoiceModel.availableLiveModels.contains(.haasWhisper))
        precondition(!VoiceModel.haasWhisper.usesAppleSpeech)
        precondition(VoiceModel.haasWhisper.title != VoiceModel.haasJapanese.title)
        precondition(VoiceModel.historyTitle(VoiceModel.haasWhisper.rawValue) == VoiceModel.haasWhisper.title)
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
        await checkPreview(one, replacing: two)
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
        let quiet = try audio(CommandLine.arguments[2])
        for buffer in quiet {
            for channel in 0..<Int(buffer.format.channelCount) {
                for sample in 0..<Int(buffer.frameLength) {
                    buffer.floatChannelData![channel][sample] *= 0.015
                }
            }
        }
        let quietText = await run([silence(quiet[0].format)] + quiet, vocabulary: ["図書館"], model: .haasWhisper)
        precondition(quietText.contains("図書館"))
        let silentWhisper = await run([blank], model: .haasWhisper)
        precondition(silentWhisper.isEmpty)
        let original = await run(one)
        precondition(original.contains("公園"))
        engine.unload()
        print("Haas silence, cancel/restart, preview, format change, editing, long speech and idle release OK")
    }
}
#endif
