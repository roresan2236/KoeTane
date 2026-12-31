#if KOETANE_HAAS
import CoreML
import Darwin
import Foundation
import HaasCoreML
import os

/// 同じアプリの子プロセス。マイクは本体だけで使い、音声と辞書はメモリ上で渡す。
final class HaasWorker {
    private static let argument = "--haas-worker"
    private let process: Process
    var isRunning: Bool { process.isRunning }
    private let channel: HaasChannel
    private let queue = DispatchQueue(label: "KoeTane.Haas", qos: .userInitiated)

    fileprivate enum Request: Codable {
        case open([String])
        case preview(Data)
        case audio(Data, final: Bool)
    }

    private init(model: VoiceModel) throws {
        guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
        let (parent, child) = try HaasChannel.pair()
        channel = parent
        process = Process()
        process.executableURL = executable
        process.arguments = [Self.argument, model.rawValue]
        process.standardInput = child
        process.standardOutput = FileHandle.nullDevice
        defer { try? child.close() }
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate() }
    }

    static func start(model: VoiceModel) async throws -> HaasWorker {
        let worker = try HaasWorker(model: model)
        _ = try await worker.exchange(nil)
        return worker
    }

    func open(_ words: [String]) async throws {
        _ = try await exchange(.open(words))
    }

    func preview(_ samples: [Float]) async throws -> String {
        try await exchange(.preview(samples.withUnsafeBytes { Data($0) }))
    }

    func transcribe(_ samples: [Float], final: Bool) async throws -> String {
        try await exchange(.audio(samples.withUnsafeBytes { Data($0) }, final: final))
    }

    /// 推論の完了を待つ読み取りで、UIやSwiftの協調スレッドを塞がない。
    private func exchange(_ request: Request?) async throws -> String {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [channel, process] in
                // 初回コンパイルには余裕を持たせる。子が応答を返さなくても次の録音を塞がない。
                let timeout = DispatchSource.makeTimerSource(queue: .global())
                timeout.setEventHandler {
                    channel.interrupt()
                    if process.isRunning { process.terminate() }
                }
                timeout.schedule(deadline: .now() + (request == nil ? 60 : 12))
                timeout.activate()
                defer { timeout.cancel() }
                continuation.resume(with: Result {
                    if let request { try channel.send(request) }
                    return try channel.receive(String.self)
                })
            }
        }
    }

    static func runIfNeeded() {
        let args = CommandLine.arguments
        guard args.count == 3, args[1] == argument, let model = VoiceModel(rawValue: args[2]),
              !model.usesAppleSpeech else { return }
        Task.detached(priority: .userInitiated) {
            do {
                let channel = try HaasChannel(handle: .standardInput)
                let models = try await HaasModels.prepare(model: model)
                let recognizer = HaasRecognizer(models: models)
                try channel.send("")
                while true {
                    let request = try channel.receive(Request.self)
                    try channel.send(try await recognizer.run(request))
                }
            } catch {
                // 親の終了・通信断・認識失敗。親側では EOF を認識失敗として扱う。
                exit(EXIT_FAILURE)
            }
        }
        dispatchMain()
    }
}

/// 初回でもCPUで先に録音を処理し、Neural Engineは録音を待たせずに準備する。
private final class HaasModels: @unchecked Sendable {
    private let preferred = OSAllocatedUnfairLock<HaasTranscriber?>(initialState: nil)

    static func prepare(model: VoiceModel) async throws -> HaasModels {
        let models = HaasModels()
        let directory = HaasEngine.directory
        if model == .haasWhisper {
            let encoder = HaasEngine.whisperDirectory.appendingPathComponent("encoder_stream_fast.onnx")
            let whisper = try await HaasTranscriber.load(directory: directory, streamingONNX: encoder)
            try await warm(whisper)
            models.preferred.withLock { $0 = whisper }
            return models
        }
        do {
            let cpu = try await HaasTranscriber.load(directory: directory, computeUnits: .cpuOnly)
            try await warm(cpu)
            models.preferred.withLock { $0 = cpu }
        } catch {
            try await models.prepareNeuralEngine()
            return models
        }
        Task.detached(priority: .utility) {
            try? await models.prepareNeuralEngine()
        }
        return models
    }

