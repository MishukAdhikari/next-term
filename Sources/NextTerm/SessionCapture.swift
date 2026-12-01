import AppKit
import NextTermCore

/// The session as the snapshot records it (SessionSnapshot), read from the open windows on the main thread: each window,
/// the one used last first, with its frame, screen, project, its place in the order the windows opened and its tabs in
/// order; each tab's splits, focus and zoom; and each pane's folder, the title the user gave it, its command line, its
/// state, its agent and its server.
///
/// A command line is kept only when the secret check passes on what was typed and on what it expanded to; the expanded
/// line itself is never kept. Only the user's title is kept, never a program's. A pane restored at launch whose action
/// has not run is saved as it was restored (`TerminalTab.restoredRecord`), with only its scrollback this quit's.
@MainActor
enum SessionCapture {
    /// The secret check's verdict on each tab's line, by tab id, while the line stays the same: a periodic save reads it
    /// again every 2 seconds.
    private static var verdicts: [UUID: (typed: String, expanded: String, secret: Bool)] = [:]

    /// Every terminal window. `scrollback` names the scrollback a quit saves for each tab, by tab id.
    static func windows(_ controllers: [TerminalWindowController], scrollback: [UUID: UUID] = [:]) -> [SessionSnapshot.Window] {
        // An agent's scratch window (AgentScratch) is not brought back.
        let kept: [TerminalWindowController] = controllers.filter { !$0.isAgentScratch }
        let numbered: [(offset: Int, element: TerminalWindowController)] = Array(kept.enumerated())
        let ordered = numbered.sorted { (a: (offset: Int, element: TerminalWindowController),
                                         b: (offset: Int, element: TerminalWindowController)) -> Bool in
            a.element.lastKey != b.element.lastKey ? a.element.lastKey > b.element.lastKey : a.offset < b.offset
        }
        let opened: [ObjectIdentifier: Int] = openingOrder(controllers)
        // Windows merged into one, numbered as they first come front to back: an unchanged session saves the same numbers.
        var tabGroups: [ObjectIdentifier: Int] = [:]
        let windows = ordered.map { (entry: (offset: Int, element: TerminalWindowController)) -> SessionSnapshot.Window in
            var saved = window(entry.element, scrollback: scrollback)
            saved.opened = opened[ObjectIdentifier(entry.element)]
            if let shown = entry.element.window, let group = shown.tabGroup, group.windows.count > 1,
               let place = group.windows.firstIndex(where: { $0 === shown }) {
                let number: Int = tabGroups[ObjectIdentifier(group)] ?? tabGroups.count
                tabGroups[ObjectIdentifier(group)] = number
                saved.windowTab = SessionSnapshot.WindowTab(group: number, place: place, front: group.safeSelectedWindow === shown)
            }
            return saved
        }
        let open = Set(controllers.flatMap(\.tabs).map(\.id))
        verdicts = verdicts.filter { (entry: (key: UUID, value: (typed: String, expanded: String, secret: Bool))) -> Bool in
            open.contains(entry.key)
        }
        return windows
    }

    /// What a periodic save compares before it captures (SessionSaveSchedule): what `windows` records, read without asking
    /// the kernel anything. It walks the windows as `windows` does, so a fact added to the capture belongs here too. A
    /// pane's agent is left to the full capture, which reads it again at least every `SessionSaveSchedule.refresh`.
    static func signature(_ controllers: [TerminalWindowController]) -> SessionSignature {
        var signature = SessionSignature()
        let index: [Int] = AppDelegate.shared.windowIndex.windows.map(\.id)
        for controller in controllers where !controller.isAgentScratch {
            var facts: [String] = [String(controller.lastKey.timeIntervalSinceReferenceDate), String(controller.activeIndex),
                                   String(index.firstIndex(of: controller.indexID) ?? -1), controller.project ?? ""]
            if let shown = controller.window?.shownWindow {
                facts += [NSStringFromRect(shown.frame), shown.screen?.localizedName ?? "", String(shown.isMiniaturized),
                          String(shown.styleMask.contains(.fullScreen))]
                if let group = shown.tabGroup, group.windows.count > 1 {
                    facts += [String(UInt(bitPattern: ObjectIdentifier(group).hashValue)),
                              String(group.windows.firstIndex { $0 === shown } ?? -1), String(group.safeSelectedWindow === shown)]
                }
            }
            signature.add("window", facts)
            for group in controller.groups {
                signature.add("group", [group.focused.id.uuidString, group.zoomed?.id.uuidString ?? "", String(group.pinned)])
                add(group.root, to: &signature)
            }
        }
        return signature
    }

