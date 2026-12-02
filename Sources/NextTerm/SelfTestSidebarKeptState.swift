#if DEBUG
import AppKit
import NextTermCore

/// The project sidebar as the person left it (SidebarKeptState) and at the text size they chose (SidebarSizing), in a
/// made-up project of its own with a package.json script (so the Run group shows) and two nested folders. Run alone with
/// NEXTTERM_SELFTEST_ONLY=sidebarKeptState or NEXTTERM_SELFTEST_ONLY=sidebarTextSize.
extension SelfTest {
    private static func sidebarProject(_ name: String) -> URL {
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: canonicalPath(NSTemporaryDirectory())).appendingPathComponent("nt-selftest-\(name)-\(getpid())")
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder.appendingPathComponent("src/app"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try? "// app\n".write(to: folder.appendingPathComponent("src/app/main.js"), atomically: true, encoding: .utf8)
        try? #"{"name": "kept", "scripts": {"hello": "echo KEPT"}}"#
            .write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        return folder
    }

    private static func node(_ sidebar: ProjectSidebarView, _ relative: String) -> FileNode? {
        guard let root = sidebar.root else { return nil }
        return root.node(at: root.path + "/" + relative)
    }

    private static func isOpen(_ sidebar: ProjectSidebarView, _ relative: String) -> Bool {
        node(sidebar, relative).map { sidebar.outline.isItemExpanded($0) } ?? false
    }

    /// Closes the Run group and opens src and src/app as a person's clicks do, closes the window, and opens the project
    /// in a new window: the group is closed and both folders open, a kept folder that is gone is passed over, and the
    /// new window's own opens change nothing kept.
    static func sidebarKeptStateChecks(_ c: TerminalWindowController) async {
        guard let app = AppDelegate.shared else { return }
        SidebarKeptStateStore.testIsOn = true
        let folder = sidebarProject("kept")
        let path = folder.path
        SidebarKeptStateStore.update(path) { (entry: inout SidebarKeptState.Entry) in entry = SidebarKeptState.Entry() }
        defer {
            SidebarKeptStateStore.update(path) { (entry: inout SidebarKeptState.Entry) in entry = SidebarKeptState.Entry() }
            SidebarKeptStateStore.testIsOn = false
            try? FileManager.default.removeItem(at: folder)
        }

        let first = app.openWindow(directory: path, project: path)
        if !first.isSidebarVisible { first.toggleProjectSidebar(nil) }
        let sidebar = first.sidebar
        let shown = await wait(15) { sidebar.runGroup.hasRows && sidebar.outline.isItemExpanded(sidebar.runGroup) }
        check(shown, "kept state: the Run group shows, open, in a project never seen")
        check(SidebarKeptStateStore.entry(for: path) == nil, "kept state: a group opening by itself keeps nothing")

        // As a person's clicks do: the same path as a row's arrow, nothing announced.
        sidebar.toggle(sidebar.runGroup)
        guard let src = node(sidebar, "src") else { return check(false, "kept state: src is in the tree") }
        sidebar.toggle(src)
        _ = await wait(5) { isOpen(sidebar, "src") && node(sidebar, "src/app") != nil }
        if let app = node(sidebar, "src/app") { sidebar.toggle(app) }
        let clicked = await wait(5) { isOpen(sidebar, "src/app") && !sidebar.outline.isItemExpanded(sidebar.runGroup) }
        check(clicked, "kept state: the Run group closes and src and src/app open as clicked")
        let written = await wait(3) { SidebarKeptStateStore.entry(for: path)?.openFolders == ["src", "src/app"] }
        let entry = SidebarKeptStateStore.entry(for: path)
        check(written && entry?.closedGroups == [.run], "kept state: the person's own close and opens are kept a moment later",
              "\(String(describing: entry))")

        // A folder kept open that is gone since: passed over.
        SidebarKeptStateStore.update(path) { (entry: inout SidebarKeptState.Entry) in entry.openFolders.append("gone") }
        let before = SidebarKeptStateStore.entry(for: path)
        first.window?.close()
        _ = await wait(3) { first.window?.isVisible != true }

        let second = app.openWindow(directory: path, project: path)
        if !second.isSidebarVisible { second.toggleProjectSidebar(nil) }
        let again = second.sidebar
        let restored = await wait(15) {
            again.runGroup.hasRows && isOpen(again, "src") && isOpen(again, "src/app")
        }
        let groupClosed = again.outline.row(forItem: again.runGroup) >= 0 && !again.outline.isItemExpanded(again.runGroup)
        check(restored && groupClosed, "kept state: a new window opens the project as the person left it: Run closed, src and src/app open",
              "run open \(again.outline.isItemExpanded(again.runGroup)), src \(isOpen(again, "src")), src/app \(isOpen(again, "src/app"))")
        check(!isOpen(again, "docs"), "kept state: a folder never opened stays closed")
        try? await Task.sleep(nanoseconds: 700_000_000) // past the moment a write would wait
        let after = SidebarKeptStateStore.entry(for: path)
        check(after?.closedGroups == before?.closedGroups && after?.openFolders == before?.openFolders,
              "kept state: the new window's own opens, and the folder that is gone, change nothing kept", "\(String(describing: after))")
        second.window?.close()
        _ = await wait(3) { second.window?.isVisible != true }
    }

