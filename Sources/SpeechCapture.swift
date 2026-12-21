import AppKit
import AVFoundation
import Speech
import Accelerate

enum VoiceModel: String, CaseIterable {
    case appleJapanese = "apple-ja"
    case appleEnglish = "apple-en"
    case whisperJapanese = "whisper-ja"
    case whisperAuto = "whisper-auto"

    case appleFrench = "apple-fr"
    case appleSpanish = "apple-es"
    case appleKorean = "apple-ko"
    case appleChinese = "apple-zh"
    case appleGerman = "apple-de"
    case whisperEnglish = "whisper-en"

    var locale: String {
        switch self {
        case .appleEnglish, .whisperEnglish: return "en-US"
        case .appleFrench: return "fr-FR"
        case .appleSpanish: return "es-ES"
        case .appleKorean: return "ko-KR"
        case .appleChinese: return "zh-CN"
        case .appleGerman: return "de-DE"
        default: return "ja-JP"
        }
    }

    var languageName: String {
        let id = String(locale.prefix(2))
        return Locale(identifier: id).localizedString(forLanguageCode: id)?.capitalized(with: Locale(identifier: id)) ?? id
    }

    var title: String {
        let name = self == .whisperAuto ? L("言語自動判定", "Auto-detect") : languageName
        return (usesWhisper ? "Whisper Turbo" : "Apple") + "  ·  " + name
    }

    var usesWhisper: Bool { rawValue.hasPrefix("whisper-") }
    static var available: [VoiceModel] {
        allCases.filter { model in
            let apple = SFSpeechRecognizer(locale: Locale(identifier: model.locale))?.supportsOnDeviceRecognition == true
            return apple && (!model.usesWhisper || WhisperTranscriber.isInstalled)
        }
    }
}

struct VoiceAudioPart {
    let samples: Data
    let sampleRate: Double

    // マイク切り替え前後の各区間を、Whisper のモノラル 16 kHz に揃える。
    func resampled() -> Data? {
        let stride = MemoryLayout<Float>.size
        let count = samples.count / stride
        guard count > 0, count < Int(UInt32.max), sampleRate > 0 else { return nil }
        if sampleRate == 16000 { return samples }
        let capacity = ceil(Double(count) * 16000 / sampleRate) + 512
        guard capacity < Double(UInt32.max),
              let source = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: UInt32(count)),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: UInt32(capacity)),
              let src = input.floatChannelData?[0], let dst = output.floatChannelData?[0] else { return nil }
        input.frameLength = UInt32(count)
        samples.copyBytes(to: UnsafeMutableRawBufferPointer(start: src, count: count * stride))
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent { flag.pointee = .endOfStream; return nil }
            sent = true
            flag.pointee = .haveData
            return input
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return Data(bytes: dst, count: Int(output.frameLength) * stride)
    }
}

enum WhisperTranscriber {
    static let environment = VoiceFiles.directory.appendingPathComponent("whisper-env")
    static let python = environment.appendingPathComponent("bin/python")
    static var modelURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub/models--mlx-community--whisper-large-v3-turbo/snapshots/a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb")
        return ["config.json", "weights.safetensors"].allSatisfy {
            FileManager.default.isReadableFile(atPath: url.appendingPathComponent($0).path)
        } ? url : nil
    }
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: environment.appendingPathComponent(".ready").path)
            && FileManager.default.isExecutableFile(atPath: python.path) && modelURL != nil
    }

    static func transcribe(_ parts: [VoiceAudioPart], model: VoiceModel, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let modelURL else { DispatchQueue.main.async { completion(nil) }; return }
            let task = Process()
            task.executableURL = python
            task.arguments = ["-I", "-c", """
                import sys, numpy as np, webrtcvad
                samples = np.frombuffer(sys.stdin.buffer.read(), dtype=np.float32).copy()
                vad = webrtcvad.Vad(2)
                voiced = 0
                for pos in range(0, len(samples)-319, 320):
                    frame = samples[pos:pos+320]
                    speech = vad.is_speech((frame.clip(-1,1)*32767).astype('<i2').tobytes(), 16000)
                    if speech and np.mean(frame**2) > 1e-6:
                        voiced += 1
                        if voiced >= 4:
                            break
                else:
                    sys.exit(0)
                import mlx_whisper
                result = mlx_whisper.transcribe(samples, path_or_hf_repo=sys.argv[1], language=sys.argv[2] or None, verbose=None)
                print(result['text'].strip())
                """, modelURL.path, model == .whisperJapanese ? "ja" : (model == .whisperEnglish ? "en" : "")]
            var env = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path]
            env["PATH"] = "/usr/bin:/bin"
            env["HF_HUB_DISABLE_TELEMETRY"] = "1"
            env["HF_HUB_OFFLINE"] = "1"
            task.environment = env
            let output = Pipe()
            let input = Pipe()
            task.standardInput = input
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            var text: String?
            do {
                try task.run()
                let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
                var failed = false
                for part in parts {
                    guard let audio = part.resampled() else { failed = true; break }
                    do { try input.fileHandleForWriting.write(contentsOf: audio) }
                    catch { failed = true; break }
                }
                try? input.fileHandleForWriting.close()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                timeout.cancel()
                if !failed && task.terminationStatus == 0 {
                    text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } catch { }
            DispatchQueue.main.async { completion(text) }
        }
    }
}

