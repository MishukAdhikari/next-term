import Foundation
import Testing
@testable import NextTermCore

/// Copy Output, Copy Command and Output, Select Output and read_tab's last_command: a command and its output found by the
/// prompt marks in a terminal's rows (CommandOutput).
@Suite struct CommandOutputTests {
    typealias Row = CommandOutput.Row

    /// A prompt row as zsh draws it: the prompt mark, the prompt's cells, then the line typed.
    static func prompt(_ typed: String, prompt: String = "~ % ") -> Row {
        Row(text: prompt + typed, prompt: true, marked: true, input: typed)
    }

    static func out(_ text: String) -> Row { Row(text: text, output: !text.trimmingCharacters(in: .whitespaces).isEmpty) }

    /// `ls -la`, `git status`, and the prompt being typed at.
    static let session: [Row] = [
        prompt("ls -la"), out("total 8"), out("drwxr-xr-x  a"), out("-rw-r--r--  b"), out(""),
        prompt("git status"), out("On branch main"), out("nothing to commit"), out(""), out(""),
        prompt(""),
    ]

    @Test func eachCommandIsItsPromptToTheNext() {
        let blocks = CommandOutput.blocks(Self.session)
        #expect(blocks.map(\.typed) == ["ls -la", "git status"])
        #expect(blocks.map(\.prompt) == [0, 5])
        #expect(blocks.map(\.end) == [5, 10])
        #expect(blocks.allSatisfy { $0.finished })
        // Blank rows at the end of the output are left out.
        #expect(blocks.map(\.output) == [1..<4, 6..<8])
    }

    @Test func outputHasNoPromptNoLineAndNoTrailingBlankLines() {
        let blocks = CommandOutput.blocks(Self.session)
        #expect(CommandOutput.output(of: blocks[0], in: Self.session) == "total 8\ndrwxr-xr-x  a\n-rw-r--r--  b")
        #expect(CommandOutput.output(of: blocks[1], in: Self.session) == "On branch main\nnothing to commit")
    }

    @Test func aRightClickTakesTheCommandUnderThePointer() {
        let blocks = CommandOutput.blocks(Self.session)
        #expect(CommandOutput.block(at: 2, in: blocks)?.typed == "ls -la") // its output
        #expect(CommandOutput.block(at: 0, in: blocks)?.typed == "ls -la") // its prompt
        #expect(CommandOutput.block(at: 9, in: blocks)?.typed == "git status") // a blank row under its output
        #expect(CommandOutput.block(at: 10, in: blocks) == nil) // the prompt being typed at
    }

    @Test func theMenuBarTakesTheLastFinishedOrTheOneRunningOnceItPrinted() {
        let blocks = CommandOutput.blocks(Self.session)
        #expect(CommandOutput.current(in: blocks)?.typed == "git status")
        // A command running that has printed: its output so far.
        let running: [Row] = Array(Self.session.dropLast()) + [Self.prompt("npm test"), Self.out("PASS a.test.js")]
        let runningBlocks = CommandOutput.blocks(running)
        let current = CommandOutput.current(in: runningBlocks)
        #expect(current?.typed == "npm test" && current?.finished == false)
        #expect(CommandOutput.output(of: current!, in: running) == "PASS a.test.js")
        // read_tab's last_command waits for it to finish.
        #expect(CommandOutput.lastFinished(in: runningBlocks)?.typed == "git status")
        // One running that has printed nothing yet is not taken.
        let started: [Row] = Array(Self.session.dropLast()) + [Self.prompt("sleep 5")]
        #expect(CommandOutput.current(in: CommandOutput.blocks(started) { $0 == 10 })?.typed == "git status")
    }

    @Test func returnOnAnEmptyLineIsNoCommand() {
        let rows = [Self.prompt("echo hi"), Self.out("hi"), Self.prompt(""), Self.prompt("")]
        let blocks = CommandOutput.blocks(rows)
        #expect(blocks.map(\.typed) == ["echo hi"])
        #expect(CommandOutput.current(in: blocks)?.typed == "echo hi")
    }

