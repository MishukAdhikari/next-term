import AppKit
import NextTermCore
import Quartz

#if DEBUG
/// Reaching things by keyboard, the real keys pressed (NSApp.sendEvent) with each surface in front and Keyboard navigation
/// off: plan mac-keyboard-conformance R6-R8, R11 and R12.
///
/// macKeys3: ⇧⌘E gives the file tree the keyboard (showing the sidebar), type-select, Space for Quick Look and Escape back
/// out one layer at a time, ⌘↓ opens, ⇧⌘. shows hidden files (R6, R7); Find in Files' ↓ from the query, Return, ⌘G ⇧⌘G and
/// its switches (R8); ⇧⌘U reaches waiting approval panels, oldest first, Return pressing none (R11).
///
/// macKeys4: the chat's composer to its conversation and back, and ⌘F from the composer searching the conversation (R12).
extension SelfTest {
    static func macKeys3Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await macKeysReachFront(window) else { return }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        await macKeysSidebarChecks(c, window: window, proj: proj)
        await macKeysFindInFilesChecks(c, window: window, proj: proj)
        await macKeysApprovalChecks(c, window: window)
    }

    private static func macKeysReachFront(_ window: NSWindow) async -> Bool {
        guard await bringToFront(window) else {
            note("mac keys: skipped, \(notFrontmost(window))")
            return false
        }
        return true
    }

    // MARK: R6, R7

    private static func macKeysSidebarChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let fm = FileManager.default
        let folder = proj.appendingPathComponent("kbtree")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["alpha-keys.txt", "beta-keys.txt", "zebra-keys.txt"] {
            try? "\(name)\n".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try? "x".write(to: proj.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        let sidebar = c.sidebar
        defer {
            try? fm.removeItem(at: folder)
            try? fm.removeItem(at: proj.appendingPathComponent(".DS_Store"))
        }
        guard await wait(5, { sidebar.root?.path == canonicalPath(proj.path) && sidebar.root?.isLoaded == true }) else {
            return check(false, "mac keys R6: the tree shows the project", sidebar.root?.path ?? "nil")
        }
        sidebar.reloadAll()
        // The new folder is read as the tree catches up: reveal until its file is selected.
        let alpha = folder.appendingPathComponent("alpha-keys.txt").path
        guard await wait(8, {
            if sidebar.selectedNodes.first?.name != "alpha-keys.txt" { sidebar.reveal(alpha) }
            return sidebar.selectedNodes.first?.name == "alpha-keys.txt"
        }) else { return check(false, "mac keys R6: the tree lists and selects the test's file", "\(sidebar.selectedNodes.map(\.name))") }

        // ⇧⌘E with the sidebar hidden and a terminal holding the keyboard.
        let tab = c.activeTab ?? c.addTab(directory: proj.path)
        c.show(tab)
        let wasVisible = c.isSidebarVisible
        if wasVisible { c.toggleProjectSidebar(nil) }
        window.makeFirstResponder(tab.view)
        let terminal = window.firstResponder
        pressKey(window, code: 14, [.command, .shift]) // ⇧⌘E
        let focused = await wait(3) { window.firstResponder === sidebar.outline }
        check(focused && c.isSidebarVisible && sidebar.selectedNodes.first?.name == "alpha-keys.txt",
              "mac keys R6: ⇧⌘E (View › Focus Project Sidebar) shows the sidebar and gives the tree the keyboard, its selection kept",
              "visible \(c.isSidebarVisible), responder \(String(describing: window.firstResponder)), selected \(sidebar.selectedNodes.map(\.name)); "
                + keyRoute("focusProjectSidebar:"))
        guard focused else {
            if !wasVisible, c.isSidebarVisible { c.toggleProjectSidebar(nil) }
            return
        }

        // Outstanding question 8: type-select on the sidebar's custom cells.
        pressKey(window, code: 6, []) // z
        let typed = await wait(2) { sidebar.selectedNodes.first?.name == "zebra-keys.txt" }
        check(typed, "mac keys R7 (question 8): typing a name's first letter selects its row in the tree",
              "\(sidebar.selectedNodes.map(\.name))")
        await pause(1.2) // past type-select's pause, so Space is no part of a name

        // Space: Quick Look on the selection; ↑ moves it and Quick Look follows; Space closes; Escape closes it first, then
        // gives the keyboard back.
        pressKey(window, code: 49, []) // Space
        let shown = await wait(3) { SidebarQuickLook.shared.shownURLs?.first?.lastPathComponent == "zebra-keys.txt" }
        check(shown && window.firstResponder === sidebar.outline, "mac keys R7: Space shows the selected file in Quick Look, the tree keeps the keyboard",
              "\(SidebarQuickLook.shared.shownURLs?.map(\.lastPathComponent) ?? [])")
        pressKey(window, code: 126, []) // ↑
        check(await wait(2) { SidebarQuickLook.shared.shownURLs?.first?.lastPathComponent == "beta-keys.txt" },
              "mac keys R7: ↑ moves the selection and Quick Look shows the new one", "\(SidebarQuickLook.shared.shownURLs?.map(\.lastPathComponent) ?? [])")
        // Closed means off the screen: the panel itself, not only the app's record of it, and the keyboard with the project
        // window's tree.
        func closedForReal() -> Bool {
            SidebarQuickLook.shared.shownURLs == nil && !quickLookPanelUp() && NSApp.keyWindow === window && window.firstResponder === sidebar.outline
        }
        func closedState() -> String {
            "record \(SidebarQuickLook.shared.shownURLs?.map(\.lastPathComponent) ?? []), panel up \(quickLookPanelUp()), key \(String(describing: NSApp.keyWindow)), "
                + "responder \(String(describing: window.firstResponder))"
        }
        pressKey(window, code: 49, [])
        check(await wait(2) { closedForReal() }, "mac keys R7: Space again closes Quick Look, its panel off the screen", closedState())
        pressKey(window, code: 49, [])
        let reopened = await wait(2) { SidebarQuickLook.shared.shownURLs != nil && quickLookPanelUp() }
        check(reopened, "mac keys R7: Space opens Quick Look again", closedState())
        escape3(window)
        check(await wait(2) { closedForReal() },
              "mac keys R6: Escape with Quick Look open closes it, its panel off the screen, the tree keeps the keyboard (one press, one layer)",
              closedState())
        // ⌘W with Quick Look up closes Quick Look, as any panel in front, and nothing of the project behind it.
        let tabs = c.tabs.count
        pressKey(window, code: 49, [])
        _ = await wait(2) { SidebarQuickLook.shared.shownURLs != nil && quickLookPanelUp() }
        pressKey(window, code: 13, .command) // ⌘W
        check(await wait(2) { closedForReal() } && c.tabs.count == tabs,
              "mac keys R7: ⌘W with Quick Look open closes it, its panel off the screen, no tab closed", closedState() + ", tabs \(c.tabs.count) of \(tabs)")
        escape3(window)
        check(await wait(2) { window.firstResponder === terminal }, "mac keys R6: Escape in the tree gives the keyboard back to the terminal it came from",
              "\(String(describing: window.firstResponder))")

        // ⌘↓ opens the selected file.
        window.makeFirstResponder(sidebar.outline)
        pressKey(window, code: 125, .command) // ⌘↓
        check(await wait(3) { c.editorArea.activePath?.hasSuffix("beta-keys.txt") == true }, "mac keys R7: ⌘↓ in the tree opens the selected file",
              c.editorArea.activePath ?? "nil")

        // ⇧⌘.: what the tree hides (.DS_Store) is listed, and hidden again.
        func listsHidden() -> Bool { sidebar.root?.children?.contains { $0.name == ".DS_Store" } == true }
        let before = listsHidden()
        let saved = Preferences.showsHiddenFiles
        pressKey(window, code: 47, [.command, .shift]) // ⇧⌘.
        let after = await wait(3) { listsHidden() != before }
        check(after && Preferences.showsHiddenFiles != saved, "mac keys R7: ⇧⌘. (View › Show Hidden Files) lists .DS_Store in the tree",
              "before \(before), now \(listsHidden())")
        pressKey(window, code: 47, [.command, .shift])
        check(await wait(3) { listsHidden() == before } && Preferences.showsHiddenFiles == saved, "mac keys R7: ⇧⌘. again hides it")
        if Preferences.showsHiddenFiles != saved { AppDelegate.shared?.toggleHiddenFiles(nil) }

        await macKeysTabLoopChecks(c, window: window, tab: tab, folder: folder)

        c.editorArea.closeAll()
        if !wasVisible, c.isSidebarVisible { c.toggleProjectSidebar(nil) }
        window.makeFirstResponder(tab.view)
    }

    /// The window's Tab loop: from a view that passes Tab on (a Markdown file's Preview), Shift-Tab reaches the file tree
    /// and Tab from there goes on along the loop; Tab in a terminal stays the shell's and in the editor indents.
    private static func macKeysTabLoopChecks(_ c: TerminalWindowController, window: NSWindow, tab: TerminalTab, folder: URL) async {
        let sidebar = c.sidebar
        // The window in front with the keyboard.
        guard await bringToFront(window), await wait(3, { NSApp.keyWindow === window }) else {
            return note("mac keys tab loop: skipped, \(notFrontmost(window)); key \(String(describing: NSApp.keyWindow))")
        }
        let notes = folder.appendingPathComponent("notes-keys.md")
        try? "# Notes\n\nSome text.\n".write(to: notes, atomically: true, encoding: .utf8)
        c.openFile(notes)
        guard let editor = c.editorArea.activeEditor, editor.document.path == canonicalPath(notes.path), let strip = editor.readingStrip else {
            return check(false, "mac keys tab loop: a Markdown file opens with its Preview control")
        }
        strip.chatButton.performClick(nil)
        guard let reading = editor.reading, await wait(2, { window.firstResponder === reading.textView }) else {
            return check(false, "mac keys tab loop: the Preview takes the keyboard", "\(String(describing: window.firstResponder))")
        }
        let stops = WindowKeyLoop.stops(in: window)
        check(stops.first === sidebar.outline && stops.contains { $0 === reading.textView },
              "mac keys tab loop: the file tree is the first stop of the window's loop, the Preview one of the others",
              stops.map { String(describing: type(of: $0)) }.joined(separator: ", "))
        // Shift-Tab, as many times as there are stops at most, reaches the tree.
        var presses = 0
        while window.firstResponder !== sidebar.outline, presses < stops.count {
            pressKey(window, code: 48, .shift)
            presses += 1
            await pause(0.1)
        }
        check(window.firstResponder === sidebar.outline && presses == 1,
              "mac keys tab loop: Shift-Tab from the Preview gives the file tree the keyboard",
              "presses \(presses), responder \(String(describing: window.firstResponder))")
        pressKey(window, code: 48, [])
        check(await wait(2) { window.firstResponder === reading.textView },
              "mac keys tab loop: Tab in the tree reached by the loop goes on to the Preview", "\(String(describing: window.firstResponder))")
        // ⇧⌘E then Tab: back where the keyboard came from, as before.
        pressKey(window, code: 14, [.command, .shift])
        _ = await wait(2) { window.firstResponder === sidebar.outline }
        pressKey(window, code: 48, [])
        check(await wait(2) { window.firstResponder === reading.textView },
              "mac keys tab loop: after ⇧⌘E, Tab in the tree gives the keyboard back where it came from",
              "\(String(describing: window.firstResponder))")

        // The editor keeps Tab: it indents.
        strip.terminalButton.performClick(nil)
        window.makeFirstResponder(editor.textView)
        editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
        let before = editor.textView.string
        pressKey(window, code: 48, [])
        await pause(0.2)
        check(window.firstResponder === editor.textView && editor.textView.string != before,
              "mac keys tab loop: Tab in the code editor still indents, the keyboard stays there",
              "responder \(String(describing: window.firstResponder)), editable \(editor.textView.isEditable), changed \(editor.textView.string != before)")
        if editor.textView.string != before { editor.textView.undoManager?.undo() }

        // The terminal keeps Tab: it goes to the shell.
        c.show(tab)
        window.makeFirstResponder(tab.view)
        pressKey(window, code: 48, [])
        await pause(0.2)
        check(window.firstResponder === tab.view, "mac keys tab loop: Tab in a terminal stays the shell's, the keyboard stays there",
              "\(String(describing: window.firstResponder))")
        tab.view.send(txt: "\u{3}")
        try? FileManager.default.removeItem(at: notes)
    }

    private static func escape3(_ window: NSWindow) { pressKey(window, code: 53, []) }

    /// Quick Look's panel on the screen, whoever opened it.
    private static func quickLookPanelUp() -> Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true
    }

    // MARK: R8

    private static func macKeysFindInFilesChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let folder = proj.appendingPathComponent("kbfind")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "one\nNeedleKB first\ntwo\nneedlekb second\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "NeedleKB third\n".write(to: folder.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard await bringToFront(window) else { return note("mac keys R8: skipped, \(notFrontmost(window))") }
        let finder = c.finder
        finder.show(root: folder.path, replacing: false, initialText: "NeedleKB", over: window)
        guard let panel = finder.window, await wait(10, { !finder.isSearching && finder.matchCount == 3 }),
              await bringToFront(panel) else {
            await screenshot(window, suffix: "-mac-keys-find-in-files")
            let keyType: String = NSApp.keyWindow.map { "\(type(of: $0)) of \(String(describing: $0.windowController.map { type(of: $0) }))" } ?? "none"
            finder.window?.close()
            return check(false, "mac keys R8: Find in Files finds the three matches (key window \(keyType), sheet \(window.attachedSheet != nil))",
                         "\(finder.matchCount), searching \(finder.isSearching), key \(finder.window?.isKeyWindow == true), key window \(NSApp.keyWindow?.title ?? "none")")
        }
        panel.makeFirstResponder(finder.queryControl)
        pressKey(panel, code: 125, []) // ↓
        pressKey(panel, code: 125, [])
        let moved = finder.selectedResult
        let stillInQuery = panel.firstResponder === finder.queryControl.currentEditor()
        check(moved != nil && stillInQuery, "mac keys R8: ↓ from the query moves through the results, the query keeps the keyboard",
              "\(moved.map { "\($0.path):\($0.line)" } ?? "none"), responder \(String(describing: panel.firstResponder))")
        pressKey(panel, code: 36, []) // Return
        let movedPath: String = moved?.path ?? "-"
        let opened = await wait(3) { (c.editorArea.activePath ?? "").hasSuffix(movedPath) }
        check(opened && panel.isKeyWindow, "mac keys R8: Return opens the selected result at its line, the panel keeps the keyboard",
              "\(c.editorArea.activePath ?? "nil"), key \(panel.isKeyWindow)")

        let start = finder.selectedResult
        pressKey(panel, code: 5, .command) // ⌘G
        let next = finder.selectedResult
        pressKey(panel, code: 5, [.command, .shift]) // ⇧⌘G
        let back = finder.selectedResult
        check(next != nil && (next?.path != start?.path || next?.line != start?.line) && back?.path == start?.path && back?.line == start?.line
              && panel.isKeyWindow,
              "mac keys R8: ⌘G and ⇧⌘G step to the next and the previous match while the panel is key",
              "start \(start.map { "\($0.path):\($0.line)" } ?? "-"), next \(next.map { "\($0.path):\($0.line)" } ?? "-"), back \(back.map { "\($0.path):\($0.line)" } ?? "-")")

        // The results list itself: Return opens.
        panel.makeFirstResponder(finder.resultsView)
        c.editorArea.closeAll()
        panel.makeKey()
        pressKey(panel, code: 36, [])
        check(await wait(3) { c.editorArea.activePath != nil }, "mac keys R8: Return in the results list opens the selected result")

        // The switches: ⌥⌘C, ⌥⌘W, ⌥⌘R in the panel, and Edit › Find's items (checked, on only while the panel is key).
        _ = await bringToFront(panel)
        let options = finder.options
        pressKey(panel, code: 8, [.command, .option]) // ⌥⌘C
        let cased = finder.options.matchCase != options.matchCase
        check(cased, "mac keys R8: ⌥⌘C switches Match Case while Find in Files is key")
        check(await wait(5) { !finder.isSearching && finder.matchCount == 2 }, "mac keys R8: Match Case narrows the matches to the two NeedleKB",
              "\(finder.matchCount)")
        pressKey(panel, code: 8, [.command, .option])
        _ = await bringToFront(panel)
        pressKey(panel, code: 13, [.command, .option]) // ⌥⌘W
        pressKey(panel, code: 15, [.command, .option]) // ⌥⌘R
        check(finder.options.wholeWord != options.wholeWord && finder.options.regex != options.regex && finder.options.matchCase == options.matchCase,
              "mac keys R8: ⌥⌘W and ⌥⌘R switch Whole Words and Regular Expression", "\(finder.options)")
        let menuItem = findMenuItem(#selector(FindInFilesController.toggleSearchWholeWords(_:)))
        if let menuItem {
            let enabled = finder.validateMenuItem(menuItem)
            check(enabled && menuItem.state == .on, "mac keys R8: Edit › Find › Whole Words is on and checked while the panel is key")
        } else {
            check(false, "mac keys R8: Edit › Find has Whole Words")
        }
        pressKey(panel, code: 13, [.command, .option])
        pressKey(panel, code: 15, [.command, .option])
        escape3(panel)
        _ = await wait(2) { !panel.isVisible }
        if panel.isVisible { panel.close() }
        c.editorArea.closeAll()
        _ = await bringToFront(window)
    }

    private static func findMenuItem(_ action: Selector, in menu: NSMenu? = NSApp.mainMenu) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == action { return item }
            if let found = findMenuItem(action, in: item.submenu) { return found }
        }
        return nil
    }

    // MARK: R11

    private static func macKeysApprovalChecks(_ c: TerminalWindowController, window: NSWindow) async {
        final class Answers { var approved = 0; var declined = 0 }
        let answers = Answers()
        func panel(_ title: String) -> AgentApprovalWindow {
            let request = AgentApprovalWindow.Request(title: title, requester: "the self-test", agentWords: nil,
                                                      details: "Nothing happens either way.", approveTitle: "Approve")
            return AgentApprovalWindow(request, approve: { $0.finish(); answers.approved += 1 }, decline: { _ in answers.declined += 1 })
        }
        let first = panel("Self-test: the first request"), second = panel("Self-test: the second request")
        first.present()
        await pause(0.2)
        second.present()
        defer {
            first.close()
            second.close()
        }
        guard let one = first.window, let two = second.window else { return }
        guard await bringToFront(window) else { return note("mac keys R11: skipped, \(notFrontmost(window))") }
        check(!one.isKeyWindow && !two.isKeyWindow && window.isKeyWindow, "mac keys R11: the approval panels open without taking the keyboard")
        pressKey(window, code: 32, [.command, .shift]) // ⇧⌘U
        let reachedFirst = await wait(3) { one.isKeyWindow }
        check(reachedFirst, "mac keys R11: ⇧⌘U (Go to Next Agent Needing You) gives the oldest waiting approval panel the keyboard",
              "key \(String(describing: NSApp.keyWindow?.title))")
        pressKey(one, code: 36, []) // Return
        await pause(0.3)
        check(answers.approved == 0 && answers.declined == 0 && one.isVisible, "mac keys R11: Return there presses nothing (Approve keeps no key)")
        pressKey(one, code: 32, [.command, .shift])
        check(await wait(3) { two.isKeyWindow }, "mac keys R11: ⇧⌘U again goes to the next waiting panel",
              "key \(String(describing: NSApp.keyWindow?.title))")
        // Tab reaches its buttons; Escape declines (DialogKeys).
        escape3(two)
        check(await wait(3) { answers.declined == 1 && !two.isVisible }, "mac keys R11: Escape in a panel reached this way declines it")
        _ = await bringToFront(window)
    }
}
#endif