/// 音声データを認識要求に渡す。オーディオスレッドとメインスレッドの共有状態を保護する。
private final class VoiceAudioSink {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var audio: Data?
    private var power: Float = 0

    func setRequest(_ value: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }
        let previous = request
        request = value
        previous?.endAudio()
    }
    func recordForWhisper(_ enabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        audio = enabled ? Data() : nil
    }
    func takeAudio() -> Data? {
        lock.lock(); defer { lock.unlock() }
        let saved = audio
        audio = nil
        return saved
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        request?.append(buffer)
        if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            if audio != nil {
                if buffer.stride == 1 {
                    audio?.append(contentsOf: UnsafeRawBufferPointer(start: samples, count: Int(buffer.frameLength) * MemoryLayout<Float>.size))
                } else {
                    let channel = (0..<Int(buffer.frameLength)).map { samples[$0 * buffer.stride] }
                    channel.withUnsafeBytes { audio?.append(contentsOf: $0) }
                }
            }
            var rms: Float = 0
            vDSP_rmsqv(samples, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            power = min(1, max(0, (20 * log10f(max(rms, 0.00001)) + 55) / 55))
        }
    }
    func level() -> Float { lock.lock(); defer { lock.unlock() }; return power }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        request?.endAudio()
        request = nil
    }
}

/// 認識エンジンが無音後に新しい発話だけを返す場合も、それ以前の文章を保持する。
struct VoiceTranscript {
    private var committed = ""
    private var previousPhrases: [String] = []
    private var draft = ""
    private var lastEnd: TimeInterval = 0

    var text: String {
        committed + (previousPhrases + [draft]).joined(separator: "\n")
    }

    mutating func update(_ value: String, start: TimeInterval, end: TimeInterval) {
        guard !value.isEmpty else { return }
        let nextUtterance = lastEnd > 0 && start >= lastEnd - 0.05
        let clockRestarted = end > 0 && end + 2 < lastEnd && !draft.hasPrefix(value)
        // Apple が時刻を返さず、無音の後に短い別の文から認識を始める場合がある。
        let lostPrefix = draft.count >= 6 && value.count * 2 <= draft.count
            && !value.hasPrefix(draft.prefix(2))
        if let first = previousPhrases.first, value.hasPrefix(first), !nextUtterance {
            // 一時的に短くなった結果が全文に戻った場合は重複させない。
            previousPhrases.removeAll()
        } else if !draft.isEmpty, !value.hasPrefix(draft), nextUtterance || clockRestarted || lostPrefix {
            if lostPrefix && draft.hasSuffix(value) && !nextUtterance {
                previousPhrases.append(String(draft.dropLast(value.count)))
            } else {
                previousPhrases.append(draft)
            }
        }
        draft = value
        lastEnd = end
    }

    mutating func commit() {
        if !draft.isEmpty { committed = text + "\n" }
        previousPhrases.removeAll()
        draft = ""
        lastEnd = 0
    }
}

