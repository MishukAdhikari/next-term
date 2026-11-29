import AppKit
import NextTermCore

/// Where the app reads agent sessions from, and how it resumes one. The self-test points these at its
/// own sessions and makes the command harmless: in a self-test run, never at yours.
enum SessionStore {
    nonisolated(unsafe) static var home = SelfTest.isRequested ? SelfTest.sessionsHome : NSHomeDirectory()
    /// Put before every resume command (the self-test's "echo ").
    nonisolated(unsafe) static var commandPrefix = ""
    private static let queue = DispatchQueue(label: "nextterm.sessions", qos: .userInitiated)

    /// The sessions for a project (its subfolders included), and the tabs any of them are open in, off the
    /// main thread. `resolving`: as AgentSessions.list's (false: nothing in the project's folder is looked at).
    static func load(_ project: String, resolving: Bool = true, done: @escaping (AgentSessions.Listing, SessionTabs) -> Void) {
        let home = self.home
        let running = runningAgents()
        queue.async {
            let listing = AgentSessions.list(project: project, home: home, subfolders: true, resolving: resolving)
            let open = AgentSessions.openSessions(running, home: home)
            DispatchQueue.main.async { done(listing, SessionTabs(open: open)) }
        }
    }

    /// The agents running in this Mac's tabs, each with when it started and the command that started it.
    static func runningAgents() -> [RunningAgent] {
        guard let app = AppDelegate.shared else { return [] }
        return app.controllers.flatMap(\.tabs).compactMap { tab -> RunningAgent? in
            let status = tab.status
            guard tab.remote == nil, status.running, status.kind == .agent, let since = status.runningSince,
                  let agent = AgentKind(program: status.program) ?? AgentKind(program: CommandClassifier.programName(status.expandedCommand))
            else { return nil }
            let line = status.expandedCommand.isEmpty ? status.command : status.command + " ; " + status.expandedCommand
            // The agent leads the pty's foreground group: its folder is its own (`cd web && codex` runs in
            // web), and by its process Claude Code and Copilot CLI say which session it has open.
            let pgid = tcgetpgrp(tab.view.process.childfd)
            let folder = (pgid > 0 ? ProcessInspector.currentDirectory(of: pgid) : nil) ?? tab.currentDirectory()
            // OpenCode's title names the session it shows ("OC | <title>"), matched off the main thread.
            let shown = agent == .opencode ? tab.programTitle : nil
            return RunningAgent(key: tab.id.uuidString, agent: agent, directory: folder, commandLine: line,
                                startedAt: startDate(of: tab, since: since), pid: pgid > 0 ? pgid : nil, shownTitle: shown)
        }
    }

    /// When the agents in tabs started, by the wall clock.
    nonisolated(unsafe) static var agentStarts = AgentStarts()

    /// When `tab`'s agent, which the tab saw start at `since` on its uptime clock, started by the wall clock:
    /// worked out the first time it is asked (on the refresh right after the start) and kept, so a sleep
    /// after that does not move it on.
    static func startDate(of tab: TerminalTab, since: TimeInterval) -> Date {
        agentStarts.date(of: tab.id.uuidString, since: since, uptime: TerminalTab.now)
    }

    /// "main", from .git/HEAD (a worktree's .git file points to its own HEAD). No git process.
    static func branch(of folder: String) -> String? {
        let git = (folder as NSString).appendingPathComponent(".git")
        var headPath = (git as NSString).appendingPathComponent("HEAD")
        if isRegularFile(git), let text = try? String(contentsOfFile: git, encoding: .utf8), text.hasPrefix("gitdir: ") {
            var dir = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
            if !dir.hasPrefix("/") { dir = (folder as NSString).appendingPathComponent(dir) }
            headPath = (dir as NSString).appendingPathComponent("HEAD")
        }
        guard isRegularFile(headPath), let head = try? String(contentsOfFile: headPath, encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref: refs/heads/") { return String(line.dropFirst(16)) }
        return line.count >= 7 ? String(line.prefix(7)) : nil // detached: the commit
    }

    /// "just now", "12 min ago", "3 h ago", "yesterday", "Tue", "Sep 14".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "\(Int(seconds / 3600)) h ago" }
        if calendar.isDateInYesterday(date) { return "yesterday" }
        if seconds < 6 * 86400 { return weekday.string(from: date) }
        let thisYear: Bool = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return (thisYear ? monthDay : monthDayYear).string(from: date)
    }

