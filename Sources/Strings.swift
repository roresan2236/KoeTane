import Foundation

func L(_ ja: String, _ en: String) -> String {
    UserDefaults.standard.string(forKey: "uiLanguage") == "en" ? en : ja
}

extension Locale {
    static var koeTaneUI: Locale { Locale(identifier: L("ja_JP", "en_US")) }
}

var interfaceLanguageNames: [String] { [L("日本語", "Japanese"), "English"] }
