import AppKit
import Foundation
import CryptoKit

enum VoiceFiles {
    #if KOETANE_STORE_TESTS
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("KoeTane-tests-" + UUID().uuidString, isDirectory: true)
    #else
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/KoeTane", isDirectory: true)
    #endif
    static let history = directory.appendingPathComponent("VoiceHistory.json")
    static let dictionary = directory.appendingPathComponent("VoiceDictionary.json")
    static let settings = directory.appendingPathComponent("VoiceSettings.json")

    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    @discardableResult
    static func write<T: Encodable>(_ value: T, to url: URL) throws -> Data {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // 権限の設定を含め、失敗し得る準備をすべて済ませてから同一ディレクトリで置き換える。
        let data = try encoder.encode(value)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return data
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

struct VoiceShortcut: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt
    var doubleTap: Bool? = nil

    func conflicts(with other: VoiceShortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    var isSingleCommand: Bool { isModifierOnly && flags == .command && doubleTap != true }
    var isPlainEscape: Bool { keyCode == 53 && flags.intersection(Self.modifierMask).isEmpty }

    // 登録と実行で同じ判定を使う。修飾キーを全て離した時点を1回とする。
    struct Gesture {
        static let interval: TimeInterval = 0.4
        private var chord: NSEvent.ModifierFlags = []
        private var previous: (flags: NSEvent.ModifierFlags, time: TimeInterval)?
        private var used = false

        mutating func interrupt() {
            previous = nil
            used = !chord.isEmpty
        }

        mutating func update(_ input: NSEvent.ModifierFlags, at time: TimeInterval) -> VoiceShortcut? {
            let flags = input.intersection(VoiceShortcut.modifierMask)
            if !flags.isEmpty {
                if !chord.isSuperset(of: flags) && !flags.isSuperset(of: chord) { interrupt() }
                chord.formUnion(flags)
                return nil
            }
            defer { chord = []; used = false }
            guard !used, !chord.isEmpty else { return nil }
            let repeated = previous.map {
                $0.flags == chord && time >= $0.time && time - $0.time <= Self.interval
            } ?? false
            previous = repeated ? nil : (chord, time)
            return VoiceShortcut(keyCode: UInt16.max, modifiers: chord.rawValue, doubleTap: repeated ? true : nil)
        }
    }
    static let modifierMask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    static let recording = VoiceShortcut(keyCode: 49, modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
    static let history = VoiceShortcut(keyCode: 9, modifiers: NSEvent.ModifierFlags([.option, .shift]).rawValue)
    static let cancel = VoiceShortcut(keyCode: 53, modifiers: NSEvent.ModifierFlags.command.rawValue)

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var isModifierOnly: Bool { keyCode == UInt16.max }
    var title: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control,"⌃"),(.option,"⌥"),(.shift,"⇧"),(.command,"⌘")]
        let prefix = symbols.filter { flags.contains($0.0) }.map(\.1).joined()
        if isModifierOnly { return doubleTap == true ? prefix + " × 2" : prefix }
        let keys: [UInt16: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",23:"5",22:"6",26:"7",28:"8",25:"9",29:"0",31:"O",32:"U",34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M",36:"↩",48:"Tab",49:"Space",51:"⌫",53:"Esc",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",123:"←",124:"→",125:"↓",126:"↑"]
        return prefix + (keys[keyCode] ?? L("キー\(keyCode)", "Key \(keyCode)"))
    }
}

enum VoicePreviewMode: String, Codable, CaseIterable {
    case hidden, single, three, full

    var lineLimit: Int? {
        switch self {
        case .single: return 1
        case .three: return 3
        case .hidden, .full: return nil
        }
    }

