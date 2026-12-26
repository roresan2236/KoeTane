#if KOETANE_STORE_TESTS
import Foundation

func checkVoiceStore() throws {
    var settings = VoiceSettings()
    settings.selectLiveModel(.appleEnglish)
    for mode in PerformanceMode.allCases {
        settings.selectPerformance(mode, available: [.appleEnglish, .appleJapanese])
        let saved = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(VoiceSettings.self, from: saved)
        precondition(restored.performance == mode && restored.liveModel == .appleEnglish)
    }
    let store = VoiceStore()
    defer { try? FileManager.default.removeItem(at: VoiceFiles.directory) }
    try store.saveDictionary([VoiceReplacement(original: "もも", replacement: "桃")])
    precondition(store.corrected("もも") == "桃" && store.vocabulary == ["桃"])
    try VoiceFiles.write([VoiceReplacement(original: "もも", replacement: "モモ")], to: VoiceFiles.dictionary)
    precondition(store.corrected("もも") == "モモ" && store.vocabulary == ["モモ"])
    try Data("{".utf8).write(to: VoiceFiles.dictionary)
    precondition(store.corrected("もも") == "モモ")
    try store.saveDictionary([])
    precondition(store.corrected("もも") == "もも" && store.vocabulary.isEmpty)

    func record(_ index: Int) -> VoiceRecord {
        VoiceRecord(date: Date(timeIntervalSince1970: Double(index)), text: "例文 \(index)",
                    model: "apple-ja", source: "Example", duration: 2)
    }
    let latest = record(3)
    store.add(record(1))
    store.add(latest)
    store.add(record(2))
    try store.setHistoryLimit(2)
    precondition(store.search("  ").first == latest && store.records.count == 2)
    let initial = store.records
    for external in [Data("[]".utf8), Data("[".utf8)] {
        try external.write(to: VoiceFiles.history)
        store.add(record(4))
        let saved = try Data(contentsOf: VoiceFiles.history)
        precondition(saved == external && store.records == initial && store.storageError != nil)
    }
    try VoiceFiles.write(initial, to: VoiceFiles.history)
    try store.clearHistory()
    precondition(VoiceStore().records.isEmpty)
    print("Dictionary reload and external history changes OK")
}
#endif
