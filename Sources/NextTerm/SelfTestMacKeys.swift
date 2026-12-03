import AppKit
import NextTermCore

#if DEBUG
/// The Mac's standard keys pressed for real (NSApp.sendEvent, as the keyboard's arrive) with each surface in front, with
/// Keyboard navigation (Full Keyboard Access) off: plan mac-keyboard-conformance R1-R5, R9, R10 and R13.
///
/// macKeys1, Escape: a confirm whose Cancel holds Return, a question whose safe answer is Not Now and a titled panel whose
/// Cancel has no key all answer Escape safely (R1); Go to File, Go to Anything and Find in Files close on it and the
/// project window gets its keyboard back where it was, and the editor's find bar closes to the editor (R2); a proposed
/// edit's diff rejects (R3); the update download's window cancels (R4); a terminal's program gets the Escape (R5).
///
/// macKeys2, reaching things: ⌘F to Settings' and Welcome's searches (R9), Settings' ⌘[ ⌘], ↓ from its search, Return
/// and ⌘⌫ on a row (R10), and Go to File's list keys (R13).
extension SelfTest {
    static func macKeys1Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await macKeysFront(window) else { return }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        await macKeysConfirmChecks(window)
        await macKeysPaletteChecks(c, window: window, proj: proj)
        await macKeysDiffChecks(c, window: window, proj: proj)
        await macKeysDownloadChecks(window)
        await macKeysTerminalChecks(c, window: window, proj: proj)
    }

    static func macKeys2Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await macKeysFront(window) else { return }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        await macKeysListChecks(c, window: window, proj: proj)
        await macKeysSettingsChecks()
        await macKeysWelcomeChecks(window)
    }

    private static func macKeysFront(_ window: NSWindow) async -> Bool {
        note("mac keys: Keyboard navigation is \(NSApp.isFullKeyboardAccessEnabled ? "on" : "off") on this Mac; checked as with it off")
        guard await bringToFront(window) else {
            note("mac keys: skipped, \(notFrontmost(window))")
            return false
        }
        return true
    }

    /// Escape: 53. The key goes through the app as the keyboard's does.
    private static func escape(_ window: NSWindow) { pressKey(window, code: 53, []) }

    // MARK: R1

    private static func macKeysConfirmChecks(_ window: NSWindow) async {
        func ask(_ titles: [String], destructive: Int?, returnCancels: Bool) async -> NSApplication.ModalResponse? {
            let alert = NSAlert()
            alert.messageText = "The self-test asks"
            for title in titles { alert.addButton(withTitle: title) }
            if let destructive { alert.buttons[destructive].hasDestructiveAction = true }
            if returnCancels { alert.returnCancels() }
            final class Answer { var response: NSApplication.ModalResponse? }
            let answer = Answer()
            alert.beginSheetModal(for: window) { answer.response = $0 }
            guard await wait(3, { window.attachedSheet?.isKeyWindow == true }), let sheet = window.attachedSheet else { return nil }
            escape(sheet)
            _ = await wait(3) { answer.response != nil }
            if answer.response == nil { await endSheets(over: window, with: .abort) }
            return answer.response
        }
        let removed = await ask(["Remove", "Cancel"], destructive: 0, returnCancels: true)
        check(removed == .alertSecondButtonReturn, "mac keys R1: Escape cancels a confirm whose Cancel holds Return",
              "\(removed.map { "\($0.rawValue)" } ?? "no answer")")
        let later = await ask(["Continue", "Not Now"], destructive: nil, returnCancels: false)
        check(later == .alertSecondButtonReturn, "mac keys R1: Escape answers Not Now where there is no Cancel",
              "\(later.map { "\($0.rawValue)" } ?? "no answer")")

        // A titled panel of the app's whose Cancel holds no key (as Remote access pairing's): Escape presses it.
        final class Target: NSObject {
            var cancelled = 0
            var allowed = 0
            @objc func cancel() { cancelled += 1 }
            @objc func allow() { allowed += 1 }
        }
        let target = Target()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let cancel = NSButton(title: "Cancel", target: target, action: #selector(Target.cancel))
        let allow = NSButton(title: "Allow", target: target, action: #selector(Target.allow))
        for button in [cancel, allow] { button.keyEquivalent = "" }
        let row = NSStackView(views: [cancel, allow])
        row.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        panel.contentView = row
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        if await wait(3, { panel.isKeyWindow }) {
            escape(panel)
            check(target.cancelled == 1 && target.allowed == 0, "mac keys R1: Escape presses a titled panel's Cancel that holds no key",
                  "cancelled \(target.cancelled), allowed \(target.allowed)")
        } else {
            check(false, "mac keys R1: the test panel takes the keyboard")
        }
        panel.close()
        _ = await bringToFront(window)
    }

    // MARK: R2

    private static func macKeysPaletteChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let tab = c.activeTab ?? c.addTab(directory: proj.path)
        c.show(tab)
        window.makeFirstResponder(tab.view)
        let before = window.firstResponder
        func back() -> Bool { window.isKeyWindow && window.firstResponder === before }

        let finder = c.fileFinder
        c.goToFile(nil)
        if await wait(3, { finder.isVisible && finder.panelWindow.isKeyWindow }) {
            escape(finder.panelWindow)
            let closed = await wait(3) { !finder.isVisible }
            let returned = await wait(2, back)
            check(closed && returned, "mac keys R2: Escape closes Go to File, the keyboard back in the terminal",
                  "visible \(finder.isVisible), responder \(String(describing: window.firstResponder))")
        } else {
            check(false, "mac keys R2: Go to File opens with the keyboard")
            finder.close()
        }

        GoToAnythingPanel.toggle(from: c)
        if await wait(3, { GoToAnythingPanel.open?.isKeyWindow == true }), let palette = GoToAnythingPanel.open {
            escape(palette)
            let closed = await wait(3) { GoToAnythingPanel.open == nil }
            let returned = await wait(2, back)
            check(closed && returned,
                  "mac keys R2: Escape closes Go to Anything, the keyboard back in the terminal", "responder \(String(describing: window.firstResponder))")
        } else {
            check(false, "mac keys R2: Go to Anything opens with the keyboard")
            GoToAnythingPanel.open?.close()
        }

        // Outstanding question 4: does Escape close Find in Files? (NSPanel's own cancelOperation:, from its query.)
        c.finder.show(root: proj.path, replacing: false, initialText: "macKeys", over: window)
        if let panel = c.finder.window, await wait(3, { panel.isKeyWindow }) {
            escape(panel)
            let closed = await wait(3) { !panel.isVisible }
            let key = await wait(2) { window.isKeyWindow }
            check(closed && key, "mac keys R2 (question 4): Escape closes Find in Files, the project window key again",
                  "visible \(panel.isVisible)")
            if !closed { panel.close() }
        } else {
            check(false, "mac keys R2: Find in Files opens with the keyboard")
            c.finder.window?.close()
        }

        // The editor's find bar: Escape in its field closes it and gives the editor the keyboard.
        let file = proj.appendingPathComponent("mac-keys.txt")
        try? "one\ntwo needle\nthree\n".write(to: file, atomically: true, encoding: .utf8)
        c.openFile(file)
        guard await wait(3, { c.editorArea.activeEditor?.document.path == canonicalPath(file.path) }),
              let view = c.editorArea.activeEditor?.textView else { return check(false, "mac keys R2: the file opens in the editor") }
        window.makeFirstResponder(view)
        pressKey(window, code: 3, .command) // ⌘F
        let scroll = view.enclosingScrollView
        guard await wait(3, { scroll?.isFindBarVisible == true }) else { return check(false, "mac keys R2: ⌘F opens the editor's find bar") }
        // Posted, so it comes through the run loop as the keyboard's does: AppKit's find bar closes on it, and the app
        // reads which key closed it (NSApp.currentEvent).
        if let key = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 53, keyDown: true),
           let event = NSEvent(cgEvent: key) {
            NSApp.postEvent(event, atStart: false)
        }
        check(await wait(3) { scroll?.isFindBarVisible == false } && window.firstResponder === view,
              "mac keys R2: Escape in the find bar closes it, the keyboard back in the editor",
              "bar \(scroll?.isFindBarVisible == true), responder \(String(describing: window.firstResponder))")

        // The same in a Markdown preview: its find bar closes to the preview's text, not the terminal.
        let notes = proj.appendingPathComponent("mac-keys.md")
        try? "# Mac keys\n\nA needle in the preview.\n".write(to: notes, atomically: true, encoding: .utf8)
        let choices = AppDelegate.shared?.markdownReadingChoices
        AppDelegate.shared?.markdownReadingChoices.set(true, for: canonicalPath(notes.path))
        c.openFile(notes)
        if await wait(3, { c.editorArea.activeEditor?.document.path == canonicalPath(notes.path) && c.editorArea.activeEditor?.reading != nil }),
           let reading = c.editorArea.activeEditor?.reading {
            let text = reading.textView
            window.makeFirstResponder(text)
            pressKey(window, code: 3, .command) // ⌘F
            let previewScroll = text.enclosingScrollView
            if await wait(3, { previewScroll?.isFindBarVisible == true }) {
                if let key = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 53, keyDown: true),
                   let event = NSEvent(cgEvent: key) {
                    NSApp.postEvent(event, atStart: false)
                }
                check(await wait(3) { previewScroll?.isFindBarVisible == false } && window.firstResponder === text,
                      "mac keys R2: Escape in a Markdown preview's find bar closes it, the keyboard back in the preview",
                      "bar \(previewScroll?.isFindBarVisible == true), responder \(String(describing: window.firstResponder))")
            } else {
                check(false, "mac keys R2: ⌘F opens the Markdown preview's find bar")
            }
        } else {
            check(false, "mac keys R2: the Markdown file opens in Preview")
        }
        if let choices { AppDelegate.shared?.markdownReadingChoices = choices }
        c.editorArea.closeAll()
    }

    // MARK: R3

    private static func macKeysDiffChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        final class Decision { var accepted: Bool? }
        let decision = Decision()
        let path = canonicalPath(proj.appendingPathComponent("mac-keys.txt").path)
        let pane = c.editorArea.openProposal(for: path, proposal: DiffPane.Proposal(original: "one\n", proposed: "one\nmore\n", author: "Self-test",
                                                                                  tag: "mac-keys", client: nil)) { accepted, _ in decision.accepted = accepted }
        guard await wait(3, { pane.window === window }) else { return check(false, "mac keys R3: the proposal opens") }
        let side = pane.oldSideView
        window.makeFirstResponder(side)
        // The find bar first: one layer a press.
        let finder = NSMenuItem()
        finder.tag = NSTextFinder.Action.showFindInterface.rawValue
        side.performTextFinderAction(finder)
        if await wait(2, { side.enclosingScrollView?.isFindBarVisible == true }) {
            window.makeFirstResponder(side)
            escape(window)
            check(await wait(2) { side.enclosingScrollView?.isFindBarVisible == false } && decision.accepted == nil,
                  "mac keys R3: Escape with the diff's find bar open closes the bar, the proposal still waiting")
        }
        window.makeFirstResponder(side)
        escape(window)
        check(await wait(3) { decision.accepted == false }, "mac keys R3: Escape in a proposed edit's diff rejects it, as Reject does",
              "decision \(decision.accepted.map { "\($0)" } ?? "none")")
        if decision.accepted == nil { pane.decide(false) }
        c.editorArea.closeAll()
    }

    // MARK: R4

    private static func macKeysDownloadChecks(_ window: NSWindow) async {
        final class Flag { var cancelled = false }
        let flag = Flag()
        let progress = UpdateProgressWindow(title: "Downloading Next Term (self-test)…")
        progress.onCancel = { flag.cancelled = true }
        progress.show()
        if await wait(3, { progress.window.isKeyWindow }) {
            escape(progress.window)
            check(await wait(2) { flag.cancelled }, "mac keys R4: Escape cancels the update download (its window's Cancel)")
            await screenshot(progress.window, suffix: "-mac-keys-download")
        } else {
            check(false, "mac keys R4: the download window takes the keyboard")
        }
        progress.close()
        _ = await bringToFront(window)
        await macKeysUpdaterCancelChecks(window)
    }

    /// The Updater's own download (its network stood in for, `Updater.downloadStandIn`): Escape in its progress window
    /// cancels the download under way, the window goes, nothing is staged and nothing is said.
    private static func macKeysUpdaterCancelChecks(_ window: NSWindow) async {
        let updater = Updater.shared
        guard !updater.installing else { return note("mac keys R4: skipped the Updater's own download, one is under way") }
        final class Seen { var started = false; var cancelled = false }
        let seen = Seen()
        updater.downloadStandIn = {
            seen.started = true
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                seen.cancelled = true
                throw error
            }
        }
        defer { updater.downloadStandIn = nil }
        let base = "https://github.com/\(Updater.repository)/releases/download/v99.9.0/"
        let release = ReleaseInfo(version: AppVersion("99.9.0")!, tag: "v99.9.0",
                                  pageURL: URL(string: "https://github.com/\(Updater.repository)/releases/tag/v99.9.0")!,
                                  dmgURL: URL(string: base + "NextTerm-99.9.0.dmg"), checksumURL: URL(string: base + "NextTerm-99.9.0.dmg.sha256"),
                                  notes: "")
        updater.download(release)
        guard await wait(3, { seen.started && updater.progressWindow?.window.isKeyWindow == true }),
              let progress = updater.progressWindow else {
            updater.progressWindow?.window.close()
            return check(false, "mac keys R4: the Updater's download window shows and takes the keyboard", "started \(seen.started)")
        }
        escape(progress.window)
        let stopped = await wait(3) { seen.cancelled && !updater.installing && updater.progressWindow == nil }
        check(stopped && NSApp.modalWindow == nil && updater.badge != .relaunch(release.version),
              "mac keys R4: Escape in the Updater's download window cancels the download itself: the window goes, nothing staged or said",
              "cancelled \(seen.cancelled), installing \(updater.installing), window \(updater.progressWindow != nil), modal \(NSApp.modalWindow != nil)")
        _ = await bringToFront(window)
    }

    // MARK: R5

    private static func macKeysTerminalChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let tab = c.addTab(directory: proj.path)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "mac keys R5: a tab's shell starts") }
        tab.view.send(txt: "cat -v\r")
        await pause(0.5)
        window.makeFirstResponder(tab.view)
        escape(window)
        pressKey(window, code: 36, [])
        let reached = await wait(3) { tab.screenTail(10).contains { $0.contains("^[") } }
        check(reached && window.firstResponder === tab.view, "mac keys R5: Escape in a terminal goes to its program (cat -v shows ^[), the keyboard stays",
              tab.screenTail(5).joined(separator: " | "))
        tab.view.send(txt: "\u{4}")
        c.requestClose(tab)
        await endSheets(over: window, with: .alertFirstButtonReturn)
    }

    // MARK: R13

    private static func macKeysListChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let folder = proj.appendingPathComponent("keylist")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<40 { try? "x\n".write(to: folder.appendingPathComponent(String(format: "keyfile%02d.txt", index)), atomically: true, encoding: .utf8) }
        let finder = c.fileFinder
        finder.show(root: proj.path, recent: [], query: "keyfile", over: window)
        guard await wait(10, { finder.shownPaths.count >= 40 && finder.panelWindow.isKeyWindow }) else {
            finder.close()
            return check(false, "mac keys R13: Go to File lists the 40 files", "\(finder.shownPaths.count)")
        }
        let panel = finder.panelWindow
        let count = finder.shownPaths.count
        pressKey(panel, code: 125, .command) // ⌘↓
        let last = finder.selectedIndex
        pressKey(panel, code: 126, .command) // ⌘↑
        let first = finder.selectedIndex
        pressKey(panel, code: 45, .control) // ⌃N
        let next = finder.selectedIndex
        pressKey(panel, code: 35, .control) // ⌃P
        let previous = finder.selectedIndex
        pressKey(panel, code: 121, []) // Page Down
        let paged = finder.selectedIndex
        check(last == count - 1 && first == 0 && next == 1 && previous == 0 && paged > 1 && paged < count - 1,
              "mac keys R13: Go to File's list answers ⌘↓ ⌘↑ (last, first), ⌃N ⌃P and Page Down from its search",
              "last \(last)/\(count - 1), first \(first), ⌃N \(next), ⌃P \(previous), page \(paged)")
        check(finder.query == "keyfile", "mac keys R13: the list keys leave the search's text as it was", finder.query)
        escape(panel)
        _ = await wait(2) { !finder.isVisible }
        if finder.isVisible { finder.close() }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: R9, R10

    private static func macKeysSettingsChecks() async {
        guard let app = AppDelegate.shared else { return }
        app.showSettings(tab: "general")
        guard let settings = app.openSettings, let window = settings.window, await bringToFront(window) else {
            return check(false, "mac keys R10: Settings opens with the keyboard")
        }
        pressKey(window, code: 30, .command) // ⌘]
        let after = settings.shownTab
        pressKey(window, code: 33, .command) // ⌘[
        let back = settings.shownTab
        check(after == "editor" && back == "general", "mac keys R10: ⌘] and ⌘[ go to the next and the previous Settings section",
              "\(after ?? "nil"), then \(back ?? "nil")")
        let held = window.firstResponder
        pressKey(window, code: 3, .command) // ⌘F where there is no search
        check(settings.sectionSearch == nil && window.firstResponder === held,
              "mac keys R9: ⌘F in a section without a search leaves the keyboard where it was", "\(String(describing: window.firstResponder))")

        settings.showTab("keys")
        window.makeFirstResponder(nil)
        pressKey(window, code: 3, .command) // ⌘F
        let search = settings.sectionSearch
        let inSearch = search?.currentEditor() != nil && window.firstResponder === search?.currentEditor()
        check(inSearch, "mac keys R9: ⌘F in Settings › Keyboard Shortcuts goes to its search", "\(String(describing: window.firstResponder))")
        let table = settings.shortcutsTable
        pressKey(window, code: 125, []) // ↓
        check(window.firstResponder === table && table.selectedRow == 0, "mac keys R10: ↓ from the search goes into the list, on its first row",
              "responder \(String(describing: window.firstResponder)), row \(table.selectedRow)")
        pressKey(window, code: 36, []) // Return
        let recording = settings.shortcutTitle(row: 0) == "Type shortcut…"
        check(recording, "mac keys R10: Return on a shortcut row starts recording, as a click does", settings.shortcutTitle(row: 0) ?? "nil")
        escape(window)
        check(settings.shortcutTitle(row: 0) != "Type shortcut…", "mac keys R10: Escape stops the recording, the shortcut kept")

        // ⌘⌫ on a row runs its Delete (Secrets', Skills' and MCP Servers' lists are this list too).
        final class Deleted { var count = 0 }
        let deleted = Deleted()
        table.onDelete = { deleted.count += 1 }
        window.makeFirstResponder(table)
        pressKey(window, code: 51, .command)
        table.onDelete = nil
        check(deleted.count == 1, "mac keys R10: ⌘⌫ on a selected row runs its Delete")
        // And the real lists have the wiring: Secrets', Skills' and MCP Servers' Return and ⌘⌫ (nothing is pressed on a
        // real entry here; macKeys8 presses Secrets › Delete…'s confirm).
        for section in ["secrets", "skills", "mcp"] {
            settings.showTab(section)
            func lists(_ view: NSView) -> [SettingsListTable] {
                ((view as? SettingsListTable).map { [$0] } ?? []) + view.subviews.flatMap(lists)
            }
            // The section's own list (the tab view holds only the section shown). MCP Servers' stack detaches its list
            // while it has no servers, so that one is asked for by name.
            let item = (window.contentView as? NSTabView)?.tabViewItems.first { $0.identifier as? String == section }
            let mcpTable: SettingsListTable? = (item?.pane as? MCPServersSettingsView)?.table
            _ = await wait(2) { window.contentView.map(lists)?.isEmpty == false || mcpTable != nil }
            let shown: [SettingsListTable] = (window.contentView.map(lists) ?? []) + (mcpTable.map { [$0] } ?? [])
            check(!shown.isEmpty && shown.allSatisfy { $0.onReturn != nil && $0.onDelete != nil },
                  "mac keys R10: Settings › \(section)'s list answers Return and ⌘⌫", "\(shown.count) lists")
        }
        settings.window?.close()
    }

    private static func macKeysWelcomeChecks(_ window: NSWindow) async {
        guard let app = AppDelegate.shared else { return }
        app.showWelcome(nil)
        guard let welcome = app.welcome, let panel = welcome.window, await bringToFront(panel) else {
            return check(false, "mac keys R9: Welcome opens with the keyboard")
        }
        if welcome.selectedProject == nil {
            panel.makeFirstResponder(nil)
            pressKey(panel, code: 3, .command)
            let field = welcome.projectsSearchField
            check(field.currentEditor() != nil && panel.firstResponder === field.currentEditor(),
                  "mac keys R9: ⌘F in Welcome with no project's sessions shown goes to the projects search")
        } else {
            note("mac keys R9: Welcome shows a project's sessions; ⌘F there goes to the sessions search (checked by the welcome part)")
        }
        panel.close()
        _ = await bringToFront(window)
    }
}
#endif
