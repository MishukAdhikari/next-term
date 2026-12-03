import AppKit
import NextTermCore

#if DEBUG
/// The standard Mac menus and the editor's keys, pressed for real (NSApp.sendEvent) with each surface in front and
/// Keyboard navigation off: plan mac-keyboard-conformance R23-R30.
///
/// macKeys7, menus and the editor: Edit's Spelling and Grammar, Substitutions, Transformations and Speech, spelling as you
/// type in Markdown and not in code, ⌘; (R23); ⇧⌘S Duplicate, ⌥⇧⌘S Save As…, Revert To › Last Saved behind a confirm whose
/// Return keeps the edits, Print… and Export as PDF… (R24); ⌃↩ a plain newline (R25); F7 / ⇧F7 in a diff, F7 left to a
/// terminal and the editor (R26); the ⌥ alternates (question 1), Delete, Paste and Match Style, Help, Rename Project… and
/// ⌃⇧⌘← / ⌃⇧⌘→ (R27).
///
/// macKeys8, the shortcut recorder (R28), the commit sheet's ⌘↩ (R29) and Secrets › Delete…'s Return and Escape (R30).
extension SelfTest {
    static func macKeys7Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await macKeysMenusFront(window) else { return }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        await macKeysSpellingChecks(c, window: window, proj: proj)
        await macKeysFileMenuChecks(c, window: window, proj: proj)
        await macKeysNewlineChecks(c, window: window, proj: proj)
        await macKeysChangeChecks(c, window: window, proj: proj)
        await macKeysStandardItemChecks(c, window: window, proj: proj)
        await macKeysMoveTabChecks(c, window: window, proj: proj)
        await macKeysMoveResizeChecks(window)
    }

    /// Window › Move & Resize (macOS's own items, in the Window menu Next Term hands it): each moves a project window
    /// as it does any Mac window. Left and Right halves, Fill, and Return to Previous Size, the window's frame put back
    /// after.
    private static func macKeysMoveResizeChecks(_ window: NSWindow) async {
        guard let windows = NSApp.windowsMenu, let screen = window.screen else { return check(false, "mac keys Move & Resize: a Window menu") }
        windows.update()
        guard let move = windows.items.first(where: { $0.submenu != nil && $0.title.contains("Move") && $0.title.contains("Resize") })?.submenu else {
            return note("mac keys Move & Resize: SKIPPED, this macOS adds no Move & Resize to the Window menu")
        }
        move.update()
        guard await bringToFront(window) else { return note("mac keys Move & Resize: skipped, \(notFrontmost(window))") }
        let saved = window.frame
        defer { window.setFrame(saved, display: true) }
        let area = screen.visibleFrame
        func item(_ title: String) -> NSMenuItem? {
            move.items.first { $0.title == title && $0.action != nil }
        }
        func press(_ title: String) -> Bool {
            guard let item = item(title), let index = move.items.firstIndex(of: item) else { return false }
            move.performActionForItem(at: index)
            return true
        }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 24 }
        let titles = move.items.map(\.title).filter { !$0.isEmpty }
        // Left: the left half of the screen (a margin between tiles, if the Mac keeps one, allowed).
        guard press("Left") else { return check(false, "mac keys Move & Resize: the submenu has Left", titles.joined(separator: ", ")) }
        let left = await wait(3) { near(window.frame.minX, area.minX) && near(window.frame.width, area.width / 2) && near(window.frame.height, area.height) }
        check(left, "mac keys Move & Resize: Window › Move & Resize › Left puts a project window on the screen's left half",
              "frame \(window.frame), screen \(area)")
        if press("Right") {
            let right = await wait(3) { near(window.frame.maxX, area.maxX) && near(window.frame.width, area.width / 2) }
            check(right, "mac keys Move & Resize: Right puts it on the right half", "frame \(window.frame), screen \(area)")
        }
        if press("Fill") {
            let fill = await wait(3) { near(window.frame.width, area.width) && near(window.frame.height, area.height) }
            check(fill, "mac keys Move & Resize: Fill fills the screen", "frame \(window.frame), screen \(area)")
        }
        if press("Return to Previous Size") {
            let back = await wait(3) { !(near(window.frame.width, area.width) && near(window.frame.height, area.height)) }
            check(back, "mac keys Move & Resize: Return to Previous Size undoes it", "frame \(window.frame)")
        }
    }

    static func macKeys8Checks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window, await macKeysMenusFront(window) else { return }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        await macKeysRecorderChecks(window)
        _ = await bringToFront(window)
        await macKeysCommitSheetChecks(c, window: window)
        await macKeysSecretsDeleteChecks(window)
    }

    private static func macKeysMenusFront(_ window: NSWindow) async -> Bool {
        note("mac keys: Keyboard navigation is \(NSApp.isFullKeyboardAccessEnabled ? "on" : "off") on this Mac; checked as with it off")
        guard await bringToFront(window) else {
            note("mac keys: skipped, \(notFrontmost(window))")
            return false
        }
        return true
    }

    /// The menu bar's item at `path` ("File", "Revert To", "Last Saved"), shown or not.
    private static func menuItem(_ path: [String]) -> NSMenuItem? {
        var menu = NSApp.mainMenu
        var found: NSMenuItem?
        for title in path {
            found = menu?.items.first { $0.title == title }
            menu = found?.submenu
        }
        return found
    }

    /// Whether `item` is on now, as the menu bar would show it.
    private static func isOn(_ item: NSMenuItem?) -> Bool {
        guard let item, let menu = item.menu else { return false }
        menu.update()
        return item.isEnabled
    }

    private static func choose(_ item: NSMenuItem?) {
        guard let item, let menu = item.menu, let index = menu.items.firstIndex(of: item) else { return }
        menu.performActionForItem(at: index)
    }

    /// Opens `name` in the project with `text`, the editor's text view with the keyboard.
    private static func editFile(_ c: TerminalWindowController, window: NSWindow, proj: URL, _ name: String, _ text: String) async -> CodeTextView? {
        let file = proj.appendingPathComponent(name)
        try? text.write(to: file, atomically: true, encoding: .utf8)
        c.openFile(file)
        guard await wait(3, { c.editorArea.activeEditor?.document.path == canonicalPath(file.path) }),
              let view = c.editorArea.activeEditor?.textView else { return nil }
        window.makeFirstResponder(view)
        return view
    }

    // MARK: R23

    private static func macKeysSpellingChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let submenus = ["Spelling and Grammar", "Substitutions", "Transformations", "Speech"]
        check(submenus.allSatisfy { menuItem(["Edit", $0])?.submenu != nil }, "mac keys R23: Edit has Spelling and Grammar, Substitutions, Transformations and Speech",
              "\(submenus.filter { menuItem(["Edit", $0])?.submenu == nil })")
        let show = menuItem(["Edit", "Spelling and Grammar", "Show Spelling and Grammar"]), now = menuItem(["Edit", "Spelling and Grammar", "Check Document Now"])
        check(show.flatMap(KeyboardShortcuts.chord(of:))?.display == "⌘:" && now.flatMap(KeyboardShortcuts.chord(of:))?.display == "⌘;",
              "mac keys R23: Show Spelling and Grammar is ⌘: and Check Document Now ⌘;")

        guard let code = await editFile(c, window: window, proj: proj, "mac-keys-code.swift", "let teh = 1\n") else {
            return check(false, "mac keys R23: a Swift file opens in the editor")
        }
        check(!code.isContinuousSpellCheckingEnabled, "mac keys R23: a code file is not spell checked as you type")
        let toggle = menuItem(["Edit", "Spelling and Grammar", "Check Spelling While Typing"])
        if isOn(toggle) {
            choose(toggle)
            check(code.isContinuousSpellCheckingEnabled, "mac keys R23: Check Spelling While Typing turns it on for the file in front")
            choose(toggle)
        } else {
            check(false, "mac keys R23: Check Spelling While Typing is on in the editor")
        }
        guard let prose = await editFile(c, window: window, proj: proj, "mac-keys-prose.md", "This is teh text.\n") else {
            return check(false, "mac keys R23: a Markdown file opens in the editor")
        }
        check(prose.isContinuousSpellCheckingEnabled, "mac keys R23: a Markdown file is spell checked as you type")
        prose.setSelectedRange(NSRange(location: 0, length: 0))
        pressKey(window, code: 41, .command) // ⌘;
        let misspelled = (prose.string as NSString).range(of: "teh")
        check(await wait(3) { prose.selectedRange() == misspelled }, "mac keys R23: ⌘; (Check Document Now) selects the misspelled word",
              "selection \(prose.selectedRange())")
        c.editorArea.closeAll()
    }

    // MARK: R24

    private static func macKeysFileMenuChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        guard let view = await editFile(c, window: window, proj: proj, "mac-keys-menus.swift", "let one = 1\n") else {
            return check(false, "mac keys R24: the file opens in the editor")
        }
        let original = c.editorArea.activeEditor?.document
        pressKey(window, code: 1, [.command, .shift]) // ⇧⌘S
        let duplicated = await wait(3) { c.editorArea.activeEditor?.document.isUntitled == true }
        let copy = c.editorArea.activeEditor?.document
        check(duplicated && copy?.text == "let one = 1\n" && copy?.suggestedName == "mac-keys-menus copy.swift" && original?.isDirty == false,
              "mac keys R24: ⇧⌘S (File › Duplicate) opens an untitled copy, offered as “name copy.ext”, the file left as it is",
              "untitled \(duplicated), text \(copy?.text.debugDescription ?? "none"), name \(copy?.suggestedName ?? "none")")
        if let copy, copy.isUntitled {
            copy.storage.replaceCharacters(in: NSRange(location: 0, length: copy.storage.length), with: "") // nothing to save
            if let editor = c.editorArea.activeEditor { c.editorArea.requestClose(editor) }
        }
        _ = await wait(2) { c.editorArea.activeEditor?.document === original }
        window.makeFirstResponder(view)

        let saveAs = menuItem(["File", "Save As…"])
        check(saveAs?.isAlternate == true && saveAs.flatMap(KeyboardShortcuts.chord(of:))?.display == "⌥⇧⌘S",
              "mac keys R24: Save As… is Duplicate's ⌥ alternate, ⌥⇧⌘S")
        pressKey(window, code: 1, [.command, .shift, .option]) // ⌥⇧⌘S
        let panelShown = await wait(3) { window.attachedSheet is NSSavePanel }
        let named = (window.attachedSheet as? NSSavePanel)?.nameFieldStringValue
        check(panelShown && named == "mac-keys-menus.swift", "mac keys R24: ⌥⇧⌘S (Save As…) asks where, offering the file's name",
              "sheet \(window.attachedSheet.map { String(describing: type(of: $0)) } ?? "none"), name \(named ?? "none")")
        await endSheets(over: window, with: .cancel)

        // Revert To › Last Saved: off while nothing is unsaved; its confirm keeps the edits on Return.
        let revert = menuItem(["File", "Revert To", "Last Saved"])
        window.makeFirstResponder(view)
        check(!isOn(revert), "mac keys R24: Revert To › Last Saved is off with nothing unsaved")
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.insertText("let two = 2\n", replacementRange: view.selectedRange())
        check(isOn(revert), "mac keys R24: Revert To › Last Saved is on with unsaved edits")
        choose(revert)
        if await wait(3, { window.attachedSheet?.isKeyWindow == true }), let sheet = window.attachedSheet {
            pressKey(sheet, code: 36, []) // ↩
            check(await wait(3) { window.attachedSheet == nil } && original?.isDirty == true,
                  "mac keys R24: Return in Revert's confirm keeps the edits (Cancel holds it)")
        } else {
            check(false, "mac keys R24: Revert To › Last Saved asks first")
        }
        choose(revert)
        if await wait(3, { window.attachedSheet != nil }) {
            await endSheets(over: window, with: .alertFirstButtonReturn)
            check(await wait(3) { original?.isDirty == false && original?.text == "let one = 1\n" },
                  "mac keys R24: Revert puts back the last saved text", original?.text.debugDescription ?? "none")
        } else {
            check(false, "mac keys R24: Revert To › Last Saved asks again")
        }

        // Print… and Export as PDF…: no keys (⌘P is Go to File); the editor's file while it has the keyboard, else the terminal.
        let print = menuItem(["File", "Print…"]), export = menuItem(["File", "Export as PDF…"])
        check(print?.keyEquivalent == "" && export?.keyEquivalent == "", "mac keys R24: Print… and Export as PDF… have no keys")
        window.makeFirstResponder(view)
        check(isOn(print) && c.printable()?.name == "mac-keys-menus.swift", "mac keys R24: Print… prints the editor's file while it has the keyboard",
              c.printable()?.name ?? "nothing")
        let tab = c.activeTab ?? c.addTab(directory: proj.path)
        window.makeFirstResponder(tab.view)
        _ = await wait(3) { !(tab.screenTail(5).joined().isEmpty) }
        check(isOn(export) && c.printable().map { $0.text.length > 0 && $0.name != "mac-keys-menus.swift" } == true,
              "mac keys R24: with the terminal's keyboard Print… and Export as PDF… take its text")
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("nt-selftest-\(ProcessInfo.processInfo.processIdentifier).pdf")
        if let content = c.printable() { Printing.writePDF(content.text, to: pdf, title: content.name) }
        let head = (try? FileHandle(forReadingFrom: pdf))?.readData(ofLength: 4)
        check(head == Data("%PDF".utf8), "mac keys R24: Export as PDF… writes a PDF")
        try? FileManager.default.removeItem(at: pdf)
        c.editorArea.closeAll()
    }

    // MARK: R25

    private static func macKeysNewlineChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        guard let view = await editFile(c, window: window, proj: proj, "mac-keys-newline.json", "{\"a\": 1}") else {
            return check(false, "mac keys R25: the file opens in the editor")
        }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        // With its characters: a ⌃↩ made from the key code alone carries none, and the text system ignores it.
        pressAppKey(window, "\r", code: 36, flags: .control) // ⌃↩
        check(await wait(3) { view.string.contains("\n") } && !view.string.contains("\u{2028}"),
              "mac keys R25: ⌃↩ in the code editor is a plain newline, never U+2028",
              "\(view.string.debugDescription), editable \(view.isEditable), responder \(String(describing: window.firstResponder))")
        c.editorArea.activeEditor?.document.reload()
        c.editorArea.closeAll()
    }

    // MARK: R26

    private static func macKeysChangeChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let f7Item = menuItem(["View", "Next Change"])
        check(KeyboardShortcuts.shared.editorKeys[KeyChord(key: "\u{F70A}")] === f7Item && f7Item?.keyEquivalent == "",
              "mac keys R26: View › Next Change is F7, kept off the menu bar while it is closed")
        let lines = (1...20).map { "line \($0)" }
        var proposed = lines
        proposed[2] = "changed 3"
        proposed[16] = "changed 17"
        let path = canonicalPath(proj.appendingPathComponent("mac-keys-changes.txt").path)
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        final class Decision { var accepted: Bool? }
        let decision = Decision()
        let pane = c.editorArea.openProposal(for: path, proposal: DiffPane.Proposal(original: lines.joined(separator: "\n") + "\n",
                                                                                  proposed: proposed.joined(separator: "\n") + "\n", author: "Self-test",
                                                                                  tag: "mac-keys-f7", client: nil)) { accepted, _ in decision.accepted = accepted }
        guard await wait(3, { pane.window === window && pane.hunkCount >= 2 }) else {
            if decision.accepted == nil { pane.decide(false) }
            return check(false, "mac keys R26: a proposal with two changes opens", "hunks \(pane.hunkCount)")
        }
        window.makeFirstResponder(pane.oldSideView)
        let start = pane.currentHunk
        pressKey(window, code: 98, []) // F7
        let forward = await wait(2) { pane.currentHunk == (start + 1) % pane.hunkCount }
        pressKey(window, code: 98, .shift) // ⇧F7
        let back = await wait(2) { pane.currentHunk == start }
        check(forward && back, "mac keys R26: F7 and ⇧F7 step a diff's changes with the diff's keyboard", "hunk \(start) → \(pane.currentHunk)")
        if decision.accepted == nil { pane.decide(false) }
        c.editorArea.closeAll()

        // F7 anywhere else goes on as any key: the menus don't take it.
        let tab = c.activeTab ?? c.addTab(directory: proj.path)
        c.show(tab)
        window.makeFirstResponder(tab.view)
        let f7 = String(Character(UnicodeScalar(NSF7FunctionKey)!))
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: f7, charactersIgnoringModifiers: f7,
                                     isARepeat: false, keyCode: 98)
        check(event.map { NSApp.mainMenu?.performKeyEquivalent(with: $0) == false } == true,
              "mac keys R26: F7 in a terminal is the terminal's, never swallowed by the menu bar")
        if let code = await editFile(c, window: window, proj: proj, "mac-keys-code.swift", "let one = 1\n"), let event {
            check(!code.performKeyEquivalent(with: event) && NSApp.mainMenu?.performKeyEquivalent(with: event) == false,
                  "mac keys R26: F7 in a code file goes on as any key")
        }
        c.editorArea.closeAll()
    }

    // MARK: R27

    private static func macKeysStandardItemChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        // Question 1: AppKit adds no ⌥ alternates to a menu built in code; these are Next Term's, one each.
        let windowMenu = menuItem(["Window"])?.submenu
        let minimizeAll = windowMenu?.items.filter { $0.action == #selector(NSApplication.miniaturizeAll(_:)) } ?? []
        check(minimizeAll.count == 1, "mac keys R27 (question 1): Window has one Minimize All, Next Term's", "\(minimizeAll.count)")
        let expected: [(String, String, String)] = [("Quit and Keep Windows", "Quit Next Term", "⌥⌘Q"), ("Save As…", "Duplicate", "⌥⇧⌘S"),
                                                    ("Minimize All", "Minimize", "⌥⌘M"), ("Zoom All", "Zoom", "none")]
        note("mac keys (question 1): Window menu as built: " + (windowMenu?.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.isAlternate ? " (⌥)" : "") }
            .joined(separator: ", ") ?? "none"))
        // Arrange in Front is AppKit's, added to the windows menu by itself: there once, on ⌥.
        let arrange = windowMenu?.items.filter { $0.title == "Arrange in Front" } ?? []
        check(arrange.count == 1 && arrange.first?.isAlternate == true, "mac keys R27 (question 1): Arrange in Front is on ⌥ once, AppKit's own",
              "\(arrange.count)")
        let alternates = KeyboardShortcuts.shared.alternateKeys
        for (title, primary, key) in expected {
            let found = alternates.first { $0.title == title }
            check(found?.primary == primary && (found?.chord?.display ?? "none") == key,
                  "mac keys R27: \(title) is \(primary)'s ⌥ alternate on \(key)", "\(found.map { "\($0.primary) \($0.chord?.display ?? "none")" } ?? "missing")")
        }
        // ⌥⌘Q given to a command by the user: that command has it, and Quit and Keep Windows gives it up.
        let shortcuts = KeyboardShortcuts.shared
        let optionQ = KeyChord(key: "q", command: true, option: true)
        shortcuts.set(optionQ, for: "newTab:")
        let quitKeep = shortcuts.alternateKeys.first { $0.title == "Quit and Keep Windows" }
        let quitKeepItem = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.title == "Quit and Keep Windows" }
        check(quitKeep != nil && quitKeep?.chord == nil && quitKeepItem?.isHidden == true,
              "mac keys R27: a command given ⌥⌘Q takes it from Quit and Keep Windows", quitKeep?.chord?.display ?? "none")
        shortcuts.reset("newTab:")
        check(shortcuts.alternateKeys.first { $0.title == "Quit and Keep Windows" }?.chord?.display == "⌥⌘Q" && quitKeepItem?.isHidden == false,
              "mac keys R27: and gets it back once the command lets it go")
        let tab = c.activeTab ?? c.addTab(directory: proj.path)
        c.show(tab)
        window.makeFirstResponder(tab.view)
        let pasteMatch = menuItem(["Edit", "Paste and Match Style"])
        check(pasteMatch.flatMap(KeyboardShortcuts.chord(of:))?.display == "⌥⇧⌘V" && menuItem(["Edit", "Delete"]) != nil,
              "mac keys R27: Edit has Paste and Match Style (⌥⇧⌘V) and Delete")
        check(NSApp.target(forAction: #selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: pasteMatch) as AnyObject? === tab.view,
              "mac keys R27: Paste and Match Style pastes in a terminal")
        check(menuItem(["Help", "Next Term Help"])?.keyEquivalent == "", "mac keys R27: Help has Next Term Help, ⌘? left to the Help search")

        // Rename Project… from the menu bar: its sheet, which Escape cancels.
        let rename = menuItem(["File", "Rename Project…"])
        if c.sidebar.root != nil, isOn(rename) {
            let before = c.sidebar.root.map { ProjectNames.name(of: $0.path) }
            choose(rename)
            if await wait(3, { window.attachedSheet?.isKeyWindow == true }), let sheet = window.attachedSheet {
                check(sheetText(window).contains("Rename Project"), "mac keys R27: File › Rename Project… asks for the name")
                pressKey(sheet, code: 53, []) // ⎋
                check(await wait(3) { window.attachedSheet == nil } && c.sidebar.root.map { ProjectNames.name(of: $0.path) } == before,
                      "mac keys R27: Escape cancels Rename Project…, the name as it was")
            } else {
                check(false, "mac keys R27: File › Rename Project… opens its sheet")
            }
            await endSheets(over: window, with: .alertSecondButtonReturn)
        } else {
            note("mac keys R27: Rename Project… skipped, the sidebar shows no project of its own")
        }
    }

    private static func macKeysMoveTabChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        if c.groups.count < 2 { _ = c.addTab(directory: proj.path) }
        guard c.groups.count >= 2, let last = c.groups.last else { return check(false, "mac keys R27: two terminal tabs") }
        c.show(last.focused)
        window.makeFirstResponder(last.focused.view)
        let at = c.groups.count - 1
        pressKey(window, code: 123, [.command, .shift, .control]) // ⌃⇧⌘←
        let moved = await wait(2) { c.groups.firstIndex { $0 === last } == at - 1 }
        pressKey(window, code: 124, [.command, .shift, .control]) // ⌃⇧⌘→
        let back = await wait(2) { c.groups.firstIndex { $0 === last } == at }
        check(moved && back, "mac keys R27: ⌃⇧⌘← and ⌃⇧⌘→ move the terminal's tab in front, it staying in front",
              "at \(c.groups.firstIndex { $0 === last } ?? -1) of \(c.groups.count)")
        let first = proj.appendingPathComponent("mac-keys-a.txt"), second = proj.appendingPathComponent("mac-keys-b.txt")
        for file in [first, second] { try? "x\n".write(to: file, atomically: true, encoding: .utf8) }
        c.openFile(first)
        c.openFile(second)
        guard await wait(3, { c.editorArea.activeEditor?.document.path == canonicalPath(second.path) }),
              let view = c.editorArea.activeEditor?.textView, let pane = c.editorArea.activeEditor else {
            return check(false, "mac keys R27: two files open in the editor")
        }
        window.makeFirstResponder(view)
        let index = c.editorArea.activeIndex
        pressKey(window, code: 123, [.command, .shift, .control])
        check(await wait(2) { c.editorArea.activeIndex == index - 1 && c.editorArea.activePane === pane },
              "mac keys R27: with the editor's keyboard ⌃⇧⌘← moves its file's tab", "index \(index) → \(c.editorArea.activeIndex)")
        c.editorArea.closeAll()
    }

    // MARK: R28

    private static func macKeysRecorderChecks(_ projectWindow: NSWindow) async {
        let id = "equalizePanes:"
        let shortcuts = KeyboardShortcuts.shared
        let before = shortcuts.chord(for: id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let recorder = ShortcutRecorder(commandID: id)
        recorder.frame = NSRect(x: 20, y: 40, width: 200, height: 28)
        window.contentView?.addSubview(recorder)
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            shortcuts.set(before, for: id)
        }
        guard await wait(3, { window.isKeyWindow }) else { return check(false, "mac keys R28: the recorder's window takes the keyboard") }

        recorder.performClick(nil)
        pressKey(window, code: 49, .command) // ⌘Space
        let refused = await wait(3) { window.attachedSheet != nil }
        check(refused && sheetText(window).contains("can\u{2019}t be a shortcut") && sheetText(window).contains("Spotlight") && shortcuts.chord(for: id) == before,
              "mac keys R28: the recorder refuses ⌘Space, saying macOS keeps it for Spotlight", sheetText(window))
        await endSheets(over: window)

        recorder.performClick(nil)
        pressKey(window, code: 47, .command) // ⌘.
        check(!recorder.isRecording && shortcuts.chord(for: id) == before, "mac keys R28: ⌘. cancels recording, as Escape does")

        _ = await bringToFront(window) // the keys are its own only while it is key
        recorder.performClick(nil)
        pressKey(window, code: 8, .command) // ⌘C
        if await wait(3, { window.attachedSheet != nil }), let sheet = window.attachedSheet {
            sheet.makeKey()
            _ = await wait(2) { sheet.isKeyWindow }
            check(sheetText(window).contains("Copy in every Mac app"), "mac keys R28: taking ⌘C warns that it is Copy in every Mac app", sheetText(window))
            pressKey(sheet, code: 36, []) // ↩
            check(await wait(3) { window.attachedSheet == nil } && shortcuts.chord(for: id) == before
                  && shortcuts.chord(for: "copy:") == KeyChord(key: "c", command: true),
                  "mac keys R28: Return in that warning keeps ⌘C for Copy")
        } else {
            check(false, "mac keys R28: taking ⌘C warns first")
        }
        await endSheets(over: window, with: .alertSecondButtonReturn)

        _ = await bringToFront(window)
        recorder.performClick(nil)
        check(recorder.isRecording, "mac keys R28: the recorder records on a click")
        _ = await bringToFront(projectWindow)
        check(await wait(2) { !recorder.isRecording }, "mac keys R28: recording stops when its window loses the keyboard")
    }

    // MARK: R29

    private static func macKeysCommitSheetChecks(_ c: TerminalWindowController, window: NSWindow) async {
        final class Committed { var message: String? }
        let committed = Committed()
        CommitSheet.present(over: c, branch: "main", staged: ["mac-keys.txt"], changed: [], untracked: [], writer: nil, onAgent: {}) { message, _, _, _ in
            committed.message = message
        }
        guard await wait(3, { window.attachedSheet?.isKeyWindow == true }), let sheet = window.attachedSheet,
              let text = sheet.firstResponder as? NSTextView else {
            await endSheets(over: window, with: .cancel)
            return check(false, "mac keys R29: the commit sheet opens with the message's keyboard")
        }
        text.insertText("Self-test commit", replacementRange: text.selectedRange())
        pressKey(sheet, code: 36, .command) // ⌘↩
        check(await wait(3) { committed.message == "Self-test commit" } && window.attachedSheet == nil,
              "mac keys R29: ⌘↩ in the commit message commits", committed.message ?? "nothing committed")
        await endSheets(over: window, with: .cancel)
    }

    // MARK: R30

    private static func macKeysSecretsDeleteChecks(_ window: NSWindow) async {
        for (key, name) in [(UInt16(36), "Return"), (UInt16(53), "Escape")] {
            let alert = SecretsView.deleteAlert("SELFTEST_KEY")
            final class Answer { var response: NSApplication.ModalResponse? }
            let answer = Answer()
            alert.beginSheetModal(for: window) { answer.response = $0 }
            guard await wait(3, { window.attachedSheet?.isKeyWindow == true }), let sheet = window.attachedSheet else {
                check(false, "mac keys R30: Secrets › Delete…'s confirm opens")
                continue
            }
            pressKey(sheet, code: key, [])
            check(await wait(3) { answer.response == .alertSecondButtonReturn }, "mac keys R30: \(name) in Secrets › Delete…'s confirm presses Cancel",
                  answer.response.map { "\($0.rawValue)" } ?? "no answer")
            if answer.response == nil { await endSheets(over: window, with: .abort) }
        }
    }
}
#endif
