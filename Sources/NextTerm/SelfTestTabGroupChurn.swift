import AppKit
import NextTermCore

#if DEBUG
/// The tab in front of a merged window read while the group changes. Part of NEXTTERM_SELFTEST_ONLY=windowTabs.
extension SelfTest {
    /// A no-regression run, not a repro of the 1.0.4 abort (AppKit's _selectedWindow asserting on an NSNotFound index):
    /// the public calls driven here (merge, tear off, bring to the front, close) have not been seen to leave a group in
    /// that state, so the old unguarded read may pass this too. It shows that list_tabs, asked over and over a main-queue
    /// block at a time as the MCP socket runs it, answers throughout, that "behind" names every tab but the one in front
    /// once the group has settled, how many reads were skipped (TabGroupSelection.skipped), including straight after a
    /// restore's insertWindow, and, with the unanswered state stood in for, what the skip path answers and that a tab
    /// change seen then acts only once AppKit can answer again.
    static func tabGroupChurnChecks(_ c: TerminalWindowController) async {
        let app: AppDelegate = AppDelegate.shared
        guard let host = c.window, await bringToFront(host), NSApp.isActive else {
            return note("tab group churn checks skipped: Next Term isn't the app in front")
        }
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-churn-\(getpid())")
        let names: [String] = ["churn-a", "churn-b"]
        for name in names { try? FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true) }
        let saved: (mode: NSWindow.TabbingMode, id: String) = (host.tabbingMode, host.tabbingIdentifier)
        host.tabbingMode = .automatic // made while windows were kept apart
        host.tabbingIdentifier = WindowTabbing.projectIdentifier
        var made: [TerminalWindowController] = []
        // Asked from a timer in every run loop mode (tab drags and animations included), each ask its own main-queue block.
        let tally = ChurnTally()
        let asker = Timer(timeInterval: 0.004, repeats: true) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    tally.asked += 1
                    MCPControl.call("list_tabs", [:], caller: nil) { result in
                        tally.answered += 1
                        if result.isError, tally.failed.count < 3 { tally.failed.append(String(result.text.prefix(200))) }
                    }
                    // The other readers of the tab in front, as the window ticker, a save and the keyboard's repair ask.
                    _ = UsersWindow.key
                    _ = SessionCapture.signature(AppDelegate.shared.controllers)
                    for controller in AppDelegate.shared.controllers { _ = controller.window?.shownWindow }
                }
            }
        }
        RunLoop.main.add(asker, forMode: .common)
        defer {
            asker.invalidate()
            for controller in made where !controller.hasClosed {
                if controller.window?.tabGroup?.windows.count ?? 0 > 1 { controller.window?.moveTabToNewWindow(nil) }
                for tab in controller.tabs { controller.remove(tab) } // its last tab takes the window
            }
            if host.tabGroup?.windows.count ?? 0 > 1 { host.moveTabToNewWindow(nil) }
            host.tabbingMode = saved.mode
            host.tabbingIdentifier = saved.id
            c.titleBarChanged(force: true)
            try? FileManager.default.removeItem(at: root)
        }

        /// "behind" for each of these windows as list_tabs has it now, by project name.
        func behind() async -> [String: Bool] {
            await withCheckedContinuation { (done: CheckedContinuation<[String: Bool], Never>) in
                MCPControl.call("list_tabs", [:], caller: nil) { result in
                    let object = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any]
                    let windows: [[String: Any]] = object?["windows"] as? [[String: Any]] ?? []
                    var found: [String: Bool] = [:]
                    for window in windows {
                        guard let name = window["name"] as? String, names.contains(name) else { continue }
                        found[name] = window["behind"] as? Bool ?? false
                    }
                    done.resume(returning: found)
                }
            }
        }
        /// The tab in front as AppKit answers it now; nil when it could not (never the remembered one).
        func answered(_ group: NSWindowTabGroup) -> NSWindow? {
            let read = group.selectedWindowRead
            return read.known ? read.window : nil
        }
        /// After a change has settled: only `front`, the window this test brought to the front, is not behind, and AppKit
        /// itself names it in front.
        func settled(_ step: String, front: TerminalWindowController, merged: [TerminalWindowController]) async {
            let all: Bool = await wait(3) {
                guard let group = front.window?.tabGroup else { return false }
                return group.windows.count == merged.count + 1 && answered(group) === front.window
            }
            let seen: [String: Bool] = await behind()
            let wanted: [String: Bool] = Dictionary(uniqueKeysWithValues: merged.compactMap { (controller: TerminalWindowController) -> (String, Bool)? in
                controller.project.map { (($0 as NSString).lastPathComponent, controller !== front) }
            })
            let directly: Bool = merged.allSatisfy { ($0.window?.isBackgroundTab ?? false) == ($0 !== front) }
            check(all && seen == wanted && directly, "tab group churn: \(step), list_tabs says which merged window is behind",
                  "settled \(all), behind \(seen) of \(wanted), isBackgroundTab right \(directly)")
        }

        for name in names {
            let path: String = root.appendingPathComponent(name).path
            made.append(app.openWindow(directory: path, project: path))
        }
        _ = await wait(20) { made.allSatisfy { $0.tabs.first?.status.integrated == true } }
        guard made.count == 2, let first = made[0].window, let second = made[1].window else {
            return check(false, "tab group churn: two project windows open")
        }
        let (a, b): (TerminalWindowController, TerminalWindowController) = (made[0], made[1])
        let skippedBefore: Int = TabGroupSelection.skipped

        for round in 1...3 {
            // Both merge in at once, the last in front; no wait between, as a restore merges them.
            host.addTabbedWindow(first, ordered: .above)
            host.addTabbedWindow(second, ordered: .above)
            second.makeKeyAndOrderFront(nil)
            await settled("round \(round), merged with the last in front", front: b, merged: [a, b])
            // Another tab to the front, then the tab in front torn off and merged back straight away.
            host.tabGroup?.selectedWindow = first
            await settled("round \(round), another tab brought to the front", front: a, merged: [a, b])
            first.moveTabToNewWindow(nil)
            host.mergeAllWindows(nil)
            await pause(0.3)
            // Each torn off again, one after the other with no wait, then all merged.
            second.moveTabToNewWindow(nil)
            first.moveTabToNewWindow(nil)
            await pause(0.2)
            host.makeKeyAndOrderFront(nil)
            host.mergeAllWindows(nil)
            _ = await wait(3) { host.tabGroup?.windows.count == 3 }
            host.tabGroup?.selectedWindow = second
            await settled("round \(round), torn off and merged again", front: b, merged: [a, b])
            if round < 3 { second.moveTabToNewWindow(nil); first.moveTabToNewWindow(nil); await pause(0.2) }
        }
        // As a restore merges: each window inserted and the tab in front set, read in the same main-queue block.
        second.moveTabToNewWindow(nil)
        first.moveTabToNewWindow(nil)
        await pause(0.2)
        var restoreSkips: Int = 0
        if let group = host.tabGroup {
            for window in [first, second] {
                let before: Int = TabGroupSelection.skipped
                group.insertWindow(window, at: min(1, group.windows.count))
                _ = group.safeSelectedWindow
                group.selectedWindow = window // the last inserted, `second`, ends in front
                _ = group.safeSelectedWindow
                restoreSkips += TabGroupSelection.skipped - before
            }
        }
        await settled("merged as a restore merges", front: b, merged: [a, b])
        let beforeStandIn: Int = TabGroupSelection.skipped
        await unansweredFrontChecks(host: host, a: a, b: b)
        let standInSkips: Int = TabGroupSelection.skipped - beforeStandIn

        // Closed while merged: first the tab in front, then one behind.
        a.window.map { host.tabGroup?.selectedWindow = $0 }
        await pause(0.1)
        for tab in a.tabs { a.remove(tab) }
        _ = await wait(3) { a.hasClosed }
        for tab in b.tabs { b.remove(tab) }
        let closed: Bool = await wait(3) { b.hasClosed && host.tabGroup.map { $0.windows.count <= 1 } ?? true }
        await pause(0.3)
        asker.invalidate()
        await pause(0.2)
        let skips: Int = TabGroupSelection.skipped - skippedBefore
        check(closed && !host.isBackgroundTab && host.shownWindow === host && tally.failed.isEmpty && tally.answered > 50,
              "tab group churn (no regression): list_tabs answered throughout merges, tear-offs and closes, and the window left is in front",
              "closed \(closed), host behind \(host.isBackgroundTab), asked \(tally.asked), answered \(tally.answered), errors \(tally.failed), "
                  + "reads skipped \(skips) (\(restoreSkips) straight after a restore's insert)")
        note("tab group churn: reads skipped \(skips) here (\(standInSkips) of them stood in for, \(restoreSkips) straight after a restore's insert), "
             + "\(skippedBefore) earlier in this run; asked \(tally.asked), answered \(tally.answered)")
    }

    /// `a` and `b` merged into `host`'s group, `b` in front. With every group's selected index read as AppKit has it
    /// mid-change (NSNotFound), the read is skipped: the remembered front stands in, unknown, and with none remembered
    /// nothing is called behind. A tab change seen then asks no held question and moves no keyboard; once AppKit
    /// answers again, the look after asks the question of the tab in front only.
    private static func unansweredFrontChecks(host: NSWindow, a: TerminalWindowController, b: TerminalWindowController) async {
        guard let group = host.tabGroup, let first = a.window, let second = b.window, group.safeSelectedWindow === second else {
            return check(false, "tab group churn: set up for the unanswered front checks", "front \(host.tabGroup?.safeSelectedWindow?.title ?? "none")")
        }
        let before: Int = TabGroupSelection.skipped
        TabGroupSelection.unansweredForTest = true
        defer { TabGroupSelection.unansweredForTest = false }
        let read = group.selectedWindowRead
        let remembered: Bool = read.window === second && !read.known && first.isBackgroundTab && !second.isBackgroundTab
        TabGroupSelection.remember(nil, of: group)
        let noneKnown: Bool = group.safeSelectedWindow == nil && !first.isBackgroundTab && !second.isBackgroundTab
        let skipped: Bool = TabGroupSelection.skipped > before
        check(remembered && noneKnown && skipped,
              "tab group churn: a front AppKit cannot answer is never read; the one last read stands in, else none is behind",
              "remembered \(remembered), none known \(noneKnown), skipped \(TabGroupSelection.skipped - before)")

        var askedBehind = false
        var askedFront = false
        a.heldQuestion = { askedBehind = true }
        b.heldQuestion = { askedFront = true }
        a.tabSelectionChanged()
        b.tabSelectionChanged()
        await pause(0.3) // retries while unanswered
        let waited: Bool = !askedBehind && !askedFront && a.heldQuestion != nil && b.heldQuestion != nil
        TabGroupSelection.unansweredForTest = false
        let followed: Bool = await wait(3) { askedFront }
        await pause(0.2)
        check(waited && followed && !askedBehind && a.heldQuestion != nil && a.frontUnknownRetries == 0 && b.frontUnknownRetries == 0,
              "tab group churn: a tab change seen while the front is unknown waits, and acts once AppKit answers",
              "waited \(waited), front's question asked after \(followed), behind's asked \(askedBehind), "
                  + "retries \(a.frontUnknownRetries)/\(b.frontUnknownRetries)")
        a.heldQuestion = nil
        b.heldQuestion = nil
        a.updateProjectTab()
        b.updateProjectTab()
    }
}

/// The churn's asks and answers, counted on the main thread.
private final class ChurnTally: @unchecked Sendable {
    var asked: Int = 0
    var answered: Int = 0
    var failed: [String] = []
}
#endif
