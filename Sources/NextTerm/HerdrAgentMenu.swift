import AppKit
import NextTermCore

/// Getting to an agent: Window › Go to Agent… (⌃⌘A), an agent's row in the tab list, and its notice. herdr's agents
/// and Next Term's own agent tabs are one queue (AgentQueue), so the user never has to know which kind waits; herdr's
/// agents are in the index of every window too (indexAgents), where Agents › Go to Next Agent Needing You (⇧⌘U) and the
/// Dock menu find them. Choosing one of herdr's agents brings the tab that shows herdr forward and asks herdr to show
/// that agent's pane (`agent focus`, through HerdrRunner); the user chose it, so nothing asks. Built from what the last
/// checks left: nothing runs to make it.
enum HerdrAgentMenu {
    /// Some window has an agent to go to (asked as the menu bar validates, so it builds no queue).
    static var hasAgents: Bool {
        let tabs = AppDelegate.shared.controllers.flatMap(\.tabs)
        if tabs.contains(where: { !$0.exited && ($0.followsHerdr ? !$0.herdrRows.isEmpty : tabItem($0) != nil) }) { return true }
        if !RemotePoller.shared.overviews.isEmpty || !LocalHerdrWatch.shared.allMachines.isEmpty { return true }
        return RemoteHosts.all.contains { $0.keep == .herdr }
    }

    /// Every agent in every window, as the queue orders them: herdr's agents of each tab that follows herdr, in herdr's
    /// order, and each tab whose program is an agent, in tab order; then those of connected hosts with no herdr tab, and
    /// one item per saved herdr host that is not connected.
    static func queue() -> AgentQueue {
        var items: [AgentQueue.Item] = []
        let tabs = AppDelegate.shared.controllers.flatMap(\.tabs).filter { !$0.exited }
        for tab in tabs {
            if tab.followsHerdr {
                items += herdrItems(tab)
            } else if let item = tabItem(tab) {
                items.append(item)
            }
        }
        for overview in RemotePoller.shared.overviews { items += overviewItems(overview) }
        for watch in LocalHerdrWatch.shared.allMachines { items += machineItems(watch) }
        let connected = Set(tabs.compactMap { tab in tab.remoteConnected ? tab.remote?.host.id : nil })
        let saved = RemoteHosts.all.map { (id: $0.id, name: $0.name, keep: $0.keep) }
        items += AgentQueue.notConnected(saved, connected: connected)
        book.observe(items, now: TerminalTab.now)
        return AgentQueue(items, book: book)
    }

    /// What the user did about the agents that need them (plan 050 R22): acknowledged, snoozed, opened. For the app's run.
    nonisolated(unsafe) static var book = TriageBook()

    /// The state the agent at `key` shows in the marks (tab bar, window column, Welcome window) and to Go to Next Agent
    /// Needing You: what it shows now, as idle once the user acknowledged or snoozed it. The book sees it first, so new
    /// activity there undoes either at once.
    static func triaged(_ key: String, _ state: TabState, needsSince: TimeInterval?, question: String?,
                        questionID: String? = nil) -> TabState {
        book.observe(key: key, state: state, needsSince: needsSince, question: question, questionID: questionID, now: TerminalTab.now)
        return book.shownState(key, state)
    }

    /// "acknowledged" or "snoozed" for an agent that needs the user and was quieted so; nil otherwise.
    static func triageWords(_ key: String) -> String? {
        book.isSnoozed(key) ? "snoozed" : book.isAcknowledged(key) ? "acknowledged" : nil
    }

    /// Acknowledge (true) or snooze (false) the agent at `key`, and every window's marks follow at once.
    static func triage(_ key: String, acknowledge: Bool) {
        if acknowledge { book.acknowledge(key, now: TerminalTab.now) } else { book.snooze(key) }
        let app = AppDelegate.shared!
        for controller in app.controllers where !controller.hasClosed { app.indexed(controller) }
    }