    var title: String {
        switch self {
        case .hidden: return L("非表示", "Hidden")
        case .single: return L("1行", "1 line")
        case .three: return L("3行", "3 lines")
        case .full: return L("全文", "Full text")
        }
    }
}

struct VoiceSettings: Codable {
    var previewMode: VoicePreviewMode? = .full
    var transcriptMode: VoicePreviewMode { previewMode ?? .full }
    private var hiddenBarItems: [String]?
    var barItems: Set<RecordingBarItem> {
        get {
            let hidden = (hiddenBarItems ?? []).compactMap(RecordingBarItem.init(rawValue:))
            return Set(RecordingBarItem.allCases).subtracting(hidden)
        }
        set {
            hiddenBarItems = RecordingBarItem.allCases.filter { !newValue.contains($0) }.map(\.rawValue)
        }
    }
    var recordingShortcut = VoiceShortcut.recording
    var historyShortcut = VoiceShortcut.history
    private var savedCancelShortcut: VoiceShortcut? = .cancel
    var cancelShortcut: VoiceShortcut {
        get {
            if let savedCancelShortcut { return savedCancelShortcut }
            // 旧設定で ⌘Esc を使用済みなら、録音・履歴の割り当てを優先する。
            for flags: NSEvent.ModifierFlags in [.command, .control, .option] {
                let candidate = VoiceShortcut(keyCode: 53, modifiers: flags.rawValue)
                if !recordingShortcut.conflicts(with: candidate), !historyShortcut.conflicts(with: candidate) {
                    return candidate
                }
            }
            return .cancel
        }
        set { savedCancelShortcut = newValue }
    }
    var shortcutError: String? {
        let shortcuts = [recordingShortcut, historyShortcut, cancelShortcut]
        if shortcuts.contains(where: \.isPlainEscape) {
            return L("Esc は修飾キーと組み合わせてください。", "Combine Esc with a modifier.")
        }
        if shortcuts.contains(where: \.isSingleCommand) {
            return L("⌘ は2回押すか、ほかのキーと組み合わせてください。", "Double-tap ⌘ or combine it with another key.")
        }
        if recordingShortcut.conflicts(with: historyShortcut) || recordingShortcut.conflicts(with: cancelShortcut)
            || historyShortcut.conflicts(with: cancelShortcut) {
            return L("録音・キャンセル・履歴には別々のキーを設定してください。", "Choose distinct shortcuts for recording, canceling, and history.")
        }
        return nil
    }
    var microphoneUID = ""
    private var gainByModel: [String: Int]?

    func microphoneGain(for model: VoiceModel) -> MicrophoneGain {
        if let value = gainByModel?[model.rawValue], let gain = MicrophoneGain(rawValue: value) {
            return gain
        }
        #if KOETANE_HAAS
        if model == .haasWhisper { return .automatic }
        #endif
        return .off
    }

    mutating func setMicrophoneGain(_ gain: MicrophoneGain, for model: VoiceModel) {
        if gainByModel == nil { gainByModel = [:] }
        gainByModel?[model.rawValue] = gain.rawValue
    }

    var model = VoiceModel.defaultJapanese.rawValue
    var performanceMode: PerformanceMode?
    var modelBeforeLight: String?
    var performance: PerformanceMode { performanceMode ?? .recommended }

    mutating func selectPerformance(_ mode: PerformanceMode, available: [VoiceModel]) {
        performanceMode = mode
        if mode == .light {
            if !liveModel.usesAppleSpeech && available.contains(.appleJapanese) {
                modelBeforeLight = model
                selectLiveModel(.appleJapanese)
            }
        } else if let previous = modelBeforeLight {
            modelBeforeLight = nil
            if liveModel == .appleJapanese, let restored = VoiceModel(rawValue: previous),
               available.contains(restored) {
                selectLiveModel(restored)
            }
        }
    }

    var lastAppleModel: String?
    var startSound = "Tink"
    var stopSound = "Pop"
    var muteSpeakersDuringRecording: Bool?
    var autoPaste = false
    var copyToClipboard: Bool?
    var saveHistory: Bool?
    var historyLimit: Int?
    var replacementsEnabled = true

    var liveModel: VoiceModel {
        #if KOETANE_HAAS
        if let selected = VoiceModel(rawValue: model), !selected.usesAppleSpeech,
           !HaasEngine.isInstalled(selected) { return .appleJapanese }
        #endif
        if let selected = VoiceModel(rawValue: model) { return selected }
        switch model {
        case "whisper-en": return .appleEnglish
        case "whisper-auto": return lastAppleModel.flatMap(VoiceModel.init(rawValue:)) ?? .appleJapanese
        default: return .appleJapanese
        }
    }