    private static func add(_ node: PaneGroup.Node, to signature: inout SessionSignature) {
        switch node {
        case .pane(let tab):
            let status = tab.status
            signature.add("state", [tab.userTitle ?? "", String(tab.lastSelected.timeIntervalSinceReferenceDate),
                                    status.expandedCommand, String(describing: status.state), String(tab.exited),
                                    String(tab.disconnected), String(tab.remoteConnected), String(tab.fellBack),
                                    tab.remote?.session ?? "", tab.restoredRecord?.pending.map { String(describing: $0.state) } ?? ""])
            let session = AgentSessionSocket.record(of: tab).map { (record: SessionSnapshot.AgentSessionRecord) -> String in
                "\(record.agent) \(record.sessionID) \(record.folder ?? "")"
            }
            signature.addPane(id: tab.id, directory: tab.directory, running: status.running, command: status.command,
                              title: tab.programTitle, agentSession: session ?? tab.shownSessionID)
            let queue: [String] = ChatQueue.signature(tab.id)
            if !queue.isEmpty { signature.add("queue", queue) }
        case .split(let split):
            signature.add("split", [String(split.vertical), split.children.count.description]
                + split.dividers.map { (divider: CGFloat) -> String in String(Double(divider)) })
            for child in split.children { add(child, to: &signature) }
        }
    }

    /// Each window's place in the order the windows opened, among these: as the index of every window holds them, which
    /// every window's column and ⌘O read, so a restore lists them the same way (RestoreLayout.openingOrder).
    private static func openingOrder(_ controllers: [TerminalWindowController]) -> [ObjectIdentifier: Int] {
        let index: [Int] = AppDelegate.shared.windowIndex.windows.map(\.id)
        var places: [(controller: TerminalWindowController, place: Int)] = []
        for controller in controllers {
            if let place = index.firstIndex(of: controller.indexID) { places.append((controller, place)) }
        }
        places.sort { (a: (controller: TerminalWindowController, place: Int), b: (controller: TerminalWindowController, place: Int)) -> Bool in
            a.place < b.place
        }
        var order: [ObjectIdentifier: Int] = [:]
        for (rank, entry) in places.enumerated() { order[ObjectIdentifier(entry.controller)] = rank }
        return order
    }

    static func window(_ controller: TerminalWindowController, scrollback: [UUID: UUID]) -> SessionSnapshot.Window {
        let project = controller.project
        let groups: [SessionSnapshot.Group] = controller.groups.map { (group: PaneGroup) -> SessionSnapshot.Group in
            SessionSnapshot.Group(root: node(group.root, project: project, scrollback: scrollback), focused: group.focused.id,
                                  zoomed: group.zoomed?.id, pinned: group.pinned)
        }
        var window = SessionSnapshot.Window(project: project, groups: groups, selected: controller.activeIndex)
        // Merged behind another's tab, the window takes the frame, screen and state of the tab in front: they are one.
        if let shown = controller.window?.shownWindow {
            let frame = shown.frame
            window.frame = SessionSnapshot.Frame(x: Double(frame.origin.x), y: Double(frame.origin.y), width: Double(frame.width),
                                                 height: Double(frame.height))
            window.screen = shown.screen?.localizedName
            window.minimized = shown.isMiniaturized
            window.fullScreen = shown.styleMask.contains(.fullScreen)
        }
        return window
    }