    /// The agents of a connected host with no herdr tab, under "web-2 (no herdr tab)", keyed as a herdr tab of its default
    /// session keys them, so a tab that opens there takes them over.
    private static func overviewItems(_ overview: HerdrOverview) -> [AgentQueue.Item] {
        let group = AgentQueue.noHerdrTab(overview.host.name)
        return overview.tracker.rows.map { row -> AgentQueue.Item in
            AgentQueue.Item(target: .host(id: overview.host.id, pane: row.pane), key: herdrKey(overview.place, row.pane),
                            name: row.name, group: group, state: row.state, words: row.words, needsSince: row.needsSince,
                            workSince: row.workSince, tooltip: row.tooltip(now: TerminalTab.now) + "\nOpens a herdr tab on \(overview.host.name)")
        }
    }

    /// The agents on the machines saved in a herdr here, under "<label> (herdr)"; a machine herdr has not reached for three
    /// reads is one item that says so, with herdr's last words in its tooltip.
    private static func machineItems(_ watch: HerdrMachineWatch) -> [AgentQueue.Item] {
        guard let tab = watch.tab else { return [] }
        var items: [AgentQueue.Item] = []
        for machine in watch.machines {
            let group = AgentQueue.onMachine(machine.label)
            guard machine.reachable else {
                items.append(AgentQueue.Item(target: .machine(tab: tab.id.uuidString, machine: machine.id, pane: ""),
                                             key: "machine \(tab.herdrPlace) @\(machine.id)", name: machine.label, group: group,
                                             state: .idle, words: "herdr can't reach it", tooltip: machine.problem ?? ""))
                continue
            }
            for row in machine.tracker.rows {
                let question = machine.tracker.question(row.pane)
                var item = AgentQueue.Item(target: .machine(tab: tab.id.uuidString, machine: machine.id, pane: row.pane),
                                           key: machineKey(tab.herdrPlace, machine.id, row.pane), name: row.name, group: group,
                                           state: row.state, words: row.words, needsSince: row.needsSince, workSince: row.workSince,
                                           question: question?.text, choices: question?.choices ?? [],
                                           tooltip: row.tooltip(now: TerminalTab.now))
                item.questionID = question.map { String($0.serial) }
                items.append(item)
            }
        }
        return items
    }

    /// For the Welcome window's server pane: "herdr: 1 needs you, 3 working" for a connected host's herdr agents, as its
    /// herdr tabs and its check without one see them; nil while nothing here follows herdr there.
    static func summary(host: RemoteHost) -> String? {
        let items = queue().items.filter { item in
            switch item.target {
            case let .herdr(id, _): return tab(id)?.remote?.host.id == host.id
            case let .host(id, _): return id == host.id
            case .tab, .saved, .machine: return false
            }
        }
        let followed = AppDelegate.shared.controllers.flatMap(\.tabs).contains { $0.remote?.host.id == host.id && $0.followsHerdr }
            || RemotePoller.shared.overviews.contains { $0.host.id == host.id }
        guard followed else { return nil }
        let needs = items.filter(\.needsYou).count, working = items.filter { $0.state == .working }.count
        let parts = [needs > 0 ? "\(needs) need\(needs == 1 ? "s" : "") you" : nil, working > 0 ? "\(working) working" : nil].compactMap { $0 }
        guard !parts.isEmpty else { return items.isEmpty ? "herdr: no agents" : "herdr: \(items.count) idle" }
        return "herdr: " + parts.joined(separator: ", ")
    }

    /// The agents of a tab that follows herdr, under its host and herdr session.
    private static func herdrItems(_ tab: TerminalTab) -> [AgentQueue.Item] {
        let tracker = tab.herdrTracker
        let group = heading(tab)
        return tab.herdrRows.map { row -> AgentQueue.Item in
            let question = tracker.question(row.pane)
            let name = row.disambiguation.map { "\(row.name) (\($0))" } ?? row.name
            var item = AgentQueue.Item(target: .herdr(tab: tab.id.uuidString, pane: row.pane), key: herdrKey(tab.herdrPlace, row.pane),
                                       name: name, group: group, state: row.state, words: row.words, needsSince: row.needsSince,
                                       workSince: row.workSince, onScreen: tracker.isOnScreen(row.pane), question: question?.text,
                                       choices: question?.choices ?? [], tooltip: row.tooltip(now: TerminalTab.now))
            item.questionID = question.map { String($0.serial) }
            return item
        }
    }

