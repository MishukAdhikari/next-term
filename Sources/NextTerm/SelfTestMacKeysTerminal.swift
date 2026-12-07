import AppKit
import Carbon.HIToolbox
import NextTermCore
import NextTermScreen
import SwiftTerm

#if DEBUG
/// Plan mac-keyboard-conformance, the real keys (NSApp.sendEvent from the keyboard's own events) with each surface in
/// front, Keyboard navigation off:
///
/// macKeys5, a terminal: the shell's prompt marks, ⌘↑/⌘↓ between prompts, ⇧⌘↑ selecting a command, ⌘Home/⌘End (R18);
/// Secure Keyboard Entry on by itself at `read -s` (R19); Services take a selection (R20); ⌥-click moves the cursor
/// along the line being typed (R21); ⌥⌘O leaves Option as Meta alone (R22).
///
/// macKeys6, what is in front: a notice's Undo on ⌘Z, named in Edit › Undo (R14); ⌘Z in a terminal never reaches an
/// older step and only presses the notice's Undo (R15); ⌘T, ⌘D and ⇧⌘] in Go to File touch nothing behind it, and ⇧⌘W
/// there leaves the project window open (R16, Outstanding Question 5); ⌃Tab cycles the area with the keyboard (R17).
extension SelfTest {
    static func macKeys5Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await bringToFront(window) else { return note("mac keys 5: skipped, the window is not in front") }
        let tab = c.addTab(directory: proj.path)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "mac keys R18: a tab's shell starts") }
        window.makeFirstResponder(tab.view)
        await macKeysPromptChecks(tab, window: window)
        await macKeysOptionClickChecks(tab, window: window)
        await macKeysSecureChecks(tab, window: window)
        macKeysServicesChecks(tab)
        await macKeysOptionCommandOChecks(c, tab: tab, window: window)
        await macKeysAgentNewlineChecks(c, window: window, proj: proj)
        c.requestClose(tab)
        await endSheets(over: window, with: .alertFirstButtonReturn)
    }

    static func macKeys6Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await bringToFront(window) else { return note("mac keys 6: skipped, the window is not in front") }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        let tab = c.addTab(directory: proj.path)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "mac keys R15: a tab's shell starts") }
        await macKeysUndoChecks(c, tab: tab, window: window)
        await macKeysPanelKeyChecks(c, tab: tab, window: window)
        await macKeysControlTabChecks(c, tab: tab, window: window, proj: proj)
        c.requestClose(tab)
        await endSheets(over: window, with: .alertFirstButtonReturn)
    }

    // MARK: R18

    /// The scroll-invariant row the view's top shows.
    private static func topRow(_ view: NextTermView) -> Int {
        let buffer = view.getTerminal().buffer
        return buffer.totalLinesTrimmed + buffer.yDisp
    }

    private static func macKeysPromptChecks(_ tab: TerminalTab, window: NSWindow) async {
        let view = tab.view
        for n in 1...3 {
            let before = view.promptRows().count
            view.send(txt: "seq 1 \(50 + n)\r")
            _ = await wait(10) { view.promptRows().count > before && tab.screenTail(3).contains { $0.contains("\(50 + n)") } }
        }
        await pause(0.4)
        let prompts = view.promptRows()
        check(prompts.count >= 4, "mac keys R18: the shell marks each prompt (OSC 133 A)", "\(prompts.count) prompts: \(prompts)")
        guard prompts.count >= 4 else { return }
        window.makeFirstResponder(view)
        pressKey(window, code: 126, [.command]) // ⌘↑
        let first = await wait(2) { topRow(view) == prompts[prompts.count - 2] }
        check(first, "mac keys R18: ⌘↑ brings the previous prompt to the top", "top \(topRow(view)), prompts \(prompts.suffix(3))")
        pressKey(window, code: 126, [.command])
        let second = await wait(2) { topRow(view) == prompts[prompts.count - 3] }
        check(second, "mac keys R18: ⌘↑ again, the one before it", "top \(topRow(view))")
        pressKey(window, code: 125, [.command]) // ⌘↓
        let down = await wait(2) { topRow(view) == prompts[prompts.count - 2] }
        check(down, "mac keys R18: ⌘↓ the next one", "top \(topRow(view))")
        pressKey(window, code: 115, [.command]) // ⌘Home
        let top = await wait(2) { view.getTerminal().buffer.yDisp == 0 }
        pressKey(window, code: 119, [.command]) // ⌘End
        let bottom = await wait(2) { view.scrollPosition >= 1 }
        check(top && bottom, "mac keys R18: ⌘Home scrolls to the top, ⌘End to the bottom", "top \(top), bottom \(bottom)")
        pressKey(window, code: 116, [.command]) // ⌘Page Up
        let paged = await wait(2) { view.scrollPosition < 1 }
        pressKey(window, code: 119, [.command])
        check(paged && window.firstResponder === view, "mac keys R18: ⌘Page Up scrolls a page, the keyboard stays in the terminal")
        // From the bottom, ⇧⌘↑ selects the last command: its prompt, its line and its output.
        _ = await wait(2) { view.scrollPosition >= 1 }
        view.selectNone()
        pressKey(window, code: 126, [.command, .shift])
        let selected = view.getSelection() ?? ""
        check(selected.contains("seq 1 53") && selected.contains("\n53"), "mac keys R18: ⇧⌘↑ selects the last command and its output",
              String(selected.prefix(60)).replacingOccurrences(of: "\n", with: "⏎"))
        pressKey(window, code: 126, [.command, .shift])
        let grown = view.getSelection() ?? ""
        check(grown.contains("seq 1 52") && grown.contains("seq 1 53"), "mac keys R18: ⇧⌘↑ again takes the one before in too")
        view.selectNone()
        pressKey(window, code: 119, [.command])
        _ = await wait(2) { view.scrollPosition >= 1 }

        // Edit › Navigate has them, as Terminal.app does: keys shown only while the menu bar is open, on with a terminal's
        // keyboard, and choosing one jumps.
        let navigate = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu?.items.first { $0.title == "Navigate" }?.submenu
        let jump = navigate?.items.first { $0.title == "Jump to Previous Prompt" }
        let closedKey = jump?.keyEquivalent ?? "missing"
        KeyboardShortcuts.shared.menuBarOpened()
        let openKey = jump.flatMap(KeyboardShortcuts.chord(of:))?.display ?? "none"
        navigate?.update()
        let enabled = jump?.isEnabled == true
        KeyboardShortcuts.shared.menuBarClosed()
        check(closedKey == "" && openKey == "⌘↑" && jump?.keyEquivalent == "" && enabled,
              "mac keys R18: Edit › Navigate › Jump to Previous Prompt shows ⌘↑ while the menus are open, on in a terminal",
              "closed \(closedKey), open \(openKey), enabled \(enabled)")
        if let jump, let menu = jump.menu, let index = menu.items.firstIndex(of: jump) { menu.performActionForItem(at: index) }
        check(await wait(2) { topRow(view) == prompts[prompts.count - 2] }, "mac keys R18: choosing it jumps to the previous prompt",
              "top \(topRow(view))")
        pressKey(window, code: 119, [.command])
    }

    // MARK: R21

    private static func macKeysOptionClickChecks(_ tab: TerminalTab, window: NSWindow) async {
        let view = tab.view
        view.send(txt: "echo abcdefgh")
        guard await wait(5, { tab.screenTail(3).contains { $0.contains("echo abcdefgh") } }) else {
            return check(false, "mac keys R21: the line is typed")
        }
        await pause(0.3)
        let terminal = view.getTerminal()
        let cursor = terminal.getCursorLocation()
        guard let line = terminal.getLine(row: cursor.y)?.screenText(in: terminal), let range = line.range(of: "echo abcdefgh") else {
            return check(false, "mac keys R21: the line is on screen")
        }
        let column = line.distance(from: line.startIndex, to: range.lowerBound) + 5 // the "a"
        let cell = view.cellSize
        let point = view.convert(NSPoint(x: (CGFloat(column) + 0.5) * cell.width, y: view.frame.height - (CGFloat(cursor.y) + 0.5) * cell.height), to: nil)
        func click(_ flags: NSEvent.ModifierFlags) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                window.sendEvent(event)
            }
        }
        click([]) // a plain click: the cursor stays at the end
        await pause(NSEvent.doubleClickInterval + 0.3)
        let plain = terminal.getCursorLocation().x
        click([.option])
        let moved = await wait(NSEvent.doubleClickInterval + 2) { terminal.getCursorLocation().x == column }
        let absolute = terminal.buffer.yDisp + cursor.y
        check(plain == cursor.x && moved, "mac keys R21: ⌥-click on the line being typed moves the cursor there, a plain click doesn't",
              "end \(cursor.x), after plain \(plain), after ⌥ \(terminal.getCursorLocation().x), wanted \(column); mode \(terminal.semanticPromptClickMode), "
              + "origin \(String(describing: terminal.activeSemanticPromptOrigin)), cell \(String(describing: terminal.semanticContent(at: Position(col: column, row: absolute)))), "
              + "row kind \(String(describing: terminal.semanticRowKind(at: absolute)))")
        view.send(txt: "\u{3}") // ⌃C: the line goes
        _ = await wait(3) { !(tab.screenTail(1).first ?? "").contains("echo abcdefgh") }
    }

    // MARK: R19

    private static func macKeysSecureChecks(_ tab: TerminalTab, window: NSWindow) async {
        let view = tab.view
        let saved = Preferences.secureKeyboardEntry
        Preferences.secureKeyboardEntry = false
        defer { Preferences.secureKeyboardEntry = saved; SecureKeyboard.update() }
        // Secure input is on only while Next Term is the app in front: without that, these checks would prove nothing.
        NSApp.activate(ignoringOtherApps: true)
        _ = await bringToFront(window)
        let active = await wait(3) { NSApp.isActive }
        window.makeFirstResponder(view)
        view.send(txt: "read -s nt_secret; echo read-done\r")
        let asked = await wait(5) { SecureKeyboard.asksForPassword(view) }
        SecureKeyboard.update()
        let on = SecureKeyboard.isOn && SecureKeyboard.isAutomatic && IsSecureEventInputEnabled()
        if active && NSApp.isActive {
            check(asked && on, "mac keys R19: at `read -s`, Secure Keyboard Entry is on by itself",
                  "asks \(asked), on \(SecureKeyboard.isOn)")
        } else {
            check(asked && !SecureKeyboard.isOn, "mac keys R19: at `read -s` with Next Term behind another app, secure input stays off")
            note("mac keys R19: SKIPPED the automatic-on check: Next Term could not become the active app (the user is typing elsewhere?); re-run")
        }
        view.send(txt: "x\r")
        let ended = await wait(5) { !SecureKeyboard.asksForPassword(view) && tab.screenTail(4).contains { $0.contains("read-done") } }
        SecureKeyboard.update()
        check(ended && !SecureKeyboard.isOn, "mac keys R19: once the password is in, it goes off again", "on \(SecureKeyboard.isOn)")
        await macKeysRelayedPromptChecks(tab, active: active && NSApp.isActive)
        // The toggle: on while Next Term is in front, the menu checked.
        Preferences.secureKeyboardEntry = true
        SecureKeyboard.update()
        let item = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.action == #selector(AppDelegate.toggleSecureKeyboardEntry(_:)) }
        _ = item.map { AppDelegate.shared.validateMenuItem($0) }
        if NSApp.isActive {
            check(SecureKeyboard.isOn && item?.state == .on, "mac keys R19: Next Term › Secure Keyboard Entry turns it on, checked in the menu",
                  "on \(SecureKeyboard.isOn), item \(item?.title ?? "missing")")
        } else {
            check(item?.state == .on, "mac keys R19: Next Term › Secure Keyboard Entry is checked in the menu")
            note("mac keys R19: SKIPPED the toggle's secure-input check: Next Term is not the active app; re-run")
        }
    }

    /// A prompt from the far side of ssh, tmux or herdr: the pty here is raw, so only the screen says. A stand-in for ssh
    /// (`bash`, named as the relay) puts the tty raw and shows sudo's prompt, as ssh does with the far side's; ordinary
    /// output with the word in it first, which must not count.
    private static func macKeysRelayedPromptChecks(_ tab: TerminalTab, active: Bool) async {
        let view = tab.view
        SecureKeyboard.relayStandIn = "bash"
        defer { SecureKeyboard.relayStandIn = nil }
        let script = "stty raw -echo; printf 'the password: line is only output\\r\\n'; sleep 1; printf '[sudo] password for ann: '; "
            + "dd bs=1 count=1 >/dev/null 2>&1; printf '\\r\\nrelay-done\\r\\n'; stty sane"
        view.send(txt: "/bin/bash -c \(ShellQuote.quote(script))\r")
        let outputOnly = await wait(3) { tab.screenTail(3).contains { $0.contains("is only output") } }
        let quietFirst = outputOnly && !SecureKeyboard.asksForPassword(view)
        let asked = await wait(5) { SecureKeyboard.asksForPassword(view) }
        SecureKeyboard.update()
        check(quietFirst && asked, "mac keys R19: a password prompt on the screen behind ssh counts (output that only mentions one does not)",
              "output \(outputOnly), quiet \(quietFirst), asks \(asked), screen \(SecureKeyboard.showsPasswordPrompt(view)), front "
                + "\(ProcessInspector.processName(tcgetpgrp(view.process.childfd)) ?? "none"), line \(tab.screenTail(1).first ?? "")")
        if active, NSApp.isActive {
            check(SecureKeyboard.isOn && SecureKeyboard.isAutomatic, "mac keys R19: at a prompt from the far side of ssh, Secure Keyboard Entry is on by itself",
                  "on \(SecureKeyboard.isOn)")
        }
        view.send(txt: "\r")
        let ended = await wait(5) { !SecureKeyboard.asksForPassword(view) && tab.screenTail(4).contains { $0.contains("relay-done") } }
        SecureKeyboard.update()
        check(ended && !SecureKeyboard.isOn, "mac keys R19: once the relayed password line is submitted, it goes off again",
              "ended \(ended), on \(SecureKeyboard.isOn)")
    }

    /// ⇧↩ and ⌥↩ in a terminal tab where an agent runs (a stand-in `claude` that keeps the bytes it reads, raw): Esc
    /// Return each, its prompt's new line; ↩ alone still a Return.
    private static func macKeysAgentNewlineChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-mackeys-newline-\(getpid())"
        let bin = base + "/bin", out = base + "/read.bin"
        try? fm.removeItem(atPath: base)
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try? "#!/bin/sh\nstty raw -echo\nprintf 'stand-in agent ready\\r\\n'\nexec cat > \(ShellQuote.quote(out))\n"
            .write(toFile: bin + "/claude", atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/claude")
        let savedChat = LiveChatView.isOn
        LiveChatView.isOn = false
        let tab = c.addTab(directory: proj.path)
        defer {
            let group = tcgetpgrp(tab.view.process.childfd)
            if group > 0, group != tab.view.process.shellPid { kill(-group, SIGTERM) }
            LiveChatView.isOn = savedChat
            c.requestClose(tab)
            try? fm.removeItem(atPath: base)
        }
        guard await wait(20, { tab.status.integrated }) else { return check(false, "mac keys ⇧↩: a tab's shell starts") }
        tab.view.send(txt: ShellQuote.quote(bin + "/claude") + "\r")
        guard await wait(10, { tab.status.running && tab.status.kind == .agent && tab.screenTail(3).contains { $0.contains("stand-in agent ready") } }) else {
            return check(false, "mac keys ⇧↩: the stand-in agent runs in the tab", "kind \(tab.status.kind), running \(tab.status.running)")
        }
        guard await bringToFront(window) else { return note("mac keys ⇧↩: skipped, \(notFrontmost(window))") }
        c.show(tab)
        window.makeFirstResponder(tab.view)
        pressKey(window, code: 36, .shift) // ⇧↩
        pressKey(window, code: 36, .option) // ⌥↩
        pressKey(window, code: 36, []) // ↩
        let expected: [UInt8] = [0x1B, 0x0D, 0x1B, 0x0D, 0x0D]
        let read = await wait(3) { (fm.contents(atPath: out).map { [UInt8]($0) } ?? []) == expected }
        let got: [UInt8] = fm.contents(atPath: out).map { [UInt8]($0) } ?? []
        check(read, "mac keys ⇧↩: ⇧↩ and ⌥↩ reach an agent in a terminal tab as Esc Return (its new line), ↩ as Return",
              got.map { String(format: "%02x", $0) }.joined(separator: " "))
    }

    // MARK: R20

    private static func macKeysServicesChecks(_ tab: TerminalTab) {
        let view = tab.view
        view.feed(text: "\r\nservices marker text\r\n")
        let terminal = view.getTerminal()
        let rows = terminal.rows
        var found: Int?
        for y in 0..<rows where terminal.getLine(row: y)?.screenText(in: terminal).contains("services marker text") == true { found = y }
        guard let y = found else { return check(false, "mac keys R20: the marker is on screen") }
        let row = terminal.buffer.yDisp + y
        view.selection.setSelection(start: Position(col: 0, row: row), end: Position(col: 20, row: row))
        let requestor = view.validRequestor(forSendType: .string, returnType: nil)
        let board = NSPasteboard(name: NSPasteboard.Name("nt-selftest-services-\(getpid())"))
        let wrote = (requestor as? NSServicesMenuRequestor)?.writeSelection?(to: board, types: [.string]) == true
        let text = board.string(forType: .string) ?? ""
        board.releaseGlobally()
        view.selectNone()
        let none = view.validRequestor(forSendType: .string, returnType: nil) as AnyObject? === view
        check(requestor as AnyObject? === view && wrote && text.contains("services marker text") && !none,
              "mac keys R20: Services take a terminal's selection as text, and only with one", text)
    }

    // MARK: R22

    private static func macKeysOptionCommandOChecks(_ c: TerminalWindowController, tab: TerminalTab, window: NSWindow) async {
        let meta = tab.view.optionAsMetaKey
        window.makeFirstResponder(tab.view)
        // With no menu item on ⌥⌘O, so the key reaches the terminal itself (where SwiftTerm would flip Option as Meta):
        // Resume Agent Session…'s key comes off for the press, and goes back after.
        let menuItems: [NSMenuItem] = NSApp.mainMenu.map { menu in
            func all(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
            return all(menu).filter { $0.keyEquivalent.lowercased() == "o" && $0.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift]) == [.command, .option] }
        } ?? []
        let savedKeys: [(NSMenuItem, String)] = menuItems.map { ($0, $0.keyEquivalent) }
        for item in menuItems { item.keyEquivalent = "" }
        pressKey(window, code: 31, [.command, .option]) // ⌥⌘O
        await pause(0.4)
        for (item, key) in savedKeys { item.keyEquivalent = key }
        let kept = tab.view.optionAsMetaKey == meta && meta == Preferences.optionAsMeta
        // Resume Agent Session… may have opened (sessions to resume on this Mac): put it away.
        if let key = NSApp.keyWindow, key !== window { key.performClose(nil); escapeKey(key) }
        _ = await bringToFront(window)
        check(kept, "mac keys R22: ⌥⌘O in a terminal never flips Option as Meta behind the menu",
              "view \(tab.view.optionAsMetaKey), setting \(Preferences.optionAsMeta)")
    }

    private static func escapeKey(_ window: NSWindow) { pressKey(window, code: 53, []) }

    // MARK: R14, R15

    private static func macKeysUndoChecks(_ c: TerminalWindowController, tab: TerminalTab, window: NSWindow) async {
        guard let undo = window.undoManager else { return check(false, "mac keys R15: the window has an undo manager") }
        final class Flags { var older = 0, toast = 0 }
        let flags = Flags()
        // An older step, as the sidebar's Move to Trash leaves.
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: flags) { $0.older += 1 }
        undo.setActionName("Self-Test Step")
        undo.endUndoGrouping()
        window.makeFirstResponder(tab.view)
        pressKey(window, code: 6, [.command]) // ⌘Z
        await pause(0.3)
        check(flags.older == 0 && undo.canUndo, "mac keys R15: ⌘Z in a terminal never undoes an older step of the window")

        GitToast.showUndo("Self-test notice", in: window, named: "Self-Test Notice") { flags.toast += 1 }
        let editUndo = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.action == Selector(("undo:")) }
        editUndo?.menu?.update()
        let titleInTerminal = editUndo?.title ?? ""
        pressKey(window, code: 6, [.command])
        _ = await wait(2) { flags.toast == 1 }
        check(flags.toast == 1 && flags.older == 0 && !GitToast.isShowing && titleInTerminal == "Undo Self-Test Notice",
              "mac keys R15: ⌘Z in a terminal presses the notice's Undo, named in Edit › Undo",
              "notice \(flags.toast), older \(flags.older), title \(titleInTerminal)")

        // Outside a terminal, the notice's Undo is the window's ⌘Z step, once between the two.
        GitToast.showUndo("Self-test notice", in: window, named: "Self-Test Notice Two") { flags.toast += 1 }
        window.makeFirstResponder(nil)
        editUndo?.menu?.update()
        let title = editUndo?.title ?? ""
        pressKey(window, code: 6, [.command])
        _ = await wait(2) { flags.toast == 2 }
        GitToast.pressButtonForTest() // gone already: nothing
        check(flags.toast == 2 && flags.older == 0 && title == "Undo Self-Test Notice Two" && !GitToast.isShowing,
              "mac keys R14: a notice's Undo is ⌘Z, named in Edit › Undo, and runs once", "title \(title), notice \(flags.toast)")
        GitToast.showUndo("Self-test notice", in: window, named: "Self-Test Notice Three") { flags.toast += 1 }
        GitToast.pressButtonForTest()
        window.makeFirstResponder(nil)
        editUndo?.menu?.update()
        let after = editUndo?.title ?? ""
        check(flags.toast == 3 && after == "Undo Self-Test Step", "mac keys R14: the notice's own Undo takes the step off ⌘Z", after)
        undo.removeAllActions(withTarget: flags)
        window.makeFirstResponder(tab.view)
    }

    // MARK: R16

    private static func macKeysPanelKeyChecks(_ c: TerminalWindowController, tab: TerminalTab, window: NSWindow) async {
        c.show(tab)
        window.makeFirstResponder(tab.view)
        let finder = c.fileFinder
        c.goToFile(nil)
        guard await wait(3, { finder.isVisible && finder.panelWindow.isKeyWindow }) else {
            return check(false, "mac keys R16: Go to File opens with the keyboard")
        }
        let tabs = c.tabs.count, active = c.activeIndex
        pressKey(finder.panelWindow, code: 17, [.command]) // ⌘T
        pressKey(finder.panelWindow, code: 2, [.command]) // ⌘D
        pressKey(finder.panelWindow, code: 30, [.command, .shift]) // ⇧⌘]
        pressKey(finder.panelWindow, code: 18, [.command]) // ⌘1
        await pause(0.5)
        check(c.tabs.count == tabs && c.activeIndex == active && finder.isVisible,
              "mac keys R16: ⌘T, ⌘D, ⇧⌘] and ⌘1 in Go to File touch nothing in the window behind",
              "tabs \(tabs) → \(c.tabs.count), active \(active) → \(c.activeIndex), palette \(finder.isVisible)")
        // Outstanding Question 5: ⇧⌘W in Go to File never closes the project window behind it.
        pressKey(finder.panelWindow, code: 13, [.command, .shift])
        await pause(0.5)
        check(window.isVisible && c.tabs.count == tabs, "mac keys R16: ⇧⌘W in Go to File leaves the project window open",
              "window \(window.isVisible), palette \(finder.isVisible)")
        note("mac keys R16: after ⇧⌘W, Go to File is \(finder.isVisible ? "still open (Close Window beeps on it here; #105 closes it)" : "closed")")
        if finder.isVisible { escapeKey(finder.panelWindow) }
        _ = await wait(3) { !finder.isVisible }
        _ = await bringToFront(window)
    }

    // MARK: R17

    private static func macKeysControlTabChecks(_ c: TerminalWindowController, tab: TerminalTab, window: NSWindow, proj: URL) async {
        let files = ["ctab-one.txt", "ctab-two.txt"].map { proj.appendingPathComponent($0) }
        for file in files { try? "control tab\n".write(to: file, atomically: true, encoding: .utf8) }
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        for file in files { c.openFile(file) }
        guard await wait(3, { c.editorArea.panes.count >= 2 && c.isEditorFocused }) else {
            return check(false, "mac keys R17: two files open in the editor, with the keyboard")
        }
        let file = c.editorArea.activeIndex, terminalTab = c.activeIndex
        pressKey(window, code: 48, [.control]) // ⌃Tab
        await pause(0.3)
        let fileMoved = c.editorArea.activeIndex == (file + 1) % c.editorArea.panes.count && c.activeIndex == terminalTab
        pressKey(window, code: 48, [.control, .shift])
        await pause(0.3)
        let fileBack = c.editorArea.activeIndex == file
        check(fileMoved && fileBack, "mac keys R17: in the editor ⌃Tab and ⌃⇧Tab cycle its files, the terminal's tab stays",
              "file \(file) → \(c.editorArea.activeIndex), terminal tab \(terminalTab) → \(c.activeIndex)")
        c.show(tab)
        window.makeFirstResponder(tab.view)
        let files0 = c.editorArea.activeIndex, before = c.activeIndex
        pressKey(window, code: 48, [.control])
        await pause(0.3)
        let moved = c.activeIndex == (before + 1) % max(1, c.groups.count) && c.editorArea.activeIndex == files0
        pressKey(window, code: 48, [.control, .shift])
        await pause(0.3)
        check(moved && c.activeIndex == before, "mac keys R17: in a terminal ⌃Tab and ⌃⇧Tab cycle the terminal's tabs",
              "tab \(before) → \(c.activeIndex)")
        for _ in files { c.editorArea.closeActive() }
        c.show(tab)
    }
}
#endif
