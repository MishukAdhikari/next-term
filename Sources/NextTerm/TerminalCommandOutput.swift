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
    /// Where its output ended (the integration's `eol` mark): the cursor's line and column before the shell drew its
    /// partial-line mark after output with no newline at its end (zsh's `%`, fish's `⏎`), which Copy Output leaves out.
    var outputEnd: (line: BufferLine, column: Int)?
}

extension TerminalTab {
    /// Runs kept, the newest: older commands are read from the rows alone.
    static let keptCommandRuns = 200

    /// A command started (its output starts where the cursor is now): its prompt is the nearest prompt above. Runs at or
    /// below it are left over from rows a clear wiped, and go.
    func commandRunStarted(_ line: String) {
        guard let cursor = cursorRow(), let prompt = view.promptRow(atOrAbove: cursor),
              let promptLine = view.getTerminal().getScrollInvariantLine(row: prompt) else { return }
        commandRuns.removeAll { $0.row >= prompt }
        commandRuns.append(CommandRun(line: promptLine, row: prompt, command: line, directory: directory))
        if commandRuns.count > Self.keptCommandRuns { commandRuns.removeFirst(commandRuns.count - Self.keptCommandRuns) }
    }

    func commandRunEnded(_ code: Int32) {
        guard let last = commandRuns.indices.last, commandRuns[last].exit == nil else { return }
        commandRuns[last].exit = code
    }

    /// The running command's output ended at the cursor (`eol`), before the shell draws anything of its own after it.
    func commandRunOutputEnded() {
        guard let last = commandRuns.indices.last, commandRuns[last].exit == nil, commandRuns[last].outputEnd == nil,
              !view.getTerminal().isCurrentBufferAlternate, let row = cursorRow(),
              let line = view.getTerminal().getScrollInvariantLine(row: row) else { return }
        commandRuns[last].outputEnd = (line, view.getTerminal().getCursorLocation().x)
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
        /// Where its output ended, when the shell said (CommandRun.outputEnd): the row in `rows` and its text up to there.
        var end: CommandOutput.End?

        /// Its line as the shell named it; read from the rows where it named none (bash, for a line kept out of history).
        var command: String { run.map(\.command).flatMap { $0.isEmpty ? nil : $0 } ?? block.typed }
        var output: String { CommandOutput.output(of: block, in: rows, end: end) }
        var commandAndOutput: String { CommandOutput.commandAndOutput(command: command, output: output) }
        /// Its output's rows, in scroll-invariant rows (empty when it printed nothing).
        var outputRows: Range<Int> { (first + block.output.lowerBound)..<(first + block.output.upperBound) }
    }

    enum CommandLookup {
        /// The shell writes no prompt marks here.
        case noMarks
        /// A full-screen program has the alternate screen: the shell's rows are under it.
        case fullScreen
        /// No command here (a right-click on rows that are no command's), or none has run yet.
        case none
        case found(FoundCommand)

        var found: FoundCommand? {
            if case .found(let found) = self { return found }
            return nil
        }

        /// The right-click menu's line saying why the items are off, where there is something to say.
        var reason: String? {
            switch self {
            case .noMarks: return CommandOutput.noMarksLine
            case .fullScreen: return CommandOutput.fullScreenLine
            case .none, .found: return nil
            }
        }
    }

    /// The commands read from the last prompts to the end of the rows.
    struct RecentCommands {
        let rows: [CommandOutput.Row]
        /// The scroll-invariant row of `rows[0]`.
        let first: Int
        let blocks: [CommandOutput.Block]
        /// The last prompt's row (scroll-invariant), nil when none is kept.
        let lastPrompt: Int?
    }

    /// What the rows were when the recent commands were last read: the same key, the same commands.
    struct CommandRowsKey: Equatable {
        let outputBytes: Int
        let runs: Int
        let lastExit: Int32?
        let cols: Int
        let rows: Int
        let trimmed: Int
        let bottom: Int
        let cursor: Int
        /// The screen rows' change counters together: any change to what they hold, fed by the shell or by Next Term.
        let screen: UInt64
    }