    static func node(_ node: PaneGroup.Node, project: String?, scrollback: [UUID: UUID]) -> SessionSnapshot.Node {
        switch node {
        case .pane(let tab):
            return .pane(pane(tab, project: project, scrollback: scrollback[tab.id]))
        case .split(let split):
            let children: [SessionSnapshot.Node] = split.children.map { (child: PaneGroup.Node) -> SessionSnapshot.Node in
                self.node(child, project: project, scrollback: scrollback)
            }
            let dividers: [Double] = split.dividers.map { (divider: CGFloat) -> Double in Double(divider) }
            return .split(SessionSnapshot.Split(vertical: split.vertical, children: children, dividers: dividers))
        }
    }

    /// A pane's record. On a server: RemoteConnection's record of it, a plain connection when tmux or herdr fell back.
    /// Here: its folder, its shell, and the agent it runs, read now (ProcessInspector.agentEvidence).
    static func pane(_ tab: TerminalTab, project: String?, scrollback: UUID?) -> SessionSnapshot.Pane {
        if var restored = tab.restoredRecord, restored.pending?.state == .pending {
            restored.scrollback = scrollback
            restored.queued = ChatQueue.saved(tab.id)
            return restored
        }
        let status = tab.status
        var pane = SessionSnapshot.Pane(id: tab.id, userTitle: tab.userTitle, command: command(tab), stateBefore: state(tab),
                                        interrupted: interrupted(tab), lastSelected: tab.lastSelected, scrollback: scrollback)
        // The messages waiting in its queue: their words, never their images (MessageQueue.saved leaves secrets out).
        pane.queued = ChatQueue.saved(tab.id)
        if let remote = tab.remote {
            let keep = remote.keep.shown(fellBack: tab.fellBack)
            pane.remote = RemoteTabRecord(hostID: remote.host.id, destination: remote.host.destination, port: remote.host.port,
                                          directory: keep == .tmux ? remote.directory : tab.directory, session: remote.session,
                                          keep: keep, project: project, title: tab.userTitle,
                                          herdrSession: keep == .herdr ? remote.herdrSession : nil)
        } else {
            pane.folder = tab.liveDirectory
            pane.systemZsh = tab.shellPath == "/bin/zsh"
            if status.running && !tab.exited, let record = AgentSessionSocket.record(of: tab) {
                // An agent session (`nxtrm agent NAME`, plan 035 U7): its own record, not the agent process under it, which
                // runs in the session's protocol and resumes through it.
                pane.agentSession = record
            } else if status.running && !tab.exited {
                pane.agent = ProcessInspector.agentEvidence(ptyFileDescriptor: tab.view.process.childfd,
                                                            shellPid: tab.view.process.shellPid, status: status,
                                                            home: RestorePlanning.agentHome, shownSession: tab.shownSessionID)
            }
        }
        return pane
    }

    /// The tab's line, typed, with the secret check's verdict on it and on its expanded form (R11).
    static func command(_ tab: TerminalTab) -> SessionSnapshot.Command? {
        let status = tab.status
        guard !status.command.isEmpty else { return nil }
        let typed = status.command, expanded = status.expandedCommand
        let secret: Bool
        if let known = verdicts[tab.id], known.typed == typed, known.expanded == expanded {
            secret = known.secret
        } else {
            secret = ScrollbackText.holdsSecret(typed: typed, expanded: expanded.isEmpty ? nil : expanded)
            verdicts[tab.id] = (typed, expanded, secret)
        }
        return SessionSnapshot.Command(status: status, check: secret ? .secret : .kept)
    }

    /// The tab's state as MCP's `list_tabs` reports it.
    static func state(_ tab: TerminalTab) -> SessionSnapshot.PriorState {
        if tab.exited { return .exited }
        if tab.disconnected { return .disconnected }
        if tab.remote != nil && !tab.remoteConnected { return .connecting }
        let state = tab.status.state
        if state == .idle && tab.status.running && tab.status.kind != .agent { return .running }
        return SessionSnapshot.PriorState(rawValue: state.rawValue) ?? .unknown
    }

    /// Whether quitting cuts its work off: a command still running, or an agent mid-turn or waiting on a question. Work
    /// that tmux or herdr keeps on a server goes on there.
    static func interrupted(_ tab: TerminalTab) -> Bool {
        let status = tab.status
        guard status.running, !tab.exited, !tab.isKept else { return false }
        guard status.kind == .agent else { return true }
        return status.state == .working || status.state == .attention
    }
}