    /// One of herdr's agents, once however many tabs show its session: its place (host and herdr session) and pane. A
    /// connected host's check with no herdr tab keys them as a herdr tab of the default session there does.
    static func herdrKey(_ place: String, _ pane: String) -> String { "herdr \(place)\u{0}\(pane)" }

    /// One of the agents on a machine saved in a herdr here: a pane id is the machine's own, so the machine is in the key.
    static func machineKey(_ place: String, _ machine: String, _ pane: String) -> String { "\(place) @\(machine)\u{0}\(pane)" }

    /// herdr's agents that `controller`'s window leads to, for the index of every window (AppDelegate.windowIndex), where
    /// Go to Next Agent Needing You and the Dock menu find them: each herdr tab's agents, those on the machines saved in a
    /// herdr run in a tab of it, and a connected host's with no herdr tab while this is the window a herdr tab there opens
    /// in (holdingWindow). Keyed and aimed as their items in the queue are; only their states are read, so the window's
    /// refresh builds no menu text.
    static func indexAgents(of controller: TerminalWindowController) -> [WindowIndex.Agent] {
        var agents: [WindowIndex.Agent] = []
        for tab in controller.tabs where !tab.exited && tab.followsHerdr {
            let tracker = tab.herdrTracker
            let place = tab.herdrPlace
            for row in tab.herdrRows {
                // In herdr's view while herdr says its tab is the one shown.
                let herdrTab = tracker.agents.first { $0.paneID == row.pane }?.tabID
                let inView = herdrTab != nil && herdrTab == tracker.focusedTab
                let key = herdrKey(place, row.pane)
                let asked = tracker.question(row.pane)
                let state = triaged(key, row.state, needsSince: row.needsSince, question: asked?.text,
                                    questionID: asked.map { String($0.serial) })
                agents.append(WindowIndex.Agent(key: key, target: .herdr(tab: tab.id.uuidString, pane: row.pane),
                                                tab: tab.id, state: state, inView: inView))
            }
        }
        for watch in LocalHerdrWatch.shared.allMachines {
            guard let tab = watch.tab, !tab.exited, controller.tabs.contains(where: { $0 === tab }) else { continue }
            for machine in watch.machines where machine.reachable {
                for row in machine.tracker.rows {
                    let key = machineKey(tab.herdrPlace, machine.id, row.pane)
                    let asked = machine.tracker.question(row.pane)
                    let state = triaged(key, row.state, needsSince: row.needsSince, question: asked?.text,
                                        questionID: asked.map { String($0.serial) })
                    agents.append(WindowIndex.Agent(key: key, target: .machine(tab: tab.id.uuidString, machine: machine.id, pane: row.pane),
                                                    tab: tab.id, state: state))
                }
            }
        }
        for overview in RemotePoller.shared.overviews {
            let host = overview.host.id
            guard holdingWindow(of: host) === controller,
                  let tab = controller.tabs.first(where: { !$0.exited && $0.remote?.host.id == host }) else { continue }
            for row in overview.tracker.rows {
                let key = herdrKey(overview.place, row.pane)
                let state = triaged(key, row.state, needsSince: row.needsSince, question: nil)
                agents.append(WindowIndex.Agent(key: key, target: .host(id: host, pane: row.pane), tab: tab.id, state: state))
            }
        }
        return agents
    }

    /// The window that holds a host's tabs, where a herdr tab there opens: the first with a tab on it.
    private static func holdingWindow(of host: String) -> TerminalWindowController? {
        AppDelegate.shared.controllers.first { $0.tabs.contains { $0.remote?.host.id == host } }
    }

    /// The book's key of a tab whose program is an agent: its item's key in the queue.
    static func tabKey(_ tab: TerminalTab) -> String { "tab \(tab.id.uuidString)" }

