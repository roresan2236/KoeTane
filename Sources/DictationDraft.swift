import Foundation

/// 再録音の途中結果は選択箇所だけに挿入する。音声が空なら選択前の文を残す。
struct DictationDraft {
    let text: String
    let selection: NSRange

    init(text: String, selection: NSRange) {
        self.text = text
        let source = text as NSString
        let end = source.length
        func isBoundary(_ index: Int) -> Bool {
            index == end || (0..<end).contains(index) && source.rangeOfComposedCharacterSequence(at: index).location == index
        }
        if isBoundary(selection.location), selection.length >= 0, selection.length <= end - selection.location,
           isBoundary(NSMaxRange(selection)) {
            self.selection = selection
        } else {
            self.selection = NSRange(location: end, length: 0)
        }
    }

    func inserting(_ speech: String) -> String {
        guard !speech.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        return (text as NSString).replacingCharacters(in: selection, with: speech)
    }

    static func fromPreview(_ preview: String, selection: NSRange, fullText: String) -> Self {
        let offset = fullText.utf16.count - preview.utf16.count
        guard offset >= 0, fullText.hasSuffix(preview), (0...preview.utf16.count).contains(selection.location) else {
            return Self(text: fullText, selection: NSRange(location: fullText.utf16.count, length: 0))
        }
        return Self(text: fullText, selection: NSRange(location: offset + selection.location, length: selection.length))
    }
}