final class SpeechCapture {
    private var engine = AVAudioEngine()
    private var audioParts: [VoiceAudioPart] = []
    private let sink = VoiceAudioSink()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var active = false
    private var finishing = false
    private var generation = UUID()
    private var transcript = VoiceTranscript()
    private var rollover: DispatchWorkItem?
    private var pendingRequest: SFSpeechAudioBufferRecognitionRequest?
    private var finishTimeout: DispatchWorkItem?
    private var sampleRate: Double = 0
    private var model = VoiceModel.appleJapanese
    private var onText: ((String) -> Void)?
    private var onFinish: ((String, String?) -> Void)?
    private var onProcessing: (() -> Void)?
    private var configurationObserver: NSObjectProtocol?
    private var vocabulary: [String] = []

    var level: Float { sink.level() }
    static func authorize(_ completion: @escaping (String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else { completion(L("システム設定で KoeTane の音声認識を許可してください。", "Allow speech recognition for KoeTane in System Settings.")); return }
                AVCaptureDevice.requestAccess(for: .audio) { allowed in
                    DispatchQueue.main.async {
                        completion(allowed ? nil : L("システム設定で KoeTane のマイクを許可してください。", "Allow microphone access for KoeTane in System Settings."))
                    }
                }
            }
        }
    }

    func start(model: VoiceModel, microphone: String, vocabulary: [String],
               onText: @escaping (String) -> Void, onProcessing: @escaping () -> Void,
               onFinish: @escaping (String, String?) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: model.locale)),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw NSError(domain: "VoiceInput", code: 3, userInfo: [NSLocalizedDescriptionKey: L("オンデバイスの音声認識が利用できません。", "On-device speech recognition is unavailable.")])
        }
        self.recognizer = recognizer
        self.model = model
        self.vocabulary = vocabulary
        self.onText = onText
        self.onFinish = onFinish
        self.onProcessing = onProcessing
        transcript = VoiceTranscript()
        active = true
        finishing = false
        do {
            try prepareInput(engine, uid: microphone)
            try startInput()
        } catch {
            cancel()
            throw error
        }
    }

    func setModel(_ value: VoiceModel) { model = value }

    private func prepareInput(_ candidate: AVAudioEngine, uid: String) throws {
        let input = candidate.inputNode
        try AudioDevices.select(uid, on: input)
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw NSError(domain: "VoiceInput", code: 4, userInfo: [NSLocalizedDescriptionKey: L("マイクから音声を取得できません。", "No audio from the selected microphone.")])
        }
    }

    private func startInput() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        sampleRate = format.sampleRate
        // 録音途中で補正をオンにしても、冒頭から再認識できるようにする。
        sink.recordForWhisper(WhisperTranscriber.isInstalled)
        beginRecognition()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [sink] buffer, _ in sink.append(buffer) }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { [weak self, weak engine] _ in
            guard let self, self.engine === engine, self.active, !self.finishing, !self.engine.isRunning else { return }
            self.complete(note: L("マイクの接続が変わったため録音を終了しました。", "Recording ended because the audio device changed."))
        }
    }

    private func saveAudioPart() {
        if let audio = sink.takeAudio(), !audio.isEmpty {
            audioParts.append(VoiceAudioPart(samples: audio, sampleRate: sampleRate))
        }
    }

    private func disconnectInput() {
        generation = UUID()
        rollover?.cancel()
        finishTimeout?.cancel()
        pendingRequest = nil
        if let observer = configurationObserver { NotificationCenter.default.removeObserver(observer) }
        configurationObserver = nil
        stopEngine()
        sink.finish()
        task?.cancel()
        task = nil
    }

    func switchMicrophone(to uid: String) throws {
        guard active, !finishing else { return }
        let next = AVAudioEngine()
        try prepareInput(next, uid: uid)
        let previous = engine
        disconnectInput()
        saveAudioPart()
        transcript.commit()
        engine = next
        do {
            try startInput()
        } catch {
            disconnectInput()
            engine = previous
            do { try startInput() }
            catch { complete(note: L("マイクを再開できないため録音を終了しました。", "Recording stopped because the microphone could not restart.")) }
            throw error
        }
    }

    private func makeRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.contextualStrings = Array(vocabulary.prefix(100))
        return request
    }

    private func beginRecognition() {
        guard let recognizer else { return }
        generation = UUID()
        let token = generation
        let request: SFSpeechAudioBufferRecognitionRequest
        if let pendingRequest {
            request = pendingRequest
            self.pendingRequest = nil
        } else {
            request = makeRequest()
            sink.setRequest(request)
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.active, self.generation == token else { return }
                if let result {
                    let best = result.bestTranscription
                    let last = best.segments.last
                    self.transcript.update(best.formattedString, start: best.segments.first?.timestamp ?? 0,
                                           end: (last?.timestamp ?? 0) + (last?.duration ?? 0))
                    self.onText?(self.transcript.text)
                }
                if result?.isFinal == true || error != nil {
                    self.finishSegment(error: error)
                }
            }
        }
        if finishing {
            sink.finish()
            scheduleFallback()
        } else {
            scheduleRollover(after: 40, retries: 8)
        }
    }

    // 1分に達する前に区切る。話し続けている間は最大8秒、息継ぎを待つ。
    private func scheduleRollover(after delay: TimeInterval, retries: Int) {
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active, !self.finishing, self.generation == token else { return }
            if self.level > 0.22 && retries > 0 {
                self.scheduleRollover(after: 1, retries: retries - 1)
                return
            }
            // 前区間の確定待ち中もマイク入力を次の要求へ蓄える。
            self.rotateRequest()
        }
        rollover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func rotateRequest() {
        let next = makeRequest()
        pendingRequest = next
        sink.setRequest(next)
        scheduleFallback()
    }

    private func scheduleFallback() {
        finishTimeout?.cancel()
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active, self.generation == token else { return }
            self.task?.cancel()
            self.finishSegment(error: nil)
        }
        finishTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func finishSegment(error: Error?) {
        rollover?.cancel()
        finishTimeout?.cancel()
        if pendingRequest != nil {
            transcript.commit()
            beginRecognition()
        } else if finishing {
            complete()
        } else if let error {
            log("VoiceInput", "recognition ended: \((error as NSError).code)")
            if model.usesWhisper {
                // プレビューが中断しても停止操作まで録音を続ける。
                transcript.commit()
                sink.finish()
                task = nil
                generation = UUID()
            } else {
                complete(note: L("認識が中断されました。取得済みの文章を保存します。", "Recognition interrupted. Keeping the available transcript."))
            }
        } else {
            transcript.commit()
            beginRecognition()
        }
    }

    func stop() {
        guard active, !finishing else { return }
        finishing = true
        rollover?.cancel()
        stopEngine()
        if model.usesWhisper || task == nil {
            // 全区間の音声が揃った時点で、プレビューの確定を待たずに処理する。
            complete()
        } else if pendingRequest == nil {
            sink.finish()
            scheduleFallback()
        }
    }

    private func stopEngine() {
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    func cancel() { dispose(); _ = sink.takeAudio(); audioParts.removeAll() }

    private func complete(note: String? = nil) {
        guard active else { return }
        let captured = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinish
        onProcessing?()
        dispose()
        saveAudioPart()
        defer { audioParts.removeAll() }
        guard model.usesWhisper, !audioParts.isEmpty else {
            callback?(captured, note)
            return
        }
        WhisperTranscriber.transcribe(audioParts, model: model) { result in
            // 空文字は無音。実行に失敗した場合だけ Apple の結果に戻す。
            guard let result else {
                callback?(captured, L("Whisperの処理に失敗したためAppleの認識結果を保存しました。", "Whisper failed. Using the Apple transcript."))
                return
            }
            let noSpeech = captured.isEmpty && ["ご清聴ありがとうございました", "ご視聴ありがとうございました"].contains(
                result.trimmingCharacters(in: .punctuationCharacters))
            callback?(noSpeech ? "" : result, note)
        }
    }

    private func dispose() {
        active = false
        disconnectInput()
        onText = nil
        onFinish = nil
        onProcessing = nil
        recognizer = nil
    }

}