    /// A tab whose program is an agent (not herdr, whose agents are their own items), under This Mac or its host.
    private static func tabItem(_ tab: TerminalTab) -> AgentQueue.Item? {
        let status = tab.status
        guard status.running, status.kind == .agent, status.program != "herdr", tab.remote?.keep != .herdr else { return nil }
        let controller = MCPControl.controller(of: tab)
        let name = TerminalWindowController.agentName(of: tab)
        let words = tab.ownStateDescription ?? (status.state == .working ? "Working" : "Idle")
        var item = AgentQueue.Item(target: .tab(tab.id.uuidString), key: tabKey(tab), name: name.isEmpty ? tab.title : name,
                                   group: tab.remote?.host.name ?? AgentQueue.thisMac, state: status.state, words: words,
                                   needsSince: tab.needsSince ?? tab.pullRequestNewsAt, onScreen: controller?.isOnScreen(tab) ?? false,
                                   question: status.question, action: tab.blockedAction, tooltip: tab.tooltip,
                                   pullRequest: tab.pullRequestNews)
        item.questionID = MCPControl.questionID(tab)
        return item
    }

    /// "web-1", or "web-1 — review" for a named herdr session.
    private static func heading(_ tab: TerminalTab) -> String {
        let session = tab.herdrSessionName.map { " — \($0)" } ?? ""
        return (tab.remote?.host.name ?? AgentQueue.thisMac) + session
    }

    /// The tab an item's target names, if it is still open.
    static func tab(_ id: String) -> TerminalTab? {
        AppDelegate.shared.controllers.flatMap(\.tabs).first { $0.id.uuidString == id && !$0.exited }
    }

    /// Goes to the item, marking it read in the book (its urgency stays): for one of herdr's agents, as
    /// `show(tab:pane:)`; for an agent tab, its tab comes forward.
    static func go(to target: AgentQueue.Item.Target, key: String? = nil) {
        if let key { book.read(key, now: TerminalTab.now) }
        switch target {
        case let .herdr(id, pane):
            guard let tab = tab(id) else { return NSSound.beep() }
            show(tab: tab, pane: pane)
        case .tab(let id):
            guard let tab = tab(id), let controller = MCPControl.controller(of: tab) else { return NSSound.beep() }
            controller.window?.makeKeyAndOrderFront(nil)
            controller.show(tab)
        case let .host(id, pane):
            guard let host = RemoteHosts.find(id) else { return NSSound.beep() }
            openHerdrTab(on: host, focusing: pane)
        case .saved(let id):
            guard let host = RemoteHosts.find(id) else { return NSSound.beep() }
            openHerdrTab(on: host, focusing: nil)
        case let .machine(id, machine, pane):
            // herdr cannot be told which machine its screen shows: Peek, which moves nothing.
            guard !pane.isEmpty, let tab = tab(id) else { return NSSound.beep() }
            AgentPeek.show(tab, machine: machine, pane: pane)
        }
    }

    /// A herdr tab of herdr's default session on `host`, in the window that holds that host's tabs, else the one in
    /// front; once herdr lists `pane` there, its view moves to it. It logs in as any new tab does when nothing is
    /// connected (only on the user's own choice).
    static func openHerdrTab(on host: RemoteHost, focusing pane: String?) {
        let app = AppDelegate.shared!
        let holding = holdingWindow(of: host.id)
        let front = NSApp.keyWindow?.windowController as? TerminalWindowController
        let tab: TerminalTab
        if let controller = holding ?? front ?? app.controllers.first {
            tab = controller.addRemoteTab(RemoteTab(host: host, keep: .herdr))
            controller.window?.makeKeyAndOrderFront(nil)
        } else {
            let controller = app.openWindow(remote: RemoteTab(host: host, keep: .herdr))
            guard let opened = controller.tabs.last else { return }
            tab = opened
        }
        guard let pane else { return }
        focus(pane, in: tab, until: TerminalTab.now + 30)
    }

