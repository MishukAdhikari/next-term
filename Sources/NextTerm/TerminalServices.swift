import AppKit
import SwiftTerm

/// Services and Look Up on a terminal's selection (R20), as on any text in a Mac app: Next Term › Services (and the
/// user's own Services keys) take the selected text, and ⌃⌘D, a force click or a three-finger tap shows its definition.
/// A terminal takes no text back from a Service: what it shows is the program's.
extension NextTermView: NSServicesMenuRequestor {
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if returnType == nil, sendType == .string, selectionActive, getSelection()?.isEmpty == false { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard types.contains(.string), let text = getSelection(), !text.isEmpty else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }

    /// Force click or a three-finger tap: the selection's definition, else the word under the pointer's.
    override func quickLook(with event: NSEvent) {
        if !lookUpSelection(at: convert(event.locationInWindow, from: nil)) { super.quickLook(with: event) }
    }

    /// ⌃⌘D with a selection (TerminalWindow's key path): its definition, where it starts.
    func lookUpSelection() -> Bool { lookUpSelection(at: nil) }

    /// Shows the definition of the selection (or of the word at `point`, with none), at the first character's baseline.
    private func lookUpSelection(at point: NSPoint?) -> Bool {
        let terminal = getTerminal()
        let cell = cellSize
        guard cell.width > 0, cell.height > 0 else { return false }
        var text = selectionActive ? getSelection() : nil
        var start = selectionActive ? selection.start : nil
        if text?.isEmpty != false, let point {
            // The word under the pointer, as a double-click would select it.
            let row = Int((frame.height - point.y) / cell.height), col = Int(point.x / cell.width)
            guard row >= 0, row < terminal.rows, col >= 0, col < terminal.cols else { return false }
            selection.selectWordOrExpression(at: Position(col: col, row: row + terminal.buffer.yDisp), in: terminal.buffer)
            text = getSelection()
            start = selection.start
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let start else { return false }
        let row = start.row - terminal.buffer.yDisp
        let at = NSPoint(x: CGFloat(start.col) * cell.width, y: frame.height - CGFloat(row + 1) * cell.height - font.descender)
        showDefinition(for: NSAttributedString(string: text, attributes: [.font: font]), at: at)
        return true
    }
}

enum TerminalLookUp {
    /// ⌃⌘D, the Mac's Look Up key, in a terminal with a selection: its definition. With none it goes on to the program
    /// as before.
    static func handle(_ event: NSEvent, in view: NextTermView) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .control],
              event.keyCode == 2 /* D */, view.selectionActive else { return false }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        return view.lookUpSelection()
    }
}
