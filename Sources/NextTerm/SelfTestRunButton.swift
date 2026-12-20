import AppKit
import NextTermCore
import SwiftTerm

/// The Run button on a `! command` line an agent printed (RunLineButton), and the right-click menu's Run item.
extension SelfTest {
    static func runButtonChecks(_ c: TerminalWindowController) async {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-run-button-\(getpid())")
        let fakeBin = root.appendingPathComponent(".bin")
        try? FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: fakeBin.appendingPathComponent("claude"), withDestinationURL: URL(fileURLWithPath: "/bin/cat"))
        defer { try? FileManager.default.removeItem(at: root) }
        let ran = root.appendingPathComponent("ran.txt")
        let command = "echo nt-run-\(getpid()) > ran.txt"

        let agent = c.addTab(directory: root.path)
        guard await wait(20, { agent.status.integrated }) else { return check(false, "run button: the agent's tab starts") }
        agent.view.send(txt: "\u{15}PATH=\(fakeBin.path):$PATH claude >/dev/null\r")
        guard await wait(5, { agent.status.running && agent.status.kind == .agent }) else { return check(false, "run button: a stand-in agent runs") }
        c.show(agent)
        await pause(0.3)
        let view = agent.view
        view.feed(text: "\u{1b}[2J\u{1b}[H")
        view.feed(text: "Please run:\r\n\r\n  ! \(command)\r\n\r\n  It asks for your password.\r\n")
        await pause(0.3)

        let terminal = view.getTerminal()
        func point(onRowWith marker: String, col: Int = 4) -> NSPoint? {
            guard let row = (0..<terminal.rows).first(where: { terminal.getLine(row: $0)?.translateToString(trimRight: true).contains(marker) == true })
            else { return nil }
            let cell = view.cellSize
            return NSPoint(x: (CGFloat(col) + 0.5) * cell.width, y: view.frame.height - (CGFloat(row) + 0.5) * cell.height)
        }
        guard let button = view.runButton, let onCommand = point(onRowWith: "! echo"), let onProse = point(onRowWith: "It asks") else {
            return check(false, "run button: the button and the rows are there", "button \(view.runButton != nil)")
        }

        button.pointerMoved(to: onCommand)
        let textEnd = CGFloat(("  ! " + command).count) * view.cellSize.width
        check(!button.isHidden && button.command == command && button.frame.minX >= textEnd - 1
              && abs(button.frame.midY - onCommand.y) < view.cellSize.height,
              "run button: the pointer on a `! command` line shows Run at the end of that line",
              "hidden \(button.isHidden), command \(button.command ?? "none"), frame \(button.frame), text end \(textEnd)")
        await screenshot(c, suffix: "-run-button")
        button.pointerMoved(to: onProse)
        check(button.isHidden, "run button: another line shows no button")

        // The right-click menu on the line offers Run too.
        let row = view.invariantRow(at: onCommand)
        let menu = c.terminalMenu(for: agent, link: nil, row: row)
        check(menu.items.first?.title.hasPrefix("Run \u{201C}echo nt-run-") == true, "run button: the line's right-click menu starts with Run",
              menu.items.map(\.title).joined(separator: ", "))

        // A line that changed under the button runs nothing.
        button.pointerMoved(to: onCommand)
        let tabsBefore = c.tabs.count
        view.feed(text: "\u{1b}[2J\u{1b}[H")
        button.performClick(nil)
        await pause(1)
        check(c.tabs.count == tabsBefore && button.isHidden && !FileManager.default.fileExists(atPath: ran.path),
              "run button: a line that changed under the button runs nothing", "tabs \(tabsBefore) → \(c.tabs.count)")

        // A click runs it in a new pane below the agent's, with the keyboard, which closes by itself once it ends well.
        view.feed(text: "Please run:\r\n\r\n  ! \(command)\r\n")
        await pause(0.3)
        guard let again = point(onRowWith: "! echo") else { return check(false, "run button: the line is back") }
        button.pointerMoved(to: again)
        button.performClick(nil)
        let opened = await wait(10) { c.tabs.count == tabsBefore + 1 }
        let pane = c.tabs.first { $0 !== agent && c.group(of: $0) === c.group(of: agent) }
        check(opened && pane != nil, "run button: a click opens a pane below the agent's", "tabs \(tabsBefore) → \(c.tabs.count)")
        check(c.window?.firstResponder === pane?.view, "run button: the pane takes the keyboard, for a password")
        let wrote = await wait(10) { (try? String(contentsOf: ran, encoding: .utf8))?.contains("nt-run-\(getpid())") == true }
        check(wrote, "run button: the command runs in the pane")
        check(await wait(10) { c.tabs.count == tabsBefore }, "run button: the pane closes by itself once the command ends well")

        // A button left up when its pane goes out of sight comes down at its next look.
        button.pointerMoved(to: again)
        let shown = !button.isHidden
        let other = c.addTab(directory: root.path)
        c.show(other)
        let cameDown = await wait(3) { button.isHidden }
        check(shown && cameDown, "run button: it comes down once its pane is out of sight")
        c.remove(other)
        c.show(agent)

        // A tab with no agent running shows no button on the same line.
        let shell = c.addTab(directory: root.path)
        _ = await wait(20) { shell.status.integrated }
        c.show(shell)
        await pause(0.3)
        shell.view.feed(text: "\u{1b}[2J\u{1b}[H  ! \(command)\r\n")
        await pause(0.2)
        if let shellButton = shell.view.runButton {
            shellButton.pointerMoved(to: NSPoint(x: onCommand.x, y: shell.view.frame.height - 0.5 * shell.view.cellSize.height))
            check(shellButton.isHidden, "run button: a shell with no agent shows no button")
        } else {
            check(false, "run button: the shell's view has its button")
        }
        c.remove(shell)
        agent.view.send(txt: "\u{04}")
        c.remove(agent)
    }
}