    /// Moves herdr's view to `pane` once the new tab follows herdr and herdr lists it, or gives up at `deadline`.
    private static func focus(_ pane: String, in tab: TerminalTab, until deadline: TimeInterval) {
        guard !tab.exited, TerminalTab.now < deadline else { return }
        if tab.followsHerdr, tab.herdrTracker.agents.contains(where: { $0.paneID == pane }) { return show(tab: tab, pane: pane) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { focus(pane, in: tab, until: deadline) }
    }

    /// Brings `tab` forward in its window and moves herdr's view there to `pane`; Next Term's unread flag for it clears.
    /// What herdr could not do is said in the tab, in a line over its top; herdr's own screen is never written to.
    static func show(tab: TerminalTab, pane: String) {
        guard let controller = MCPControl.controller(of: tab) else { return }
        controller.window?.makeKeyAndOrderFront(nil)
        controller.show(tab)
        tab.herdrSeen(pane)
        HerdrRunner.focus(pane, in: tab) { result in
            switch result {
            case .json, .text:
                break
            case .unsupported:
                tab.view.showNote("This herdr cannot move its view to an agent: herdr 0.7.5 and later can.")
            case .error(_, let message):
                tab.view.showNote("herdr: \(message)")
            case .unreachable(let why):
                tab.view.showNote(why)
            case .cut:
                tab.view.showNote("herdr did not answer in time.")
            }
        }
    }

    /// One item in a menu: what choosing it goes to.
    private final class Choice: NSObject {
        let target: AgentQueue.Item.Target
        let key: String?

        init(_ target: AgentQueue.Item.Target, key: String? = nil) {
            self.target = target
            self.key = key
        }
    }

    /// Acknowledge or Snooze under an item of Needs You: the book's key of the agent.
    final class Triage: NSObject {
        let key: String
        let acknowledge: Bool

        init(key: String, acknowledge: Bool) {
            self.key = key
            self.acknowledge = acknowledge
        }
    }

    /// ⌃⌘A's menu: Needs You first (a decision, then a finish not seen, oldest first), then every other agent under a
    /// heading for its place ("This Mac", "web-1", "web-1 — review"). Each item starts with the agent's name, so typing it
    /// selects it, and the first nine take 1-9. A menu does not change while it is open.
    static func menu() -> NSMenu {
        let menu = NSMenu(title: "Go to Agent")
        menu.autoenablesItems = false
        let now = TerminalTab.now
        var shown = 0
        for section in queue().sections {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let header = menu.addItem(withTitle: section.title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            for item in section.items {
                let mask = SecretMask.current
                let digit = AgentQueue.digit(shown) ?? ""
                shown += 1
                // Kept apart from the item: once it has its mark, macOS 27 gives the mark back as a character of `title`.
                let words: String = mask.mask(item.menuTitle(now: now)), peekWords = "Peek at " + words
                let entry = NSMenuItem(title: words, action: #selector(Target.choose(_:)), keyEquivalent: digit)
                entry.keyEquivalentModifierMask = []
                entry.target = Target.shared
                entry.representedObject = Choice(item.target, key: item.key)
                entry.indentationLevel = 1
                entry.toolTip = mask.mask(item.tooltip)
                // Acknowledged or snoozed: its urgency mark goes (plan 050 R22).
                entry.image = StatusGlyph.image(for: item.needsYou && !item.urgent ? .idle : item.state)
                // Its agent's mark before its name, as the chat's header shows it (plan 050 U31).
                let agent = AgentIdentity.of(name: item.name)
                entry.attributedTitle = marked(words, agent: agent)
                menu.addItem(entry)
                // Holding ⌥: Peek at it instead, which moves nothing.
                let peek = NSMenuItem(title: peekWords, action: #selector(Target.peek(_:)), keyEquivalent: digit)
                peek.keyEquivalentModifierMask = [.option]
                peek.isAlternate = true
                peek.target = Target.shared
                peek.representedObject = entry.representedObject
                peek.indentationLevel = 1
                peek.image = entry.image
                peek.attributedTitle = marked(peekWords, agent: agent)
                menu.addItem(peek)
                if let answers = answerItem(item) { menu.addItem(answers) }
                for row in triageItems(item, in: section) { menu.addItem(row) }
            }
        }
        return menu
    }

    /// A row's words led by its agent's mark in the agent's colour (plan 050 U31); nil, the plain title, for a name that
    /// is no agent Next Term knows (a herdr agent the user renamed). The name stays in the words, so typing it still
    /// selects the row and the colour is never the only sign.
    static func marked(_ title: String, agent: AgentIdentity?) -> NSAttributedString? {
        guard let agent, let image = Theme.agentSymbol(agent, size: 10) else { return nil }
        let font = NSFont.menuFont(ofSize: 0)
        let attachment = NSTextAttachment()
        attachment.image = image
        let side = font.capHeight + 2
        let width = image.size.height > 0 ? side * image.size.width / image.size.height : side
        attachment.bounds = NSRect(x: 0, y: (font.capHeight - side) / 2, width: width, height: side)
        let text = NSMutableAttributedString(attachment: attachment)
        text.append(NSAttributedString(string: " " + title))
        text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// Under an item of Needs You: Acknowledge (its urgency goes, it stays listed), and with ⌥ Snooze Until New Activity
    /// (it leaves Needs You until a new question, a finish or a failure); an acknowledged one offers Snooze alone.
    private static func triageItems(_ item: AgentQueue.Item, in section: AgentQueue.Section) -> [NSMenuItem] {
        guard section.title == AgentQueue.needsYouTitle, item.needsYou else { return [] }
        func row(_ title: String, acknowledge: Bool) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: #selector(Target.triage(_:)), keyEquivalent: "")
            entry.target = Target.shared
            entry.representedObject = Triage(key: item.key, acknowledge: acknowledge)
            entry.indentationLevel = 2
            return entry
        }
        let snooze = row(snoozeTitle, acknowledge: false)
        guard !item.acknowledged else { return [snooze] }
        let acknowledge = row(acknowledgeTitle, acknowledge: true)
        acknowledge.keyEquivalentModifierMask = []
        snooze.keyEquivalentModifierMask = [.option]
        snooze.isAlternate = true
        return [acknowledge, snooze]
    }

    static let acknowledgeTitle = "Acknowledge"
    static let snoozeTitle = "Snooze Until New Activity"

    /// Under one of herdr's agents that waits on a decision whose choices were read: Answer, with a choice each ("1 Yes").
    /// Choosing one answers through the same path as answer_agent (HerdrMCP.answer), which reads the pane again first;
    /// herdr's view does not move. A choice that no longer fits says why in the tab.
    private static func answerItem(_ item: AgentQueue.Item) -> NSMenuItem? {
        guard case let .herdr(id, pane) = item.target, item.state == .attention, !item.choices.isEmpty,
              let tab = tab(id), let asked = tab.herdrTracker.question(pane) else { return nil }
        let question = HerdrMCP.questionID(asked, pane: pane, in: tab)
        let choices = NSMenu(title: "Answer")
        for (index, choice) in item.choices.enumerated() {
            let entry = NSMenuItem(title: "\(index + 1) " + SecretMask.current.mask(choice), action: #selector(Target.answer(_:)),
                                   keyEquivalent: "")
            entry.target = Target.shared
            entry.representedObject = Answer(tab: tab, pane: pane, question: question, choice: index + 1)
            choices.addItem(entry)
        }
        let answers = NSMenuItem(title: "Answer", action: nil, keyEquivalent: "")
        answers.indentationLevel = 2
        answers.submenu = choices
        return answers
    }

    /// Answers `pane`'s question as the user's own act, from a menu, Peek or a notice: the agent is the user's again, and
    /// what could not be answered is said in the tab.
    static func answer(tab: TerminalTab, pane: String, question: String, choice: Int, done: ((Bool) -> Void)? = nil) {
        let id = HerdrTarget(tabID: tab.id.uuidString, pane: pane).id
        HerdrMCP.answer(tab, pane: pane, expected: question, choice: choice, answer: nil, typing: { HerdrMCP.userActed(on: id) }) { said in
            switch said {
            case .answered:
                done?(true)
            case .refused(let refusal):
                NSSound.beep()
                tab.view.showNote(refusal.sentence)
                done?(false)
            case .failed(let problem):
                NSSound.beep()
                tab.view.showNote(problem)
                done?(false)
            }
        }
    }

    /// One choice of an agent's question in a menu.
    private final class Answer: NSObject {
        weak var tab: TerminalTab?
        let pane: String
        let question: String
        let choice: Int

        init(tab: TerminalTab, pane: String, question: String, choice: Int) {
            self.tab = tab
            self.pane = pane
            self.question = question
            self.choice = choice
        }
    }

    /// ⌃⌘A: the menu over the window's terminal, the first agent selected for Return (the first that needs you, when one
    /// does).
    static func popUp(in controller: TerminalWindowController) {
        let menu = menu()
        let first = menu.items.first { $0.representedObject is Choice }
        let shown: NSView? = controller.activeTab?.view ?? controller.window?.contentView
        guard let first, let view = shown else { return NSSound.beep() }
        let point = NSPoint(x: view.bounds.midX - 120, y: view.bounds.midY + 80)
        menu.popUp(positioning: first, at: point, in: view)
    }

    /// An agent's row's right-click menu: Show in herdr, Keep as Unread, Mute Notices, then its pane id and folder.
    static func rowMenu(tab: TerminalTab, pane: String) -> NSMenu {
        let menu = NSMenu(title: "herdr Agent")
        menu.autoenablesItems = false
        let row = tab.herdrRows.first { $0.pane == pane }
        func add(_ title: String, _ action: Selector, _ object: Any?, on: Bool = false, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = Target.shared
            item.representedObject = object
            item.state = on ? .on : .off
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let agent = AgentChoice(tab: tab, pane: pane)
        add("Show in herdr", #selector(Target.show(_:)), agent)
        add("Peek", #selector(Target.peekRow(_:)), agent)
        add("Why This State?", #selector(Target.explain(_:)), agent)
        menu.addItem(.separator())
        // herdr's own verbs (plan 040): its name (agent rename), a new agent beside it (pane split, agent start).
        add("Rename…", #selector(Target.rename(_:)), agent)
        add("New Agent Beside…", #selector(Target.newBeside(_:)), agent)
        // Its place in herdr (U5, U6, U7): zoom, its own tab, its tab's and workspace's names, a worktree beside it.
        let listed = tab.herdrTracker.agents.first { $0.paneID == pane }
        add("Zoom in herdr", #selector(Target.zoom(_:)), agent)
        add("Move to a New herdr Tab", #selector(Target.moveToNewTab(_:)), agent)
        add("Rename herdr Tab…", #selector(Target.renameHerdrTab(_:)), agent, enabled: listed?.tabID != nil)
        add("Rename herdr Workspace…", #selector(Target.renameWorkspace(_:)), agent, enabled: listed?.workspaceID != nil)
        add("New Worktree Workspace…", #selector(Target.newWorktree(_:)), agent, enabled: listed?.directory != nil)
        // herdr itself (U10–U13): its sessions, machines, integrations and its own state, each change confirmed first.
        let herdr = NSMenu(title: "herdr")
        herdr.autoenablesItems = false
        for (title, action) in [("Sessions…", #selector(Target.sessions(_:))), ("Machines…", #selector(Target.machines(_:))),
                                ("Integrations…", #selector(Target.integrations(_:))), ("herdr Status and Updates…", #selector(Target.status(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = Target.shared
            item.representedObject = agent
            item.isEnabled = title != "Machines…" || tab.remote == nil
            herdr.addItem(item)
        }
        let herdrItem = NSMenuItem(title: "herdr", action: nil, keyEquivalent: "")
        herdrItem.submenu = herdr
        menu.addItem(herdrItem)
        menu.addItem(.separator())
        // Next Term's own flag: herdr's state stays as it is. Not for an agent at work or waiting on a decision.
        let unread = tab.herdrTracker.isUnread(pane)
        let keepable = row.map { $0.status != .working && $0.status != .blocked } ?? false
        add("Keep as Unread", #selector(Target.keepUnread(_:)), agent, on: unread, enabled: unread || keepable)
        add("Mute Notices", #selector(Target.mute(_:)), agent, on: tab.herdrTracker.isMuted(pane))
        menu.addItem(.separator())
        add("Copy Pane ID", #selector(Target.copy(_:)), pane)
        add("Copy Folder", #selector(Target.copy(_:)), row?.directory, enabled: row?.directory != nil)
        return menu
    }

    /// One of herdr's agents in a row's menu: its tab, held weakly, and herdr's pane id.
    private final class AgentChoice: NSObject {
        weak var tab: TerminalTab?
        let pane: String

        init(tab: TerminalTab, pane: String) {
            self.tab = tab
            self.pane = pane
        }
    }

    /// The menus' items' target: one object for the app's life.
    final class Target: NSObject {
        static let shared = Target()

        @objc func choose(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? Choice else { return NSSound.beep() }
            HerdrAgentMenu.go(to: choice.target, key: choice.key)
        }

        @objc func triage(_ sender: NSMenuItem) {
            guard let triage = sender.representedObject as? Triage else { return NSSound.beep() }
            HerdrAgentMenu.triage(triage.key, acknowledge: triage.acknowledge)
        }

        @objc func answer(_ sender: NSMenuItem) {
            guard let answer = sender.representedObject as? Answer, let tab = answer.tab, !tab.exited else { return NSSound.beep() }
            HerdrAgentMenu.answer(tab: tab, pane: answer.pane, question: answer.question, choice: answer.choice)
        }

        @objc func peek(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? Choice else { return NSSound.beep() }
            AgentPeek.show(choice.target)
        }

        @objc func peekRow(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab, !tab.exited else { return NSSound.beep() }
            AgentPeek.show(tab, pane: choice.pane)
        }

        /// Why This State?: Peek, showing herdr's own reasons.
        @objc func explain(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab, !tab.exited else { return NSSound.beep() }
            AgentPeek.show(tab, pane: choice.pane)
            AgentPeek.current?.explain()
        }

        @objc func show(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab, !tab.exited else { return NSSound.beep() }
            HerdrAgentMenu.show(tab: tab, pane: choice.pane)
        }

        @objc func rename(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab, !tab.exited else { return NSSound.beep() }
            MainActor.assumeIsolated { HerdrAgentActions.rename(tab: tab, pane: choice.pane) }
        }

        @objc func newBeside(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab, !tab.exited else { return NSSound.beep() }
            MainActor.assumeIsolated { HerdrAgentActions.newAgent(tab: tab, beside: choice.pane) }
        }

        @objc func sessions(_ sender: NSMenuItem) { act(sender) { tab, _ in HerdrAdminSheets.sessions(tab: tab) } }
        @objc func machines(_ sender: NSMenuItem) { act(sender) { tab, _ in HerdrAdminSheets.machines(tab: tab) } }
        @objc func integrations(_ sender: NSMenuItem) { act(sender) { tab, _ in HerdrAdminSheets.integrations(tab: tab) } }
        @objc func status(_ sender: NSMenuItem) { act(sender) { tab, _ in HerdrAdminSheets.status(tab: tab) } }
        @objc func zoom(_ sender: NSMenuItem) { act(sender) { HerdrAgentActions.zoom(tab: $0, pane: $1) } }
        @objc func moveToNewTab(_ sender: NSMenuItem) { act(sender) { HerdrAgentActions.moveToNewTab(tab: $0, pane: $1) } }
        @objc func renameHerdrTab(_ sender: NSMenuItem) { act(sender) { HerdrAgentActions.renameContainer(tab: $0, pane: $1, workspace: false) } }
        @objc func renameWorkspace(_ sender: NSMenuItem) { act(sender) { HerdrAgentActions.renameContainer(tab: $0, pane: $1, workspace: true) } }
        @objc func newWorktree(_ sender: NSMenuItem) { act(sender) { HerdrAgentActions.newWorktree(tab: $0, pane: $1) } }

        private func act(_ sender: NSMenuItem, _ body: @MainActor (TerminalTab, String) -> Void) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab, !tab.exited else { return NSSound.beep() }
            MainActor.assumeIsolated { body(tab, choice.pane) }
        }

        @objc func keepUnread(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab else { return }
            tab.keepHerdrUnread(choice.pane, sender.state != .on)
        }

        @objc func mute(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? AgentChoice, let tab = choice.tab else { return }
            tab.muteHerdr(choice.pane, sender.state != .on)
        }

        @objc func copy(_ sender: NSMenuItem) {
            guard let text = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}
