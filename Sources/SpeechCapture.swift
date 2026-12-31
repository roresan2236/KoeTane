import AppKit
import AVFoundation
import Speech
import Accelerate

enum PerformanceMode: String, Codable, CaseIterable {
    case light, standard, high

    static var recommended: Self {
        ProcessInfo.processInfo.physicalMemory <= 8 * 1_073_741_824 ? .light : .standard
    }

    var title: String {
        switch self {
        case .light: return L("軽量", "Light")
        case .standard: return L("標準", "Standard")
        case .high: return L("高パフォーマンス", "High Performance")
        }
    }

    var idleTimeout: Duration {
        switch self {
        case .light: return .seconds(30)
        case .standard: return .seconds(60)
        case .high: return .seconds(300)
        }
    }

    var meterInterval: TimeInterval {
        switch self {
        case .light: return 0.15
        case .standard: return 0.1
        case .high: return 0.07
        }
    }
}

enum VoiceModel: String, CaseIterable {
    case appleJapanese = "apple-ja"
    #if KOETANE_HAAS
    case haasJapanese = "haas-ja-v1.5"
    case haasWhisper = "haas-ja-v1.5-jojonki"
    #endif
    case appleEnglish = "apple-en"
    case appleFrench = "apple-fr"
    case appleSpanish = "apple-es"
    case appleKorean = "apple-ko"
    case appleChinese = "apple-zh"
    case appleGerman = "apple-de"

    var locale: String {
        switch self {
        case .appleEnglish: return "en-US"
        case .appleFrench: return "fr-FR"
        case .appleSpanish: return "es-ES"
        case .appleKorean: return "ko-KR"
        case .appleChinese: return "zh-CN"
        case .appleGerman: return "de-DE"
        case .appleJapanese: return "ja-JP"
        #if KOETANE_HAAS
        case .haasJapanese, .haasWhisper: return "ja-JP"
        #endif
        }
    }

    private var languageCode: String { String(locale.prefix(2)) }
    var languageName: String { Locale.koeTaneUI.localizedString(forLanguageCode: languageCode) ?? languageCode }

    static var defaultJapanese: VoiceModel {
        #if KOETANE_HAAS
        if HaasEngine.isInstalled { return .haasJapanese }
        #endif
        return .appleJapanese
    }

    static var initialModels: [VoiceModel] {
        let preferred = defaultJapanese
        return [preferred] + allCases.filter { $0 != preferred && $0.usesAppleSpeech }
    }

    var usesAppleSpeech: Bool {
        #if KOETANE_HAAS
        return self != .haasJapanese && self != .haasWhisper
        #else
        return true
        #endif
    }

    var title: String {
        #if KOETANE_HAAS
        if self == .haasWhisper { return L("Haas v1.5  ·  日本語（ささやき声）", "Haas v1.5  ·  Japanese (whispered)") }
        #endif
        return (usesAppleSpeech ? "Apple" : "Haas v1.5") + "  ·  " + languageName
    }

    static func historyTitle(_ stored: String) -> String {
        if let model = VoiceModel(rawValue: stored) { return model.title }
        if stored == "haas-ja-v1.5" { return "Haas v1.5  ·  " + appleJapanese.languageName }
        // 旧モデルの識別子・表示名は履歴を読み出すときだけ現在の言語に合わせる。
        let previousEngine = "Whisper Turbo"
        let automatic = L("言語自動判定", "Auto-detect")
        switch stored {
        case "whisper-ja": return previousEngine + "  ·  " + appleJapanese.languageName
        case "whisper-en": return previousEngine + "  ·  " + appleEnglish.languageName
        case "whisper-auto": return previousEngine + "  ·  " + automatic
        default: break
        }
        let parts = stored.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, ["Apple", previousEngine].contains(parts[0]) else { return stored }
        if parts[0] == previousEngine, ["言語自動判定", "Auto-detect"].contains(parts[1]) {
            return previousEngine + "  ·  " + automatic
        }
        for model in allCases {
            for id in [model.languageCode, "ja", "en"] {
                let language = Locale(identifier: id).localizedString(forLanguageCode: model.languageCode)
                if language?.caseInsensitiveCompare(parts[1]) == .orderedSame {
                    return parts[0] + "  ·  " + model.languageName
                }
            }
        }
        return stored
    }

