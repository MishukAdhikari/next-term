import AppKit
import NextTermCore
import SwiftTerm

/// A command the integration's marks told of (OSC 6973 cmd, then end): where its prompt was, its line, its folder and,
/// once it ended, its exit status. A command in the rows (CommandOutput) is matched to its run by its prompt's line, the
/// same object at the same row; a resize that wraps the rows again or a clear leaves a run unmatched, and the command is
/// then read from the rows alone.
struct CommandRun {
    let line: BufferLine
    /// The prompt's row, in scroll-invariant rows.
    let row: Int
    let command: String
    let directory: String
    var exit: Int32?
}

extension TerminalTab {
    /// Runs kept, the newest: older commands are read from the rows alone.
    static let keptCommandRuns = 200

    /// A command started (its output starts where the cursor is now): its prompt is the nearest prompt mark above.
    func commandRunStarted(_ line: String) {
        guard let cursor = cursorRow(), let prompt = view.promptRow(atOrAbove: cursor),
              let promptLine = view.getTerminal().getScrollInvariantLine(row: prompt) else { return }
        commandRuns.append(CommandRun(line: promptLine, row: prompt, command: line, directory: directory))
        if commandRuns.count > Self.keptCommandRuns { commandRuns.removeFirst(commandRuns.count - Self.keptCommandRuns) }
    }

    func commandRunEnded(_ code: Int32) {
        guard let last = commandRuns.indices.last, commandRuns[last].exit == nil else { return }
        commandRuns[last].exit = code
    }

    /// The run that started at `prompt`'s row, if its line is still there.
    func commandRun(at prompt: Int) -> CommandRun? {
        guard let line = view.getTerminal().getScrollInvariantLine(row: prompt) else { return nil }
        return commandRuns.last { $0.row == prompt && $0.line === line }
    }

    /// A command found in the rows, with what its run adds.
    struct FoundCommand {
        /// The rows read, from scroll-invariant row `first`.
        let rows: [CommandOutput.Row]
        let first: Int
        let block: CommandOutput.Block
        let run: CommandRun?

        var command: String { run?.command ?? block.typed }
        var output: String { CommandOutput.output(of: block, in: rows) }
        var commandAndOutput: String { CommandOutput.commandAndOutput(command: command, output: output) }
        /// Its output's rows, in scroll-invariant rows (empty when it printed nothing).
        var outputRows: Range<Int> { (first + block.output.lowerBound)..<(first + block.output.upperBound) }
    }

    enum CommandLookup {
        /// The shell writes no prompt marks here (or a program has the alternate screen).
        case noMarks
        case none
        case found(FoundCommand)

        var found: FoundCommand? {
            if case .found(let found) = self { return found }
            return nil
        }
    }

    /// The command at scroll-invariant row `row` (a right-click on its prompt, line or output); with no row, or a row that
    /// is no command's, what the menu bar acts on: the one running once it has printed, else the last that finished.
    func command(at row: Int? = nil) -> CommandLookup {
        let view = self.view
        guard !view.getTerminal().isCurrentBufferAlternate, let kept = view.keptRows else { return .noMarks }
        if let row, let prompt = view.promptRow(atOrAbove: row) {
            let next = view.promptRow(below: row) ?? kept.upperBound
            let window = prompt...min(kept.upperBound, next)
            let rows = view.commandRows(window)
            let blocks = CommandOutput.blocks(rows) { self.commandRun(at: window.lowerBound + $0) != nil }
            if let block = CommandOutput.block(at: row - window.lowerBound, in: blocks) {
                return .found(found(block, rows: rows, first: window.lowerBound))
            }
        }
        guard let recent = recentCommands() else { return .noMarks }
        guard let block = CommandOutput.current(in: recent.blocks) else { return .none }
        return .found(found(block, rows: recent.rows, first: recent.first))
    }

    /// read_tab's `last_command`: the last command that finished.
    func lastFinishedCommand() -> CommandOutput.Lookup {
        guard !view.getTerminal().isCurrentBufferAlternate, let recent = recentCommands() else { return .noMarks }
        guard let block = CommandOutput.lastFinished(in: recent.blocks) else { return .noneYet }
        let found = found(block, rows: recent.rows, first: recent.first)
        return .found(CommandOutput.Finished(command: found.command, output: found.output, exitStatus: found.run?.exit,
                                             directory: found.run?.directory))
    }