    /// At Small, Medium and Large the tree's rows are their size's height and every visible row's text fits it; Large is
    /// taller than Medium. Medium is the sidebar as designed, whatever size macOS gives its own sidebars.
    static func sidebarTextSizeChecks(_ c: TerminalWindowController) async {
        guard let app = AppDelegate.shared else { return }
        let saved = SidebarSizing.scale
        let folder = sidebarProject("sizes")
        defer {
            SidebarSizing.scale = saved
            try? FileManager.default.removeItem(at: folder)
        }
        let w = app.openWindow(directory: folder.path, project: folder.path)
        if !w.isSidebarVisible { w.toggleProjectSidebar(nil) }
        let sidebar = w.sidebar
        _ = await wait(15) { sidebar.runGroup.hasRows && sidebar.outline.numberOfRows > 3 }
        if let src = node(sidebar, "src") { sidebar.toggle(src) }
        _ = await wait(5) { isOpen(sidebar, "src") }

        var heights: [SidebarTextScale: CGFloat] = [:]
        for scale in [SidebarTextScale.small, .medium, .large] {
            SidebarSizing.scale = scale
            sidebar.layoutSubtreeIfNeeded()
            let outline = sidebar.outline
            outline.layoutSubtreeIfNeeded()
            let sizes = SidebarSizing.current
            var problems: [String] = []
            var looked = 0
            for row in 0..<outline.numberOfRows {
                let rect = outline.rect(ofRow: row)
                if abs(rect.height - sizes.row) > 0.5 { problems.append("row \(row) is \(rect.height) high") }
                guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { continue }
                cell.layoutSubtreeIfNeeded()
                looked += 1
                for field in cell.subviews.compactMap({ $0 as? NSTextField }) where !field.isHidden && !field.stringValue.isEmpty {
                    if field.intrinsicContentSize.height > rect.height + 0.5 {
                        problems.append("row \(row): \"\(field.stringValue)\" needs \(field.intrinsicContentSize.height)")
                    }
                }
            }
            heights[scale] = outline.rect(ofRow: 0).height
            check(looked > 3 && problems.isEmpty, "sidebar text size: at \(scale.title) every row is \(sizes.row) high and its text fits",
                  problems.first ?? "\(looked) rows")
            check(isOpen(sidebar, "src") && sidebar.outline.isItemExpanded(sidebar.runGroup),
                  "sidebar text size: at \(scale.title) what was open stays open")
        }
        check((heights[.large] ?? 0) > (heights[.medium] ?? 0) && (heights[.medium] ?? 0) > (heights[.small] ?? .infinity) - 0.5,
              "sidebar text size: Large rows are taller than Medium, Medium no shorter than Small", "\(heights)")
        SidebarSizing.scale = .medium
        let medium = SidebarSizing.current
        check(medium == SidebarTextSizes(scale: .medium) && medium.name == 12.5 && medium.row == 24,
              "sidebar text size: Medium is the sidebar as designed, whatever macOS's own sidebar size (\(SidebarSizing.systemSize.title))")
        w.window?.close()
        _ = await wait(3) { w.window?.isVisible != true }
    }
}
#endif
