import AppKit
import NextTermCore
import UserNotifications

/// Settings › Notifications, end to end: what a tab's notice posts, with Next Term in front or not, under
/// each setting, and the Settings tab's controls. Posts are captured (AppDelegate.testNotifications), so
/// nothing reaches Notification Center.
extension SelfTest {
    /// Settings › Notifications back to its defaults, whatever is saved (a run stopped halfway, by selftest.sh's
    /// 10 minutes, leaves its choices behind). Call what it returns to put the saved ones back.
    static func defaultNotificationSettings() -> () -> Void {
        let defaults = UserDefaults.standard
        let keys = NotificationSettings.Key.all
        let saved = keys.map { defaults.object(forKey: $0) }
        keys.forEach(defaults.removeObject(forKey:))
        return {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
    }

    /// The Notifications menu: Settings › Notifications in the menu bar. Each switch shows its checkmark and flips the
    /// saved choice, a choice in a submenu is the one checked, and Settings › Notifications shows what the menu chose.
    static func notificationsMenuChecks() {
        let restore = defaultNotificationSettings()
        defer { restore() }
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "Notifications" })?.submenu else {
            return check(false, "notifications menu: Notifications is in the menu bar, after Git", NSApp.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "no menu")
        }
        let bar = NSApp.mainMenu?.items.map(\.title) ?? []
        let around = MenuBar.neighbours(of: "Notifications")
        check(bar.firstIndex(of: "Notifications").map { bar[safe: $0 - 1] == around.before && bar[safe: $0 + 1] == around.after } == true,
              "notifications menu: Notifications is in the menu bar, between \(around.before ?? "") and \(around.after ?? "")", bar.joined(separator: ", "))
        let titles = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
        check(titles == ["When an Agent Needs Your Decision", "When an Agent Finishes", "When a Command Finishes or Fails", "Only for Work That Took at Least",
                         "A Program’s Own Bell or Notification", "Play a Sound", "—", "Send Test Notification", "Notification Settings…"],
              "notifications menu: the choices of Settings › Notifications, then Send Test Notification and Notification Settings…", titles.joined(separator: " | "))
        let shared = NotificationsMenu.shared
        func item(_ title: String, in menu: NSMenu) -> NSMenuItem? { menu.items.first { $0.title == title } }
        func checked(_ item: NSMenuItem?) -> Bool {
            guard let item else { return false }
            _ = shared.validateMenuItem(item)
            return item.state == .on
        }
        let finishes = item("When an Agent Finishes", in: menu)
        check(checked(finishes), "notifications menu: When an Agent Finishes is checked by default")
        finishes.map { NSApp.sendAction($0.action!, to: $0.target, from: $0) }
        check(!checked(finishes) && NotificationSettings(defaults: .standard).agentFinished == false,
              "notifications menu: choosing it turns it off, saved as Settings saves it")
        let commands = item("When a Command Finishes or Fails", in: menu)?.submenu
        let never = commands.flatMap { item("Never", in: $0) }
        never.map { NSApp.sendAction($0.action!, to: $0.target, from: $0) }
        let inAnotherApp = commands.flatMap { item("Only When I’m in Another App", in: $0) }
        check(checked(never) && !checked(inAnotherApp) && NotificationSettings(defaults: .standard).commands == .never,
              "notifications menu: a command choice in its submenu is the one checked, and saved")
        let threshold = item("Only for Work That Took at Least", in: menu)?.submenu
        let minute = threshold.flatMap { item("1 minute", in: $0) }
        minute.map { NSApp.sendAction($0.action!, to: $0.target, from: $0) }
        check(checked(minute) && NotificationSettings(defaults: .standard).threshold == .oneMinute, "notifications menu: the time choice too")
        let pane = NotificationSettingsView()
        check(pane.agentFinished.state == .off && pane.commands.indexOfSelectedItem == CommandNotifications.allCases.firstIndex(of: .never),
              "notifications menu: Settings › Notifications shows what the menu chose")
        finishes.map { NSApp.sendAction($0.action!, to: $0.target, from: $0) }
        check(pane.agentFinished.state == .on, "notifications menu: and follows it while open")
    }

    /// View › Agent Spinner: Spinning turns the blue ring, Still keeps it put, Off hides it (and a split tab's other
    /// pane's cross shows instead); Settings › Notifications and the menu's checkmark follow; an agent's spinner frame
    /// leaves the title unless the ring turns. Only the terminal tab's mark: the done, failed and attention marks stay.
    static func agentSpinnerChecks() {
        let saved = UserDefaults.standard.string(forKey: AgentSpinner.key)
        AgentSpinner.reducesMotionOverride = false
        defer {
            AgentSpinner.reducesMotionOverride = nil
            if let saved { UserDefaults.standard.set(saved, forKey: AgentSpinner.key) } else { UserDefaults.standard.removeObject(forKey: AgentSpinner.key) }
            NotificationCenter.default.post(name: AgentSpinner.changed, object: nil)
        }
        let dot = StatusDotView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        dot.state = .working
        let pane = NotificationSettingsView()
        let item = NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu?.items.first { $0.title == "Agent Spinner" }?.submenu
        check(item?.items.map(\.title) == ["Spinning", "Still", "Off"], "agent spinner: View › Agent Spinner has Spinning, Still and Off",
              item?.items.map(\.title).joined(separator: ", ") ?? "no menu")
        AgentSpinner.current = .spinning
        check(dot.ringShows && dot.ringTurns, "agent spinner: Spinning, the working ring turns")
        check(AgentSpinner.shown("⠋ Fixing") == "⠋ Fixing", "agent spinner: Spinning, the agent's own title is as it sends it")
        if let still = item?.items.first(where: { $0.title == "Still" }) { NSApp.sendAction(still.action!, to: still.target, from: still) }
        check(dot.ringShows && !dot.ringTurns && pane.spinner.titleOfSelectedItem == "Still",
              "agent spinner: Still, the ring stays put, and Settings › Notifications shows it", pane.spinner.titleOfSelectedItem ?? "none")
        check(AgentSpinner.shown("⠋ Fixing") == "Fixing", "agent spinner: Still, the agent's spinner frame leaves the tab's title")
        if let still = item?.items.first(where: { $0.title == "Still" }) {
            _ = AppDelegate.shared.validateMenuItem(still)
            check(still.state == .on, "agent spinner: the menu checks the choice")
        }
        pane.spinner.selectItem(withTitle: "Off")
        pane.spinner.sendAction(pane.spinner.action, to: pane.spinner.target)
        check(AgentSpinner.current == .off && !dot.ringShows, "agent spinner: Off from Settings, no ring")
        check(TerminalWindowController.mostUrgent([.working, .failed]) == .failed && TerminalWindowController.mostUrgent([.working, .attention]) == .attention,
              "agent spinner: Off, a split tab shows another pane's cross rather than nothing")
        check(StatusDotView.shows(.failed) && StatusDotView.shows(.attention) && !StatusDotView.shows(.working),
              "agent spinner: Off hides only the working ring; done, failed and attention still show")
        AgentSpinner.current = .spinning
        AgentSpinner.reducesMotionOverride = true
        NotificationCenter.default.post(name: AgentSpinner.changed, object: nil)
        check(dot.ringShows && !dot.ringTurns, "agent spinner: Reduce Motion keeps Spinning still, at once")
        check(TerminalWindowController.mostUrgent([.working, .failed]) == .working, "agent spinner: shown, working ranks before failed as before")
    }

    static func notificationChecks(_ c: TerminalWindowController) async {
        guard let app = AppDelegate.shared else { return }
        let defaults = UserDefaults.standard
        let restore = defaultNotificationSettings()
        defer { restore() }

        // A tab in the background: never the one on screen.
        let back = c.addTab(directory: nil, select: false)
        defer { c.requestClose(back) }
        _ = await wait(20) { back.status.integrated }
        check(!c.isOnScreen(back), "notifications: a tab that is not selected is not on screen")

        /// What `notice` from the background tab posts, with Next Term in front (`active`) or not: nil for nothing.
        func posted(_ notice: TabNotice, active: Bool) -> UNNotificationRequest? {
            let before = app.testNotifications.count
            app.post(notice, tab: back, in: c, appActive: active)
            return app.testNotifications.dropFirst(before).last { $0.identifier == back.id.uuidString }
        }
        func agent(_ program: String, after seconds: TimeInterval) -> TabNotice {
            TabNotice(state: .done, command: program, program: program, kind: .agent, stillRunning: true, duration: seconds)
        }
        func command(_ program: String, _ state: TabState = .done) -> TabNotice {
            TabNotice(state: state, command: program, program: program, kind: .command, stillRunning: false, duration: 60)
        }
        func decision(_ program: String) -> TabNotice {
            TabNotice(state: .attention, command: program, program: program, kind: .agent, stillRunning: true,
                      question: "Do you want to make this edit to notes.md?")
        }
        func bell(_ program: String) -> TabNotice {
            TabNotice(state: .attention, command: program, program: program, kind: .command, stillRunning: true,
                      duration: .infinity, fromProgram: true)
        }

        // An agent that finished, in a tab you are not looking at, with Next Term in front.
        let title = Typography.shortened(back.title, to: 80)
        let place = Typography.shortened(c.placeName(of: back), to: 60)
        app.lastSoundAt = .distantPast
        let done = posted(agent("claude", after: 60), active: true)
        check(done?.content.body == "Claude Code is waiting for you" && done?.content.title == title,
              "notifications: an agent finishing in a background tab notifies while Next Term is in front",
              done.map { "\($0.content.title) | \($0.content.body)" } ?? "nothing posted")
        let subtitle = place == title ? "" : place
        let opens = done?.content.userInfo["tab"] as? String
        let audible = done?.content.sound != nil
        check(done?.content.subtitle == subtitle && audible && opens == back.id.uuidString,
              "naming the window's project, with a sound, and clicking it opens the tab", done?.content.subtitle ?? "nothing posted")
        check(done?.content.threadIdentifier == c.placeName(of: back), "stacked with the window's others in Notification Center",
              done?.content.threadIdentifier ?? "nothing posted")
        // Straight after it: a repeat says nothing new (the guard compares with the tab's last notification).
        check(posted(agent("claude", after: 60), active: true) == nil, "the same notification from a tab is held back for 10 seconds")
        let next = posted(agent("goose", after: 60), active: true)
        check(next != nil && next?.content.sound == nil, "another within 3 seconds comes without a sound, so tabs finishing together make one")
        defaults.set(false, forKey: NotificationSettings.Key.agentFinished)
        check(posted(agent("codex", after: 60), active: true) == nil && posted(agent("codex", after: 60), active: false) == nil,
              "with “When an agent finishes” off, it does not, in Next Term or from another app")
        defaults.removeObject(forKey: NotificationSettings.Key.agentFinished)

        // A tab another agent drives over MCP: in Next Term its agent finishing is that agent's news, not yours.
        MCPControl.driven.insert(back.id)
        check(posted(agent("opencode", after: 60), active: true) == nil, "an agent finishing in a tab another agent drives does not notify in Next Term")
        let drivenAway = posted(agent("opencode", after: 60), active: false)
        check(drivenAway?.content.body == "OpenCode is waiting for you", "but does from another app", drivenAway?.content.body ?? "nothing posted")
        check(posted(decision("opencode"), active: true) != nil, "and its decisions notify in Next Term too")
        await keyPressChecks(c, back)
        check(posted(agent("amp", after: 60), active: true) != nil, "once you have typed in it, its agent finishing notifies you again")

        // A decision, whatever the threshold; off, none.
        let asked = posted(decision("claude"), active: true)
        check(asked?.content.title == "Claude Code needs your decision" && asked?.content.body == "Do you want to make this edit to notes.md?",
              "a decision notifies while Next Term is in front, with the question", asked?.content.title ?? "nothing posted")
        // A stand-in permission whose chat knows the call: the body names the tool and the command, then the question (R20).
        var permission = decision("claude")
        permission.question = "Allow?"
        permission.action = "Bash: swift build -c release"
        let named = posted(permission, active: true)
        check(named?.content.title == "Claude Code needs your decision" && named?.content.body == "Bash: swift build -c release \u{00B7} Allow?",
              "a decision whose call the chat knows names the tool and the command", named?.content.body ?? "nothing posted")
        defaults.set(false, forKey: NotificationSettings.Key.decisions)
        check(posted(decision("gemini"), active: false) == nil, "with “When an agent needs your decision” off, it does not")
        defaults.removeObject(forKey: NotificationSettings.Key.decisions)

        // A command: by default only from another app; Always, also in Next Term; Never, not at all.
        check(posted(command("make"), active: true) == nil, "a command finishing in a background tab does not notify while Next Term is in front")
        check(posted(command("make"), active: false)?.content.body == "make finished", "but does from another app")
        defaults.set(CommandNotifications.always.rawValue, forKey: NotificationSettings.Key.commands)
        let failed = posted(command("npm", .failed), active: true)
        check(failed?.content.body.hasPrefix("npm failed") == true, "with “Always, for tabs I’m not looking at”, it does in Next Term too",
              failed?.content.body ?? "nothing posted")
        defaults.set(CommandNotifications.never.rawValue, forKey: NotificationSettings.Key.commands)
        check(posted(command("cargo"), active: false) == nil, "with “Never”, not even from another app")
        defaults.removeObject(forKey: NotificationSettings.Key.commands)

        // How long the work took.
        defaults.set(WorkThreshold.thirtySeconds.rawValue, forKey: NotificationSettings.Key.threshold)
        check(posted(agent("gemini", after: 29), active: true) == nil && posted(agent("gemini", after: 30), active: true) != nil,
              "“Only for work that took at least 30 seconds” holds back 29 seconds of work, not 30")
        defaults.removeObject(forKey: NotificationSettings.Key.threshold)

        // Sound off: the notification comes, silent.
        defaults.set(false, forKey: NotificationSettings.Key.sound)
        let silent = posted(agent("qwen", after: 60), active: true)
        check(silent != nil && silent?.content.sound == nil, "with “Play a sound” off, it has no sound")
        defaults.removeObject(forKey: NotificationSettings.Key.sound)

        // A program's own bell or notification: from another app only (in Next Term the amber mark says it). Not straight
        // after Next Term's own notice for the tab (the OpenCode checks look at that), so the ones above are forgotten.
        app.ownNoticeAt[back.id] = nil
        check(posted(bell("make"), active: true) == nil && posted(bell("make"), active: false)?.content.body == "make needs your attention",
              "a program’s bell notifies from another app only")
        defaults.set(false, forKey: NotificationSettings.Key.programAlerts)
        check(posted(bell("npm"), active: false) == nil, "and not at all with its setting off")
        defaults.removeObject(forKey: NotificationSettings.Key.programAlerts)

        attentionChecks(back, posted: { posted($0, active: $1) })

        // Never for the tab you are looking at.
        NSApp.activate(ignoringOtherApps: true)
        c.window?.makeKeyAndOrderFront(nil)
        if let front = c.activeTab, await wait(3, { NSApp.isActive && c.window?.isKeyWindow == true && !c.terminalRailed }) {
            let before = app.testNotifications.count
            app.post(agent("aider", after: 60), tab: front, in: c, appActive: true)
            app.post(decision("aider"), tab: front, in: c, appActive: true)
            check(c.isOnScreen(front) && app.testNotifications.count == before, "no notification for the tab on screen, not even a decision")
            await inFrontChecks(c, front)
            await agentFinishingChecks(c, app)
        } else {
            note("notifications: the tab on screen skipped, the app is not frontmost")
        }

        await programStatusChecks(c)
        await settingsChecks(app)
    }

    /// The attention checks on their own (the notifications part): a background tab of their own, posting as above.
    static func attentionPartChecks(_ c: TerminalWindowController) async {
        guard let app = AppDelegate.shared else { return }
        let restore = defaultNotificationSettings()
        defer { restore() }
        let back = c.addTab(directory: nil, select: false)
        defer { c.requestClose(back) }
        _ = await wait(20) { back.status.integrated }
        attentionChecks(back) { notice, active in
            let before = app.testNotifications.count
            app.post(notice, tab: back, in: c, appActive: active)
            return app.testNotifications.dropFirst(before).last { $0.identifier == back.id.uuidString }
        }
    }

    /// Settings › Notifications › Attention (plan 050 R23): the notices above and a card answered are counted, the section
    /// shows them, the file holds no text, Reset empties it and Off deletes it. On a file of the self-test's own.
    @MainActor private static func attentionChecks(_ back: TerminalTab, posted: (TabNotice, Bool) -> UNNotificationRequest?) {
        let metrics = AttentionMetrics.shared
        let own = metrics.url
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nextterm-attention-\(getpid()).json")
        try? FileManager.default.removeItem(at: url)
        metrics.url = url
        let wasOn = metrics.enabled
        defer {
            try? FileManager.default.removeItem(at: url)
            metrics.setEnabled(wasOn)
            metrics.url = own
        }
        metrics.setEnabled(true)
        metrics.reset()
        do {
            var asked = TabNotice(state: .attention, command: "attn", program: "attn", kind: .agent, stillRunning: true,
                                  question: "Allow?", duration: 1)
            asked.action = "Bash: make check"
            let out = posted(asked, false)
            let held = posted(TabNotice(state: .done, command: "attnmake", program: "attnmake", kind: .command, stillRunning: false, duration: 60), true)
            check(out != nil && held == nil, "attention: a decision goes out, a command finishing in front is held")
        }
        let key = back.id.uuidString
        let shown = Date()
        metrics.record { $0.cardShown(key, front: false, at: shown) }
        metrics.record { $0.cardAnswered(key, at: shown.addingTimeInterval(1.2)) }
        metrics.minute()
        let week = metrics.log.total(last: 1, upTo: Date())
        check(week.m4Alerts == 1 && week.m6Held == 1 && week.m1Behind == [1.2] && week.m10Quick == 1 && week.m4ActedOn == 1,
              "attention: the alert, the held one and the answer are counted", "\(week)")
        let view = NotificationSettingsView(frame: .zero)
        let text = view.attentionValues.stringValue
        check(view.attention.state == .on && text.contains("Alerts: 1,") && text.contains("Held while in front: 1")
              && text.contains("Approvals under 1.5 s: 1 of 1") && !view.attentionTrend.stringValue.isEmpty,
              "attention: Settings › Notifications › Attention shows the values and the 7-day trend", text)
        metrics.save()
        let saved = (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(!saved.isEmpty && !saved.contains(key) && !saved.contains("attn") && !saved.contains("make check"),
              "attention: the file holds counts, with no tab id or text", saved)
        view.resetAttention.performClick(nil)
        check(metrics.log.days.isEmpty && FileManager.default.fileExists(atPath: url.path) && metrics.enabled,
              "attention: Reset empties the file and collecting goes on")
        view.attention.performClick(nil)
        metrics.record { $0.alertHeld(at: Date()) }
        check(!metrics.enabled && !FileManager.default.fileExists(atPath: url.path) && metrics.log.days.isEmpty
              && NotificationSettings(defaults: .standard).attention == false && view.attentionValues.isHidden,
              "attention: Off deletes the file and records nothing more")
    }

    /// A real agent in a background tab finishing while Next Term is in front: read from its screen, held for
    /// a second, posted. Nothing stands in for NSApp.isActive here.
    private static func agentFinishingChecks(_ c: TerminalWindowController, _ app: AppDelegate) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nextterm-notify-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let agent = dir.appendingPathComponent("claude")
        try? """
        #!/bin/sh
        printf '\\342\\234\\273 Working\\342\\200\\246 (esc to interrupt)\\n'; sleep 6
        printf '\\033[2J\\033[HDone. Ready for your next prompt.\\n'
        read answer
        """.write(to: agent, atomically: true, encoding: .utf8)
        chmod(agent.path, 0o755)
        let tab = c.addTab(directory: nil, select: false)
        _ = await wait(20) { tab.status.integrated }
        c.window?.makeKeyAndOrderFront(nil)
        guard await wait(3, { NSApp.isActive && c.window?.isKeyWindow == true }) else {
            note("notifications: a real agent finishing in Next Term skipped, the app is not frontmost")
            return c.remove(tab)
        }
        tab.view.send(txt: "PATH=\(dir.path):$PATH claude\r")
        check(await wait(4) { tab.status.state == .working && tab.status.screenSynced }, "notifications: a real agent works in a background tab",
              tab.status.state.rawValue)
        let posted = await wait(12) {
            app.testNotifications.contains { $0.identifier == tab.id.uuidString && $0.content.body == "Claude Code is waiting for you" }
        }
        check(posted, "and notifies when it finishes, with Next Term in front", "\(app.testNotifications.suffix(3).map(\.content.body))")
        if !NSApp.isActive { note("notifications: the app lost the front while the agent worked") }
        tab.view.send(txt: "\u{03}")
        _ = await wait(4) { !tab.status.running }
        c.remove(tab)
    }

    /// The window's own sheet or ⌘P panel taking the keyboard leaves its tab in view; another window does not.
    private static func inFrontChecks(_ c: TerminalWindowController, _ front: TerminalTab) async {
        guard let window = c.window else { return }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet) { _ in }
        let sheetKey = await wait(3) { sheet.isKeyWindow }
        check(sheetKey && c.isOnScreen(front), "the tab in front stays in view while its window's sheet has the keyboard")
        window.endSheet(sheet)
        _ = await wait(3) { window.isKeyWindow }

        c.goToFile(nil)
        let panelKey = await wait(3) { NSApp.keyWindow is GoToFilePanel }
        check(panelKey && c.isOnScreen(front), "and while ⌘P’s panel has it")
        c.fileFinder.close()
        window.makeKeyAndOrderFront(nil)
        _ = await wait(3) { window.isKeyWindow }

        // Another window in front, such as Settings, takes it out of view: its agents notify as for any tab.
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        let otherInFront = await wait(3) { other.isKeyWindow && other.isMainWindow }
        check(otherInFront && !c.isOnScreen(front), "but not while another window is in front")
        other.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        _ = await wait(3) { window.isKeyWindow }
    }

    /// A key you press in a tab an agent drives makes it yours again; text sent to it does not.
    private static func keyPressChecks(_ c: TerminalWindowController, _ tab: TerminalTab) async {
        tab.view.send(txt: " ")
        check(MCPControl.isDriven(tab), "text sent to a tab is not you typing in it")
        tab.view.send(txt: "\u{15}")
        let shown = c.activeTab
        c.show(tab)
        defer { if let shown { c.show(shown) } }
        guard let window = c.window, window.makeFirstResponder(tab.view),
              let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                           isARepeat: false, keyCode: 49) else {
            note("notifications: a key press in a driven tab skipped, its terminal could not take the keyboard")
            MCPControl.typedByUser(tab)
            return
        }
        window.sendEvent(space)
        check(!MCPControl.isDriven(tab), "a key you press in a tab an agent drives makes it yours again")
        tab.view.send(txt: "\u{15}") // the space typed at its prompt
    }

    /// The Settings tab: its controls show the defaults, and each one changes what is saved.
    private static func settingsChecks(_ app: AppDelegate) async {
        let defaults = UserDefaults.standard
        let labels = (SettingsWindowController().window?.contentView as? NSTabView)?.tabViewItems.map(\.label) ?? []
        // Branches may add tabs of their own after these (Skills does).
        let named = ["General", "Editor", "Terminal", "Notifications", "Keyboard Shortcuts", "Import"]
        check(Array(labels.prefix(named.count)) == named, "Settings starts with General, and has a Notifications tab",
              labels.joined(separator: " | "))
        NotificationSettings.Key.all.forEach(defaults.removeObject(forKey:))
        let view = NotificationSettingsView(frame: .zero)
        check(view.openSystemSettings.isHidden, "Open Notification Settings… is hidden until macOS says notifications are off")
        let boxes = [view.decisions, view.agentFinished, view.programAlerts, view.sound]
        let allOn = boxes.allSatisfy { $0.state == .on }
        let choices = [view.commands.titleOfSelectedItem, view.threshold.titleOfSelectedItem]
        check(allOn && choices == ["Only when I’m in another app", "5 seconds"],
              "Settings › Notifications: everything on, commands only from another app, 5 seconds",
              "\(boxes.map(\.state.rawValue)) \(view.commands.titleOfSelectedItem ?? "") \(view.threshold.titleOfSelectedItem ?? "")")
        check(view.commands.itemTitles == CommandNotifications.allCases.map(\.title) && view.threshold.itemTitles == WorkThreshold.allCases.map(\.title),
              "with every choice listed", (view.commands.itemTitles + view.threshold.itemTitles).joined(separator: " | "))
        for box in boxes { box.performClick(nil) }
        view.commands.selectItem(at: CommandNotifications.allCases.firstIndex(of: .always) ?? 0)
        if let action = view.commands.action { NSApp.sendAction(action, to: view.commands.target, from: view.commands) }
        view.threshold.selectItem(at: WorkThreshold.allCases.firstIndex(of: .fiveMinutes) ?? 0)
        if let action = view.threshold.action { NSApp.sendAction(action, to: view.threshold.target, from: view.threshold) }
        var expected = NotificationSettings()
        expected.decisions = false
        expected.agentFinished = false
        expected.programAlerts = false
        expected.sound = false
        expected.commands = .always
        expected.threshold = .fiveMinutes
        check(NotificationSettings(defaults: defaults) == expected, "each control saves its choice, read at the next notice",
              "\(NotificationSettings(defaults: defaults))")
        let reopened = NotificationSettingsView(frame: .zero)
        let reopenedOff = [reopened.decisions, reopened.agentFinished, reopened.programAlerts, reopened.sound].allSatisfy { $0.state == .off }
        let reopenedChoices = [reopened.commands.titleOfSelectedItem, reopened.threshold.titleOfSelectedItem]
        check(reopenedOff && reopenedChoices == [CommandNotifications.always.title, WorkThreshold.fiveMinutes.title], "and shows it again")

        // What macOS allows, and a test notification (captured, silent as set).
        check(await wait(3) { !view.permission.stringValue.isEmpty }, "it says whether macOS lets Next Term notify", view.permission.stringValue)
        let before = app.testNotifications.count
        if let action = view.sendTest.action { NSApp.sendAction(action, to: view.sendTest.target, from: view.sendTest) }
        let test = app.testNotifications.dropFirst(before).last
        check(test?.identifier == "test" && test?.content.sound == nil, "Send Test Notification sends one, with the sound as set",
              test?.identifier ?? "nothing posted")
        permissionChecks(view)
    }

    /// What the line about macOS says for each answer it gives, and where its button goes. Not suspending, so
    /// the view's own reading of macOS cannot land in between.
    private static func permissionChecks(_ view: NotificationSettingsView) {
        typealias Permission = AppDelegate.NotificationPermission
        let read = [Permission(.authorized, alertStyle: .banner), Permission(.authorized, alertStyle: .alert),
                    Permission(.authorized, alertStyle: .none), Permission(.denied, alertStyle: .banner), Permission(.notDetermined, alertStyle: .none)]
        check(read == [.allowed, .allowed, .quiet, .off, .notAsked], "macOS’s answer is read: allowed, allowed but without banners, off, not answered",
              "\(read)")
        view.show(.quiet)
        check(!view.openSystemSettings.isHidden && view.permission.stringValue.contains("set to None"),
              "allowed with the style None says so, with Open Notification Settings…", view.permission.stringValue)
        view.show(.allowed)
        check(view.openSystemSettings.isHidden, "allowed, the button goes")
        view.testNotificationSent(false)
        check(!view.openSystemSettings.isHidden && view.permission.stringValue.hasPrefix("macOS didn’t show it"),
              "a test notification macOS refuses says so, instead of nothing happening", view.permission.stringValue)
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        let own = Bundle.main.bundleIdentifier.map { pane + "?id=" + $0 } ?? pane
        check(NotificationSettingsView.notificationSettingsURL?.absoluteString == own, "Open Notification Settings… goes to Next Term’s own entry",
              NotificationSettingsView.notificationSettingsURL?.absoluteString ?? "none")
    }
}