    private func prepareNeuralEngine() async throws {
        let neural = try await HaasTranscriber.load(directory: HaasEngine.directory, computeUnits: .cpuAndNeuralEngine)
        try await Self.warm(neural)
        preferred.withLock { $0 = neural }
    }

    private static func warm(_ model: HaasTranscriber) async throws {
        let window = HaasEngine.streamWindow
        try await model.prepare(streaming: true, chunk: window.chunk, right: window.right)
    }

    func current() throws -> HaasTranscriber {
        guard let model = preferred.withLock({ $0 }) else { throw CocoaError(.fileReadUnknown) }
        return model
    }
}

/// 一つの発話の途中ではモデルを切り替えず、次の発話から準備済みのものを使う。
private final class HaasRecognizer {
    private let models: HaasModels
    private var stream: StreamSession?
    private var vocabulary: Vocabulary?

    init(models: HaasModels) { self.models = models }

    private func makeStream(boost: Bool) throws -> StreamSession {
        let model = try models.current()
        let window = HaasEngine.streamWindow
        if boost, let vocabulary, model.supportsVocabulary,
           let session = try? model.makeStreamSession(chunk: window.chunk, right: window.right,
                                                     vocabulary: vocabulary) {
            return session
        }
        return try model.makeStreamSession(chunk: window.chunk, right: window.right)
    }

    func run(_ request: HaasWorker.Request) async throws -> String {
        switch request {
        case .open(let words):
            stream = nil
            vocabulary = words.isEmpty ? nil : try? Vocabulary(words)
            return ""
        case .preview(let data):
            // 仮表示のデコード状態やテキストは確定用セッションに渡さない。
            let draft = try makeStream(boost: false)
            try draft.push(samples(data))
            return try await draft.flush()
        case .audio(let data, let final):
            let live = try stream ?? makeStream(boost: true)
            try live.push(samples(data))
            if final {
                stream = nil
                return try await live.flush()
            }
            stream = live
            while live.ready { try await live.step() }
            return live.text
        }
    }

    private func samples(_ data: Data) throws -> [Float] {
        guard data.count.isMultiple(of: MemoryLayout<Float>.stride) else { throw CocoaError(.fileReadCorruptFile) }
        var values = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.stride)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }
}

/// 親子間専用のソケット。プロセスが中断しても相手に SIGPIPE を送らない。
private struct HaasChannel {
    private let handle: FileHandle
    private static let maxSize = 8 * 1024 * 1024

    init(handle: FileHandle) throws {
        self.handle = handle
        var enabled: Int32 = 1
        guard setsockopt(handle.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled,
                         socklen_t(MemoryLayout.size(ofValue: enabled))) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
    }

    static func pair() throws -> (HaasChannel, FileHandle) {
        var sockets = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw CocoaError(.fileReadUnknown) }
        let parent = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        return try (HaasChannel(handle: parent), child)
    }

    func interrupt() {
        shutdown(handle.fileDescriptor, SHUT_RDWR)
    }

    func send<T: Encodable>(_ message: T) throws {
        let bytes = try PropertyListEncoder().encode([message])
        guard bytes.count <= Self.maxSize else { throw CocoaError(.fileWriteUnknown) }
        try handle.write(contentsOf: withUnsafeBytes(of: UInt32(bytes.count)) { Data($0) })
        try handle.write(contentsOf: bytes)
    }

    func receive<T: Decodable>(_ type: T.Type) throws -> T {
        let count = try read(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard count <= Self.maxSize,
              let value = try PropertyListDecoder().decode([T].self, from: read(Int(count))).first
        else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    private func read(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let next = try handle.read(upToCount: count - data.count), !next.isEmpty else {
                throw CocoaError(.fileReadUnknown)
            }
            data.append(next)
        }
        return data
    }
}
#endif