    mutating func selectLiveModel(_ selected: VoiceModel) {
        model = selected.rawValue
        lastAppleModel = nil
    }
}

struct VoiceRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    let date: Date
    let text: String
    let model: String
    let source: String
    let duration: TimeInterval
}

struct VoiceReplacement: Codable, Equatable {
    let original: String
    let replacement: String
}

/// 長い語を優先し、変換後の語には置換規則を再適用しない。
struct ReplacementRules {
    private let regex: NSRegularExpression?
    private let lookup: [String: String]

    init(_ entries: [VoiceReplacement]) {
        let pairs = entries.filter { !$0.original.isEmpty }.map { ($0.original, $0.replacement) }
        lookup = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        let pattern = lookup.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        regex = pattern.isEmpty ? nil : try? NSRegularExpression(pattern: pattern)
    }

    func apply(to text: String) -> String {
        guard let regex else { return text }
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            if let replacement = lookup[source.substring(with: match.range)] {
                result.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return result as String
    }
}

final class VoiceStore {
    static let changed = Notification.Name("KoeTaneVoiceStoreChanged")
    private(set) var records: [VoiceRecord] = []
    private(set) var settings: VoiceSettings
    private var rules: ReplacementRules?
    private(set) var replacements: [VoiceReplacement] = [] {
        didSet { if oldValue != replacements { rules = nil } }
    }
    private(set) var storageError: String?
    private var historyReadError: Error?
    private var historyDigest: SHA256.Digest?
    private var dictionaryData: Data?
    private(set) var vocabulary: [String] = []

    init() {
        if let saved = try? VoiceFiles.read(VoiceSettings.self, from: VoiceFiles.settings) {
            settings = saved
        } else {
            settings = VoiceSettings()
            if settings.performance == .light {
                settings.selectPerformance(.light, available: VoiceModel.availableLiveModels)
            }
        }
        // 以後ほかのキーを編集しても、初期表示したキャンセルキーを維持する。
        settings.selectLiveModel(settings.liveModel)
        let cancel = settings.cancelShortcut
        settings.cancelShortcut = cancel
        do {
            let data = try Self.historyData()
            records = try Self.decodeHistory(data)
            historyDigest = SHA256.hash(data: data)
        } catch {
            historyReadError = error
            storageError = error.localizedDescription
        }
        do {
            if !FileManager.default.fileExists(atPath: VoiceFiles.settings.path) {
                try VoiceFiles.write(settings, to: VoiceFiles.settings)
            }
            if !FileManager.default.fileExists(atPath: VoiceFiles.dictionary.path) {
                try VoiceFiles.write([VoiceReplacement](), to: VoiceFiles.dictionary)
            }
            try reloadDictionary()
        } catch { storageError = error.localizedDescription }
    }

    func reloadDictionary() throws {
        let data = try Data(contentsOf: VoiceFiles.dictionary)
        guard data != dictionaryData else { return }
        let entries = try JSONDecoder().decode([VoiceReplacement].self, from: data)
        updateDictionary(entries, data: data)
    }

    private func updateDictionary(_ entries: [VoiceReplacement], data: Data) {
        dictionaryData = data
        replacements = entries
        vocabulary = Array(entries.lazy.map(\.replacement).filter { !$0.isEmpty }.prefix(100))
    }

