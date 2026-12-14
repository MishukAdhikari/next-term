import Foundation

/// A command and its output, found in a terminal's rows by the standard prompt marks (OSC 133: A where a prompt starts,
/// B where the line typed starts, C where the output starts, D where the command ended): Edit › Copy Output, Copy Command
/// and Output, Select Output, Send Command and Output to Agent, and read_tab's `last_command`. Next Term's zsh, bash and
/// fish integrations write them (ShellIntegration), and so does a shell on a host over ssh with an integration of its own
/// (fish 4 does by itself): the marks are read wherever they come from. A tab whose rows hold none (a remote shell
/// without them, tmux and herdr, which keep them to themselves) has none of these commands, and says so instead of
/// guessing.
///
/// The rows are read from the terminal as they are now (TerminalCommandOutput), so a resize that wraps them again or a
/// clear leaves nothing stale: a command is the rows from one primary prompt mark to the next, its line the cells typed
/// after the prompt, its output the rows below them. What the rows can't say (a command that printed nothing, its exit
/// status, its folder) comes from the integration's own marks, matched by the caller (`ran`).
public enum CommandOutput {
    /// One row of the terminal, as the terminal has it.
    public struct Row: Equatable, Sendable {
        /// Its text as the screen shows it, trimmed at its right unless the next row continues it.
        public var text: String
        /// It continues the row above (the terminal wrapped a long line there).
        public var wrapped: Bool
        /// It carries a primary prompt mark (OSC 133 A): a prompt starts here.
        public var prompt: Bool
        /// It has prompt or typed cells (after OSC 133 A or B).
        public var marked: Bool
        /// It has a printed character in an output cell (after OSC 133 C or D); blanks a prompt redraw left count not.
        public var output: Bool
        /// The text of its typed cells.
        public var input: String

        public init(text: String, wrapped: Bool = false, prompt: Bool = false, marked: Bool = false, output: Bool = false, input: String = "") {
            self.text = text
            self.wrapped = wrapped
            self.prompt = prompt
            self.marked = marked
            self.output = output
            self.input = input
        }
    }

    /// One command: its rows, from its prompt to the next prompt (or the end).
    public struct Block: Equatable, Sendable {
        /// The row of its prompt mark.
        public let prompt: Int
        /// Its output's rows, blank rows at the end left out (empty when it printed nothing).
        public let output: Range<Int>
        /// Where the next prompt starts, or the row count: the rows it holds are `prompt..<end`.
        public let end: Int
        /// A prompt follows it: the command finished.
        public let finished: Bool
        /// Its line, from the cells typed after the prompt.
        public let typed: String
        /// It printed something.
        public let printed: Bool
        /// Output whose prompt is no longer in the rows (scrollback trimmed it, or a clear wiped it): the rows above the
        /// first prompt. Its line and status come only from its run.
        public var headless = false

        public func contains(_ row: Int) -> Bool { row >= prompt && row < end }
    }

    /// The commands in `rows`, oldest first. A prompt that ran nothing (Return on an empty line, the prompt being typed at)
    /// is none, unless `ran` says a command started there (one that printed nothing, such as `false` or `cd`). `leading`:
    /// the rows start at the top of what the terminal keeps, so output above the first prompt is a command whose prompt
    /// has gone (a headless block); else those rows are left out.
    public static func blocks(_ rows: [Row], leading: Bool = false, ran: (Int) -> Bool = { _ in false }) -> [Block] {
        let prompts = rows.indices.filter { rows[$0].prompt }
        var blocks: [Block] = []
        let firstPrompt = prompts.first ?? rows.count
        if leading, (0..<firstPrompt).contains(where: { rows[$0].output && !rows[$0].marked }) {
            var last = firstPrompt
            while last > 0, rows[last - 1].text.trimmingCharacters(in: .whitespaces).isEmpty { last -= 1 }
            blocks.append(Block(prompt: 0, output: 0..<last, end: firstPrompt, finished: !prompts.isEmpty, typed: "",
                                printed: true, headless: true))
        }
        for (index, start) in prompts.enumerated() {
            let finished = index + 1 < prompts.count
            let end = finished ? prompts[index + 1] : rows.count
            // The prompt and the line typed: the marked rows before the first row with output.
            let firstOutput = (start + 1..<end).first { rows[$0].output && !rows[$0].marked }
            let typedEnd = (start..<(firstOutput ?? end)).last { rows[$0].marked || $0 == start } ?? start
            let printed = firstOutput != nil
            guard printed || ran(start) else { continue }
            var last = end
            while last > typedEnd + 1, rows[last - 1].text.trimmingCharacters(in: .whitespaces).isEmpty { last -= 1 }
            blocks.append(Block(prompt: start, output: typedEnd + 1..<max(typedEnd + 1, last), end: end, finished: finished,
                                typed: joined(rows, start...typedEnd, \.input).trimmingCharacters(in: .whitespacesAndNewlines),
                                printed: printed))
        }
        return blocks
    }

    /// The command that `row` is part of (its prompt, its line or its output).
    public static func block(at row: Int, in blocks: [Block]) -> Block? {
        blocks.last { $0.contains(row) }
    }

    /// What the menu bar acts on: a command still running once its output has started (its output so far), else the last
    /// one that finished.
    public static func current(in blocks: [Block]) -> Block? {
        if let last = blocks.last, !last.finished, last.printed { return last }
        return lastFinished(in: blocks)
    }