    /// The command at scroll-invariant row `row` (a right-click on its prompt, line or output); with no row, or a click
    /// at or below the last prompt that is no command's, what the menu bar acts on: the one running once it has printed,
    /// else the last that finished. A click on other rows that are no command's (an old empty prompt, text printed before
    /// the first one) finds none, so the items never act on text other than what was clicked.
    func command(at row: Int? = nil) -> CommandLookup {
        if view.getTerminal().isCurrentBufferAlternate { return .fullScreen }
        guard let recent = recentCommands() else { return .noMarks }
        if let row {
            if row >= recent.first {
                if let block = CommandOutput.block(at: row - recent.first, in: recent.blocks) {
                    return .found(found(block, rows: recent.rows, first: recent.first))
                }
                guard let lastPrompt = recent.lastPrompt, row >= lastPrompt else { return .none }
            } else {
                return olderCommand(at: row)
            }
        }
        guard let block = CommandOutput.current(in: recent.blocks) else { return .none }
        return .found(found(block, rows: recent.rows, first: recent.first))
    }

    /// The command at `row`, above the rows recentCommands reads: from its prompt (or the top of the kept rows, for
    /// output whose prompt has gone) to the next prompt.
    private func olderCommand(at row: Int) -> CommandLookup {
        guard let kept = view.keptRows else { return .none }
        let prompt = view.promptRow(atOrAbove: row)
        let window = (prompt ?? kept.lowerBound)...min(kept.upperBound, view.promptRow(below: row) ?? kept.upperBound)
        let rows = view.commandRows(window)
        let blocks = CommandOutput.blocks(rows, leading: prompt == nil) { self.commandRun(at: window.lowerBound + $0) != nil }
        guard let block = CommandOutput.block(at: row - window.lowerBound, in: blocks) else { return .none }
        return .found(found(block, rows: rows, first: window.lowerBound))
    }

    /// read_tab's `last_command`: the last command that finished.
    func lastFinishedCommand() -> CommandOutput.Lookup {
        if view.getTerminal().isCurrentBufferAlternate { return .fullScreen }
        guard let recent = recentCommands() else { return .noMarks }
        guard let block = CommandOutput.lastFinished(in: recent.blocks) else { return .noneYet }
        let found = found(block, rows: recent.rows, first: recent.first)
        return .found(CommandOutput.Finished(command: found.command, output: found.output, exitStatus: found.run?.exit,
                                             directory: found.run?.directory))
    }

    /// The rows from the last prompts (enough to reach past a few presses of Return on an empty line) to the end, and the
    /// commands in them; nil where the shell marks no prompts and no command was seen. Read once for rows that have not
    /// changed since, so the menus' validation and a right-click don't read them again for each item.
    func recentCommands() -> RecentCommands? {
        let terminal = view.getTerminal()
        let key = CommandRowsKey(outputBytes: view.outputBytes, runs: commandRuns.count, lastExit: commandRuns.last?.exit,
                                 cols: terminal.cols, rows: terminal.rows, trimmed: terminal.buffer.totalLinesTrimmed,
                                 bottom: view.keptRows?.upperBound ?? -1, cursor: terminal.buffer.y, screen: screenGeneration())
        if let cached = recentCommandsCache, cached.key == key { return cached.value }
        let value = readRecentCommands()
        recentCommandsCache = (key, value)
        return value
    }

    /// The screen rows' generations, folded together.
    private func screenGeneration() -> UInt64 {
        let terminal = view.getTerminal()
        guard let kept = view.keptRows else { return 0 }
        var folded: UInt64 = 0
        for row in max(kept.lowerBound, kept.upperBound - terminal.rows + 1)...kept.upperBound {
            folded = folded &* 1_099_511_628_211 &+ (terminal.getScrollInvariantLine(row: row)?.generation ?? 0)
        }
        return folded
    }

