import AppKit
import Foundation

enum VoiceFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/KoeTane", isDirectory: true)
    static let history = directory.appendingPathComponent("VoiceHistory.json")
    static let dictionary = directory.appendingPathComponent("VoiceDictionary.json")
    static let settings = directory.appendingPathComponent("VoiceSettings.json")

    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct VoiceShortcut: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt
    static let modifierMask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    static let recording = VoiceShortcut(keyCode: 49, modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
    static let history = VoiceShortcut(keyCode: 9, modifiers: NSEvent.ModifierFlags([.option, .shift]).rawValue)

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var isModifierOnly: Bool { keyCode == UInt16.max }
    var title: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control,"⌃"),(.option,"⌥"),(.shift,"⇧"),(.command,"⌘")]
        let prefix = symbols.filter { flags.contains($0.0) }.map(\.1).joined()
        if isModifierOnly { return prefix }
        let keys: [UInt16: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",23:"5",22:"6",26:"7",28:"8",25:"9",29:"0",31:"O",32:"U",34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M",36:"↩",48:"Tab",49:"Space",51:"⌫",53:"Esc",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",123:"←",124:"→",125:"↓",126:"↑"]
        return prefix + (keys[keyCode] ?? "キー\(keyCode)")
    }
}

enum VoicePreviewMode: String, Codable, CaseIterable {
    case hidden, single, three, full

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
    // 既存の設定ファイルに表示方法がなければ3行で表示する。
    var previewMode: VoicePreviewMode?
    var recordingShortcut = VoiceShortcut.recording
    var historyShortcut = VoiceShortcut.history
    var microphoneUID = ""
    var model = "apple-ja"
    var lastWhisperModel: String?
    var lastAppleModel: String?
    var startSound = "Tink"
    var stopSound = "Pop"
    var autoPaste = true
    var saveHistory: Bool?
    var replacementsEnabled = true
}

struct VoiceRecord: Codable, Identifiable {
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

final class VoiceStore {
    static let changed = Notification.Name("KoeTaneVoiceStoreChanged")
    private(set) var records: [VoiceRecord] = []
    private(set) var settings: VoiceSettings
    private(set) var replacements: [VoiceReplacement] = []
    private(set) var storageError: String?

    init() {
        settings = (try? VoiceFiles.read(VoiceSettings.self, from: VoiceFiles.settings)) ?? VoiceSettings()
        do {
            if !FileManager.default.fileExists(atPath: VoiceFiles.settings.path) {
                try VoiceFiles.write(settings, to: VoiceFiles.settings)
            }
            if FileManager.default.fileExists(atPath: VoiceFiles.history.path) {
                records = try VoiceFiles.read([VoiceRecord].self, from: VoiceFiles.history)
                records.sort { $0.date > $1.date }
            }
            if !FileManager.default.fileExists(atPath: VoiceFiles.dictionary.path) {
                try VoiceFiles.write([VoiceReplacement](), to: VoiceFiles.dictionary)
            }
            try reloadDictionary()
        } catch { storageError = error.localizedDescription }
    }

    func reloadDictionary() throws {
        replacements = try VoiceFiles.read([VoiceReplacement].self, from: VoiceFiles.dictionary)
    }

    func saveDictionary(_ entries: [VoiceReplacement]) throws {
        guard entries.allSatisfy({ !$0.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw NSError(domain: "VoiceInput", code: 1, userInfo: [NSLocalizedDescriptionKey: L("置換元を入力してください。", "Enter the text to replace.")])
        }
        try VoiceFiles.write(entries, to: VoiceFiles.dictionary)
        replacements = entries
        notify()
    }

    func corrected(_ text: String) -> String {
        guard settings.replacementsEnabled else { return text }
        // AI やエディタから変更された辞書も録音ごとに読み直す。
        do { try reloadDictionary() } catch { storageError = error.localizedDescription }
        let rules = replacements.filter { !$0.original.isEmpty }.sorted { $0.original.count > $1.original.count }
        guard !rules.isEmpty else { return text }
        // 元の文章だけを置換する。置換後の単語をさらに置換しない。
        let pattern = rules.map { NSRegularExpression.escapedPattern(for: $0.original) }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let result = NSMutableString(string: text)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: result.length))
        let source = text as NSString
        for match in matches.reversed() {
            let original = source.substring(with: match.range)
            if let rule = rules.first(where: { $0.original == original }) {
                result.replaceCharacters(in: match.range, with: rule.replacement)
            }
        }
        return result as String
    }

    func saveSettings(_ value: VoiceSettings) throws {
        try VoiceFiles.write(value, to: VoiceFiles.settings)
        settings = value
        notify()
    }

    func add(_ record: VoiceRecord) {
        records.insert(record, at: 0)
        do {
            try VoiceFiles.write(records, to: VoiceFiles.history)
            storageError = nil
        } catch { storageError = error.localizedDescription }
        notify()
    }

    func clearHistory() throws {
        try VoiceFiles.write([VoiceRecord](), to: VoiceFiles.history)
        records = []
        storageError = nil
        notify()
    }

    func search(_ query: String) -> [VoiceRecord] {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        return records.filter { record in
            words.allSatisfy { record.text.localizedStandardContains(String($0)) ||
                               record.source.localizedStandardContains(String($0)) }
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
