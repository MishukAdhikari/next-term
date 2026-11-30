import AppKit
import NextTermCore

/// The project tree's Cut, Copy, Paste and Duplicate, Rename Project…, and File › New File's Untitled tab, done as a
/// hand does: a right-click on a row and the item chosen, the Edit menu's commands with the tree holding the keyboard,
/// the sheet's field typed in, the "No project open" row clicked (NEXTTERM_SELFTEST_ONLY=filePolish).
extension SelfTest {
    static func filePolishChecks(_ c: TerminalWindowController) async {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: canonicalPath(NSTemporaryDirectory())).appendingPathComponent("nt-file-polish-\(getpid())")
        defer { try? fm.removeItem(at: base) }
        let proj = base.appendingPathComponent("polish-app")
        let docs = proj.appendingPathComponent("docs")
        try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try? "alpha\n".write(to: proj.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "# guide\n".write(to: docs.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)

        guard let (window, sidebar) = await newFileWindow(proj, "for cut, copy, paste and duplicate"),
              let w = AppDelegate.shared.controllers.first(where: { $0.window === window }) else { return }
        defer { ProjectNames.set(nil, for: proj.path) }
        sidebar.reveal(docs.appendingPathComponent("guide.md").path)
        _ = await wait(5) { newFileRow(sidebar, docs.appendingPathComponent("guide.md")) >= 0 }
        await pause(1)

        // Duplicate from the row's menu: "a copy.txt" beside it, its name edited; Escape keeps it.
        let a = proj.appendingPathComponent("a.txt"), copyOfA = proj.appendingPathComponent("a copy.txt")
        switch await choose("Duplicate", inMenuOf: a, sidebar) {
        case .chosen:
            check(await wait(3) { fm.fileExists(atPath: copyOfA.path) }, "duplicate: “a copy.txt” is made beside “a.txt”",
                  (try? fm.contentsOfDirectory(atPath: proj.path).sorted().joined(separator: ", ")) ?? "")
            check((try? String(contentsOf: copyOfA, encoding: .utf8)) == "alpha\n", "duplicate: with the same text")
            let state = nameEdit(sidebar, copyOfA)
            check(state == "editing", "duplicate: the copy is selected and its name edited, as a new file's is", state)
            press(sidebar, "\u{1b}", 53)
            check(await wait(2) { !editingAName(sidebar) && fm.fileExists(atPath: copyOfA.path) }, "duplicate: Escape keeps “a copy.txt”")
        case .skipped: note("duplicate: skipped, another app kept taking the front and closing the menu")
        case .failed: check(false, "duplicate: chosen in the row's right-click menu")
        }

        // The Edit menu's Copy and Paste with the tree holding the keyboard: into a folder, then beside the original.
        func select(_ url: URL) -> Bool {
            let row = newFileRow(sidebar, url)
            guard row >= 0 else { return false }
            sidebar.outline.selectRowIndexes([row], byExtendingSelection: false)
            window.makeFirstResponder(sidebar.outline)
            return true
        }
        func editItem(_ title: String) -> NSMenuItem? {
            let edit = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
            edit?.update()
            return edit?.items.first { $0.title == title }
        }
        window.makeKeyAndOrderFront(nil)
        if select(a) {
            check(editItem("Copy")?.isEnabled == true, "copy: Edit › Copy is on while the tree has a file selected")
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: editItem("Copy"))
            let board = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            check(board.map { canonicalPath($0.path) } == [canonicalPath(a.path)], "copy: the file is on the pasteboard, as Finder's Copy puts it",
                  board.map(\.path).joined(separator: ", "))
            _ = select(docs)
            check(editItem("Paste")?.isEnabled == true, "paste: Edit › Paste is on with a file on the pasteboard")
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: editItem("Paste"))
            check(await wait(3) { fm.fileExists(atPath: docs.appendingPathComponent("a.txt").path) }, "paste: into the selected folder")
            check(fm.fileExists(atPath: a.path), "paste: a copied file stays where it was")
            if select(a) {
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: editItem("Paste"))
                check(await wait(3) { fm.fileExists(atPath: proj.appendingPathComponent("a copy 2.txt").path) },
                      "paste: beside its original, a copy is “a copy 2.txt” (“a copy.txt” is taken)",
                      (try? fm.contentsOfDirectory(atPath: proj.path).sorted().joined(separator: ", ")) ?? "")
            }
        } else {
            check(false, "copy: “a.txt” is in the tree")
        }

        // Cut, then Paste: moved, once.
        let guide = docs.appendingPathComponent("guide.md")
        if select(guide) {
            NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: editItem("Cut"))
            _ = select(a)
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: editItem("Paste"))
            check(await wait(3) { fm.fileExists(atPath: proj.appendingPathComponent("guide.md").path) && !fm.fileExists(atPath: guide.path) },
                  "cut: Paste moves the file into the folder of the selected one")
        } else {
            check(false, "cut: “guide.md” is in the tree")
        }

        // Rename Project… on the project's own row: the name typed in the sheet shows in the title and the top row.
        if let root = sidebar.root {
            switch await choose("Rename Project…", inMenuOf: URL(fileURLWithPath: root.path), sidebar) {
            case .chosen:
                if await wait(3, { window.attachedSheet != nil }), let sheet = window.attachedSheet,
                   let field = sheet.contentView.flatMap({ allSubviews(of: $0) })?.compactMap({ $0 as? NSTextField }).first(where: \.isEditable),
                   let rename = sheet.contentView.flatMap({ allSubviews(of: $0) })?.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Rename" }) {
                    check(field.stringValue == "polish-app", "rename project: the sheet starts with the folder's name", field.stringValue)
                    field.stringValue = "Polish Studio"
                    rename.performClick(nil)
                    check(await wait(2) { ProjectNames.name(of: proj.path) == "Polish Studio" }, "rename project: the name is kept")
                    check(await wait(2) { window.title.hasPrefix("Polish Studio") && w.windowName == "Polish Studio" },
                          "rename project: the window's title starts with it", window.title)
                    let cell = sidebar.outline.view(atColumn: 0, row: 0, makeIfNecessary: false) as? FileCellView
                    let top = cell.flatMap { allSubviews(of: $0) }?.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ") ?? ""
                    check(top.contains("Polish Studio"), "rename project: the tree's top row shows it, its path beside it", top)
                    check(fm.fileExists(atPath: proj.path), "rename project: the folder keeps its name on disk")
                    ProjectNames.set(nil, for: proj.path)
                    AppDelegate.shared.projectNameChanged(proj.path)
                    check(await wait(2) { !window.title.hasPrefix("Polish Studio") }, "rename project: with no name, the folder's again", window.title)
                } else {
                    check(false, "rename project: a sheet with the name and Rename")
                    window.attachedSheet.map { window.endSheet($0) }
                }
            case .skipped: note("rename project: skipped, another app kept taking the front and closing the menu")
            case .failed: check(false, "rename project: chosen in the project row's right-click menu")
            }
        }

        // File › New File: Untitled tabs, numbered; an empty one closes without asking; Save names it.
        let area = w.editorArea
        NSApp.sendAction(#selector(TerminalWindowController.newUntitledFile(_:)), to: w, from: nil)
        let first = area.activeEditor?.document
        check(first?.isUntitled == true && first?.name == "Untitled", "new file: File › New File opens “Untitled”", first?.name ?? "nil")
        check(first.map { !fm.fileExists(atPath: $0.path) } == true, "new file: nothing is written to disk until it is saved")
        first.flatMap { doc in area.editors.first { $0.document === doc } }?.textView.insertText("print('hi')\n", replacementRange: NSRange(location: 0, length: 0))
        check(first?.isDirty == true, "new file: typed in, it has unsaved changes")
        NSApp.sendAction(#selector(TerminalWindowController.newUntitledFile(_:)), to: w, from: nil)
        let second = area.activeEditor
        check(second?.document.name == "Untitled 2", "new file: a second is “Untitled 2”", second?.document.name ?? "nil")
        if let second {
            area.requestClose(second)
            check(await wait(2) { !area.editors.contains { $0 === second } } && window.attachedSheet == nil,
                  "new file: an empty Untitled tab closes without asking")
        }
        if let first {
            let saved = proj.appendingPathComponent("hello.py")
            check(area.write(first, to: saved), "new file: Save writes it where the Save panel said")
            check((try? String(contentsOf: saved, encoding: .utf8)) == "print('hi')\n", "new file: with what was typed")
            let now = area.activeEditor?.document
            check(now?.path == canonicalPath(saved.path) && now?.isDirty == false && now?.isUntitled == false,
                  "new file: its tab is the saved file now, named hello.py", now?.name ?? "nil")
            check(now?.language == "python", "new file: coloured as its name says (python)", now?.language ?? "plain text")
        }
        // A name without an extension is kept as typed.
        NSApp.sendAction(#selector(TerminalWindowController.newUntitledFile(_:)), to: w, from: nil)
        if let doc = area.activeEditor?.document {
            area.activeEditor?.textView.insertText("all:\n\techo hi\n", replacementRange: NSRange(location: 0, length: 0))
            let makefile = proj.appendingPathComponent("Makefile")
            check(area.write(doc, to: makefile) && fm.fileExists(atPath: makefile.path), "new file: saved with no extension, as “Makefile”")
        }
        await screenshot(window, suffix: "-file-polish")
        await closeNewFileWindow(window, c)

        // "No project open": its New File row opens an Untitled tab in that window.
        let home = AppDelegate.shared.openWindow(directory: NSHomeDirectory())
        _ = await wait(20) { home.tabs.first?.status.integrated == true }
        if !home.isSidebarVisible { home.toggleProjectSidebar(nil) }
        if await wait(5, { !home.sidebar.noProject.isHidden && home.sidebar.noProject.window != nil }) {
            home.sidebar.noProject.newFileRow.performClick(nil)
            check(await wait(2) { home.editorArea.activeEditor?.document.isUntitled == true },
                  "no project: New File opens an Untitled tab in the window")
            if let window = home.window { await screenshot(window, suffix: "-no-project-new-file") }
        } else {
            note("no project: the window's tab went into a project, so its sidebar has no “No project open”")
        }
        if let window = home.window { await closeNewFileWindow(window, c) }
    }

    /// Every view under `view`.
    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }
}
