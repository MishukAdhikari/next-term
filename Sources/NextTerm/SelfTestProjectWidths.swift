import AppKit
import NextTermCore

#if DEBUG
/// A project window resized, its sidebar and its editor's split dragged by hand, then closed: the project opened again
/// comes back at that frame and those widths, though every other window's (the shared ones) were set differently since.
/// Then as after a quit with the Welcome window at launch: the store read afresh from the defaults gives the same frame,
/// and a saved frame too large for the screen comes back made to fit, never at the 1100 by 720 of a new window
/// (ProjectLayoutStore).
extension SelfTest {
    static func projectWidthsChecks(_ c: TerminalWindowController) async {
        guard let app = AppDelegate.shared else { return }
        ProjectLayoutStore.testIsOn = true
        let defaults = UserDefaults.standard
        let saved = (side: app.sidebarSide, position: app.terminalPosition, shares: savedEditorShares(), width: defaults.object(forKey: "sidebarWidth"),
                     visible: app.sidebarVisible)
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-widths-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "# widths\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let path = canonicalPath(folder.path)
        defer {
            ProjectLayoutStore.testIsOn = false
            app.sidebarSide = saved.side
            app.terminalPosition = saved.position
            restoreEditorShares(saved.shares)
            if let width = saved.width { defaults.set(width, forKey: "sidebarWidth") } else { defaults.removeObject(forKey: "sidebarWidth") }
            app.sidebarVisible = saved.visible
            try? FileManager.default.removeItem(at: folder)
        }
        app.sidebarSide = .left
        app.terminalPosition = .right
        app.sidebarVisible = true

        let first = app.openWindow(directory: path, project: path)
        guard let window = first.window, await wait(5, { window.isVisible }) else { return check(false, "project widths: the project's window opens") }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        _ = await wait(3) { window.isKeyWindow }
        guard let visible = window.screen?.visibleFrame else { return check(false, "project widths: the window is on a screen") }
        let wanted = NSRect(x: visible.minX + 40, y: visible.minY + 30, width: min(1000, visible.width - 80), height: min(660, visible.height - 60))
        window.setFrame(wanted, display: true)
        first.applyLayout()
        first.openFile(folder.appendingPathComponent("README.md"))
        window.layoutIfNeeded()

        // By hand: the sidebar's edge 60 points out, the line between editor and terminal 80 points in.
        let outer = first.outerSplitView
        let edge = outer.convert(NSPoint(x: first.sidebar.frame.maxX + outer.dividerThickness / 2, y: outer.bounds.midY), to: nil)
        let sidebarBefore = first.sidebar.frame.width
        await drag(in: window, from: edge, to: NSPoint(x: edge.x + 60, y: edge.y), steps: 4)
        window.layoutIfNeeded()
        let area = first.editorArea
        guard let work = area.superview as? NSSplitView else { return check(false, "project widths: the work area is a split view") }
        let line = work.convert(NSPoint(x: area.frame.maxX + work.dividerThickness / 2, y: work.bounds.midY), to: nil)
        let editorBefore = area.frame.width
        await drag(in: window, from: line, to: NSPoint(x: line.x - 80, y: line.y), steps: 4)
        window.layoutIfNeeded()
        let dragged = abs(first.sidebar.frame.width - (sidebarBefore + 60)) <= 3 && abs(area.frame.width - (editorBefore - 80)) <= 3
        if !dragged && displayAsleep {
            note("project widths: the drags did not arrive, the display is asleep; checking the frame only")
        } else {
            check(dragged, "project widths: a hand's drags move the sidebar's edge and the editor's line",
                  "sidebar \(sidebarBefore) → \(first.sidebar.frame.width), editor \(editorBefore) → \(area.frame.width)")
        }
        let kept = (frame: window.frame, sidebar: first.sidebar.frame.width, share: area.frame.width / work.bounds.width)
        let entry = ProjectLayoutStore.entry(for: path)
        check(dragged ? entry?.sidebarWidth.map { abs($0 - kept.sidebar) <= 1 } == true && entry?.editorShareSideBySide != nil : true,
              "project widths: the drags are kept as the project's own", "\(String(describing: entry))")

        // Every other window's widths set otherwise since: the project's own win.
        defaults.set(200.0, forKey: "sidebarWidth")
        app.setEditorFraction(0.7, sideBySide: true)
        window.close()
        _ = await wait(3) { !window.isVisible }
        check(ProjectLayoutStore.entry(for: path)?.frame.map { NSEqualRects($0, kept.frame) } == true,
              "project widths: the frame it closed at is kept", "\(String(describing: ProjectLayoutStore.entry(for: path)?.frame)) vs \(kept.frame)")

        let second = app.openWindow(directory: path, project: path)
        guard let again = second.window, await wait(5, { again.isVisible }) else { return check(false, "project widths: the project opens again") }
        second.openFile(folder.appendingPathComponent("README.md"))
        again.layoutIfNeeded()
        let shown = (frame: again.frame, sidebar: second.sidebar.frame.width,
                     share: (second.editorArea.superview as? NSSplitView).map { second.editorArea.frame.width / $0.bounds.width } ?? 0)
        check(NSEqualRects(shown.frame, kept.frame), "project widths: the project opened again comes back at the frame it closed at",
              "\(shown.frame) vs \(kept.frame)")
        if dragged {
            check(abs(shown.sidebar - kept.sidebar) <= 2 && abs(shown.share - kept.share) <= 0.02,
                  "project widths: and at its own sidebar width and editor split, not the ones set since in other windows",
                  "sidebar \(shown.sidebar) vs \(kept.sidebar), share \(shown.share) vs \(kept.share)")
        }
        if dragged { await projectWidthsRestoreChecks(second, kept: kept.sidebar) }
        again.close()
        _ = await wait(3) { !again.isVisible }

        // As after a quit: read afresh from the defaults (the Welcome window at launch never restores the session).
        let reread = ProjectLayouts(propertyList: defaults.dictionary(forKey: ProjectLayouts.key)).entry(for: path)
        check(reread?.frame.map { NSEqualRects($0, kept.frame) } == true, "project widths: the frame reads back from the defaults as a relaunch reads it")
        // A frame saved on a screen gone since, larger than any screen: made to fit the main one, its size kept as far as it goes.
        ProjectLayoutStore.update(path) { (entry: inout ProjectLayouts.Entry) in
            entry.frame = CGRect(x: -20_000, y: 0, width: 30_000, height: 20_000)
            entry.screen = "A display gone since"
        }
        let third = app.openWindow(directory: path, project: path)
        if let fitted = third.window, await wait(5, { fitted.isVisible }) {
            let main = NSScreen.screens.first?.visibleFrame ?? .zero
            check(abs(fitted.frame.width - main.width) <= 1 && abs(fitted.frame.height - main.height) <= 1 && main.contains(fitted.frame.insetBy(dx: 1, dy: 1)),
                  "project widths: a frame from a screen gone since opens made to fit the main screen, not at a new window's size",
                  "\(fitted.frame) on \(main)")
            fitted.close()
        }
    }

