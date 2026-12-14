import AppKit
import Carbon.HIToolbox
import NextTermCore
import NextTermScreen
import SwiftTerm

#if DEBUG
/// Plan terminal-copy-output, in a local zsh tab with real commands: right-click › Copy Output on an older command's
/// output (AE1), Edit › Copy Command and Output (AE2), ⇧⌘A selecting the last output, read_tab's last_command after
/// `false` (AE5), the items off with a line saying why where there are no marks (AE4, a program on the alternate screen as
/// in tmux or herdr), and Send Command and Output to Agent typing the quote into an agent's prompt (AE3).
extension SelfTest {
    static func copyOutputChecks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await bringToFront(window) else { return note("copy output: skipped, the window is not in front") }
        let tab = c.addTab(directory: proj.path)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "copy output: a zsh tab starts") }
        window.makeFirstResponder(tab.view)
        let view = tab.view

        /// Runs `line` and waits for its prompt after it.
        func run(_ line: String) async -> Bool {
            let before = tab.commandRuns.last.map(runID)
            view.send(txt: "\u{15}" + line + "\r") // Ctrl-U first: a key pressed on the shared screen is not part of the line
            let ended = await wait(10) { tab.commandRuns.last.map(runID) != before && tab.commandRuns.last?.exit != nil }
            await pause(0.4)
            return ended
        }
        let ranFirst = await run("printf 'alpha one\\nalpha two\\n'")
        let ranSecond = await run("printf 'beta one\\n\\nbeta two\\n\\n\\n'")
        let ran = ranFirst && ranSecond
        guard ran else { return check(false, "copy output: the commands run", tab.screenTail(8).joined(separator: " | ")) }

        // AE1: a right-click on the first command's output, as a hand does: Copy Output takes that one's output only.
        let board = NSPasteboard.general
        let terminal = view.getTerminal()
        guard let alphaRow = (0..<terminal.rows).first(where: { terminal.getLine(row: $0)?.screenText(in: terminal) == "alpha two" }) else {
            return check(false, "copy output: the first output is on screen", tab.screenTail(12).joined(separator: " | "))
        }
        let cell = view.cellSize
        let point = view.convert(NSPoint(x: cell.width * 2.5, y: view.frame.height - (CGFloat(alphaRow) + 0.5) * cell.height), to: nil)
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        let menu = click.flatMap { view.menu(for: $0) } ?? NSMenu()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let at = titles.firstIndex(of: "Select All") ?? -1
        check(Array(titles.dropFirst(at + 1).prefix(3)) == ["Copy Output", "Copy Command and Output", "Select Output"],
              "copy output R6: the right-click menu has Copy Output, Copy Command and Output and Select Output after Copy and Paste",
              titles.joined(separator: ", "))
        board.clearContents()
        _ = perform("Copy Output", in: menu)
        check(board.string(forType: .string) == "alpha one\nalpha two", "copy output AE1: right-click › Copy Output copies that command's output only",
              board.string(forType: .string) ?? "nothing")
        let selectFirst = click.flatMap { view.menu(for: $0) } ?? NSMenu()
        _ = perform("Select Output", in: selectFirst)
        check(view.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines) == "alpha one\nalpha two",
              "copy output R1: its Select Output selects the clicked command's output", view.getSelection() ?? "nothing")
        view.selectNone()

        // AE2: Edit › Copy Command and Output, the last command: its line first, then its output, no blank lines after it.
        let edit = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
        board.clearContents()
        let both = performBar("Copy Command and Output", in: edit)
        check(both && board.string(forType: .string) == "printf 'beta one\\n\\nbeta two\\n\\n\\n'\nbeta one\n\nbeta two",
              "copy output AE2: Edit › Copy Command and Output copies the last command's line, then its output",
              board.string(forType: .string) ?? "nothing")
        board.clearContents()
        _ = performBar("Copy Output", in: edit)
        check(board.string(forType: .string) == "beta one\n\nbeta two", "copy output R3: Edit › Copy Output, without the prompt, the line or trailing blank lines",
              board.string(forType: .string) ?? "nothing")

        // R5: ⇧⌘A, the real key, selects the last output; ⌘C then copies it.
        let selectItem = edit?.items.first { $0.title == "Select Output" }
        check(selectItem.flatMap(KeyboardShortcuts.chord(of:))?.display == "⇧⌘A", "copy output R5: Edit › Select Output is ⇧⌘A",
              selectItem.flatMap(KeyboardShortcuts.chord(of:))?.display ?? "no key")
        window.makeFirstResponder(view)
        SelfTest.pressKey(window, code: UInt16(kVK_ANSI_A), [.command, .shift])
        let selected = await wait(2) { view.selectionActive }
        check(selected && view.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines) == "beta one\n\nbeta two",
              "copy output R5: ⇧⌘A selects the last command's output", view.getSelection() ?? "nothing")
        board.clearContents()
        SelfTest.pressKey(window, code: UInt16(kVK_ANSI_C), [.command])
        check(await wait(2) { board.string(forType: .string)?.contains("beta two") == true }, "copy output R5: and ⌘C copies it")
        view.selectNone()

        // AE5: read_tab's last_command after `false`: its line, no output, exit status 1, its folder.
        _ = await run("false")
        let answer = await mcpCall("read_tab", ["tab_id": tab.id.uuidString, "last_command": true])
        let last = (jsonObject(answer.text)?["last_command"] as? [String: Any]) ?? [:]
        check(!answer.isError && last["command"] as? String == "false" && last["output"] as? String == "" && last["exit_status"] as? Int == 1
              && (last["directory"] as? String).map { canonicalPath($0) == canonicalPath(proj.path) } == true,
              "copy output AE5: read_tab with last_command after `false` gives it, no output, exit status 1 and the folder", answer.text)
        let screenOnly = await mcpCall("read_tab", ["tab_id": tab.id.uuidString])
        check(jsonObject(screenOnly.text)?["last_command"] == nil && jsonObject(screenOnly.text)?["screen"] != nil,
              "copy output R8: read_tab without it reads the screen as before")

        await sendCommandChecks(c, tab: tab, proj: proj)
        await clearChecks(c, tab: tab, run: run)
        await partialLineChecks(c, tab: tab, run: run, shell: "zsh")
        await fullScreenChecks(c, tab: tab, edit: edit)
        await foreignMarksChecks(c, tab: tab)
        await noMarksChecks(c, tab: tab)

        c.requestClose(tab)
        await endSheets(over: window, with: .alertFirstButtonReturn)

        for bash in ["/bin/bash", "/opt/homebrew/bin/bash", "/usr/local/bin/bash"] where FileManager.default.isExecutableFile(atPath: bash) {
            await otherShellChecks(c, shell: bash, proj: proj)
        }
        let fishes = [ProcessInfo.processInfo.environment["NT_FISH"] ?? "", "/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
        if let fish = fishes.first(where: { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }) {
            await otherShellChecks(c, shell: fish, proj: proj)
        } else {
            note("copy output: no fish on this Mac, its tab not checked (scripts/shell-marks-test.py runs one given NT_FISH)")
        }
    }

    /// Output with no newline at its end: Copy Output gives it without the shell's partial-line mark after it (zsh's `%`,
    /// fish's `⏎`), and a `%` the command printed itself stays.
    private static func partialLineChecks(_ c: TerminalWindowController, tab: TerminalTab, run: (String) async -> Bool,
                                          shell: String) async {
        let board = NSPasteboard.general
        let ran = await run("printf 'no newline'")
        board.clearContents()
        c.copyCommandOutput(nil)
        check(ran && board.string(forType: .string) == "no newline",
              "copy output (\(shell)): output with no newline at its end, without the shell's mark after it",
              (board.string(forType: .string) ?? "nothing") + " | " + tab.screenTail(3).joined(separator: " | "))
        let percent = await run("printf 'done 100%%'")
        board.clearContents()
        c.copyCommandOutput(nil)
        check(percent && board.string(forType: .string) == "done 100%", "copy output (\(shell)): a `%` the command printed itself stays",
              board.string(forType: .string) ?? "nothing")
    }

    /// A shell elsewhere with prompt marks of its own (over ssh): plain OSC 133 marks, no nonce, no run of Next Term's.
    /// The items work on them as on Next Term's own, the line read from the cells typed after B.
    private static func foreignMarksChecks(_ c: TerminalWindowController, tab: TerminalTab) async {
        let view = tab.view
        c.show(tab)
        tab.commandRuns = []
        view.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J")
        view.feed(text: "\u{1b}]133;A\u{07}remote$ \u{1b}]133;B\u{07}uname -s\r\n\u{1b}]133;C\u{07}Linux\r\n\u{1b}]133;D;0\u{07}"
                      + "\u{1b}]133;A\u{07}remote$ \u{1b}]133;B\u{07}")
        tab.recentCommandsCache = nil
        let board = NSPasteboard.general
        board.clearContents()
        c.copyCommandAndOutput(nil)
        check(board.string(forType: .string) == "uname -s\nLinux",
              "copy output: a remote shell's own prompt marks (no nonce) find its command and output", board.string(forType: .string) ?? "nothing")
        let answer = await mcpCall("read_tab", ["tab_id": tab.id.uuidString, "last_command": true])
        let last = (jsonObject(answer.text)?["last_command"] as? [String: Any]) ?? [:]
        check(last["command"] as? String == "uname -s" && last["output"] as? String == "Linux" && last["exit_status"] is NSNull,
              "copy output: and read_tab's last_command, its exit status unknown rather than guessed", answer.text)
    }

    /// A local bash or fish tab, with real commands: its integration marks them, so Copy Output and the rest work there as
    /// in zsh. Its startup files are a home folder of the test's own, never the user's.
    private static func otherShellChecks(_ c: TerminalWindowController, shell: String, proj: URL) async {
        let name = (shell as NSString).lastPathComponent
        let home = proj.appendingPathComponent(".copy-output-\(name)-home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? Data("PS1='\\W \\$ '\nHISTFILE=\"$HOME/.bash_history\"\n".utf8).write(to: home.appendingPathComponent(".bash_profile"))
        try? FileManager.default.createDirectory(at: home.appendingPathComponent(".config/fish"), withIntermediateDirectories: true)
        try? Data("function fish_greeting; end\nfunction fish_prompt; printf '%s> ' (basename $PWD); end\n".utf8)
            .write(to: home.appendingPathComponent(".config/fish/config.fish"))
        defer { try? FileManager.default.removeItem(at: home) }
        TerminalTab.testShell = (shell, home.path)
        defer { TerminalTab.testShell = nil }
        let tab = c.addTab(directory: proj.path)
        let label = "copy output (\(shell))"
        guard await wait(20, { tab.status.integrated }) else {
            return check(false, "\(label): the tab's shell reports in", tab.screenTail(6).joined(separator: " | "))
        }
        c.window?.makeFirstResponder(tab.view)
        func run(_ line: String) async -> Bool {
            let before = tab.commandRuns.last.map(runID)
            tab.view.send(txt: "\u{15}" + line + "\r")
            let ended = await wait(10) { tab.commandRuns.last.map(runID) != before && tab.commandRuns.last?.exit != nil }
            await pause(0.4)
            return ended
        }
        let board = NSPasteboard.general
        let first = await run("printf 'alpha one\\nalpha two\\n'")
        let second = await run("printf 'beta one\\n\\nbeta two\\n\\n\\n'")
        board.clearContents()
        c.copyCommandAndOutput(nil)
        check(first && second && board.string(forType: .string) == "printf 'beta one\\n\\nbeta two\\n\\n\\n'\nbeta one\n\nbeta two",
              "\(label): Copy Command and Output gives the last command's line, then its output only",
              (board.string(forType: .string) ?? "nothing") + " | " + tab.screenTail(6).joined(separator: " | "))
        // The older command, as a right-click on its output finds it.
        let terminal = tab.view.getTerminal()
        let top = terminal.buffer.totalLinesTrimmed + terminal.buffer.yDisp
        if let alpha = (0..<terminal.rows).first(where: { terminal.getLine(row: $0)?.screenText(in: terminal) == "alpha two" }) {
            board.clearContents()
            let menu = c.terminalMenu(for: tab, link: nil, row: top + alpha)
            _ = perform("Copy Output", in: menu)
            check(board.string(forType: .string) == "alpha one\nalpha two", "\(label): right-click › Copy Output on an older command's output",
                  board.string(forType: .string) ?? "nothing")
        } else {
            check(false, "\(label): the first output is on screen", tab.screenTail(10).joined(separator: " | "))
        }
        c.selectCommandOutput(nil)
        check(tab.view.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines) == "beta one\n\nbeta two",
              "\(label): Select Output selects the last output", tab.view.getSelection() ?? "nothing")
        tab.view.selectNone()
        await partialLineChecks(c, tab: tab, run: run, shell: shell)
        _ = await run("false")
        let answer = await mcpCall("read_tab", ["tab_id": tab.id.uuidString, "last_command": true])
        let last = (jsonObject(answer.text)?["last_command"] as? [String: Any]) ?? [:]
        check(last["command"] as? String == "false" && last["output"] as? String == "" && last["exit_status"] as? Int == 1
              && (last["directory"] as? String).map { canonicalPath($0) == canonicalPath(proj.path) } == true,
              "\(label): read_tab's last_command after `false`: its line, no output, exit status 1 and the folder", answer.text)
        c.requestClose(tab)
        if let window = c.window { await endSheets(over: window, with: .alertFirstButtonReturn) }
    }

    /// A clear leaves the prompt marks of the rows it blanks: output that later passes over them is still one command's,
    /// and the prompt zsh draws again after ⌘K (with no mark of its own) still starts the next command.
    private static func clearChecks(_ c: TerminalWindowController, tab: TerminalTab, run: (String) async -> Bool) async {
        let view = tab.view
        c.show(tab)
        c.window?.makeFirstResponder(view)
        let count = view.getTerminal().rows * 2
        let cleared = await run("clear")
        let printed = await run("seq 1 \(count)")
        let board = NSPasteboard.general
        board.clearContents()
        c.copyCommandOutput(nil) // the menu bar's command (its item was checked above)
        let all = (1...count).map(String.init).joined(separator: "\n")
        check(cleared && printed && board.string(forType: .string) == all,
              "copy output: after `clear`, output passing over the wiped prompts' rows is still one command's",
              "cleared \(cleared) printed \(printed): " + String((board.string(forType: .string) ?? "nothing").prefix(200)))
        c.clear(tab) // ⌘K at a prompt: zsh draws it again, with no prompt mark
        await pause(0.6)
        let after = await run("printf 'after the clear\\n'")
        let answer = await mcpCall("read_tab", ["tab_id": tab.id.uuidString, "last_command": true])
        let last = (jsonObject(answer.text)?["last_command"] as? [String: Any]) ?? [:]
        check(after && last["command"] as? String == "printf 'after the clear\\n'" && last["output"] as? String == "after the clear"
              && last["exit_status"] as? Int == 0,
              "copy output: after ⌘K the next command is found, its line, output and exit status", answer.text)
    }

    /// A full-screen program on the alternate screen (less, vim, an agent): the items are off and say a program has the
    /// screen, not that the shell marks no commands; read_tab's last_command says the same.
    private static func fullScreenChecks(_ c: TerminalWindowController, tab: TerminalTab, edit: NSMenu?) async {
        let view = tab.view
        c.show(tab)
        view.feed(text: "\u{1b}[?1049h\u{1b}[2J\u{1b}[Hlike less\r\n")
        defer { view.feed(text: "\u{1b}[?1049l") }
        let menu = c.terminalMenu(for: tab, link: nil, row: view.getTerminal().buffer.totalLinesTrimmed + view.getTerminal().buffer.yDisp)
        let items = ["Copy Output", "Copy Command and Output", "Select Output"].map { title in menu.items.first { $0.title == title } }
        let why = menu.items.first { $0.title == CommandOutput.fullScreenLine }
        check(items.allSatisfy { $0?.isEnabled == false } && why != nil && why?.isEnabled == false
              && !menu.items.contains { $0.title == CommandOutput.noMarksLine },
              "copy output: under a full-screen program the items are off and the menu says a full-screen program is running",
              menu.items.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" }.joined(separator: ", "))
        edit?.update()
        let bar = ["Copy Output", "Copy Command and Output", "Select Output"].compactMap { title in edit?.items.first { $0.title == title } }
        check(bar.count == 3 && bar.allSatisfy { !c.validateMenuItem($0) }, "copy output R9: and Edit's are off")
        let agents = NSApp.mainMenu?.items.first { $0.title == "Agents" }?.submenu?.items.first { $0.title == "Send Command and Output to Agent" }
        check(agents.map { !c.validateMenuItem($0) } == true, "copy output R9: and Agents › Send Command and Output to Agent")
        let answer = await mcpCall("read_tab", ["tab_id": tab.id.uuidString, "last_command": true])
        let json = jsonObject(answer.text) ?? [:]
        check(json["last_command"] is NSNull && json["marks"] == nil && json["note"] as? String == CommandOutput.fullScreenNote,
              "copy output: read_tab's last_command says a full-screen program has the screen, not that there are no marks", answer.text)
    }

    /// AE4 / R9: rows with no prompt marks and no command seen (as in a shell without Next Term's integration): the items
    /// are off, the right-click menu says why, and read_tab's last_command says so instead of guessing. Last, as it leaves
    /// the tab's rows as no shell drew them.
    private static func noMarksChecks(_ c: TerminalWindowController, tab: TerminalTab) async {
        let view = tab.view
        c.show(tab)
        tab.commandRuns = []
        // Wiped, then text in output cells (OSC 133 D), as a shell that marks nothing prints it.
        view.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J\u{1b}]133;D\u{07}$ ls\r\na b c\r\n$ ")
        tab.recentCommandsCache = nil
        let menu = c.terminalMenu(for: tab, link: nil, row: view.getTerminal().buffer.totalLinesTrimmed + view.getTerminal().buffer.yDisp + 1)
        let items = ["Copy Output", "Copy Command and Output", "Select Output"].map { title in menu.items.first { $0.title == title } }
        let why = menu.items.first { $0.title == CommandOutput.noMarksLine }
        check(items.allSatisfy { $0?.isEnabled == false } && why != nil && why?.isEnabled == false,
              "copy output AE4: with no marks the items are off and the menu says the shell marks no commands here",
              menu.items.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" }.joined(separator: ", "))
        let answer = await mcpCall("read_tab", ["tab_id": tab.id.uuidString, "last_command": true])
        let json = jsonObject(answer.text) ?? [:]
        check(json["last_command"] is NSNull && json["marks"] as? Bool == false && (json["note"] as? String)?.hasPrefix(CommandOutput.noMarksLine) == true,
              "copy output R9: read_tab's last_command says there are no marks instead of guessing", answer.text)
    }

    /// AE3 / R7: Send Command and Output to Agent types the quoted line and output into the agent's prompt, Return not
    /// pressed, the agent's tab taking the keyboard, as Send Selection to Agent does.
    private static func sendCommandChecks(_ c: TerminalWindowController, tab: TerminalTab, proj: URL) async {
        let fakeBin = proj.appendingPathComponent(".copy-output-bin")
        try? FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: fakeBin.appendingPathComponent("claude"), withDestinationURL: URL(fileURLWithPath: "/bin/cat"))
        defer { try? FileManager.default.removeItem(at: fakeBin) }
        let agent = c.addTab(directory: proj.path)
        guard await wait(20, { agent.status.integrated }) else { return check(false, "copy output AE3: the agent's tab starts") }
        agent.view.send(txt: "\u{15}PATH=\(fakeBin.path):$PATH claude >/dev/null\r")
        guard await wait(5, { agent.status.running && agent.status.kind == .agent }) else { return check(false, "copy output AE3: a stand-in agent runs") }
        agent.view.feed(text: "\u{1b}[?2004h") // it takes pastes, as agents do
        c.show(tab)
        c.window?.makeFirstResponder(tab.view)
        let failing = "printf 'FAIL test_login\\nexpected 200\\n'; false"
        let before = tab.commandRuns.last.map(runID)
        tab.view.send(txt: failing + "\r")
        _ = await wait(10) { tab.commandRuns.last.map(runID) != before && tab.commandRuns.last?.exit != nil }
        await pause(0.4)
        let menu = c.terminalMenu(for: tab, link: nil)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        check(titles.last == "Send Command and Output to Agent", "copy output R7: the right-click menu has Send Command and Output to Agent",
              titles.joined(separator: ", "))
        let agentsItem = NSApp.mainMenu?.items.first { $0.title == "Agents" }?.submenu?.items.first { $0.title == "Send Command and Output to Agent" }
        check(agentsItem.map { c.validateMenuItem($0) } == true, "copy output R7: Agents › Send Command and Output to Agent is on")
        _ = perform("Send Command and Output to Agent", in: menu)
        func quoted() -> Bool {
            let rows = agent.screenTail(12)
            guard let line = rows.firstIndex(where: { $0.hasSuffix(failing) }) else { return false }
            return rows.dropFirst(line).contains("FAIL test_login") && rows.dropFirst(line).contains("expected 200")
                && rows[..<line].joined().contains("```")
        }
        check(await wait(4) { quoted() }, "copy output AE3: the command and its output reach the agent's prompt as a quote",
              agent.screenTail(8).joined(separator: " | "))
        check(c.activeTab === agent && c.window?.firstResponder === agent.view && agent.status.running,
              "copy output AE3: the agent's tab takes the keyboard, Return not pressed")
        // In the agent's own tab, with no other agent to send to, the item is not offered: it would get its own screen back.
        let own = c.terminalMenu(for: agent, link: nil)
        check(!own.items.contains { $0.title == "Send Command and Output to Agent" },
              "copy output R7: an agent's own tab doesn't offer to send its command and output to itself",
              own.items.map(\.title).joined(separator: ", "))
        agent.view.feed(text: "\u{1b}[?2004l")
        agent.view.send(txt: "\u{03}")
        agent.view.send(txt: "\u{03}")
        _ = await wait(3) { !agent.status.running }
        c.remove(agent)
        c.show(tab)
    }

    /// A run told apart from the others: its prompt's row and line. (Their count can fall: a clear's runs go.)
    private static func runID(_ run: CommandRun) -> String { "\(run.row) \(ObjectIdentifier(run.line).hashValue)" }

    private static func perform(_ title: String, in menu: NSMenu) -> Bool {
        guard let index = menu.items.firstIndex(where: { $0.title == title }), menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    /// A menu-bar item chosen as a hand does: validated, then sent along the responder chain.
    private static func performBar(_ title: String, in menu: NSMenu?) -> Bool {
        guard let menu, let index = menu.items.firstIndex(where: { $0.title == title }) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    private static func mcpCall(_ name: String, _ arguments: [String: Any]) async -> MCPServer.CallResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<MCPServer.CallResult, Never>) in
            MCPControl.call(name, arguments, caller: nil) { (result: MCPServer.CallResult) in continuation.resume(returning: result) }
        }
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}
#endif