    func saveDictionary(_ entries: [VoiceReplacement]) throws {
        guard entries.allSatisfy({ !$0.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw NSError(domain: "VoiceInput", code: 1, userInfo: [NSLocalizedDescriptionKey: L("置換元を入力してください。", "Enter the text to replace.")])
        }
        let data = try VoiceFiles.write(entries, to: VoiceFiles.dictionary)
        updateDictionary(entries, data: data)
        notify()
    }

    func corrected(_ text: String) -> String {
        guard settings.replacementsEnabled else { return text }
        // AI やエディタから変更された辞書も録音ごとに読み直す。
        do { try reloadDictionary() } catch { storageError = error.localizedDescription }
        if rules == nil { rules = ReplacementRules(replacements) }
        return rules?.apply(to: text) ?? text
    }

    func saveSettings(_ value: VoiceSettings) throws {
        // 録音中などに取得した古い設定で、確認済みの保存上限を戻さない。
        var next = value
        next.historyLimit = settings.historyLimit
        try VoiceFiles.write(next, to: VoiceFiles.settings)
        settings = next
        notify()
    }

    static func limitedHistory(_ records: [VoiceRecord], limit: Int?) -> [VoiceRecord] {
        let newestFirst = records.sorted { $0.date > $1.date }
        guard let limit, limit > 0, limit < newestFirst.count else { return newestFirst }
        return Array(newestFirst.prefix(limit))
    }

    private static func historyData() throws -> Data {
        do { return try Data(contentsOf: VoiceFiles.history) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Data("[]".utf8) }
    }

    private static func decodeHistory(_ data: Data) throws -> [VoiceRecord] {
        let saved = try JSONDecoder().decode([VoiceRecord].self, from: data)
        return limitedHistory(saved, limit: nil)
    }

    private func saveHistory(_ entries: [VoiceRecord]) throws {
        let data = try VoiceFiles.write(entries, to: VoiceFiles.history)
        historyDigest = SHA256.hash(data: data)
    }

    // 起動後に破損・変更された履歴を古い内容で上書きしない。
    private func checkHistory() throws {
        if let historyReadError { throw historyReadError }
        // 保存時と同じ内容なら、全件のデコードと並べ替えを省く。
        let data = try Self.historyData()
        let digest = SHA256.hash(data: data)
        if historyDigest == digest { return }
        guard try Self.decodeHistory(data) == records else {
            throw NSError(domain: "VoiceInput", code: 2, userInfo: [NSLocalizedDescriptionKey:
                L("KoeTane を再起動して変更された履歴を確認してください。",
                  "History changed on disk. Restart KoeTane to review it.")])
        }
    }

    func setHistoryLimit(_ limit: Int?) throws {
        if let limit, limit < 1 {
            throw NSError(domain: "VoiceInput", code: 3, userInfo: [NSLocalizedDescriptionKey:
                L("保存件数は1件以上にしてください。", "The history limit must be at least 1.")])
        }
        try checkHistory()
        let retained = Self.limitedHistory(records, limit: limit)
        var next = settings
        next.historyLimit = limit
        // 保存上限を書き込めないときは履歴を削除しない。
        try VoiceFiles.write(next, to: VoiceFiles.settings)
        if retained.count < records.count {
            do {
                try saveHistory(retained)
            } catch {
                let historyError = error
                do {
                    try VoiceFiles.write(settings, to: VoiceFiles.settings)
                } catch {
                    settings = next
                    storageError = error.localizedDescription
                    notify()
                    throw error
                }
                throw historyError
            }
        }
        settings = next
        records = retained
        storageError = nil
        notify()
    }

    func add(_ record: VoiceRecord) {
        do {
            try checkHistory()
            var retained = records
            let index = retained.firstIndex { $0.date <= record.date } ?? retained.endIndex
            retained.insert(record, at: index)
            if let limit = settings.historyLimit, limit > 0, retained.count > limit {
                retained.removeLast(retained.count - limit)
            }
            try saveHistory(retained)
            records = retained
            storageError = nil
        } catch { storageError = error.localizedDescription }
        notify()
    }

    func clearHistory() throws {
        try checkHistory()
        try saveHistory([])
        records = []
        storageError = nil
        notify()
    }

    func search(_ query: String) -> [VoiceRecord] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return records }
        return records.filter { record in
            words.allSatisfy { record.text.localizedStandardContains($0) ||
                               record.source.localizedStandardContains($0) }
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

extension Array where Element == VoiceRecord {
    var transcriptText: String { map(\.text).joined(separator: "\n\n") }
}