    /// The session restore builds the window from a snapshot and sets its frame after the controller laid out its
    /// sidebar at the init size: the project's sidebar comes back at its own width there too.
    private static func projectWidthsRestoreChecks(_ shown: TerminalWindowController, kept: CGFloat) async {
        let header = SessionSnapshot.Header(launchID: UUID(), generation: 1, clean: true, savedAt: Date())
        let snapshot = SessionSnapshot(header: header, windows: SessionCapture.windows([shown]))
        let nothing = SessionLookup(read: { (_: AgentKind, _: String, _: Date) -> [AgentSession] in [] },
                                    newest: { (_: AgentKind, _: String, _: Date, _: Set<String>) -> AgentSession? in nil })
        let world = RestorePlanner.World(home: NSHomeDirectory(), checkFolder: { (_: String) -> FolderCheck in .found },
                                         resumeFacts: { (_: SessionSnapshot.Evidence, _: String?, _: [String]) -> ResumeFacts in
                                             ResumeFacts()
                                         }, sessions: nothing)
        let plans: [PanePlan] = RestorePlanner.plan(snapshot, kind: .quit, quitConsent: true, world: world)
        let built: RestoreBuild.Built = RestoreBuild.build(snapshot, planned: RestorePlanning.Planned(plans: plans, folders: [:]),
                                                           scrollback: [:], savedAt: nil)
        guard let restored = built.windows.first, let window = restored.window else {
            return check(false, "project widths: the restore builds the project's window", "\(built.windows.count)")
        }
        window.layoutIfNeeded()
        let width = restored.sidebar.frame.width
        check(abs(width - kept) <= 2, "project widths: a session restore brings the project's sidebar back at its own width",
              "sidebar \(width) vs \(kept)")
        for c in built.windows {
            c.window?.close()
            _ = await wait(3) { c.window?.isVisible != true }
        }
    }
}
#endif