    /// Made once each, not for every row drawn: "Tue", "Sep 14" and "Sep 14, 2025", as the user's region writes them.
    private static let weekday: DateFormatter = formatter("EEE")
    private static let monthDay: DateFormatter = formatter("MMM d")
    private static let monthDayYear: DateFormatter = formatter("MMM d yyyy")

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static func color(_ agent: AgentKind) -> NSColor {
        switch agent {
        case .claude: return Theme.agentMark("claude")
        case .codex: return Theme.agentMark("codex")
        case .commandCode: return Theme.agentMark("commandCode")
        case .gemini: return Theme.agentMark("gemini")
        case .qwen: return Theme.agentMark("qwen")
        case .opencode: return Theme.agentMark("opencode")
        case .cursor: return Theme.agentMark("cursor")
        case .copilot: return Theme.agentMark("copilot")
        }
    }
}

/// Which sessions are open in which of this Mac's tabs (from `AgentSessions.openSessions`).
struct SessionTabs {
    var open: [String: String] = [:]

    /// The tab `session` is open in, while that tab still runs an agent.
    func tab(of session: AgentSession) -> (controller: TerminalWindowController, tab: TerminalTab)? {
        guard let key = AgentSessions.tab(of: session, in: open), let app = AppDelegate.shared else { return nil }
        for controller in app.controllers {
            if let tab = controller.tabs.first(where: { $0.id.uuidString == key }), tab.status.running, tab.status.kind == .agent {
                return (controller, tab)
            }
        }
        return nil
    }
}

/// One session in a list: its title on the first line; the agent (with its colour), when, the branch and
/// the model on the second. A session open in a tab, or in an agent running elsewhere, says so.
final class SessionCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SessionCell")
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let dot = NSView()

    /// The title's font, as shown.
    var titleFont: NSFont? {
        guard title.attributedStringValue.length > 0 else { return nil }
        return title.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        Typography.singleLine(title, truncation: .byTruncatingTail)
        Typography.singleLine(detail, truncation: .byTruncatingTail)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        for view in [dot, title, detail] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            detail.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// `sizes`: the session picker's are the chat's (View › Bigger and Smaller, plan 050 R34); elsewhere the 13-point design.
    func show(_ session: AgentSession, project: String?, inTab: Bool = false, sizes: ChatTextSizes = ChatTextSizes(base: ChatTextSizes.standard)) {
        // A name you gave it reads a little stronger than one the agent made up.
        title.attributedStringValue = NSAttributedString(string: session.title, attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(sizes.body), weight: session.named ? .semibold : .regular), .foregroundColor: Theme.text,
        ])
        dot.themedBackground(SessionStore.color(session.agent))
        var parts = [session.agent.name, SessionStore.when(session.updatedAt)]
        if let project, session.cwd != project, session.cwd.hasPrefix(project + "/") {
            parts.append(String(session.cwd.dropFirst(project.count + 1))) // started in a subfolder
        }
        if let branch = session.gitBranch { parts.append("⎇ " + branch) }
        if let model = session.model { parts.append(model) }
        let text = NSMutableAttributedString()
        if inTab || session.isRunning {
            let open: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: CGFloat(sizes.secondary), weight: .medium),
                                                       .foregroundColor: Theme.done]
            text.append(NSAttributedString(string: inTab ? "● open in a tab" : "● open in a running agent", attributes: open))
            text.append(ChatBlockRenderer.gap(open))
        }
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: CGFloat(sizes.secondary)), .foregroundColor: Theme.textDim]
        for (index, part) in parts.enumerated() {
            if index > 0 { text.append(ChatBlockRenderer.separator(dim)) }
            text.append(NSAttributedString(string: part, attributes: dim))
        }
        detail.attributedStringValue = text
        let command = SessionStore.commandPrefix + session.resumeCommand()
        toolTip = session.title + "\n" + session.cwd + "\n" + (inTab ? "Open in a tab now" : command)
        let state = inTab ? ", open in a tab" : session.isRunning ? ", open in a running agent" : ""
        setAccessibilityLabel("\(session.title), \(session.agent.name), \(SessionStore.when(session.updatedAt))" + state)
    }
}