    private func readRecentCommands() -> RecentCommands? {
        guard let kept = view.keptRows else { return nil }
        var prompts: [Int] = []
        var at = kept.upperBound
        while prompts.count < 40, let prompt = view.promptRow(atOrAbove: at) {
            prompts.append(prompt)
            at = prompt - 1
        }
        guard !prompts.isEmpty || !commandRuns.isEmpty else { return nil }
        // Output above the first prompt kept is a command whose prompt has gone (trimmed, or wiped by a clear) only when a
        // run started above it; then the rows are read from the top.
        let oldest = prompts.last ?? kept.upperBound + 1
        let leading = prompts.count < 40 && commandRuns.contains { $0.row < oldest }
        let first = leading ? kept.lowerBound : oldest
        guard first <= kept.upperBound else { return RecentCommands(rows: [], first: first, blocks: [], lastPrompt: nil) }
        let rows = view.commandRows(first...kept.upperBound)
        let blocks = CommandOutput.blocks(rows, leading: leading) { self.commandRun(at: first + $0) != nil }
        return RecentCommands(rows: rows, first: first, blocks: blocks, lastPrompt: prompts.first)
    }

    private func found(_ block: CommandOutput.Block, rows: [CommandOutput.Row], first: Int) -> FoundCommand {
        // Output whose prompt has gone: the run that started last above the rows' first prompt.
        let run = block.headless ? commandRuns.last { $0.row < first + block.end } : commandRun(at: first + block.prompt)
        var found = FoundCommand(rows: rows, first: first, block: block, run: run)
        // Output with no newline at its end: the row where it ended, up to the column, without the shell's mark after it.
        let terminal = view.getTerminal()
        if let end = run?.outputEnd, end.column > 0, end.column < min(end.line.count, terminal.cols),
           let row = block.output.last(where: { terminal.getScrollInvariantLine(row: first + $0) === end.line }) {
            found.end = CommandOutput.End(row: row, text: end.line.screenText(trimRight: false, endCol: end.column))
        }
        return found
    }
}

extension NextTermView {
    /// Whether a prompt starts at scroll-invariant row `row`: a primary prompt mark (OSC 133 A) on a row that still holds
    /// prompt or typed cells, or the first row of prompt cells with no mark at all. A clear (the `clear` command, ⌘K, ED 2)
    /// blanks a row's cells but leaves its marks, so a mark on a row that holds no prompt any more is stale; and the prompt
    /// zsh draws again after Ctrl-L or ⌘K comes with no mark, only its cells.
    func promptStarts(at row: Int) -> Bool {
        let terminal = getTerminal()
        guard let line = terminal.getScrollInvariantLine(row: row) else { return false }
        let columns = min(line.count, terminal.cols)
        guard columns > 0 else { return false }
        if terminal.semanticPromptMarks(at: row - terminal.buffer.totalLinesTrimmed).contains(where: { $0.kind == .initial }) {
            return (0..<columns).contains { Self.isPromptCell(line[$0]) }
        }
        guard !line.isWrapped, Self.isPromptCell(line[0]) else { return false }
        guard let above = terminal.getScrollInvariantLine(row: row - 1), above.count > 0 else { return true }
        return !Self.isPromptCell(above[0])
    }

    /// A cell zsh wrote as its prompt or as the line typed (after OSC 133 A or B).
    static func isPromptCell(_ cell: CharData) -> Bool {
        switch cell.semanticContent {
        case .prompt, .input: return true
        case .output, .none: return false
        }
    }

    /// The nearest row at or above `row` (scroll-invariant) where a prompt starts.
    func promptRow(atOrAbove row: Int) -> Int? {
        guard !getTerminal().isCurrentBufferAlternate, let kept = keptRows else { return nil }
        var at = min(row, kept.upperBound)
        while at >= kept.lowerBound {
            if promptStarts(at: at) { return at }
            at -= 1
        }
        return nil
    }

