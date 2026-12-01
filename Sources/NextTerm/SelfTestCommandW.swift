#if DEBUG
import AppKit
import NextTermCore

/// ⌘W through the real main menu closes what is in front, innermost first (CommandW): a popover, a sheet's Cancel, a
/// panel with or without a close box, a window of Next Term's own; and only with the project window itself in front the
/// editor's file or the terminal's tab, never a tab behind something else.
extension SelfTest {
    static func commandWChecks(_ c: TerminalWindowController) async {
        guard let window = c.window else { return check(false, "⌘W: the project window is there") }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-commandw-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.txt")
        try? "one\ntwo\n".write(to: file, atomically: true, encoding: .utf8)

        func front(_ w: NSWindow) async -> Bool {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return await wait(2) { NSApp.keyWindow === w }
        }
        /// ⌘W as the keyboard sends it to the menu bar; whether a menu item took it.
        func commandW() -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: "w",
                                               charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        /// The project's tabs, its editor's files and the one in front, which nothing in front of the window may close.
        func behind() -> String {
            let files = c.editorArea.editors.map { $0.document.path }.joined(separator: ", ")
            return "\(c.tabs.count) tabs, files [\(files)], active \(c.editorArea.activeEditor?.document.path ?? "none")"
        }

        // The project window behind with a file open in its editor, which keeps the keyboard there.
        _ = await front(window)
        c.openFile(file)
        _ = await wait(3) { c.editorArea.activeEditor != nil }
        let notes = canonicalPath(file.path)
        let before = behind()
        check(c.editorArea.activeEditor?.document.path == notes, "⌘W: notes.txt is the editor's file in front before the checks", before)

        // A window of Next Term's own with a close box (Skills): it closes.
        SkillsWindowController.show()
        if let skills = SkillsWindowController.shared?.window, await front(skills) {
            let handled = commandW()
            let closed = await wait(2) { !skills.isVisible }
            check(handled && closed && behind() == before, "⌘W: closes the Skills window, nothing behind it",
                  "handled \(handled), closed \(closed), \(before) → \(behind())")
            if skills.isVisible { skills.close() }
        } else {
            check(false, "⌘W: the Skills window comes to the front")
        }

        // A panel with a close box over the project window (Find in Files): key, never main, so AppKit hands ⌘W to the
        // project window behind; the panel is what closes.
        _ = await front(window)
        c.findInFiles(nil)
        if let finder = c.finder.window, await wait(2, { finder.isVisible }), await front(finder) {
            let mainIsProject = NSApp.mainWindow === window
            let handled = commandW()
            let closed = await wait(2) { !finder.isVisible }
            check(handled && closed && behind() == before, "⌘W: closes Find in Files, not the file or tab behind it",
                  "main is the project \(mainIsProject), handled \(handled), closed \(closed), \(before) → \(behind())")
            if finder.isVisible { finder.close() }
        } else {
            check(false, "⌘W: Find in Files opens over the project window")
        }

        // A panel with no close box (Go to Anything): it closes as Escape closes it.
        _ = await front(window)
        GoToAnythingPanel.toggle(from: c)
        if let panel = GoToAnythingPanel.open, await wait(2, { NSApp.keyWindow === panel }) {
            let handled = commandW()
            let closed = await wait(2) { GoToAnythingPanel.open == nil && !panel.isVisible }
            check(handled && closed && behind() == before, "⌘W: closes Go to Anything, a panel with no close box, and nothing behind it",
                  "handled \(handled), closed \(closed), \(before) → \(behind())")
            if let open = GoToAnythingPanel.open { open.close() }
        } else {
            check(false, "⌘W: Go to Anything opens")
        }

        // A borderless popup over the project window (Go to File): it closes, the editor's file stays.
        _ = await front(window)
        c.goToFile(nil)
        if await wait(2, { c.fileFinder.isVisible && NSApp.keyWindow !== window }) {
            let handled = commandW()
            let closed = await wait(2) { !c.fileFinder.isVisible }
            check(handled && closed && behind() == before, "⌘W: closes Go to File, not the file under it",
                  "handled \(handled), closed \(closed), \(before) → \(behind())")
            if c.fileFinder.isVisible { c.fileFinder.close() }
        } else {
            check(false, "⌘W: Go to File opens", "visible \(c.fileFinder.isVisible)")
        }

        // A popover over the project window: it closes, the project's tab and file stay.
        _ = await front(window)
        let popover = NSPopover()
        let content = NSViewController()
        let field = NSTextField(string: "")
        field.frame = NSRect(x: 12, y: 12, width: 200, height: 22)
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 46))
        content.view.addSubview(field)
        popover.contentViewController = content
        popover.behavior = .transient
        if let anchor = window.contentView {
            popover.show(relativeTo: NSRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 1, height: 1), of: anchor, preferredEdge: .maxY)
            if let shown = content.view.window { shown.makeKey(); shown.makeFirstResponder(field) }
        }
        // With the keyboard (Agent Peek, a review note) or without it (Secrets' reveal), the popover is what closes.
        if await wait(2, { popover.isShown }) {
            _ = await wait(1) { NSApp.keyWindow === content.view.window }
            let keyed = NSApp.keyWindow === content.view.window
            let handled = commandW()
            let closed = await wait(2) { !popover.isShown }
            check(handled && closed && behind() == before, "⌘W: closes a popover in front, not the tab or file behind it",
                  "keyboard in it \(keyed), handled \(handled), closed \(closed), \(before) → \(behind())")
        } else {
            check(false, "⌘W: a popover opens", "shown \(popover.isShown)")
        }
        if popover.isShown { popover.close() }

        // A sheet (Rename Project…): ⌘W is its Cancel, the name stays, nothing behind it closes.
        _ = await front(window)
        if let root = c.sidebar.root?.path {
            let name = ProjectNames.name(of: root)
            c.sidebar.renameProject()
            if await wait(2, { window.attachedSheet != nil && NSApp.keyWindow === window.attachedSheet }) {
                if let sheet = window.attachedSheet, let typed = sheet.firstResponder as? NSTextView { typed.string = "Renamed by ⌘W" }
                let handled = commandW()
                let cancelled = await wait(2) { window.attachedSheet == nil }
                check(handled && cancelled && ProjectNames.name(of: root) == name && behind() == before,
                      "⌘W: cancels the Rename Project sheet, the name unchanged, nothing behind it closed",
                      "handled \(handled), cancelled \(cancelled), name \(ProjectNames.name(of: root) ?? "none"), \(before) → \(behind())")
            } else {
                check(false, "⌘W: the Rename Project sheet opens")
            }
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            _ = ProjectNames.set(name, for: root)
        } else {
            note("⌘W: no project in the sidebar, the sheet check skipped")
        }

        // An alert sheet whose Cancel holds Return, not Escape (a destructive choice first): ⌘W still presses Cancel.
        _ = await front(window)
        let alert = NSAlert()
        alert.messageText = "⌘W self-test"
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        var answer: NSApplication.ModalResponse?
        alert.beginSheetModal(for: window) { answer = $0 }
        if await wait(2, { window.attachedSheet === alert.window && NSApp.keyWindow === alert.window }) {
            let handled = commandW()
            let cancelled = await wait(2) { answer != nil }
            check(handled && answer == .alertSecondButtonReturn && behind() == before,
                  "⌘W: presses Cancel on an alert whose Cancel holds Return, not the destructive choice, nothing behind it closed",
                  "handled \(handled), cancelled \(cancelled), answer \(answer.map { "\($0.rawValue)" } ?? "none"), \(before) → \(behind())")
        } else {
            check(false, "⌘W: the alert sheet opens")
        }
        if let sheet = window.attachedSheet { window.endSheet(sheet) }

        // The project window itself, the editor's file with the keyboard: that file closes, every terminal tab stays.
        _ = await front(window)
        let tabs = c.tabs.count
        let path = notes
        func fileOpen() -> Bool { c.editorArea.editors.contains { $0.document.path == path } }
        c.openFile(file)
        if let view = c.editorArea.activeEditor?.textView { window.makeFirstResponder(view) }
        let editing = c.isEditorFocused && c.editorArea.activeEditor?.document.path == path
        let fileHandled = commandW()
        let fileClosed = await wait(2) { !fileOpen() }
        check(editing && fileHandled && fileClosed && c.tabs.count == tabs, "⌘W: with the editor's keyboard, closes that file and no terminal tab",
              "editing \(editing), handled \(fileHandled), closed \(fileClosed), key \(NSApp.keyWindow?.title ?? "none"), tabs \(tabs) → \(c.tabs.count)")

        // The terminal's keyboard: only that tab closes.
        let extra = c.addTab(directory: folder.path)
        _ = await wait(20) { extra.status.integrated }
        _ = await front(window)
        window.makeFirstResponder(extra.view)
        let count = c.tabs.count
        let tabHandled = commandW()
        let tabClosed = await wait(3) { !c.tabs.contains { $0 === extra } }
        check(tabHandled && tabClosed && c.tabs.count == count - 1, "⌘W: with a terminal's keyboard, closes only that tab",
              "handled \(tabHandled), closed \(tabClosed), tabs \(count) → \(c.tabs.count)")
        if c.tabs.contains(where: { $0 === extra }) { c.remove(extra) }
        if let first = c.tabs.first { window.makeFirstResponder(first.view) }
    }
}
#endif
