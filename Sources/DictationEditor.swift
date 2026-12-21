import AppKit

final class DictationPanel: NSPanel {
    var editing = false
    override var canBecomeKey: Bool { editing }
}

final class DictationTextView: CodeEditorTextView {
    var startEditing: (() -> Bool)?
    var selectionReady: (() -> Void)?
    var confirm: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { isEditable }

    override func mouseDown(with event: NSEvent) {
        if isEditable {
            super.mouseDown(with: event)
            return
        }
        guard startEditing?() == true else { return }
        // クリック・ドラッグした位置がずれないように、範囲を取得してから全文へ広げる。
        super.mouseDown(with: event)
        selectionReady?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isEditable, !hasMarkedText(), event.keyCode == 36,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            confirm?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