    @Test func aCommandThatPrintedNothingCountsWhenItsRunWasSeen() {
        let rows = [Self.prompt("echo hi"), Self.out("hi"), Self.prompt("false"), Self.prompt("")]
        #expect(CommandOutput.blocks(rows).map(\.typed) == ["echo hi"])
        let blocks = CommandOutput.blocks(rows) { $0 == 2 }
        #expect(blocks.map(\.typed) == ["echo hi", "false"])
        #expect(blocks[1].output.isEmpty && !blocks[1].printed)
        #expect(CommandOutput.output(of: blocks[1], in: rows) == "")
        #expect(CommandOutput.lastFinished(in: blocks)?.typed == "false")
    }

    @Test func rowsTheTerminalWrappedAreOneLineAgain() {
        // A space at the wrap point is kept: a row is untrimmed where the next continues it.
        let rows = [
            Row(text: "~ % echo a-very-", prompt: true, marked: true, input: "echo a-very-"),
            Row(text: "long-line", wrapped: true, marked: true, input: "long-line"),
            Row(text: "abcde ", output: true), Row(text: "fghij", wrapped: true, output: true),
            Self.prompt(""),
        ]
        let block = CommandOutput.blocks(rows)[0]
        #expect(block.typed == "echo a-very-long-line")
        #expect(block.output == 2..<4)
        #expect(CommandOutput.output(of: block, in: rows) == "abcde fghij")
    }

    @Test func aTwoLinePromptKeepsItsSecondLineOutOfTheOutput() {
        let rows = [
            Row(text: "~/repo (main)", prompt: true, marked: true),
            Row(text: "❯ make", marked: true, input: "make"),
            Self.out("cc -o app main.c"),
            Self.prompt(""),
        ]
        let block = CommandOutput.blocks(rows)[0]
        #expect(block.typed == "make")
        #expect(CommandOutput.output(of: block, in: rows) == "cc -o app main.c")
    }

    @Test func blanksAPromptRedrawLeftInOutputCellsAreNoOutput() {
        // zsh's PROMPT_SP fills a row with spaces after a command; on an empty line's prompt they are no output.
        let rows = [Self.prompt(""), Row(text: "", output: false), Self.prompt("")]
        #expect(CommandOutput.blocks(rows).isEmpty)
    }

    @Test func withoutPromptMarksThereIsNoCommand() {
        let rows = [Self.out("$ ls"), Self.out("a b c"), Self.out("$ ")]
        #expect(CommandOutput.blocks(rows).isEmpty)
        #expect(CommandOutput.current(in: []) == nil)
    }

    @Test func outputWhosePromptHasGoneIsACommandWhenTheRowsStartAtTheTop() {
        // `seq 5000` overran the scrollback: its prompt was trimmed, its output's end is still kept, then `echo hi`.
        let rows = [Self.out("4998"), Self.out("4999"), Self.out("5000"), Self.prompt("echo hi"), Self.out("hi"), Self.prompt("")]
        // Read from a prompt down, rows above the first prompt are none of the commands.
        #expect(CommandOutput.blocks(rows).map(\.typed) == ["echo hi"])
        let blocks = CommandOutput.blocks(rows, leading: true)
        #expect(blocks.count == 2)
        let headless = blocks[0]
        #expect(headless.headless && headless.finished && headless.typed == "")
        #expect(CommandOutput.output(of: headless, in: rows) == "4998\n4999\n5000")
        // A right-click on its output takes it, not the last command.
        #expect(CommandOutput.block(at: 1, in: blocks)?.headless == true)
        // Still running (no prompt after it yet): the menu bar takes its output so far.
        let running = Array(rows.prefix(3))
        let current = CommandOutput.current(in: CommandOutput.blocks(running, leading: true))
        #expect(current?.headless == true && current?.finished == false)
        // Text printed before the first prompt with no output cells (a login message) is no command.
        let motd = [Row(text: "Last login: today"), Self.prompt("ls"), Self.out("a"), Self.prompt("")]
        #expect(CommandOutput.blocks(motd, leading: true).map(\.typed) == ["ls"])
    }