    static var availableLiveModels: [VoiceModel] {
        allCases.filter { model in
            #if KOETANE_HAAS
            if !model.usesAppleSpeech { return HaasEngine.isInstalled(model) }
            #endif
            return SFSpeechRecognizer(locale: Locale(identifier: model.locale))?.supportsOnDeviceRecognition == true
        }
    }
}

enum MicrophoneGain: Int, CaseIterable {
    case automatic = -1, off = 0, plus5 = 5, plus10 = 10, plus15 = 15, plus20 = 20
    case plus25 = 25, plus30 = 30, plus35 = 35, plus40 = 40

    var title: String {
        switch self {
        case .automatic: return L("自動（最大 +30 dB）", "Auto (up to +30 dB)")
        case .off: return L("オフ（0 dB）", "Off (0 dB)")
        default: return "+\(rawValue) dB"
        }
    }
}

/// 全チャンネルに同じ倍率を使い、急な大音量では即座に抑えて約250msかけて戻す。
struct MicrophoneAmplifier {
    private let automatic: Bool
    private let maximum: Float
    private var previous: Float?

    init(_ gain: MicrophoneGain) {
        automatic = gain == .automatic
        maximum = pow(10, Float(automatic ? 30 : gain.rawValue) / 20)
    }

    private func peak(of input: AVAudioPCMBuffer) -> Float {
        guard let channels = input.floatChannelData else { return 0 }
        var peak: Float = 0
        for channel in 0..<Int(input.format.channelCount) {
            var value: Float = 0
            vDSP_maxmgv(channels[channel], vDSP_Stride(input.stride), &value, vDSP_Length(input.frameLength))
            peak = max(peak, value)
        }
        return peak
    }

    private func targetGain(peak: Float) -> Float {
        // 自動ではピークを約 −18 dBFS に寄せる。通常の声はそのまま通す。
        guard automatic, peak > 0 else { return maximum }
        return min(maximum, max(1, 0.126 / peak))
    }

    mutating func process(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard maximum > 1, input.frameLength > 0, let source = input.floatChannelData,
              let output = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength),
              let destination = output.floatChannelData else { return input }
        output.frameLength = input.frameLength
        let peak = peak(of: input)
        let desired = targetGain(peak: peak)
        let limit = 0.95 / max(peak, 0.000001)
        let start = min(previous ?? desired, limit)
        let seconds = Float(input.frameLength) / Float(input.format.sampleRate)
        let response = desired < start ? Float(0.015) : 0.25
        let end = min(limit, start + (desired - start) * (1 - exp(-seconds / response)))
        previous = end
        var step = (end - start) / Float(input.frameLength)
        for channel in 0..<Int(input.format.channelCount) {
            var scale = start
            vDSP_vrampmul(source[channel], vDSP_Stride(input.stride), &scale, &step,
                          destination[channel], vDSP_Stride(output.stride), vDSP_Length(input.frameLength))
        }
        return output
    }
}

/// 音声データを認識要求に渡す。オーディオスレッドとメインスレッドの共有状態を保護する。
private final class VoiceAudioSink {
    private let lock = NSLock()
    private var receive: ((AVAudioPCMBuffer, Bool) -> Void)?
    private var amplifier = MicrophoneAmplifier(.off)
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var power: Float = 0
    private var peak: Float?
    private var showsWaveform = false

    init(receive: ((AVAudioPCMBuffer, Bool) -> Void)? = nil) { self.receive = receive }

    func setGain(_ gain: MicrophoneGain) {
        lock.lock(); defer { lock.unlock() }
        amplifier = MicrophoneAmplifier(gain)
    }

    func setWaveformVisible(_ visible: Bool) {
        lock.lock(); defer { lock.unlock() }
        showsWaveform = visible
        if !visible { peak = nil }
    }

