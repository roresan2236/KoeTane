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

    static func fromPreview(_ preview: String, selection: NSRange, fullText: String, start: Int? = nil) -> Self {
        let offset = start ?? (fullText.utf16.count - preview.utf16.count)
        guard offset >= 0, offset <= fullText.utf16.count - preview.utf16.count,
              fullText[String.Index(utf16Offset: offset, in: fullText)...].hasPrefix(preview),
              (0...preview.utf16.count).contains(selection.location) else {
            return Self(text: fullText, selection: NSRange(location: fullText.utf16.count, length: 0))
        }
        return Self(text: fullText, selection: NSRange(location: offset + selection.location, length: selection.length))
    }
}

/// 録音バーの短い表示には、挿入位置の前後だけを渡す。編集時に全文上の選択位置へ戻す。
struct TranscriptPreview {
    let text: String
    let offset: Int?

    init(_ fullText: String, insertion: Int?) {
        guard let insertion, insertion >= 0, insertion < fullText.utf16.count else {
            text = String(fullText.suffix(512))
            offset = nil
            return
        }
        let cursor = String.Index(utf16Offset: insertion, in: fullText)
        let end = fullText.index(cursor, offsetBy: 128, limitedBy: fullText.endIndex) ?? fullText.endIndex
        let part = fullText[..<end].suffix(512)
        text = String(part)
        offset = part.startIndex.utf16Offset(in: fullText)
    }
}