    @Test func copyCommandAndOutputPutsTheLineFirst() {
        #expect(CommandOutput.commandAndOutput(command: "git status", output: "On branch main") == "git status\nOn branch main")
        #expect(CommandOutput.commandAndOutput(command: "false", output: "") == "false")
        // A line nobody named (a remote shell's marks without B): the output alone, never a guess and no blank line first.
        #expect(CommandOutput.commandAndOutput(command: "", output: "a b c") == "a b c")
    }

    // MARK: zsh's partial-line mark

    /// `printf foo` in zsh: its output, then zsh's PROMPT_SP `%` and the spaces after it on the same row (which wrap to the
    /// prompt's row), where the integration's `eol` mark said the output ended at column 3.
    @Test func thePartialLineMarkAfterOutputWithNoNewlineIsLeftOut() {
        let rows: [Row] = [Self.prompt("printf foo"), Self.out("foo%" + String(repeating: " ", count: 20)), Self.prompt("")]
        let block = CommandOutput.blocks(rows)[0]
        #expect(CommandOutput.output(of: block, in: rows) == "foo%") // as the rows hold it
        #expect(CommandOutput.output(of: block, in: rows, end: CommandOutput.End(row: 1, text: "foo")) == "foo")
        // A `%` the command printed itself, before zsh's own: kept.
        let percent: [Row] = [Self.prompt("printf 'foo%%'"), Self.out("foo%%"), Self.prompt("")]
        let percentBlock = CommandOutput.blocks(percent)[0]
        #expect(CommandOutput.output(of: percentBlock, in: percent, end: CommandOutput.End(row: 1, text: "foo%")) == "foo%")
        // Output on several rows ending with no newline: only its last row is cut.
        let lines: [Row] = [Self.prompt("printf 'a%%\\nb'"), Self.out("a%"), Self.out("b%"), Self.prompt("")]
        let linesBlock = CommandOutput.blocks(lines)[0]
        #expect(CommandOutput.output(of: linesBlock, in: lines, end: CommandOutput.End(row: 2, text: "b")) == "a%\nb")
        // Output ending in a newline has no mark to leave out: an end outside the output changes nothing.
        let plain: [Row] = [Self.prompt("echo 100%"), Self.out("100%"), Self.prompt("")]
        let plainBlock = CommandOutput.blocks(plain)[0]
        #expect(CommandOutput.output(of: plainBlock, in: plain, end: CommandOutput.End(row: 2, text: "~ % ")) == "100%")
        #expect(CommandOutput.output(of: plainBlock, in: plain, end: nil) == "100%")
    }

    @Test func theEndMarkIsParsedWithTheTabsNonceOnly() {
        #expect(ShellIntegration.parse(Array("n0nce;eol;".utf8), nonce: "n0nce") == .outputEnded)
        #expect(ShellIntegration.parse(Array("n0nce;eol;3".utf8), nonce: "n0nce") == nil)
        #expect(ShellIntegration.parse(Array("other;eol;".utf8), nonce: "n0nce") == nil)
    }

    /// The zsh integration puts its `eol` mark at the start of PROMPT_EOL_MARK, zero width, zsh's default after it, and
    /// leaves an exported one alone.
    @Test func zshMarksWhereTheOutputEndedBeforeItsPartialLineMark() {
        let script = ShellIntegration.zshenvScript
        #expect(script.contains(#"local eol=$'%{\e]6973;'$__nextterm_nonce$';eol;\a%}'"#))
        #expect(script.contains("PROMPT_EOL_MARK=$eol'%B%S%#%s%b'"))
        #expect(script.contains("PROMPT_EOL_MARK=$eol$PROMPT_EOL_MARK"))
        #expect(script.contains("${(t)PROMPT_EOL_MARK-} != *export*"))
    }

    // MARK: read_tab's last_command

