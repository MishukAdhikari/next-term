import AppKit
import SwiftTerm

/// The keys every Mac terminal has for moving through what a terminal shows (R18): ⌘↑ / ⌘↓ jump to the previous / next
/// prompt, ⇧⌘↑ / ⇧⌘↓ select to it, ⌘Home / ⌘End scroll to the top / bottom, ⌘Page Up / ⌘Page Down a page. Prompts are
/// where the standard mark (OSC 133 A) put them: Next Term's zsh, bash and fish integrations write it, as does a remote
/// shell with an integration of its own. A shell without it (tmux, herdr, a remote shell with none) has none: there ⌘↑ / ⌘↓ scroll a page, and beep only where there is nothing to scroll (the
/// alternate screen, or already at the end). Home, End and Page Up / Down without ⌘ stay the program's.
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

extension TerminalPromptKeys {
    /// Edit › Navigate's items (Terminal.app has the same under Edit › Navigate), so the keys show in the menu bar and
    /// in Help's search. They are no commands of Settings' (KeyboardShortcuts leaves them out) and hold their keys only
    /// while the menu bar is open: with the menus closed ⌘↑ stays the code editor's and a text field's, and a terminal
    /// answers it here (`handle`). Each is on only while a terminal has the keyboard.
    static let menuIdentifier = NSUserInterfaceItemIdentifier("terminalPromptKeys")

    struct MenuEntry {
        let title: String
        let action: Selector
        let key: String
        let modifiers: NSEvent.ModifierFlags
    }

    static let menuEntries: [MenuEntry] = {
        func k(_ code: Int) -> String { String(Character(UnicodeScalar(UInt32(code))!)) }
        let up = k(NSUpArrowFunctionKey), down = k(NSDownArrowFunctionKey), home = k(NSHomeFunctionKey), end = k(NSEndFunctionKey)
        let pageUp = k(NSPageUpFunctionKey), pageDown = k(NSPageDownFunctionKey)
        return [
            MenuEntry(title: "Jump to Previous Prompt", action: #selector(NextTermView.jumpToPreviousPrompt(_:)), key: up, modifiers: .command),
            MenuEntry(title: "Jump to Next Prompt", action: #selector(NextTermView.jumpToNextPrompt(_:)), key: down, modifiers: .command),
            MenuEntry(title: "Select to Previous Prompt", action: #selector(NextTermView.selectToPreviousPrompt(_:)), key: up, modifiers: [.command, .shift]),
            MenuEntry(title: "Select to Next Prompt", action: #selector(NextTermView.selectToNextPrompt(_:)), key: down, modifiers: [.command, .shift]),
            MenuEntry(title: "Scroll to Top", action: #selector(NextTermView.scrollToTopOfBuffer(_:)), key: home, modifiers: .command),
            MenuEntry(title: "Scroll to Bottom", action: #selector(NextTermView.scrollToBottomOfBuffer(_:)), key: end, modifiers: .command),
            MenuEntry(title: "Page Up", action: #selector(NextTermView.scrollPageUpInBuffer(_:)), key: pageUp, modifiers: .command),
            MenuEntry(title: "Page Down", action: #selector(NextTermView.scrollPageDownInBuffer(_:)), key: pageDown, modifiers: .command),
        ]
    }()

    /// Shows (menu bar open) or takes off (closed) the Navigate items' keys.
    static func showKeys(_ shown: Bool, on items: [NSMenuItem]) {
        for item in items {
            guard let entry = menuEntries.first(where: { $0.action == item.action }) else { continue }
            item.keyEquivalent = shown ? entry.key : ""
            item.keyEquivalentModifierMask = shown ? entry.modifiers : []
        }
    }
}

extension NextTermView {
    @objc func jumpToPreviousPrompt(_ sender: Any?) { runPromptKey(.previousPrompt) }
    @objc func jumpToNextPrompt(_ sender: Any?) { runPromptKey(.nextPrompt) }
    @objc func selectToPreviousPrompt(_ sender: Any?) { runPromptKey(.selectPrevious) }
    @objc func selectToNextPrompt(_ sender: Any?) { runPromptKey(.selectNext) }
    @objc func scrollToTopOfBuffer(_ sender: Any?) { runPromptKey(.top) }
    @objc func scrollToBottomOfBuffer(_ sender: Any?) { runPromptKey(.bottom) }
    @objc func scrollPageUpInBuffer(_ sender: Any?) { runPromptKey(.pageUp) }
    @objc func scrollPageDownInBuffer(_ sender: Any?) { runPromptKey(.pageDown) }

    /// Edit › Navigate's items are on whenever this terminal has the keyboard (SwiftTerm turns off what it doesn't know).
    func validatePromptKeys(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        guard let action = item.action, TerminalPromptKeys.menuEntries.contains(where: { $0.action == action }) else { return nil }
        return true
    }

    private func runPromptKey(_ key: TerminalPromptKeys.Key) {
        if !perform(key) { NSSound.beep() }
    }
}

extension NextTermView {
    /// The rows of the buffer in scroll-invariant rows (getScrollInvariantLine), the first one kept and the last one.
    var keptRows: ClosedRange<Int>? {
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
            if prompts.isEmpty {
                // No marks to jump to: a page, as far as there is scrollback.
                guard canScroll, up ? scrollPosition > 0 : scrollPosition < 1 else { return false }
                return perform(up ? .pageUp : .pageDown)
            }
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
