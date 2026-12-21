import Foundation

func L(_ ja: String, _ en: String) -> String {
    UserDefaults.standard.string(forKey: "uiLanguage") == "en" ? en : ja
}
