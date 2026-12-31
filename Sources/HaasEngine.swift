#if KOETANE_HAAS
import AVFoundation
import HaasCoreML
import os

/// モデルの準備と録音開始はメインスレッドから行い、ロードと推論だけを外に出す。
final class HaasEngine {
    static let shared = HaasEngine()
    // 160msずつ処理し、発話の続き480msを認識に使う。
    static let streamWindow = (chunk: 2, right: 6)
    static let statusChanged = Notification.Name("KoeTaneHaasStatusChanged")
    enum Status { case idle, loading, ready, unavailable }
    private(set) var status: Status = .idle {
        didSet {
            if status != oldValue { NotificationCenter.default.post(name: Self.statusChanged, object: nil) }
        }
    }
    static let whisperDirectory = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
        .appendingPathComponent("Haas-ja-v1.5-jojonki-int8", isDirectory: true)
        .resolvingSymlinksInPath()
    static let directory = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
        .appendingPathComponent("Haas-ja-v1.5-int8", isDirectory: true)
        .resolvingSymlinksInPath()
    static let isInstalled = isInstalled(.haasJapanese)

    static func isInstalled(_ model: VoiceModel) -> Bool {
        guard #available(macOS 15, *) else { return false }
        let shared = ["config.json", "decoder.bin", "mel_filterbank.f32", "mel_window.f32", "vocab.json",
                "tokenizer.json"]
        let encoder = ["encoder.mlpackage/Manifest.json",
                "encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                "encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"]
        if model == .haasWhisper {
            guard ["encoder_stream_fast.onnx", "encoder_weights.bin"].allSatisfy({
                FileManager.default.isReadableFile(atPath: whisperDirectory.appendingPathComponent($0).path)
            }) else { return false }
        }
        return (model == .haasWhisper ? shared : shared + encoder).allSatisfy {
            FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path)
        }
    }

