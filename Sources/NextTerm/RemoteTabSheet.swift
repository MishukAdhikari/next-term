import AppKit
import NextTermCore

/// "New Remote Tab…" (⌥⌘T): pick a saved host or describe a new one, then open a tab on it. Hosts are
/// saved here (and through MCP); there is nothing to set up in Settings. ssh does the rest as the user
/// has it configured: keys, agent, ~/.ssh/config. A password or a new host key is asked for by ssh
/// itself, in the tab, where the user sees it.
final class RemoteTabSheet: NSObject, NSTextFieldDelegate {
    private static var current: RemoteTabSheet?

    static func show(over window: NSWindow, open: @escaping (RemoteTab) -> Void) {
        guard current == nil else { return }
        let sheet = RemoteTabSheet(open: open)
        current = sheet
        window.beginSheet(sheet.panel) { _ in current = nil }
    }

    private let open: (RemoteTab) -> Void
    private let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
    private let hostPopup = NSPopUpButton()
    private let removeButton = NSButton(title: "Remove Host", target: nil, action: nil)
    private let nameField = NSTextField()
    private let destinationField = NSTextField()
    private let portField = NSTextField()
    private let folderField = NSTextField()
    private let keepControl = NSSegmentedControl(labels: KeepMode.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
    private let keepNote = NSTextField(wrappingLabelWithString: "")
    /// Next Term's tmux on the host: its prefix key and the history each pane keeps, shown while keep is tmux.
    private let prefixPopup = NSPopUpButton()
    private let historyField = NSTextField()
    private let tmuxNote = NSTextField(wrappingLabelWithString: TmuxSettingsText.note)
    private var grid: NSGridView?
    /// The tmux row and its note, in the grid.
    private static let tmuxRows = [7, 8]
    /// Next Term's tmux sessions still running on the host, to reattach one (after a closed tab); for keep herdr, herdr's
    /// sessions there, to open one.
    private let sessionPopup = NSPopUpButton()
    private let sessionNote = NSTextField(wrappingLabelWithString: "")
    private var sessions: [RemoteSession] = []
    /// herdr's sessions on the host (nil: none listed, so herdr's default only), and the running ones' agents, by session
    /// ("" for the default).
    private var herdrSessions: [HerdrSession]?
    private var herdrAgents: [String: [HerdrAgent]] = [:]
    /// What the line under the popup says instead of the sessions (looking, or why there are none); nil once listed.
    private var sessionStatus: String?
    /// Each load of the session list; an answer to an older one is dropped.
    private var sessionLoad = 0
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    /// Tab completion's hook on the selected host (RemoteCompletionConsent).
    private let completionRow = RemoteCompletionRow()
    private var hosts = RemoteHosts.all

    private init(open: @escaping (RemoteTab) -> Void) {
        self.open = open
        super.init()
        build()
        let last = UserDefaults.standard.string(forKey: "lastRemoteHost")
        select(hosts.firstIndex { $0.id == last } ?? (hosts.isEmpty ? nil : 0))
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        return field
    }

    private func build() {
        panel.title = "New Remote Tab"
        hostPopup.target = self
        hostPopup.action = #selector(hostChosen(_:))
        removeButton.target = self
        removeButton.action = #selector(removeHost(_:))
        removeButton.bezelStyle = .rounded
        keepControl.target = self
        keepControl.action = #selector(keepChanged(_:))

        nameField.placeholderString = "web-1"
        destinationField.placeholderString = "user@203.0.113.5, or a Host from ~/.ssh/config"
        portField.placeholderString = "22"
        folderField.placeholderString = "~"
        destinationField.delegate = self
        historyField.placeholderString = String(TmuxOptions.defaultHistory)
        for field in [nameField, destinationField, portField, folderField, historyField] {
            field.lineBreakMode = .byTruncatingTail
            field.usesSingleLineMode = true
        }
        for prefix in TmuxPrefix.allCases { prefixPopup.addItem(withTitle: prefix.title) }
        prefixPopup.toolTip = "The key tmux’s own commands start with in Next Term’s tmux sessions on this host. Pressed twice, it goes on to the program."
        historyField.toolTip = "Lines of history each tmux pane keeps on this host: 1,000 to 200,000."
        tmuxNote.textColor = .secondaryLabelColor
        tmuxNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        keepNote.textColor = .secondaryLabelColor
        keepNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sessionNote.textColor = .secondaryLabelColor
        sessionNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problemLabel.textColor = .systemRed
        problemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problemLabel.isHidden = true

        let hostRow = NSStackView(views: [hostPopup, removeButton])
        hostRow.spacing = 8
        let tmuxRow = NSStackView(views: [prefixPopup, NSTextField(labelWithString: "History:"), historyField,
                                          NSTextField(labelWithString: "lines")])
        tmuxRow.spacing = 6
        let grid = NSGridView(views: [
            [label("Host:"), hostRow],
            [label("Name:"), nameField],
            [label("SSH destination:"), destinationField],
            [label("Port:"), portField],
            [label("Folder on host:"), folderField],
            [label("Keep agents running:"), keepControl],
            [NSGridCell.emptyContentView, keepNote],
            [label("tmux prefix:"), tmuxRow],
            [NSGridCell.emptyContentView, tmuxNote],
            [label("Session:"), sessionPopup],
            [NSGridCell.emptyContentView, sessionNote],
            [label("Tab completion:"), completionRow],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        portField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        historyField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        destinationField.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        self.grid = grid

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let connect = NSButton(title: "Connect", target: self, action: #selector(connect(_:)))
        connect.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, connect])
        buttons.spacing = 8

        let stack = NSStackView(views: [grid, problemLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: grid.widthAnchor),
            problemLabel.widthAnchor.constraint(equalTo: grid.widthAnchor),
            keepNote.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            tmuxNote.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            sessionNote.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            // A long host name or destination is cut in its middle, never widening the sheet.
            hostPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        (hostPopup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        panel.contentView = content
        rebuildPopup()
    }

    private func rebuildPopup() {
        hostPopup.removeAllItems()
        for host in hosts { hostPopup.addItem(withTitle: "\(host.name) — \(host.destination)") }
        if !hosts.isEmpty { hostPopup.menu?.addItem(.separator()) }
        hostPopup.addItem(withTitle: "New Host…")
    }

    /// Shows a saved host (index), or empty fields for a new one (nil).
    private func select(_ index: Int?) {
        if let index, hosts.indices.contains(index) {
            hostPopup.selectItem(at: index)
            let host = hosts[index]
            nameField.stringValue = host.name
            destinationField.stringValue = host.destination
            portField.stringValue = host.port.map(String.init) ?? ""
            folderField.stringValue = host.directory
            keepControl.selectedSegment = KeepMode.allCases.firstIndex(of: host.keep) ?? 1
            prefixPopup.selectItem(at: TmuxPrefix.allCases.firstIndex(of: host.tmuxPrefix ?? .ctrlB) ?? 0)
            historyField.stringValue = host.tmuxHistory.map(String.init) ?? ""
            removeButton.isEnabled = true
        } else {
            hostPopup.selectItem(at: hostPopup.numberOfItems - 1)
            for field in [nameField, destinationField, portField, folderField, historyField] { field.stringValue = "" }
            keepControl.selectedSegment = KeepMode.allCases.firstIndex(of: .tmux) ?? 1
            prefixPopup.selectItem(at: 0)
            removeButton.isEnabled = false
        }
        keepChanged(nil)
        loadSessions()
        completionRow.show(selectedHost, over: panel)
        problemLabel.isHidden = true
        DialogFit.fit(panel)
        panel.makeFirstResponder(destinationField.stringValue.isEmpty ? destinationField : folderField)
    }

    private var selectedHost: RemoteHost? {
        let index = hostPopup.indexOfSelectedItem
        return hosts.indices.contains(index) ? hosts[index] : nil
    }

    @objc private func hostChosen(_ sender: Any?) {
        let index = hostPopup.indexOfSelectedItem
        select(hosts.indices.contains(index) ? index : nil)
    }

    @objc private func keepChanged(_ sender: Any?) {
        let keep = KeepMode.allCases[max(0, keepControl.selectedSegment)]
        keepNote.stringValue = keep.summary
        for row in Self.tmuxRows { grid?.row(at: row).isHidden = keep != .tmux }
        fillSessions(keep)
        DialogFit.fit(panel) // rows hidden take their space with them
    }

    /// The session popup for `keep`: tmux's sessions to reattach, or herdr's to open, from the last list; nothing else.
    private func fillSessions(_ keep: KeepMode) {
        let chosen = sessionPopup.selectedItem?.representedObject as? String
        sessionPopup.removeAllItems()
        switch keep {
        case .herdr:
            sessionPopup.addItem(withTitle: "Default session")
            for session in herdrSessions ?? [] where !session.isDefault {
                sessionPopup.addItem(withTitle: session.name + (session.running ? "" : " (not running)"))
                sessionPopup.lastItem?.representedObject = session.name
            }
            sessionNote.stringValue = sessionStatus ?? herdrSummary()
        case .tmux, .off:
            sessionPopup.addItem(withTitle: "New session")
            for session in sessions {
                let what = session.program.isEmpty ? "" : " — \(session.program)"
                sessionPopup.addItem(withTitle: "Reattach \(session.name)\(what) (\((session.directory as NSString).lastPathComponent))")
                sessionPopup.lastItem?.representedObject = session.name
            }
            sessionNote.stringValue = sessionStatus ?? tmuxSummary()
        }
        if let chosen, let item = sessionPopup.itemArray.first(where: { $0.representedObject as? String == chosen }) {
            sessionPopup.select(item)
        }
        sessionPopup.isEnabled = keep != .off && sessionPopup.numberOfItems > 1
    }

    private func tmuxSummary() -> String {
        sessions.isEmpty ? "No other sessions are running there."
            : "\(sessions.count) session\(sessions.count == 1 ? "" : "s") still running there, from tabs that were closed."
    }

    /// The running sessions' agents, a few: "claude — working — ~/api; review: codex — blocked — ~/web".
    private func herdrSummary() -> String {
        var parts: [String] = []
        var count = 0
        let named = (herdrSessions ?? []).filter { !$0.isDefault }.map(\.name)
        for session in [""] + named {
            for agent in herdrAgents[session] ?? [] {
                count += 1
                guard parts.count < 6 else { continue }
                let folder = agent.directory.map { " — " + $0 } ?? ""
                let line = "\(agent.name) — \(agent.status.rawValue)\(folder)"
                parts.append(session.isEmpty ? line : "\(session): \(line)")
            }
        }
        if parts.isEmpty {
            return herdrSessions == nil ? "herdr lists its sessions here once it answers on the host." : "No agents run in herdr there now."
        }
        let more = count > parts.count ? "; and \(count - parts.count) more" : ""
        return SecretMask.current.mask(parts.joined(separator: "; ") + more)
    }

    /// The saved host's tmux sessions and herdr's sessions and agents, over a connection a tab already has (the sheet never
    /// logs in).
    private func loadSessions() {
        sessionLoad += 1
        let load = sessionLoad
        sessions = []
        herdrSessions = nil
        herdrAgents = [:]
        sessionStatus = nil
        sessionPopup.removeAllItems()
        sessionPopup.addItem(withTitle: "New session")
        sessionPopup.isEnabled = false
        guard let host = selectedHost else {
            sessionStatus = ""
            return keepChanged(nil)
        }
        guard RemoteConnection.masterAlive(host) else {
            sessionStatus = "Sessions kept on this host are listed here while a tab on it is connected."
            return keepChanged(nil)
        }
        sessionStatus = "Looking for sessions on \(host.name)…"
        keepChanged(nil)
        RemoteConnection.run(host, script: RemoteShell.sessionsScript, timeout: 15) { [weak self] output in
            guard let self, load == self.sessionLoad, self.selectedHost?.id == host.id else { return }
            guard let listed = RemoteSession.parseList(output.output) else {
                self.sessionStatus = "Could not list the sessions: \(output.problem)"
                return self.keepChanged(nil)
            }
            let open = Set(AppDelegate.shared.controllers.flatMap(\.tabs).compactMap { $0.exited ? nil : $0.remote?.session })
            self.sessions = listed.sessions.filter { !open.contains($0.name) }
            self.herdrSessions = listed.herdrSessions
            if let report = listed.herdr, case .agents(let agents) = report.listing { self.herdrAgents[""] = agents }
            for (name, report) in listed.herdrReports {
                if case .agents(let agents) = report.listing { self.herdrAgents[name] = agents }
            }
            self.sessionStatus = nil
            self.keepChanged(nil)
        }
    }

    /// A new host gets its destination as its name until the user gives one.
    func controlTextDidChange(_ notification: Notification) {
        guard selectedHost == nil, notification.object as? NSTextField === destinationField else { return }
        let destination = destinationField.stringValue
        nameField.placeholderString = destination.isEmpty ? "web-1" : String(destination.split(separator: "@").last ?? Substring(destination))
    }

    @objc private func removeHost(_ sender: Any?) {
        guard let host = selectedHost else { return }
        let open = AppDelegate.shared.controllers.flatMap(\.tabs).filter { $0.remote?.host.id == host.id && !$0.exited }.count
        let alert = NSAlert()
        alert.messageText = "Remove “\(host.name)”?"
        alert.informativeText = (open > 0 ? "\(open) tab\(open == 1 ? "" : "s") on it stay open until closed, and will not be reopened at the next launch. " : "")
            + "Sessions kept on the host (tmux, herdr) keep running there."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.returnCancels()
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            RemoteHosts.remove(id: host.id)
            self.hosts = RemoteHosts.all
            self.rebuildPopup()
            self.select(self.hosts.isEmpty ? nil : 0)
        }
    }

    @objc private func cancel(_ sender: Any?) {
        panel.sheetParent?.endSheet(panel)
    }

    @objc private func connect(_ sender: Any?) {
        let destination = destinationField.stringValue.trimmingCharacters(in: .whitespaces)
        var name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = nameField.placeholderString == "web-1" ? destination : nameField.placeholderString ?? destination }
        let portText = portField.stringValue.trimmingCharacters(in: .whitespaces)
        let folderText = folderField.stringValue.trimmingCharacters(in: .whitespaces)
        var host = selectedHost ?? RemoteHost(name: name, destination: destination)
        host.name = name
        host.destination = destination
        host.port = portText.isEmpty ? nil : Int(portText) ?? -1
        host.directory = folderText.isEmpty ? "~" : folderText
        host.keep = KeepMode.allCases[max(0, keepControl.selectedSegment)]
        // The tmux rows show only while keep is tmux: hidden, they keep what the host had, and never block Connect.
        if host.keep == .tmux {
            let prefix: TmuxPrefix = TmuxPrefix.allCases[max(0, prefixPopup.indexOfSelectedItem)]
            host.tmuxPrefix = prefix == .ctrlB ? nil : prefix
            host.tmuxHistory = TmuxSettingsText.history(historyField.stringValue)
        } else {
            host.tmuxPrefix = selectedHost?.tmuxPrefix
            host.tmuxHistory = selectedHost?.tmuxHistory
        }
        // A new or changed name also shows as itself (RemoteHost.nameProblem); a saved one stays as it was.
        if let problem = host.problem ?? (host.name != selectedHost?.name ? RemoteHost.nameProblem(host.name) : nil) {
            problemLabel.stringValue = problem
            problemLabel.isHidden = false
            DialogFit.fit(panel)
            NSSound.beep()
            return
        }
        // Pointed somewhere else: a new host as far as saved tabs go (they do not follow it there).
        if let saved = selectedHost, saved.destination != host.destination || saved.port != host.port {
            RemoteHosts.remove(id: saved.id)
            host.id = RemoteHost.makeID()
        }
        RemoteHosts.save(host)
        UserDefaults.standard.set(host.id, forKey: "lastRemoteHost")
        let chosen = sessionPopup.selectedItem?.representedObject as? String
        let session = host.keep == .tmux ? sessions.first { $0.name == chosen } : nil
        // Only a session herdr listed: a tab never makes one by its name.
        let herdrSession = host.keep == .herdr ? herdrSessions?.first { $0.name == chosen && !$0.isDefault }?.name : nil
        panel.sheetParent?.endSheet(panel)
        open(RemoteTab(host: host, directory: session?.directory.isEmpty == false ? session?.directory : nil, session: session?.name,
                       herdrSession: herdrSession, expectsSession: session != nil))
    }
}

#if DEBUG
extension RemoteTabSheet {
    /// The sheet that shows, for the self-test.
    static var shownForTest: RemoteTabSheet? { current }

    /// Whether tmux's prefix and history row shows.
    var showsTmuxOptions: Bool { Self.tmuxRows.allSatisfy { (row: Int) -> Bool in grid?.row(at: row).isHidden == false } }

    /// Picks `keep`, as a click on its segment does.
    func chooseKeep(_ keep: KeepMode) {
        keepControl.selectedSegment = KeepMode.allCases.firstIndex(of: keep) ?? 0
        keepChanged(nil)
    }
}
#endif