extension AppDelegate {
    /// Picks a session up again: the project's window (opened if needed), a new tab in the folder the
    /// agent worked in, and its resume command typed and run there. A session already open in a tab goes
    /// to that tab instead of starting a second copy of it (`tabs`); a fork always gets a tab of its own.
    func resume(_ session: AgentSession, fork: Bool, project: String, tabs: SessionTabs = SessionTabs()) {
        if !fork, let open = tabs.tab(of: session) { return goTo(open.tab, in: open.controller) }
        let controller = openFolder(project, newWindow: false)
        let exists = FileManager.default.fileExists(atPath: session.cwd)
        let command = SessionStore.commandPrefix + session.resumeCommand(fork: fork)
        controller.runInNewTab(directory: exists ? session.cwd : project, command: command, title: nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Brings a tab and its window to the front.
    func goTo(_ tab: TerminalTab, in controller: TerminalWindowController) {
        controller.show(tab)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// ⌥⌘O in a project window: the project's agent sessions, newest first; type to filter, ↩ resumes (or goes
/// to the tab the session is open in), ⌘↩ forks (a copy, leaving the original as it was).
final class SessionsPanelController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    var onResume: ((AgentSession, _ fork: Bool) -> Void)?
    private let panel = GoToFilePanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 100), styleMask: [.borderless],
                                      backing: .buffered, defer: false)
    private let field = NSTextField()
    private let table = NSTableView()
    private let footer = NSTextField(labelWithString: "")
    private let hints = NSTextField(labelWithString: "")
    /// The selected session's last turns, beside the list.
    let preview = SessionPreview()
    private var all: [AgentSession] = []
    private var rows: [AgentSession] = []
    private var tabs = SessionTabs()
    private var project = ""

    override init() {
        super.init()
        build()
    }

    func show(project: String, over parent: NSWindow) {
        self.project = canonicalPath(project)
        field.stringValue = ""
        all = []
        rows = []
        tabs = SessionTabs()
        table.reloadData()
        updateHints()
        preview.show(nil)
        footer.stringValue = "Reading sessions…"
        let frame = parent.frame
        let width = min(980, frame.width - 40)
        applySizes()
        let height: CGFloat = 52 + table.rowHeight * 9 + 30
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: parent.contentTop - 72 - height, width: width, height: height), display: false)
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        let requested = self.project
        SessionStore.load(requested) { [weak self] listing, tabs in
            guard let self, self.project == requested, self.panel.isVisible else { return }
            self.all = listing.sessions
            self.tabs = tabs
            self.filter()
            if !listing.problems.isEmpty {
                self.footer.stringValue += ChatUsageLine.separator + "Could not read: " + listing.problems.keys.map(\.name).sorted().joined(separator: ", ")
            }
        }
    }

    func close() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    var isVisible: Bool { panel.isVisible }
    var shownTitles: [String] { rows.map(\.title) }
    var panelWindow: NSWindow { panel }
    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue; filter() }
    }

    private func filter() {
        rows = AgentSessions.matching(all, field.stringValue)
        table.reloadData()
        if !rows.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        preview.show(rows[safe: table.selectedRow])
        let name = (project as NSString).lastPathComponent
        footer.stringValue = all.isEmpty ? "No agent sessions in \(name) yet."
            : "\(rows.count) of \(all.count) sessions in \(name)"
        updateHints()
    }

    /// What ↩ and ⌘↩ do for the selected session: go to its tab when it is open in one, and no fork for
    /// an agent that cannot.
    private func updateHints() {
        let session = rows[safe: table.selectedRow]
        let inTab = session.map { tabs.tab(of: $0) != nil } ?? false
        var parts = [inTab ? "↩ go to tab" : "↩ resume"]
        if session?.agent.canFork != false { parts.append("⌘↩ fork") }
        parts.append("esc close")
        hints.stringValue = parts.joined(separator: ChatUsageLine.separator)
    }

    var hintText: String { hints.stringValue }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateHints()
        preview.show(rows[safe: table.selectedRow])
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            resumeSelected(fork: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private func move(by delta: Int) {
        guard !rows.isEmpty else { return }
        let row = max(0, min(rows.count - 1, max(0, table.selectedRow) + delta))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() { resumeSelected(fork: false) }

    func resumeSelected(fork: Bool) {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard rows.indices.contains(row) else { return NSSound.beep() }
        let session = rows[row]
        if fork, !session.agent.canFork {
            footer.stringValue = "\(session.agent.name) cannot fork a session from the command line."
            return NSSound.beep()
        }
        close()
        if !fork, let open = tabs.tab(of: session) { return AppDelegate.shared.goTo(open.tab, in: open.controller) }
        onResume?(session, fork)
    }

    private func build() {
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.appearance = nil // the app\'s look (Settings › General › Appearance)
        let background = NSView()
        background.wantsLayer = true
        background.themedBackground(Theme.bar)
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.themedBorder(WorkSplitView.line)
        panel.contentView = background

        let glass = NSImageView(image: NSImage(systemSymbolName: "bubble.left.and.text.bubble.right", accessibilityDescription: nil) ?? NSImage())
        glass.contentTintColor = Theme.textDim
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = Theme.text
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        let rule = NSBox()
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = WorkSplitView.line
        table.addTableColumn(NSTableColumn(identifier: .init("session")))
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // Its counts change as the user types: tabular digits.
        footer.textColor = Theme.textDim
        footer.lineBreakMode = .byTruncatingTail
        hints.textColor = Theme.textDim
        let divider = NSBox()
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = WorkSplitView.line
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let previewWidth = preview.widthAnchor.constraint(equalTo: background.widthAnchor, multiplier: 0.42)
        previewWidth.priority = .defaultHigh
        for view in [glass, field, rule, scroll, divider, preview, footer, hints] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            glass.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            glass.widthAnchor.constraint(equalToConstant: 18),
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 14),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            rule.topAnchor.constraint(equalTo: background.topAnchor, constant: 51),
            rule.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: rule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            divider.topAnchor.constraint(equalTo: rule.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.trailingAnchor.constraint(equalTo: preview.leadingAnchor),
            preview.topAnchor.constraint(equalTo: rule.bottomAnchor),
            preview.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            preview.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            // The preview takes what the list leaves past 560 points, none in a narrow window.
            previewWidth,
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 520),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -8),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: hints.leadingAnchor, constant: -12),
            hints.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            hints.firstBaselineAnchor.constraint(equalTo: footer.firstBaselineAnchor),
        ])
        table.tableColumns.first?.resizingMask = .autoresizingMask
        table.tableColumns.first?.width = 560
        applySizes()
    }

    /// The fonts and rows at the chat's sizes (View › Bigger and Smaller, plan 050 R34): 16, 13 and 11 points and
    /// 46-point rows at the 13-point design. Applied as it shows, and again while it shows when the size changes.
    func applySizes() {
        let sizes = LiveChatView.sizes
        guard sizes != appliedSizes else { return }
        appliedSizes = sizes
        field.font = .systemFont(ofSize: CGFloat(sizes.field))
        field.placeholderAttributedString = NSAttributedString(string: "Resume an agent session", attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(sizes.field)), .foregroundColor: Theme.system(.placeholder),
        ])
        table.rowHeight = CGFloat(sizes.scaled(46))
        footer.font = .monospacedDigitSystemFont(ofSize: CGFloat(sizes.secondary), weight: .regular)
        hints.font = .systemFont(ofSize: CGFloat(sizes.secondary))
        table.reloadData()
    }

    private var appliedSizes: ChatTextSizes?

    /// For the self-test: the search field's, a row's title's and the footer's point sizes.
    var fontSizes: (field: CGFloat, title: CGFloat, footer: CGFloat) {
        let cell = rows.isEmpty ? nil : table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? SessionCell
        let title = cell?.titleFont?.pointSize ?? 0
        return (field.font?.pointSize ?? 0, title, footer.font?.pointSize ?? 0)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { GoToFileRowView() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: SessionCell.identifier, owner: self) as? SessionCell ?? SessionCell()
        cell.show(rows[row], project: project, inTab: tabs.tab(of: rows[row]) != nil, sizes: appliedSizes ?? LiveChatView.sizes)
        return cell
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { close() }
    }
}