    /// The rows from the last prompts (enough to reach past a few presses of Return on an empty line) to the end, and the
    /// commands in them; nil where the shell marks no prompts.
    private func recentCommands() -> (rows: [CommandOutput.Row], first: Int, blocks: [CommandOutput.Block])? {
        guard let kept = view.keptRows else { return nil }
        var prompts: [Int] = []
        var at = kept.upperBound
        while prompts.count < 40, let prompt = view.promptRow(atOrAbove: at) {
            prompts.append(prompt)
            at = prompt - 1
        }
        guard let oldest = prompts.last else { return nil }
        let rows = view.commandRows(oldest...kept.upperBound)
        return (rows, oldest, CommandOutput.blocks(rows) { self.commandRun(at: oldest + $0) != nil })
    }

    private func found(_ block: CommandOutput.Block, rows: [CommandOutput.Row], first: Int) -> FoundCommand {
        FoundCommand(rows: rows, first: first, block: block, run: commandRun(at: first + block.prompt))
    }
}

extension NextTermView {
    /// The nearest row at or above `row` (scroll-invariant) that carries a primary prompt mark.
    func promptRow(atOrAbove row: Int) -> Int? {
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate, let kept = keptRows else { return nil }
        let trimmed = kept.lowerBound
        var at = min(row, kept.upperBound)
        while at >= kept.lowerBound {
            if terminal.semanticPromptMarks(at: at - trimmed).contains(where: { $0.kind == .initial }) { return at }
            at -= 1
        }
        return nil
    }

    /// The nearest row below `row` that carries a primary prompt mark.
    func promptRow(below row: Int) -> Int? {
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate, let kept = keptRows, row < kept.upperBound else { return nil }
        let trimmed = kept.lowerBound
        for at in max(row + 1, kept.lowerBound)...kept.upperBound
        where terminal.semanticPromptMarks(at: at - trimmed).contains(where: { $0.kind == .initial }) {
            return at
        }
        return nil
    }

    /// Scroll-invariant rows `range` as CommandOutput reads them: each one's text and which marks' cells it holds.
    func commandRows(_ range: ClosedRange<Int>) -> [CommandOutput.Row] {
        let terminal = getTerminal()
        let trimmed = terminal.buffer.totalLinesTrimmed
        return range.map { (row: Int) -> CommandOutput.Row in
            guard let line = terminal.getScrollInvariantLine(row: row) else { return CommandOutput.Row(text: "") }
            let continued = terminal.getScrollInvariantLine(row: row + 1)?.isWrapped == true
            var marked = false, output = false
            var input = ""
            for column in 0..<min(line.count, terminal.cols) {
                let cell = line[column]
                switch cell.semanticContent {
                case .prompt:
                    marked = true
                case .input:
                    marked = true
                    if !line.isWideHalf(column) { input.append(ScreenText.character(cell.getCharacter())) }
                case .output:
                    let character = cell.getCharacter()
                    if character != " ", character != "\u{0}" { output = true }
                case .none:
                    break
                }
            }
            let prompt = terminal.semanticPromptMarks(at: row - trimmed).contains { $0.kind == .initial }
            return CommandOutput.Row(text: line.screenText(trimRight: !continued), wrapped: line.isWrapped, prompt: prompt,
                                     marked: marked || prompt, output: output, input: continued ? input : CommandOutput.trimmedRight(input))
        }
    }

    /// Selects scroll-invariant rows `rows`, whole, and brings their start into view when it is above it.
    func selectRows(_ rows: Range<Int>) {
        let terminal = getTerminal()
        guard !rows.isEmpty, let kept = keptRows else { return }
        let trimmed = kept.lowerBound
        let from = max(rows.lowerBound, kept.lowerBound), to = min(rows.upperBound - 1, kept.upperBound)
        guard from <= to else { return }
        promptSelection = nil
        selection.setSelection(start: Position(col: 0, row: from - trimmed),
                               end: Position(col: max(0, terminal.cols - 1), row: to - trimmed))
        let top = terminal.buffer.totalLinesTrimmed + terminal.buffer.yDisp
        if from < top || from >= top + terminal.rows { scrollTo(row: from - trimmed) }
        setNeedsDisplay(bounds)
    }