    func setRequest(_ value: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }
        let previous = request
        request = value
        previous?.endAudio()
    }

    func append(_ input: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        let buffer = amplifier.process(input)
        request?.append(buffer)
        receive?(buffer, buffer !== input)
        // Apple の発話区切りには波形を隠していても音量が必要。
        guard showsWaveform || request != nil else { return }
        if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var rms: Float = 0
            vDSP_rmsqv(samples, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            power = min(1, max(0, (20 * log10f(max(rms, 0.00001)) + 55) / 55))
            if showsWaveform { peak = max(peak ?? 0, power) }
        }
    }
    // 描画の間に入った短い発声を拾う。Apple の発話区切りは直近の音量で判定する。
    func meterLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        let value = peak ?? power
        peak = nil
        return value
    }

    func level() -> Float { lock.lock(); defer { lock.unlock() }; return power }
    func finish() {
        lock.lock()
        receive = nil
        lock.unlock()
        setRequest(nil)
    }
}

/// 認識エンジンが無音後に新しい発話だけを返す場合も、それ以前の文章を保持する。
struct VoiceTranscript {
    private var committed = ""
    private var previousPhrases = ""
    private var prefix = ""
    private var draft = ""
    private var lastStart: TimeInterval = 0
    private var lastEnd: TimeInterval = 0

    var text: String {
        committed + previousPhrases + prefix + draft
    }

    // Apple が区間の途中から結果を返したら、重なる文字を二重に入れずに冒頭だけを残す。
    private func displacedPrefix(by value: String, timed: Bool) -> Substring? {
        let minimum = timed ? 2 : 4
        let head = value.prefix(minimum)
        guard head.count == minimum else { return nil }
        var search = draft.dropFirst()
        while let start = search.range(of: head)?.lowerBound {
            let suffix = draft[start...]
            if value.hasPrefix(suffix) { return draft[..<start] }
            search = draft[draft.index(after: start)...]
        }
        return nil
    }

    @discardableResult
    mutating func update(_ value: String, start: TimeInterval, end: TimeInterval) -> Bool {
        guard !value.isEmpty else { return false }
        let nextUtterance = lastEnd > 0 && start >= lastEnd - 0.05 && start > lastStart
        let advanced = start > lastStart + 0.1
        let untimed = end == 0 || lastEnd == 0 || (start == 0 && lastStart == 0)
        let clockRestarted = end > 0 && end + 2 < lastEnd && !draft.hasPrefix(value)
        lastStart = start
        lastEnd = end
        if value == draft && !nextUtterance { return false }

        if !previousPhrases.isEmpty && !nextUtterance && value.hasPrefix(previousPhrases.prefix { $0 != "\n" }) {
            previousPhrases = ""
            prefix = ""
        } else if !prefix.isEmpty && !nextUtterance && value.hasPrefix(prefix) {
            prefix = ""
        } else if !draft.isEmpty && (nextUtterance || !value.hasPrefix(draft)) {
            if !nextUtterance, advanced || untimed, let leading = displacedPrefix(by: value, timed: advanced) {
                prefix += leading
            } else if nextUtterance || clockRestarted || (untimed && startsNewPhrase(value)) {
                previousPhrases += prefix + draft + "\n"
                prefix = ""
            }
        }
        draft = value
        return true
    }

    private func startsNewPhrase(_ value: String) -> Bool {
        guard !value.hasPrefix(draft.prefix(2)) else { return false }
        if let last = draft.last, "。！？.!?".contains(last), !value.hasSuffix(draft.suffix(3)) { return true }
        return draft.count >= 6 && value.count * 2 <= draft.count
    }

    mutating func commit() {
        if !draft.isEmpty { committed = text + "\n" }
        previousPhrases = ""
        prefix = ""
        draft = ""
        lastStart = 0
        lastEnd = 0
    }
}

final class SpeechCapture {
    private var engine: AVAudioEngine

    init(input: AVAudioEngine) { engine = input }

