#if KOETANE_HAAS
import AVFoundation
import CoreML
import HaasCoreML
import os

/// モデルの準備と録音開始はメインスレッドから行い、ロードと推論だけを外に出す。
final class HaasEngine {
    static let shared = HaasEngine()
    // 160msずつ処理し、発話の続き480msを認識に使う。
    fileprivate static let streamWindow = (chunk: 2, right: 6)
    static let statusChanged = Notification.Name("KoeTaneHaasStatusChanged")
    enum Status { case idle, loading, ready, unavailable }
    private(set) var status: Status = .idle {
        didSet {
            if status != oldValue { NotificationCenter.default.post(name: Self.statusChanged, object: nil) }
        }
    }
    static let directory = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
        .appendingPathComponent("Haas-ja-v1.5-fp16", isDirectory: true)
        .resolvingSymlinksInPath()
    static let isInstalled: Bool = {
        guard #available(macOS 15, *) else { return false }
        return ["config.json", "decoder.bin", "mel_filterbank.f32", "mel_window.f32", "vocab.json",
                "tokenizer.json", "encoder.mlpackage/Manifest.json",
                "encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                "encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"].allSatisfy {
            FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path)
        }
    }()

    private var loader: Task<HaasTranscriber, Error>?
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
        guard model == .haasJapanese else { unload(); return }
        let changed = idleTimeout != mode.idleTimeout
        idleTimeout = mode.idleTimeout
        // 初回の Core ML コンパイルだけは録音操作を待たずに始める。
        let firstLoad = Self.build != UserDefaults.standard.string(forKey: "haasPreparedBuild")
        if (firstLoad || mode == .high) && !underPressure && loader == nil {
            prepareForRecording()
        } else if changed && loader != nil {
            scheduleRelease()
        }
    }

    func prepareForRecording() {
        guard Self.isInstalled else { return }
        _ = load()
        // マイクの準備中に取り消した場合にも解放する。
        scheduleRelease(preparing: true)
    }

    func unload() {
        idleRelease?.cancel()
        idleRelease = nil
        loader = nil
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

    private static func prepareModel(using units: MLComputeUnits) async throws -> HaasTranscriber {
        let model = try await HaasTranscriber.load(directory: directory, computeUnits: units)
        try await model.prepare(streaming: true, chunk: streamWindow.chunk, right: streamWindow.right)
        return model
    }

    private func load() -> Task<HaasTranscriber, Error> {
        if let loader { return loader }
        let task = Task.detached(priority: .userInitiated) { [loadingFinished] in
            // モデルを選び直しても同じファイルを同時にコンパイルしない。
            await loadingFinished?.value
            do {
                return try await Self.prepareModel(using: .cpuAndNeuralEngine)
            } catch {
                return try await Self.prepareModel(using: .cpuAndGPU)
            }
        }
        loader = task
        status = .loading
        loadingFinished = Task { @MainActor [weak self] in
            let result = await task.result
            guard let self, self.loader == task else { return }
            switch result {
            case .success:
                if let build = Self.build { UserDefaults.standard.set(build, forKey: "haasPreparedBuild") }
                self.status = .ready
            case .failure:
                self.loader = nil
                self.status = .unavailable
            }
        }
        return task
    }

    func record(vocabulary: [String], phrase: UUID,
                notify: @escaping (HaasRecording.Update) -> Void) -> HaasRecording {
        // 取消直後にも、同じモデルを複数の推論で同時に使わない。
        let task = load()
        let recording = HaasRecording(loader: task, after: lastRecording, vocabulary: vocabulary,
                                      phrase: phrase) { [weak self] update in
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
    fileprivate let worker: Task<Void, Never>

    fileprivate init(loader: Task<HaasTranscriber, Error>, after previous: Task<Void, Never>?,
                     vocabulary: [String], phrase: UUID, notify: @escaping (Update) -> Void) {
        let (stream, input) = Input.makeStream(bufferingPolicy: .bufferingOldest(1536))
        self.input = input
        latestPhrase = OSAllocatedUnfairLock(initialState: phrase)
        worker = Task.detached(priority: .userInitiated) { [latestPhrase] in
            await previous?.value
            do {
                try Task.checkCancellation()
                let model = try await loader.value
                try Task.checkCancellation()
                try await Self.recognize(stream, with: model, vocabulary: vocabulary, phrase: phrase,
                                         latestPhrase: latestPhrase, notify: notify)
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
        send(.audio(copy))
    }

    func reset(phrase: UUID) {
        latestPhrase.withLock { $0 = phrase }
        send(.reset(phrase))
    }
    func finish() { input.finish() }
    func cancel() {
        worker.cancel()
        input.finish()
    }

    private func send(_ event: Event) {
        if case .dropped = input.yield(event) { input.finish(throwing: Failure.overrun) }
    }

    private static func recognize(_ stream: Input, with model: HaasTranscriber, vocabulary: [String],
                                  phrase: UUID, latestPhrase: OSAllocatedUnfairLock<UUID>,
                                  notify: @escaping (Update) -> Void) async throws {
        let words = Array(Set(vocabulary.prefix(100))).sorted()
        let boost = model.supportsVocabulary && !words.isEmpty ? try? Vocabulary(words) : nil
        let window = HaasEngine.streamWindow
        func open(_ vocabulary: Vocabulary?) throws -> LiveSession {
            // 640ms の認識窓が揃う最初の判定点（100ms 刻み）から推論を開始する。
            try LiveSession(transcriber: model, method: .stream, chunk: window.chunk, right: window.right,
                            vocabulary: vocabulary, phrases: PhraseConfig(minAudioSeconds: 0.7))
        }
        func makeSession() throws -> LiveSession {
            if let boost, let live = try? open(boost) { return live }
            return try open(nil)
        }
        var live = try makeSession()
        var converter: HaasAudioConverter?
        var current = phrase
        var displayed = ""
        for try await event in stream {
            try Task.checkCancellation()
            switch event {
            case let .reset(id):
                guard latestPhrase.withLock({ $0 }) == id else { continue }
                current = id
                live = try makeSession()
                converter = nil
                displayed = ""
            case let .audio(buffer):
                // 録り直し前にキューに残った区間は、変換も推論もせずに読み飛ばす。
                guard latestPhrase.withLock({ $0 }) == current else { continue }
                if converter?.inputFormat != buffer.format {
                    // マイクを切り替えても認識中の文章は残す。
                    if let converter { try live.push(converter.convert(nil)) }
                    converter = try HaasAudioConverter(buffer.format)
                }
                if let converter { try live.push(converter.convert(buffer)) }
                while try await live.step() {
                    try Task.checkCancellation()
                    guard latestPhrase.withLock({ $0 }) == current else { break }
                    let text = live.text
                    guard text != displayed else { continue }
                    displayed = text
                    let update = Update.transcript(current, text, final: false)
                    await MainActor.run { if !Task.isCancelled { notify(update) } }
                }
            }
        }
        try Task.checkCancellation()
        if let converter { try live.push(converter.convert(nil)) }
        let final = try await live.flush()
        let update = Update.transcript(current, final, final: true)
        await MainActor.run { if !Task.isCancelled { notify(update) } }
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