    /// The scroll-invariant row under `point` (in the view).
    func invariantRow(at point: NSPoint) -> Int? {
        let terminal = getTerminal()
        let cell = cellSize
        guard terminal.rows > 0, cell.height > 0 else { return nil }
        let y = Int((frame.height - point.y) / cell.height)
        guard y >= 0, y < terminal.rows else { return nil }
        return terminal.buffer.totalLinesTrimmed + terminal.buffer.yDisp + y
    }
}

/// Edit › Copy Output, Copy Command and Output and Select Output, Agents › Send Command and Output to Agent, and the same
/// in the terminal's right-click menu: on a command its prompt marks find (CommandOutput).
extension TerminalWindowController {
    /// The terminal the menu bar's command acts on: the one in front.
    private var commandTab: TerminalTab? { terminalRailed ? nil : activeTab }

    @objc func copyCommandOutput(_ sender: Any?) {
        guard let found = commandTab?.command().found else { return NSSound.beep() }
        Self.copyToPasteboard(found.output)
    }

    @objc func copyCommandAndOutput(_ sender: Any?) {
        guard let found = commandTab?.command().found else { return NSSound.beep() }
        Self.copyToPasteboard(found.commandAndOutput)
    }

    @objc func selectCommandOutput(_ sender: Any?) {
        guard let tab = commandTab, let found = tab.command().found else { return NSSound.beep() }
        select(found, in: tab)
    }

    @objc func sendCommandOutputToAgent(_ sender: Any?) {
        guard let tab = commandTab, let found = tab.command().found else { return NSSound.beep() }
        sendTerminalText(found.commandAndOutput, from: tab, what: "The command and its output are")
    }

    /// Select Output: its rows selected, the keyboard in its terminal, so ⌘C, Find and Send Selection to Agent act on them.
    func select(_ found: TerminalTab.FoundCommand, in tab: TerminalTab) {
        guard !found.outputRows.isEmpty else { return NSSound.beep() }
        window?.makeFirstResponder(tab.view)
        tab.view.selectRows(found.outputRows)
    }

    /// The right-click menu's items for the command at `row` (or the menu bar's, with none).
    func addCommandItems(to menu: NSMenu, for tab: TerminalTab, row: Int?) {
        let lookup = tab.command(at: row)
        let found = lookup.found
        menu.addCommand("Copy Output", "copyCommandOutput:", enabled: found != nil) { Self.copyToPasteboard(found?.output ?? "") }
        menu.addCommand("Copy Command and Output", "copyCommandAndOutput:", enabled: found != nil) {
            Self.copyToPasteboard(found?.commandAndOutput ?? "")
        }
        menu.addCommand("Select Output", "selectCommandOutput:", enabled: found.map { !$0.outputRows.isEmpty } ?? false) { [weak self] in
            if let found { self?.select(found, in: tab) }
        }
        if case .noMarks = lookup {
            let why = NSMenuItem(title: CommandOutput.noMarksLine, action: nil, keyEquivalent: "")
            why.isEnabled = false
            menu.addItem(why)
        }
    }

    /// Send Command and Output to Agent in the right-click menu, beside Send Selection to Agent.
    func addSendCommandItem(to menu: NSMenu, for tab: TerminalTab, row: Int?) {
        let found = tab.command(at: row).found
        menu.addCommand("Send Command and Output to Agent", "sendCommandOutputToAgent:", enabled: found != nil) { [weak self] in
            if let found { self?.sendTerminalText(found.commandAndOutput, from: tab, what: "The command and its output are") }
        }
    }

    /// Whether these commands are on now (nil for any other item): the terminal in front has a command to act on.
    func validateCommandOutputItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(copyCommandOutput(_:)), #selector(copyCommandAndOutput(_:)), #selector(sendCommandOutputToAgent(_:)):
            return commandTab?.command().found != nil
        case #selector(selectCommandOutput(_:)):
            return commandTab?.command().found.map { !$0.outputRows.isEmpty } ?? false
        default:
            return nil
        }
    }
}