    /// The nearest row below `row` where a prompt starts.
    func promptRow(below row: Int) -> Int? {
        guard !getTerminal().isCurrentBufferAlternate, let kept = keptRows, row < kept.upperBound else { return nil }
        for at in max(row + 1, kept.lowerBound)...kept.upperBound where promptStarts(at: at) {
            return at
        }
        return nil
    }

    /// Scroll-invariant rows `range` as CommandOutput reads them: each one's text and which marks' cells it holds.
    func commandRows(_ range: ClosedRange<Int>) -> [CommandOutput.Row] {
        let terminal = getTerminal()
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
            let prompt = promptStarts(at: row)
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
        sendCommand(found, from: tab)
    }

    private func sendCommand(_ found: TerminalTab.FoundCommand, from tab: TerminalTab) {
        sendTerminalText(found.commandAndOutput, from: tab, what: "The command and its output are",
                         instead: "Select Output, then send part of it with Send Selection to Agent, or copy it.")
    }

    /// Whether Send Command and Output to Agent has somewhere to go from `tab`: not into the agent running in `tab`
    /// itself, which would get its own screen back. With no agent at all, the item asks for one, as Send to Agent does.
    func commandCanBeSent(from tab: TerminalTab) -> Bool {
        agentTab(receivingFrom: tab) !== tab
    }

    /// Select Output: its rows selected, the keyboard in its terminal, so ⌘C, Find and Send Selection to Agent act on them.
    func select(_ found: TerminalTab.FoundCommand, in tab: TerminalTab) {
        guard !found.outputRows.isEmpty else { return NSSound.beep() }
        window?.makeFirstResponder(tab.view)
        tab.view.selectRows(found.outputRows)
    }

    /// The right-click menu's items for the command `lookup` found (at the row clicked, or the menu bar's).
    func addCommandItems(to menu: NSMenu, for tab: TerminalTab, lookup: TerminalTab.CommandLookup) {
        let found = lookup.found
        menu.addCommand("Copy Output", "copyCommandOutput:", enabled: found != nil) { Self.copyToPasteboard(found?.output ?? "") }
        menu.addCommand("Copy Command and Output", "copyCommandAndOutput:", enabled: found != nil) {
            Self.copyToPasteboard(found?.commandAndOutput ?? "")
        }
        menu.addCommand("Select Output", "selectCommandOutput:", enabled: found.map { !$0.outputRows.isEmpty } ?? false) { [weak self] in
            if let found { self?.select(found, in: tab) }
        }
        if let reason = lookup.reason {
            let why = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
            why.isEnabled = false
            menu.addItem(why)
        }
    }

    /// Send Command and Output to Agent in the right-click menu, beside Send Selection to Agent.
    func addSendCommandItem(to menu: NSMenu, for tab: TerminalTab, lookup: TerminalTab.CommandLookup) {
        let found = lookup.found
        menu.addCommand("Send Command and Output to Agent", "sendCommandOutputToAgent:", enabled: found != nil) { [weak self] in
            if let found { self?.sendCommand(found, from: tab) }
        }
    }

    /// Whether these commands are on now (nil for any other item): the terminal in front has a command to act on. The
    /// rows are read once for all of them (recentCommands), not once an item.
    func validateCommandOutputItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(copyCommandOutput(_:)), #selector(copyCommandAndOutput(_:)):
            return commandTab?.command().found != nil
        case #selector(sendCommandOutputToAgent(_:)):
            guard let tab = commandTab else { return false }
            return commandCanBeSent(from: tab) && tab.command().found != nil
        case #selector(selectCommandOutput(_:)):
            return commandTab?.command().found.map { !$0.outputRows.isEmpty } ?? false
        default:
            return nil
        }
    }
}