    private var sink = VoiceAudioSink()
    var microphoneGain: MicrophoneGain = .off {
        didSet { if oldValue != microphoneGain { sink.setGain(microphoneGain) } }
    }
    var showsWaveform = true {
        didSet { sink.setWaveformVisible(showsWaveform) }
    }
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var active = false
    private var finishing = false
    private var generation = UUID()
    private var transcript = VoiceTranscript()
    #if KOETANE_HAAS
    private var haas: HaasRecording?
    private var haasText = ""
    #endif
    private var rollover: DispatchWorkItem?
    private var pendingRequests: [SFSpeechAudioBufferRecognitionRequest] = []
    private var finishTimeout: DispatchWorkItem?
    private var onText: ((String) -> Void)?
    private var onPreview: ((String) -> Void)?
    private var onFinish: ((String, String?) -> Void)?
    private var onProcessing: (() -> Void)?
    private var configurationObserver: NSObjectProtocol?
    private var vocabulary: [String] = []

    func meterLevel() -> Float { sink.meterLevel() }
    static func authorize(model: VoiceModel, _ completion: @escaping (String?) -> Void) {
        if !model.usesAppleSpeech || SFSpeechRecognizer.authorizationStatus() == .authorized {
            authorizeMicrophone(completion)
            return
        }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else { completion(L("システム設定で KoeTane の音声認識を許可してください。", "Allow speech recognition for KoeTane in System Settings.")); return }
                authorizeMicrophone(completion)
            }
        }
    }

    private static func authorizeMicrophone(_ completion: @escaping (String?) -> Void) {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { completion(nil); return }
        AVCaptureDevice.requestAccess(for: .audio) { allowed in
            DispatchQueue.main.async {
                completion(allowed ? nil : L("システム設定で KoeTane のマイクを許可してください。", "Allow microphone access for KoeTane in System Settings."))
            }
        }
    }

    func start(model: VoiceModel, vocabulary: [String], onPreview: ((String) -> Void)? = nil,
               onText: @escaping (String) -> Void, onProcessing: @escaping () -> Void,
               onFinish: @escaping (String, String?) -> Void) throws {
        if model.usesAppleSpeech {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: model.locale)),
                  recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
                throw NSError(domain: "VoiceInput", code: 3, userInfo: [NSLocalizedDescriptionKey: L("オンデバイスの音声認識が利用できません。", "On-device speech recognition is unavailable.")])
            }
            self.recognizer = recognizer
        }
        self.vocabulary = vocabulary
        self.onPreview = onPreview
        self.onText = onText
        self.onFinish = onFinish
        self.onProcessing = onProcessing
        transcript = VoiceTranscript()
        active = true
        finishing = false
        do {
            #if KOETANE_HAAS
            if !model.usesAppleSpeech {
                guard HaasEngine.isInstalled(model) else {
                    throw NSError(domain: "VoiceInput", code: 5, userInfo: [NSLocalizedDescriptionKey:
                        L("Haas を利用できません。設定で Apple を選んでください。", "Haas is unavailable. Choose Apple in Settings.")])
                }
                startHaas(model: model)
            }
            #endif
            try startInput()
        } catch {
            cancel()
            throw error
        }
    }

    #if KOETANE_HAAS
    private func startHaas(model: VoiceModel) {
        haasText = ""
        let preview: ((UUID, String) -> Void)? = onPreview.map { callback in
            { [weak self] phrase, text in
                guard let self, active, !finishing, generation == phrase, haasText.isEmpty else { return }
                callback(text)
            }
        }
        haas = HaasEngine.shared.record(model: model, vocabulary: vocabulary, phrase: generation, preview: preview) { [weak self] update in
            guard let self, self.active else { return }
            switch update {
            case let .transcript(phrase, text, final):
                guard self.generation == phrase else { return }
                self.haasText = text
                if final { self.complete() }
                else { self.onText?(text) }
            case .failed:
                self.complete(note: L("Haas の認識が中断されました。設定で Apple に戻せます。",
                                      "Haas recognition stopped. You can switch to Apple in Settings."))
            }
        }
    }
    #endif

    private func startInput() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // 旧マイクのタップから遅れて届いたバッファを次の認識要求に混ぜない。
        if recognizer != nil {
            sink = VoiceAudioSink()
            if task == nil { beginRecognition() }
            else { rotateRequest() }
        }
        #if KOETANE_HAAS
        if let haas {
            sink = VoiceAudioSink { buffer, owned in
                if owned { haas.appendOwned(buffer) }
                else { haas.append(buffer) }
            }
        }
        #endif
        sink.setGain(microphoneGain)
        sink.setWaveformVisible(showsWaveform)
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

    private func detachInput() {
        if let observer = configurationObserver { NotificationCenter.default.removeObserver(observer) }
        configurationObserver = nil
        stopEngine()
        sink.finish()
    }

    func switchMicrophone(to next: AVAudioEngine) throws {
        guard active, !finishing else { return }
        let previous = engine
        // 切り替え前のタスクを破棄せず、新しいマイクの音声は別の要求で受ける。
        detachInput()
        engine = next
        do {
            try startInput()
        } catch {
            detachInput()
            engine = previous
            do { try startInput() }
            catch { complete(note: L("マイクを再開できないため録音を終了しました。", "Recording stopped because the microphone could not restart.")) }
            throw error
        }
    }

    /// カーソル移動時は認識対象だけを切り替える。マイク、タップ、音量設定には触れない。
    func beginNewPhrase() {
        guard active, !finishing else { return }
        #if KOETANE_HAAS
        if let haas {
            generation = UUID()
            haasText = ""
            haas.reset(phrase: generation)
            return
        }
        #endif
        guard !transcript.text.isEmpty else { return }
        rollover?.cancel()
        finishTimeout?.cancel()
        let previous = task
        transcript = VoiceTranscript()
        // 先に新しい要求を接続し、旧要求から遅れて届く結果は generation で除外する。
        beginRecognition()
        previous?.cancel()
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
        if pendingRequests.isEmpty {
            request = makeRequest()
            sink.setRequest(request)
        } else {
            request = pendingRequests.removeFirst()
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.active, self.generation == token else { return }
                if let result {
                    let best = result.bestTranscription
                    let last = best.segments.last
                    let changed = self.transcript.update(best.formattedString,
                        start: best.segments.first?.timestamp ?? 0, end: (last?.timestamp ?? 0) + (last?.duration ?? 0))
                    if changed { self.onText?(self.transcript.text) }
                }
                if result?.isFinal == true || error != nil {
                    self.finishSegment(error: error)
                }
            }
        }
        if !pendingRequests.isEmpty {
            // 確定待ちの間に複数回切り替えたときは、既に閉じた要求から順に認識する。
            scheduleFallback()
        } else if finishing {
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
            if self.sink.level() > 0.22 && retries > 0 {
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
        rollover?.cancel()
        let next = makeRequest()
        pendingRequests.append(next)
        sink.setRequest(next)
        if pendingRequests.count == 1 { scheduleFallback() }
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
        if !pendingRequests.isEmpty {
            transcript.commit()
            beginRecognition()
        } else if finishing {
            complete()
        } else if let error {
            log("VoiceInput", "recognition ended: \((error as NSError).code)")
            complete(note: L("認識が中断されました。取得済みの文章を保存します。", "Recognition interrupted. Keeping the available transcript."))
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
        #if KOETANE_HAAS
        if let haas {
            sink.finish()
            haas.finish()
            return
        }
        #endif
        if task == nil {
            complete()
        } else if pendingRequests.isEmpty {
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

    func cancel() { dispose() }

    private func complete(note: String? = nil) {
        guard active else { return }
        var text = transcript.text
        #if KOETANE_HAAS
        if haas != nil { text = haasText }
        #endif
        let captured = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinish
        onProcessing?()
        dispose()
        callback?(captured, note)
    }

    private func dispose() {
        active = false
        generation = UUID()
        rollover?.cancel()
        finishTimeout?.cancel()
        pendingRequests.removeAll()
        detachInput()
        #if KOETANE_HAAS
        haas?.cancel()
        haas = nil
        haasText = ""
        #endif
        task?.cancel()
        task = nil
        onText = nil
        onPreview = nil
        onFinish = nil
        onProcessing = nil
        recognizer = nil
    }

}
