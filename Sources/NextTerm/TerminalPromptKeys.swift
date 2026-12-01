import AppKit
import SwiftTerm

/// The keys every Mac terminal has for moving through what a terminal shows (R18): ⌘↑ / ⌘↓ jump to the previous / next
/// prompt, ⇧⌘↑ / ⇧⌘↓ select to it, ⌘Home / ⌘End scroll to the top / bottom, ⌘Page Up / ⌘Page Down a page. Prompts are
/// where the shell integration's standard mark (OSC 133 A) put them; a shell without it has none, and ⌘↑ beeps. Home,
/// End and Page Up / Down without ⌘ stay the program's.
enum TerminalPromptKeys {
    enum Key: Equatable {
        case previousPrompt, nextPrompt, selectPrevious, selectNext, top, bottom, pageUp, pageDown
    }

    /// The key `event` is, or nil: ⌘ (with ⇧ for the selections) and nothing else.
    static func key(_ event: NSEvent) -> Key? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let shifted = flags == [.command, .shift]
        guard flags == .command || shifted else { return nil }
        switch Int(event.keyCode) {
        case 126: return shifted ? .selectPrevious : .previousPrompt // ↑
        case 125: return shifted ? .selectNext : .nextPrompt // ↓
        case 115: return shifted ? nil : .top // Home
        case 119: return shifted ? nil : .bottom // End
        case 116: return shifted ? nil : .pageUp
        case 121: return shifted ? nil : .pageDown
        default: return nil
        }
    }

    /// True: `event` was one of these keys, and the view moved (or beeped where there was nowhere to go). A menu item the
    /// user gave the key in Settings › Keyboard Shortcuts keeps it.
    static func handle(_ event: NSEvent, in view: NextTermView) -> Bool {
        guard let key = key(event) else { return false }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        if !view.perform(key) { NSSound.beep() }
        return true
    }
}

extension NextTermView {
    /// The rows of the buffer in scroll-invariant rows (getScrollInvariantLine), the first one kept and the last one.
    private var keptRows: ClosedRange<Int>? {
        let terminal = getTerminal()
        let top = terminal.buffer.totalLinesTrimmed
        guard terminal.getScrollInvariantLine(row: top) != nil else { return nil }
        var low = top, high = top + 1_000_000
        while low < high {
            let mid = (low + high + 1) / 2
            if terminal.getScrollInvariantLine(row: mid) != nil { low = mid } else { high = mid - 1 }
        }
        return top...low
    }

    /// Where a prompt starts, in scroll-invariant rows, oldest first: the rows that carry a primary prompt mark.
    func promptRows() -> [Int] {
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate, let rows = keptRows else { return [] }
        let trimmed = rows.lowerBound
        return rows.filter { row in
            terminal.semanticPromptMarks(at: row - trimmed).contains { $0.kind == .initial }
        }
    }

    /// The row the view's top shows, in scroll-invariant rows.
    private var topRow: Int { getTerminal().buffer.totalLinesTrimmed + getTerminal().buffer.yDisp }

    /// The cursor's row, in scroll-invariant rows.
    private var cursorInvariantRow: Int {
        let terminal = getTerminal()
        guard let rows = keptRows else { return 0 }
        return rows.upperBound - terminal.rows + 1 + terminal.getCursorLocation().y
    }

    /// Where the next jump goes on from: the prompt jumped to last while the view is still where that left it, else the
    /// view's top once scrolled up, else the cursor's line (at the bottom, ⌘↑ reaches the prompt before the one typed at).
    private func jumpOrigin(up: Bool) -> Int {
        if let jump = promptJump, jump.top == topRow { return jump.row }
        promptJump = nil
        let scrolledUp = canScroll && scrollPosition < 1
        return scrolledUp ? (up ? topRow + 1 : topRow) : cursorInvariantRow
    }

    /// Brings `row` (scroll-invariant) to the top of the view, as far as the buffer lets it.
    private func show(row: Int) {
        let trimmed = getTerminal().buffer.totalLinesTrimmed
        scrollTo(row: row - trimmed)
        promptJump = (row, topRow)
    }

    fileprivate func perform(_ key: TerminalPromptKeys.Key) -> Bool {
        let terminal = getTerminal()
        let rowsShown = terminal.rows
        switch key {
        case .top:
            promptJump = nil
            scrollTo(row: 0)
            return true
        case .bottom:
            promptJump = nil
            scroll(toPosition: 1)
            return true
        case .pageUp:
            promptJump = nil
            scrollUp(lines: max(1, rowsShown - 1))
            return true
        case .pageDown:
            promptJump = nil
            scrollDown(lines: max(1, rowsShown - 1))
            return true
        case .previousPrompt, .nextPrompt:
            promptSelection = nil
            let up = key == .previousPrompt
            let prompts = promptRows()
            let origin = jumpOrigin(up: up)
            if up {
                guard let row = prompts.last(where: { $0 < origin }) else { return false }
                show(row: row)
            } else {
                guard let row = prompts.first(where: { $0 > origin }) else {
                    // Past the last prompt: the bottom, where the typing is.
                    guard canScroll && scrollPosition < 1 else { return false }
                    promptJump = nil
                    scroll(toPosition: 1)
                    return true
                }
                show(row: row)
            }
            return true
        case .selectPrevious, .selectNext:
            let up = key == .selectPrevious
            let prompts = promptRows()
            guard let rows = keptRows else { return false }
            // A selection these keys made, still the one shown, grows by a prompt; else one starts at the jump origin.
            let current = promptSelection.flatMap { selectionActive ? $0 : nil }
            let origin = jumpOrigin(up: up)
            var from = current?.from ?? origin, to = current?.to ?? origin - 1
            if up {
                guard let row = prompts.last(where: { $0 < from }) else { return false }
                from = row
                if current == nil { to = max(row, origin - 1) }
            } else {
                let start = current == nil ? (prompts.last(where: { $0 <= origin }) ?? origin) : to + 1
                if current == nil { from = start }
                to = (prompts.first(where: { $0 > start }) ?? rows.upperBound + 1) - 1
                guard to >= from, to >= start else { return false }
            }
            to = min(to, rows.upperBound)
            let trimmed = rows.lowerBound
            selection.setSelection(start: Position(col: 0, row: from - trimmed),
                                   end: Position(col: max(0, terminal.cols - 1), row: to - trimmed))
            promptSelection = (from, to)
            show(row: up ? from : max(rows.lowerBound, to - rowsShown + 1))
            setNeedsDisplay(bounds)
            return true
        }
    }
}

extension TerminalWindowController {
    /// ⌥⌘O reaching a terminal: its menu item (Resume Agent Session…) is off just now. SwiftTerm would flip Option as Meta
    /// on it, behind the menu's back (its checkmark then lies); here it beeps, and only File › Use Option as Meta Key
    /// changes it (R22). The menu is asked first, in case the key is the user's for another command.
    static func swallowsOptionCommandO(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .option],
              event.charactersIgnoringModifiers?.lowercased() == "o" || event.keyCode == 31 else { return false }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        NSSound.beep()
        return true
    }
}