    @Test func lastCommandAnswerGivesTheCommandOutputExitStatusAndFolder() throws {
        let found = CommandOutput.Finished(command: "false", output: "", exitStatus: 1, directory: "/tmp/project")
        let answer = CommandOutput.answer(.found(found))
        let last = try #require(answer["last_command"] as? [String: Any])
        #expect(last["command"] as? String == "false")
        #expect(last["output"] as? String == "")
        #expect(last["exit_status"] as? Int == 1)
        #expect(last["directory"] as? String == "/tmp/project")
        #expect(last["output_cut"] == nil && answer["marks"] == nil)
        // An exit status the shell's mark didn't give is null, not a guess.
        let unknown = CommandOutput.answer(.found(CommandOutput.Finished(command: "ls", output: "a", exitStatus: nil, directory: nil)))
        #expect((unknown["last_command"] as? [String: Any])?["exit_status"] is NSNull)
    }

    @Test func lastCommandAnswerWithoutMarksSaysSoInsteadOfGuessing() {
        let answer = CommandOutput.answer(.noMarks)
        #expect(answer["last_command"] is NSNull)
        #expect(answer["marks"] as? Bool == false)
        #expect((answer["note"] as? String)?.hasPrefix(CommandOutput.noMarksLine) == true)
        let none = CommandOutput.answer(.noneYet)
        #expect(none["last_command"] is NSNull && none["marks"] == nil && none["note"] as? String == CommandOutput.noneYetNote)
    }

    @Test func lastCommandAnswerKeepsTheEndOfALongOutputAndMasks() throws {
        let output = (1...2500).map { "line \($0) token-SECRET" }.joined(separator: "\n")
        let found = CommandOutput.Finished(command: "cat log SECRET", output: output, exitStatus: 0, directory: "/")
        let answer = CommandOutput.answer(.found(found)) { $0.replacingOccurrences(of: "SECRET", with: "•••") }
        let last = try #require(answer["last_command"] as? [String: Any])
        let text = try #require(last["output"] as? String)
        #expect(text.split(separator: "\n").count == CommandOutput.maxAnswerLines)
        #expect(text.hasSuffix("line 2500 token-•••") && !text.contains("SECRET"))
        #expect(last["command"] as? String == "cat log •••")
        #expect(last["output_cut"] is String)
    }

    @Test func lastCommandAnswerMasksBeforeItCutsSoNoPartOfAKeyIsLeft() throws {
        // A stored key straddles where the 200,000-character cut falls.
        let key = "sk-live-ABCDEFGHIJ"
        let head = String(repeating: "a", count: 49_995)
        let output = head + key + String(repeating: "b", count: CommandOutput.maxAnswerCharacters - key.count + 9)
        let found = CommandOutput.Finished(command: "cat big", output: output, exitStatus: 0, directory: "/")
        let answer = CommandOutput.answer(.found(found)) { $0.replacingOccurrences(of: key, with: "•••") }
        let text = try #require((answer["last_command"] as? [String: Any])?["output"] as? String)
        #expect(text.count <= CommandOutput.maxAnswerCharacters)
        #expect(!text.contains("FGHIJ") && !text.contains("sk-live"))
    }

    @Test func lastCommandAnswerUnderAFullScreenProgramSaysSoNotNoMarks() {
        let answer = CommandOutput.answer(.fullScreen)
        #expect(answer["last_command"] is NSNull)
        #expect(answer["marks"] == nil)
        #expect(answer["note"] as? String == CommandOutput.fullScreenNote)
        #expect(!CommandOutput.fullScreenNote.contains("Next Term's zsh"))
    }

    @Test func noShortcutSetGivesSelectOutputsKeyToAnotherCommand() {
        let key = KeyChord(key: "a", command: true, shift: true)
        #expect(MenuKeys.defaults["selectCommandOutput:"] == key)
        for preset in KeymapPreset.allCases {
            let others = MenuKeys.defaults.keys.filter { id in
                id != "selectCommandOutput:" && preset.chord(for: id, default: MenuKeys.defaults[id]) == key
            }
            #expect(others.isEmpty, "\(preset.name): \(others)")
            #expect(preset.overrides.allSatisfy { $0.value != key }, "\(preset.name)")
        }
        #expect(KeyBindings.partCommands.allSatisfy { $0.chord != key })
    }
}