    private var loadedModel: VoiceModel?
    private var loader: Task<HaasWorker, Error>?
    private weak var readyWorker: HaasWorker?
    private var loadingFinished: Task<Void, Never>?
    private var lastRecording: Task<Void, Never>?
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    private var idleRelease: Task<Void, Never>?
    private var idleTimeout: Duration
    private var underPressure = false
    private let pressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: .main)

    init(idleTimeout: Duration = .seconds(60)) {
        self.idleTimeout = idleTimeout
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.underPressure = !self.pressure.data.contains(.normal)
            if self.underPressure { self.scheduleRelease() }
        }
        pressure.activate()
    }

    func configure(model: VoiceModel, mode: PerformanceMode) {
        guard !model.usesAppleSpeech else { unload(); return }
        if loadedModel != model { unload() }
        let changed = idleTimeout != mode.idleTimeout
        idleTimeout = mode.idleTimeout
        // 初回の Core ML コンパイルだけは録音操作を待たずに始める。
        let firstLoad = model == .haasJapanese && Self.build != UserDefaults.standard.string(forKey: "haasPreparedBuild")
        if (firstLoad || mode == .high) && !underPressure && loader == nil {
            prepareForRecording(model: model)
        } else if changed && loader != nil {
            scheduleRelease()
        }
    }

    func prepareForRecording(model: VoiceModel = .haasJapanese) {
        guard Self.isInstalled(model) else { return }
        _ = load(model)
        // マイクの準備中に取り消した場合にも解放する。
        scheduleRelease(preparing: true)
    }

    func unload() {
        idleRelease?.cancel()
        idleRelease = nil
        loader = nil
        loadedModel = nil
        status = .idle
    }

    private func scheduleRelease(preparing: Bool = false) {
        idleRelease?.cancel()
        idleRelease = Task { @MainActor [weak self, lastRecording, loadingFinished, idleTimeout] in
            await loadingFinished?.value
            await lastRecording?.value
            guard !Task.isCancelled else { return }
            if preparing || self?.underPressure == false {
                do { try await Task.sleep(for: idleTimeout) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.unload()
        }
    }

    private func load(_ model: VoiceModel) -> Task<HaasWorker, Error> {
        if loadedModel != model { unload() }
        if status == .ready && readyWorker?.isRunning != true { unload() }
        if let loader { return loader }
        let task = Task.detached(priority: .userInitiated) { [loadingFinished] in
            // モデルを選び直しても同じファイルを同時にコンパイルしない。
            await loadingFinished?.value
            return try await HaasWorker.start(model: model)
        }
        loadedModel = model
        loader = task
        status = .loading
        loadingFinished = Task { @MainActor [weak self] in
            let result = await task.result
            guard let self, self.loader == task else { return }
            switch result {
            case .success(let worker):
                self.readyWorker = worker
                if model == .haasJapanese, let build = Self.build { UserDefaults.standard.set(build, forKey: "haasPreparedBuild") }
                self.status = .ready
            case .failure:
                self.loader = nil
                self.status = .unavailable
            }
        }
        return task
    }

    func record(model: VoiceModel = .haasJapanese, vocabulary: [String], phrase: UUID, preview: ((UUID, String) -> Void)? = nil,
                notify: @escaping (HaasRecording.Update) -> Void) -> HaasRecording {
        // 取消直後にも、同じモデルを複数の推論で同時に使わない。
        let task = load(model)
        let recording = HaasRecording(whisper: model == .haasWhisper, loader: task, after: lastRecording, vocabulary: vocabulary,
                                      phrase: phrase, preview: preview) { [weak self] update in
            if case .failed = update, self?.loader == task {
                self?.loader = nil
                self?.status = .unavailable
            }
            notify(update)
        }
        lastRecording = recording.worker
        scheduleRelease()
        return recording
    }
}

/// マイク、カーソルの移動、終了を届いた順に一つのタスクで処理する。
final class HaasRecording {
    enum Update {
        case transcript(UUID, String, final: Bool)
        case failed
    }
    private enum Event {
        case audio(AVAudioPCMBuffer)
        case reset(UUID)
    }
    private enum Failure: Error { case invalidAudio, overrun }
    private typealias Input = AsyncThrowingStream<Event, Error>
    private let input: Input.Continuation
    private let latestPhrase: OSAllocatedUnfairLock<UUID>
    private let finishing = OSAllocatedUnfairLock(initialState: false)
    fileprivate let worker: Task<Void, Never>

    fileprivate init(whisper: Bool, loader: Task<HaasWorker, Error>, after previous: Task<Void, Never>?,
                     vocabulary: [String], phrase: UUID, preview: ((UUID, String) -> Void)?,
                     notify: @escaping (Update) -> Void) {
        let (stream, input) = Input.makeStream(bufferingPolicy: .bufferingOldest(1536))
        self.input = input
        latestPhrase = OSAllocatedUnfairLock(initialState: phrase)
        let (blocks, output) = Blocks.makeStream(bufferingPolicy: .bufferingOldest(1024))
        let conversion = Task.detached(priority: .userInitiated) { [latestPhrase] in
            do {
                try await Self.convert(stream, whisper: whisper, preview: preview != nil, phrase: phrase, latestPhrase: latestPhrase, output: output)
                output.finish()
            } catch { output.finish(throwing: error) }
        }
        worker = Task.detached(priority: .userInitiated) { [latestPhrase, finishing] in
            defer { conversion.cancel(); input.finish() }
            await previous?.value
            do {
                try Task.checkCancellation()
                let words = Array(Set(vocabulary.prefix(100))).sorted()
                var current: UUID?
                var committed = ""
                var displayed = ""
                for try await block in blocks {
                    try Task.checkCancellation()
                    guard latestPhrase.withLock({ $0 }) == block.id else { continue }
                    if block.kind == .finish {
                        let final = current == block.id ? committed : ""
                        await MainActor.run {
                            if !Task.isCancelled { notify(.transcript(block.id, final, final: true)) }
                        }
                        return
                    }
                    if block.kind == .preview && (preview == nil || block.id != phrase || finishing.withLock({ $0 })) {
                        continue
                    }
                    let model = try await loader.value
                    guard latestPhrase.withLock({ $0 }) == block.id else { continue }
                    if current != block.id {
                        try await model.open(words)
                        current = block.id
                        committed = ""
                        displayed = ""
                    }
                    if block.kind == .preview {
                        guard let preview, !finishing.withLock({ $0 }) else { continue }
                        let text = try await model.preview(block.audio)
                        await MainActor.run {
                            if !Task.isCancelled && !text.isEmpty && !finishing.withLock({ $0 })
                                && latestPhrase.withLock({ $0 }) == block.id {
                                preview(block.id, text)
                            }
                        }
                        continue
                    }
                    let part = try await model.transcribe(block.audio, final: block.kind == .endPhrase)
                    let text = committed + part
                    if block.kind == .endPhrase { committed = text }
                    guard text != displayed else { continue }
                    displayed = text
                    await MainActor.run {
                        if !Task.isCancelled && latestPhrase.withLock({ $0 }) == block.id {
                            notify(.transcript(block.id, text, final: false))
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { await MainActor.run { notify(.failed) } }
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        // タップから返した後も有効なコピーだけをワーカーへ渡す。
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { input.finish(throwing: Failure.invalidAudio); return }
        copy.frameLength = buffer.frameLength
        for (src, dst) in zip(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList),
                              UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)) {
            guard let source = src.mData, let target = dst.mData, src.mDataByteSize <= dst.mDataByteSize
            else { input.finish(throwing: Failure.invalidAudio); return }
            memcpy(target, source, Int(src.mDataByteSize))
        }
        appendOwned(copy)
    }

    /// 増幅済みのバッファはタップから独立しているので、そのまま渡せる。
    func appendOwned(_ buffer: AVAudioPCMBuffer) {
        send(.audio(buffer))
    }

    func reset(phrase: UUID) {
        latestPhrase.withLock { $0 = phrase }
        send(.reset(phrase))
    }
    func finish() {
        finishing.withLock { $0 = true }
        input.finish()
    }
    func cancel() {
        worker.cancel()
        input.finish()
    }

    private func send(_ event: Event) {
        if case .dropped = input.yield(event) { input.finish(throwing: Failure.overrun) }
    }

    private typealias Blocks = AsyncThrowingStream<Block, Error>
    private struct Block {
        enum Kind { case preview, speech, endPhrase, finish }
        let id: UUID
        let kind: Kind
        let audio: [Float]
    }

    /// マイクの変換と発話区切りは推論と並行して進める。変換器を触るのはこのタスクだけ。
    private static func convert(_ input: Input, whisper: Bool, preview: Bool, phrase: UUID, latestPhrase: OSAllocatedUnfairLock<UUID>,
                                output: Blocks.Continuation) async throws {
        var phrases = try Phrases(id: phrase, output: output, whisper: whisper, preview: preview)
        var converter: HaasAudioConverter?
        for try await event in input {
            try Task.checkCancellation()
            switch event {
            case .reset(let id):
                guard latestPhrase.withLock({ $0 }) == id else { continue }
                phrases = try Phrases(id: id, output: output, whisper: whisper, preview: false)
                converter = nil
            case .audio(let buffer):
                guard latestPhrase.withLock({ $0 }) == phrases.id else { continue }
                if converter?.inputFormat != buffer.format {
                    if let converter { try phrases.push(converter.convert(nil)) }
                    converter = try HaasAudioConverter(buffer.format)
                }
                if let converter { try phrases.push(converter.convert(buffer)) }
            }
        }
        try Task.checkCancellation()
        if let converter { try phrases.push(converter.convert(nil)) }
        try phrases.finish()
    }

    /// SDKと同じ100msごとの発話判定。無音は判定に使い、発話のない間は子プロセスを呼ばない。
    private final class Phrases {
        let id: UUID
        private let output: Blocks.Continuation
        private let segmenter: PhraseSegmenter
        private let frame = Int(PhraseConfig.frameSeconds * 16_000)
        // Haas v1.5 の1フレームは80ms（160サンプル × 8）。
        private static let frameSamples = 160 * 8
        private static let firstWindow = (HaasEngine.streamWindow.chunk + HaasEngine.streamWindow.right) * frameSamples
        private var nextWindow = firstWindow
        private var pending = [Float]()
        private var sent = 0
        private var needsPreview: Bool

        init(id: UUID, output: Blocks.Continuation, whisper: Bool, preview: Bool) throws {
            needsPreview = preview
            self.id = id
            self.output = output
            segmenter = try PhraseSegmenter(config: PhraseConfig(minAudioSeconds: 0.5, floorMarginDb: whisper ? 4 : 6).forMethod(.stream))
        }

        func push(_ samples: [Float]) throws {
            pending.append(contentsOf: samples)
            let whole = pending.count - pending.count % frame
            for start in stride(from: 0, to: whole, by: frame) {
                segmenter.push(pending[start..<(start + frame)])
                if segmenter.ended() { try closePhrase() }
                else if segmenter.readable() { try sendSpeech() }
            }
            pending.removeFirst(whole)
        }

        private func sendSpeech() throws {
            let audio = segmenter.audio
            if needsPreview {
                needsPreview = false
                try emit(Block(id: id, kind: .preview, audio: audio))
            }
            // StreamSession.ready と同じ判定にして、推論できるときだけ送る。
            guard audio.count > nextWindow else { return }
            try emit(Block(id: id, kind: .speech, audio: Array(audio[sent...])))
            repeat { nextWindow += HaasEngine.streamWindow.chunk * Self.frameSamples } while audio.count > nextWindow
            sent = audio.count
        }

        private func closePhrase() throws {
            let phrase = segmenter.takePhrase()
            try emit(Block(id: id, kind: .endPhrase, audio: Array(phrase.audio[sent...])))
            sent = 0
            nextWindow = Self.firstWindow
        }

        func finish() throws {
            if !pending.isEmpty { segmenter.push(pending) }
            if segmenter.hasSpeech() { try closePhrase() }
            try emit(Block(id: id, kind: .finish, audio: []))
        }

        private func emit(_ block: Block) throws {
            if case .dropped = output.yield(block) { throw Failure.overrun }
        }
    }
}

/// 変換器をタップごとに作り直すとサンプル境界で音が欠ける。終端で残りも読み出す。
private final class HaasAudioConverter {
    private let converter: AVAudioConverter
    private var scratch: AVAudioPCMBuffer?
    var inputFormat: AVAudioFormat { converter.inputFormat }
    private enum Failure: Error { case conversion }

    init(_ format: AVAudioFormat) throws {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: format, to: mono) else { throw Failure.conversion }
        converter.downmix = true
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer?) throws -> [Float] {
        let length = Double(buffer?.frameLength ?? 0) * 16_000 / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(length)) + 256
        if (scratch?.frameCapacity ?? 0) < capacity {
            scratch = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
        }
        guard let output = scratch else { throw Failure.conversion }
        var next = buffer
        var samples: [Float] = []
        samples.reserveCapacity(Int(capacity))
        repeat {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if let input = next {
                    next = nil
                    state.pointee = .haveData
                    return input
                }
                state.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            guard status != .error, let floats = output.floatChannelData?[0] else { throw Failure.conversion }
            samples.append(contentsOf: UnsafeBufferPointer(start: floats, count: Int(output.frameLength)))
            if status != .haveData || output.frameLength == 0 { break }
        } while true
        return samples
    }
}
#endif