    /// The last command that finished, as read_tab's `last_command` gives it.
    public static func lastFinished(in blocks: [Block]) -> Block? {
        blocks.last { $0.finished }
    }

    /// Where a command's output ended, as the shell said (its `eol` mark): the row, and that row's text up to the column.
    /// What the row holds after it is the shell's own partial-line mark after output with no newline at its end (zsh's
    /// `%` and the spaces after it, fish's `⏎`), not the command's.
    public struct End: Equatable, Sendable {
        public let row: Int
        public let text: String

        public init(row: Int, text: String) {
            self.row = row
            self.text = text
        }
    }

    /// `block`'s output as text: rows the terminal wrapped joined again, blank lines at the end left out. With `end`, the
    /// row where the output ended stops there: the shell's partial-line mark after it is left out, a `%` the command
    /// printed itself kept.
    public static func output(of block: Block, in rows: [Row], end: End? = nil) -> String {
        guard !block.output.isEmpty else { return "" }
        var rows = rows
        if let end, block.output.contains(end.row) { rows[end.row].text = end.text }
        return joined(rows, block.output.lowerBound...(block.output.upperBound - 1), \.text)
    }

    /// Copy Command and Output, and what Send Command and Output to Agent sends: the line, then what it printed.
    /// A line nobody named (a remote shell's marks with no B, where the typed cells can't be told from the prompt) is left
    /// out rather than guessed.
    public static func commandAndOutput(command: String, output: String) -> String {
        output.isEmpty || command.isEmpty ? command + output : command + "\n" + output
    }

    /// The rows' `part`, a wrapped row joined to the one above, each line trimmed at its right.
    static func joined(_ rows: [Row], _ range: ClosedRange<Int>, _ part: KeyPath<Row, String>) -> String {
        var lines: [String] = []
        for index in range where rows.indices.contains(index) {
            let text = rows[index][keyPath: part]
            if rows[index].wrapped, index != range.lowerBound, !lines.isEmpty {
                lines[lines.count - 1] += text
            } else {
                lines.append(text)
            }
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.map(trimmedRight).joined(separator: "\n")
    }

    /// `line` without the spaces and tabs at its end.
    public static func trimmedRight(_ line: String) -> String {
        var line = Substring(line)
        while let last = line.last, last == " " || last == "\t" { line = line.dropLast() }
        return String(line)
    }

    // MARK: read_tab's last_command

    /// The last command that finished, as read_tab answers it.
    public struct Finished: Equatable, Sendable {
        public let command: String
        public let output: String
        /// nil when the shell's own mark of its end was not seen (a prompt drawn again since, the rows wrapped again).
        public let exitStatus: Int32?
        public let directory: String?

        public init(command: String, output: String, exitStatus: Int32?, directory: String?) {
            self.command = command
            self.output = output
            self.exitStatus = exitStatus
            self.directory = directory
        }
    }

    /// What a tab knows of its last command.
    public enum Lookup: Equatable, Sendable {
        /// The shell writes no prompt marks here: nothing to find the command by.
        case noMarks
        /// Marks, but no command has finished yet.
        case noneYet
        /// A full-screen program (less, vim, an agent) has the alternate screen: the shell's rows are under it.
        case fullScreen
        case found(Finished)
    }

    /// Output longer than this is cut from its start, its end kept.
    public static let maxAnswerLines = 2000
    public static let maxAnswerCharacters = 200_000

    /// Said where a tab's shell marks no commands: the right-click menu's line, and read_tab's note.
    public static let noMarksLine = "The shell marks no commands here"
    public static let noMarksNote = noMarksLine
        + " (Next Term's zsh, bash and fish do, and a remote shell with prompt marks of its own; tmux and herdr keep them): read its screen instead."
    public static let noneYetNote = "No command has finished in this tab yet."
    /// Said while a full-screen program covers the shell's rows.
    public static let fullScreenLine = "A full-screen program is running"
    public static let fullScreenNote = fullScreenLine + "; the shell's last command shows again once it quits: read its screen instead."

    /// read_tab's fields with `last_command`: the command, its output, exit status and folder, or why there is none.
    /// `mask` hides stored keys in the text, as the screen's are.
    public static func answer(_ lookup: Lookup, mask: (String) -> String = { $0 }) -> [String: Any] {
        switch lookup {
        case .noMarks:
            return ["last_command": NSNull(), "marks": false, "note": noMarksNote]
        case .noneYet:
            return ["last_command": NSNull(), "note": noneYetNote]
        case .fullScreen:
            return ["last_command": NSNull(), "note": fullScreenNote]
        case .found(let found):
            // Masked whole before it is cut, so a cut through a stored key can't leave part of it unmasked.
            var output = mask(found.output)
            var cut = false
            var lines = output.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count > maxAnswerLines {
                lines = Array(lines.suffix(maxAnswerLines))
                output = lines.joined(separator: "\n")
                cut = true
            }
            if output.count > maxAnswerCharacters {
                output = String(output.suffix(maxAnswerCharacters))
                cut = true
            }
            var command: [String: Any] = [
                "command": mask(found.command),
                "output": output,
                "exit_status": found.exitStatus.map { Int($0) as Any } ?? NSNull(),
                "directory": found.directory ?? NSNull(),
            ]
            if cut { command["output_cut"] = "Only its last \(maxAnswerLines) lines (\(maxAnswerCharacters) characters) are given." }
            return ["last_command": command]
        }
    }
}
