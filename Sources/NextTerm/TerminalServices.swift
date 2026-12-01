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

    /// Force click or a three-finger tap: the selection's definition when it lands inside it, else the word under the pointer's.
    override func quickLook(with event: NSEvent) {
        if !lookUpSelection(at: convert(event.locationInWindow, from: nil)) { super.quickLook(with: event) }
    }

    /// ⌃⌘D with a selection (TerminalWindow's key path): its definition, where it starts.
    func lookUpSelection() -> Bool { lookUpSelection(at: nil) }

    /// Shows the definition of the selection when `point` is nil or falls inside it, else of the word at `point`, at the
    /// first character's baseline. The word is only looked up: the selection stays as it was, as in TextEdit.
    private func lookUpSelection(at point: NSPoint?) -> Bool {
        let terminal = getTerminal()
        let cell = cellSize
        guard cell.width > 0, cell.height > 0 else { return false }
        var pointed: Position?
        if let point {
            let row = Int((frame.height - point.y) / cell.height), col = Int(point.x / cell.width)
            guard row >= 0, row < terminal.rows, col >= 0, col < terminal.cols else { return false }
            pointed = Position(col: col, row: row + terminal.buffer.yDisp)
        }
        let selected = selectionActive ? getSelection() : nil
        let useSelection = selected?.isEmpty == false && pointed.map(selectionContains) != false
        var text = useSelection ? selected : nil
        var start = useSelection ? selection.start : nil
        if !useSelection, let pointed {
            // The word under the pointer, as a double-click would select it, read and then put back.
            let was = (active: selection.active, start: selection.start, end: selection.end, mode: selection.selectionMode,
                       pivot: selection.pivot)
            selection.selectWordOrExpression(at: pointed, in: terminal.buffer)
            text = getSelection()
            start = selection.start
            if was.active {
                selection.setSelection(start: was.start, end: was.end)
                selection.selectionMode = was.mode
                selection.pivot = was.pivot
            } else {
                selection.selectNone()
            }
            setNeedsDisplay(bounds)
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let start else { return false }
        let row = start.row - terminal.buffer.yDisp
        let at = NSPoint(x: CGFloat(start.col) * cell.width, y: frame.height - CGFloat(row + 1) * cell.height - font.descender)
        showDefinition(for: NSAttributedString(string: text, attributes: [.font: font]), at: at)
        return true
    }

    /// Whether the cell at `position` (buffer rows) is inside the selection, however it was dragged.
    private func selectionContains(_ position: Position) -> Bool {
        let a = selection.start, b = selection.end
        let (low, high) = (a.row, a.col) <= (b.row, b.col) ? (a, b) : (b, a)
        let at = (position.row, position.col)
        return at >= (low.row, low.col) && at <= (high.row, high.col)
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
