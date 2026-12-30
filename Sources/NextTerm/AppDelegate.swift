import AppKit
import NextTermCore
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuDelegate, NSMenuItemValidation {
    // Set in main.swift before the app runs; every window controller talks to it.
    nonisolated(unsafe) static var shared: AppDelegate!

    private(set) var controllers: [TerminalWindowController] = []
    private(set) var isTerminating = false
    private var lastBadge = -1
    /// Last notification per tab, to rate-limit noisy programs.
    private var lastNotified: [UUID: (at: Date, key: String)] = [:]
    /// The same for each of herdr's agents, by its id ("<tab id>/<pane>").
    private var lastHerdrNotified: [String: (at: Date, key: String)] = [:]
    /// herdr agents' notices still in Notification Center, by id: who posted each (a tab's id, or "host:<id>" for a host
    /// with no herdr tab), its agent's pane, and whether it was about a decision (else a finish), so each is withdrawn
    /// once its agent no longer needs the user that way.
    private var herdrDelivered: [String: (owner: String, pane: String, decision: Bool)] = [:]
    /// The categories registered for notices' buttons, by id, the order they came in (the oldest give way), and their
    /// buttons, which the self-test reads.
    var noticeCategories: [String: UNNotificationCategory] = [:]
    var noticeCategoryOrder: [String] = []
    var noticeActions: [String: [NoticeActions.Action]] = [:]
    /// When Next Term last posted its own notice for each tab (system uptime): a program's notice for the tab soon
    /// after it is dropped (ProgramNotice.repeatWindow). The self-test clears it between its checks.
    var ownNoticeAt: [UUID: TimeInterval] = [:]
    #if DEBUG
    /// Stands in for whether Next Term is in front, for the self-test's notices that come from a tab's own output.
    var appActiveStandIn: Bool?
    #endif
    /// When a notification last played its sound: tabs finishing together make one sound, not one each.
    var lastSoundAt = Date.distantPast
    /// Next Term › Undo Agent Setup…, shown while an agent's setup can be undone (AgentSetupUndo).
    var undoAgentSetupItem: NSMenuItem?
    /// File › Reopen Windows from Before the Update, shown while some did not come back (BeforeUpdate).
    var reopenBeforeUpdateItem: NSMenuItem?

    /// The editor's font size, which terminals use too while they have no size of their own.
    var fontSize: CGFloat {
        get {
            let saved = UserDefaults.standard.double(forKey: "fontSize")
            return saved > 0 ? CGFloat(saved) : Theme.defaultFontSize
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "fontSize") }
    }

    /// The terminal's own font size (Settings › Terminal), or nil while terminals use the editor's: saved only
    /// once it is set, so nothing changes for anyone until then.
    var terminalOwnFontSize: CGFloat? {
        get {
            let saved = UserDefaults.standard.double(forKey: "terminalFontSize")
            return saved > 0 ? CGFloat(saved) : nil
        }
        set {
            if let newValue { UserDefaults.standard.set(Double(newValue), forKey: "terminalFontSize") }
            else { UserDefaults.standard.removeObject(forKey: "terminalFontSize") }
        }
    }

    /// The size terminals use: their own, else the editor's.
    var terminalFontSize: CGFloat { terminalOwnFontSize ?? fontSize }

    var sidebarVisible: Bool {
        get { UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sidebarVisible") }
    }

    var sidebarWidth: CGFloat {
        get {
            let saved = UserDefaults.standard.double(forKey: "sidebarWidth")
            return saved >= 160 ? CGFloat(saved) : ProjectSidebarView.defaultWidth
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "sidebarWidth") }
    }

    /// Where the terminal sits relative to the editor.
    typealias TerminalPosition = NextTermCore.TerminalPosition

    enum SidebarSide: String {
        case left, right
        /// As View's position menus list it.
        var title: String { self == .left ? "Left" : "Right" }
    }

    var terminalPosition: TerminalPosition {
        get { TerminalPosition(stored: UserDefaults.standard.string(forKey: "terminalPosition")) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "terminalPosition") }
    }

    var sidebarSide: SidebarSide {
        get { SidebarSide(rawValue: UserDefaults.standard.string(forKey: "sidebarSide") ?? "") ?? .left }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "sidebarSide") }
    }

    /// Where the terminal's tabs show: along its bar at the top, or in a list down its left or right.
    var terminalTabs: TerminalTabsSetting {
        get { TerminalTabsSetting(stored: UserDefaults.standard.string(forKey: TerminalTabsSetting.key)) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: TerminalTabsSetting.key) }
    }

    /// Show Folders: every row of the tab list gets a second line, the tab's folder or the question its agent asks.
    var tabListShowsFolders: Bool {
        get { UserDefaults.standard.bool(forKey: "tabListShowsFolders") }
        set { UserDefaults.standard.set(newValue, forKey: "tabListShowsFolders") }
    }

    // MARK: the window column

    /// Every window's column (WindowColumns): its rows, whether it shows, and what changed.
    let windowColumns = WindowColumns()
    /// Settings › General's checkbox follows the View menu, and the menu Settings.
    static let windowColumnChanged = Notification.Name(WindowColumnSettings.changedName)

    /// "Show the window column when two or more windows are open" (Settings › General, View › Hide Window Column): on
    /// unless turned off, for every window.
    var showsWindowColumn: Bool {
        get { WindowColumnSettings.shown(UserDefaults.standard.object(forKey: WindowColumnSettings.shownKey)) }
        set {
            guard newValue != showsWindowColumn else { return }
            UserDefaults.standard.set(newValue, forKey: WindowColumnSettings.shownKey)
            WindowColumnOffer.columnSet(shown: newValue, windows: windowIndex.windows.count, now: Date(), .standard)
            windowColumns.dismissOffer()
            windowColumns.settingsChanged()
            NotificationCenter.default.post(name: Self.windowColumnChanged, object: nil)
        }
    }

    /// Unfolded in every window (⌃⌘S, View › Expand Window Column, the column's chevron); folded by default.
    var windowColumnExpanded: Bool {
        get { WindowColumnSettings.expanded(UserDefaults.standard.object(forKey: WindowColumnSettings.expandedKey)) }
        set {
            guard newValue != windowColumnExpanded else { return }
            UserDefaults.standard.set(newValue, forKey: WindowColumnSettings.expandedKey)
            // Pinned or folded back, by any route: the column's basics are known.
            MainActor.assumeIsolated { HintCenter.shared.retire(.columnBasics, reason: .actionPerformed) }
            windowColumns.settingsChanged()
            NotificationCenter.default.post(name: Self.windowColumnChanged, object: nil)
        }
    }

    /// View › Hide Window Column, or Show Window Column while it is off (⌃⇧⌘S). With fewer than two windows open nothing
    /// on the screen changes, so a notice says what did.
    @objc func toggleWindowColumn(_ sender: Any?) {
        showsWindowColumn.toggle()
        guard windowIndex.windows.count < 2, !GitToast.isShowing,
              let window = (NSApp.keyWindow?.windowController as? TerminalWindowController)?.window else { return }
        GitToast.show(WindowColumnSettings.unseenLine(shown: showsWindowColumn), in: window)
    }

    /// Help › Show Tips Again, as Settings › General's Reset Tips: tips seen or closed show again, each on its trigger.
    @objc func showTipsAgain(_ sender: Any?) { MainActor.assumeIsolated { HintCenter.shared.reset() } }
    /// File › Go to Anything…: every tab and project by name, over the window in front.
    @objc func goToAnything(_ sender: Any?) {
        let front: TerminalWindowController? = (NSApp.keyWindow?.windowController as? TerminalWindowController)
            ?? (NSApp.mainWindow?.windowController as? TerminalWindowController)
        GoToAnythingPanel.toggle(from: front)
    }

    /// View › Collapse Window Column, or Expand Window Column while it is folded: every window at once.
    @objc func toggleWindowColumnExpanded(_ sender: Any?) { windowColumnExpanded.toggle() }

    /// A click on a window's badge or row: that window in front, with its tab as it is. Nothing it shows changes.
    func bringForward(_ id: Int) {
        guard let controller = controllers.first(where: { $0.indexID == id && !$0.hasClosed }), let window = controller.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func setTerminalPosition(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let position = TerminalPosition(rawValue: raw) else { return }
        moveTerminal(to: position, announce: true)
    }

    /// Settings › Terminal › Position follows the menus.
    static let terminalPositionChanged = Notification.Name("NextTermTerminalPositionChanged")

    /// Moves the terminal in every window. The position it has already changes nothing: no window is laid out
    /// again, so a folded terminal stays folded and no divider moves. `announce`: the user chose it (a menu,
    /// Settings); with no file open in the window in front its terminal fills it, so a notice says where the
    /// terminal goes once a file opens, rather than the choice seeming ignored.
    func moveTerminal(to position: TerminalPosition, announce: Bool = false) {
        guard position != terminalPosition else { return }
        terminalPosition = position
        // Moved, by any route (the View menu, the terminal's ⋯, Settings, an import, an agent): the hint on it is done.
        MainActor.assumeIsolated { HintCenter.shared.retire(.terminalBeside, reason: .actionPerformed) }
        controllers.forEach { $0.applyLayout() }
        NotificationCenter.default.post(name: Self.terminalPositionChanged, object: nil)
        guard announce, let front = TerminalWindow.front, let controller = front.windowController as? TerminalWindowController,
              controller.editorArea.isHidden else { return }
        GitToast.show(position.noticeWithNoFileOpen, in: front)
    }

    /// The editor's line height, as a multiple of the font's natural line height (1.35: readable code).
    static let lineHeights: [CGFloat] = [1.0, 1.15, 1.25, 1.35, 1.5, 1.75, 2.0]

    var editorLineHeight: CGFloat {
        get {
            let saved = UserDefaults.standard.double(forKey: "editorLineHeight")
            return saved >= 1 && saved <= 2.5 ? CGFloat(saved) : 1.35
        }
        set {
            UserDefaults.standard.set(Double(min(2.5, max(1, newValue))), forKey: "editorLineHeight")
            controllers.forEach { $0.editorArea.applyFont() }
        }
    }

    @objc func setLineHeight(_ sender: NSMenuItem) {
        if let value = sender.representedObject as? Double { editorLineHeight = CGFloat(value) }
    }

    // MARK: Claude Code link

    /// Claude Code in a tab sees the editor's selection (and ⌥⌘K goes straight into its prompt).
    var shareWithClaude: Bool {
        get { UserDefaults.standard.object(forKey: "shareWithClaude") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "shareWithClaude")
            if newValue { startClaudeLink() } else { ClaudeIDEServer.shared.stop(); GeminiIDEServer.shared.stop() }
        }
    }

    // MARK: MCP

    /// Any AI agent can drive Next Term through its MCP server (`nxtrm mcp`): list projects and tabs,
    /// start agents, give them prompts, read their screens. On unless turned off in Settings.
    var agentControl: Bool {
        get { UserDefaults.standard.object(forKey: "agentControl") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "agentControl")
            MainActor.assumeIsolated { RemoteAccess.shared.agentControlChanged(newValue) } // off: Remote access too
            if newValue { startAgentControl() } else { MCPControlServer.shared.stop(); MCPRegistration.update(on: false) }
            syncBuiltInSkills()
        }
    }

    /// Settings › Editor › "Agents offer to run parallel work in tabs" (MCP: agents_offer_tabs): Next Term's next-term-tabs
    /// skill (BuiltInSkill) in its skill library over MCP (list_skills, get_skill), and its line first in the MCP
    /// instructions an agent in a tab gets (MCPBridge), and its copy in the agents' skills folders (BuiltInSkillInstall).
    /// On by default; off takes all three out at once.
    static let offerTabsKey = "agentsOfferTabs"
    static let offerTabsChanged = Notification.Name("NextTermAgentsOfferTabsChanged")
    var agentsOfferTabs: Bool {
        get { UserDefaults.standard.object(forKey: Self.offerTabsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.offerTabsKey)
            NotificationCenter.default.post(name: Self.offerTabsChanged, object: nil)
            syncBuiltInSkills()
        }
    }

    /// Next Term's own skills in its library: none while agents may not control Next Term, next-term-tabs only while
    /// agents offer tabs.
    var builtInSkills: [BuiltInSkill] { agentControl ? BuiltInSkill.offered(tabs: agentsOfferTabs) : [] }

    /// The agents' skills folders get the same skills the library offers, at launch and when agent control or the tabs
    /// setting changes. Never in a self-test, whose home is the user's own, and never from an update.
    func syncBuiltInSkills() {
        guard !SelfTest.isRequested else { return }
        let wanted: [BuiltInSkill] = builtInSkills
        MainActor.assumeIsolated { BuiltInSkillInstall.sync(wanted: wanted) }
    }

    /// Settings › Editor › "When an agent opens a tab" (MCP: agents_bring_tabs_forward): its window comes forward and
    /// takes focus, comes forward only, or stays where it is (AgentArrival). The tab never takes the keyboard by itself.
    static let agentArrivalKey = "agentsBringTabsForward"
    static let agentArrivalChanged = Notification.Name("NextTermAgentArrivalChanged")
    var agentArrival: AgentArrival.Mode {
        get { UserDefaults.standard.string(forKey: Self.agentArrivalKey).flatMap(AgentArrival.Mode.init(rawValue:)) ?? .focus }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.agentArrivalKey)
            NotificationCenter.default.post(name: Self.agentArrivalChanged, object: nil)
        }
    }

    func startAgentControl() {
        SecretsStore.marksLoadedBeforeSocket = SecretsStore.marksLoaded
        MCPControlServer.shared.start(path: SelfTest.isRequested ? SelfTest.mcpSocketPath : nil)
        AgentChatWatch.removeLeftovers(socket: MCPControlServer.shared.path) // plan 047: journals of an earlier run
        MCPRegistration.update(on: true)
    }

    /// Which tab each connected `claude` runs in.
    private(set) var claudeTabs: [ClaudeIDEServer.ClientID: Weak<TerminalTab>] = [:]

    private func startClaudeLink() {
        let server = ClaudeIDEServer.shared
        server.onClientReady = { [weak self] client, pid in
            guard let self else { return }
            let tabs = self.controllers.flatMap(\.tabs)
            if let pid, let tab = ClaudeIDEServer.tab(for: pid, among: tabs) { self.claudeTabs[client] = Weak(tab) }
            // It starts with whatever the editor shows now.
            let window = self.claudeTabs[client]?.value.flatMap { tab in self.controllers.first { $0.tabs.contains { $0 === tab } } }
            (window ?? self.controllers.last)?.shareSelectionWithClaude(only: [client])
        }
        server.onClientGone = { [weak self] client in self?.claudeTabs.removeValue(forKey: client) }
        // opencode connects without the token: only from a process in one of these shells (IDEPeer).
        server.tabShells = { [weak self] in
            guard let self else { return [] }
            let tabs = self.controllers.flatMap(\.tabs).filter { $0.remote == nil }
            return tabs.map { $0.view.process.shellPid }
        }
        // Claude's proposed edits: shown as a diff in the window of the tab it runs in.
        server.onOpenDiff = { [weak self] client, path, proposed, tabName in
            guard let self else { return }
            let tab = self.claudeTabs[client]?.value
            let controller = tab.flatMap { tab in self.controllers.first { $0.tabs.contains { $0 === tab } } }
                ?? (NSApp.keyWindow?.windowController as? TerminalWindowController) ?? self.controllers.last
            guard let controller else { return ClaudeIDEServer.shared.resolveDiff(tabName, accepted: false, text: nil) }
            let original: String = {
                guard isRegularFile(path), let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let (text, _) = TextFile.decode(data) else { return "" }
                return text
            }()
            let proposal = DiffPane.Proposal(original: original, proposed: proposed, author: "Claude", tag: tabName, client: client)
            controller.editorArea.openProposal(for: canonicalPath(path), proposal: proposal) { accepted, text in
                ClaudeIDEServer.shared.resolveDiff(tabName, accepted: accepted, text: text)
            }
        }
        server.onCloseDiffs = { [weak self] client, names in
            guard let self else { return }
            for controller in self.controllers {
                for pane in controller.editorArea.proposals where pane.proposal?.client == client && names.contains(pane.proposal?.tag ?? "") {
                    controller.editorArea.close(pane)
                }
            }
        }
        server.start(workspaces: controllers.compactMap(\.project))
        let gemini = GeminiIDEServer.shared
        gemini.onOpenDiff = { [weak self] path, proposed in
            guard let self, let controller = (NSApp.keyWindow?.windowController as? TerminalWindowController) ?? self.controllers.last else { return }
            let original = isRegularFile(path) ? ((try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { TextFile.decode($0)?.text } ?? "") : ""
            // One proposal per file: a new one replaces the old.
            for pane in controller.editorArea.proposals where pane.proposal?.tag == "gemini:" + path { controller.editorArea.close(pane) }
            let proposal = DiffPane.Proposal(original: original, proposed: proposed, author: "Gemini", tag: "gemini:" + path, client: nil)
            controller.editorArea.openProposal(for: canonicalPath(path), proposal: proposal) { accepted, text in
                GeminiIDEServer.shared.decided(path, accepted: accepted, content: text)
            }
        }
        gemini.onCloseDiff = { [weak self] path in
            for controller in self?.controllers ?? [] {
                for pane in controller.editorArea.proposals where pane.proposal?.tag == "gemini:" + path {
                    controller.editorArea.close(pane)
                }
            }
        }
        gemini.start(workspaces: agentWorkspaces)
        enableAgentIDEModes()
    }

    /// Gemini CLI and Qwen Code read their IDE switch when they start: keep it on while Next Term's is.
    func enableAgentIDEModes() {
        if agentControl { MCPRegistration.update(on: true) } // Gemini can drop it when it rewrites its settings
        guard shareWithClaude, !SelfTest.isRequested else { return } // the self-test never edits your settings
        DispatchQueue.global(qos: .utility).async {
            for file in AgentIDESettings.settingsFiles() { AgentIDESettings.ensureEnabled(file, overridingOff: true) }
        }
    }

    /// Every folder a tab works in (projects, the sidebar's roots, each tab's own project): Gemini CLI and
    /// Qwen Code connect only from inside one of these. Never a folder that is never a project (the home folder, /:
    /// ProjectRoot.isNeverRoot), from which they would connect wherever they start.
    var agentWorkspaces: [String] {
        var roots: [String] = []
        for controller in controllers {
            if let project = controller.project { roots.append(project) }
            if let root = controller.sidebar.root?.path { roots.append(root) }
            roots += controller.tabs.compactMap { (tab: TerminalTab) -> String? in ProjectRoot.project(from: tab.directory) }
        }
        var seen = Set<String>()
        return roots.map(canonicalPath).filter { !ProjectRoot.isNeverRoot($0) && seen.insert($0).inserted }
    }

    /// The `claude` clients whose tab is in `controller` (and, for the key window, ones whose tab is unknown).
    func claudeClients(in controller: TerminalWindowController) -> Set<ClaudeIDEServer.ClientID> {
        var result = Set<ClaudeIDEServer.ClientID>()
        for client in ClaudeIDEServer.shared.clients where client.ready {
            if let tab = claudeTabs[client.id]?.value {
                if controller.tabs.contains(where: { $0 === tab }) { result.insert(client.id) }
            } else if NSApp.keyWindow === controller.window {
                result.insert(client.id)
            }
        }
        return result
    }

    func claudeClient(for tab: TerminalTab) -> ClaudeIDEServer.ClientID? {
        claudeTabs.first { $0.value.value === tab }?.key
    }

    /// The open projects, so a `claude` started in another terminal inside one finds Next Term too, and a kept remote
    /// tab waiting for its project's window reattaches once it opens.
    func projectsChanged() {
        ClaudeIDEServer.shared.updateWorkspaces(controllers.compactMap(\.project))
        GeminiIDEServer.shared.updateWorkspaces(agentWorkspaces)
        updateCopilotFolders()
        RemoteConnection.projectsChanged()
        MainActor.assumeIsolated { ProjectHistoryRecorder.shared.update(controllers) }
    }

    /// Brand icons on configuration folders (.github, .claude, .idea); off: they stay plain and quiet.
    var iconsOnDotFolders: Bool {
        get { UserDefaults.standard.bool(forKey: "iconsOnDotFolders") }
        set {
            UserDefaults.standard.set(newValue, forKey: "iconsOnDotFolders")
            controllers.forEach { $0.sidebar.outline.reloadData() }
        }
    }

    /// One click in the project sidebar opens a file, in a preview tab, and opens or closes a folder (off: a click
    /// selects, and a double-click does those). Read at each click, so it applies to every window at once. Turning it
    /// off keeps every preview as an ordinary tab. A new install has it on, stored at its first launch
    /// (`SidebarClick.settleDefault`); an install used before that never chose keeps it off, and a key never written
    /// reads off.
    var sidebarSingleClickOpens: Bool {
        get { UserDefaults.standard.bool(forKey: SidebarClick.settingKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: SidebarClick.settingKey)
            if !newValue { controllers.forEach { $0.editorArea.keepPreview() } }
        }
    }

    @objc func toggleSidebarSingleClick(_ sender: Any?) {
        sidebarSingleClickOpens.toggle()
    }

    /// Long lines in the editor wrap at the edge (on unless turned off).
    var softWrap: Bool {
        get { UserDefaults.standard.object(forKey: "softWrap") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "softWrap") }
    }

    /// View › Privacy › Suggestions While Typing: on or off for every tab, as Settings › Terminal › While typing sets it (stored).
    @objc func toggleSuggestionsWhileTyping(_ sender: Any?) {
        GhostPreferences.set(!GhostPreferences.isOn)
    }

    /// View › Privacy › Private Mode (suggestions while typing): none show and nothing is recorded, for every tab, until it is
    /// turned off or Next Term quits.
    @objc func togglePrivateMode(_ sender: Any?) {
        GhostPreferences.setPrivateMode(!GhostPreferences.privateMode)
    }

    @objc func toggleSoftWrap(_ sender: Any?) {
        softWrap.toggle()
        controllers.forEach { $0.editorArea.applyWrap() }
    }

    /// The values in .env files drawn as bullets, for screen shares (off unless turned on). Changing it
    /// also undoes each file's own choice from the View menu.
    var hidesEnvValues: Bool {
        get { UserDefaults.standard.bool(forKey: "hideEnvValues") }
        set {
            UserDefaults.standard.set(newValue, forKey: "hideEnvValues")
            controllers.forEach { $0.editorArea.applyEnvValuesSetting() }
        }
    }

    /// Markdown files open in Live Preview (on unless turned off in Settings › Editor). A file's own choice from View › Editor ›
    /// Markdown Live Preview wins (markdownViewChoices); changing this, every open file without one follows.
    var markdownLivePreview: Bool {
        get { UserDefaults.standard.object(forKey: "markdownLivePreview") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "markdownLivePreview")
            controllers.forEach { $0.editorArea.applyMarkdownPreviewSetting() }
        }
    }

    /// Each Markdown file's own choice of Live Preview or Source, the newest 500.
    var markdownViewChoices: MarkdownViewChoices {
        get { MarkdownViewChoices.decode(UserDefaults.standard.data(forKey: MarkdownViewChoices.defaultsKey)) }
        set { UserDefaults.standard.set(newValue.encoded(), forKey: MarkdownViewChoices.defaultsKey) }
    }

    /// The Markdown files last shown in Preview (the editor's Edit | Preview), the newest 500; any other opens in Edit.
    var markdownReadingChoices: MarkdownReadingChoices {
        get { MarkdownReadingChoices.decode(UserDefaults.standard.data(forKey: MarkdownReadingChoices.defaultsKey)) }
        set { UserDefaults.standard.set(newValue.encoded(), forKey: MarkdownReadingChoices.defaultsKey) }
    }

    /// Who last changed each line, in a column beside the line numbers (off unless turned on).
    var blameAnnotations: Bool {
        get { UserDefaults.standard.bool(forKey: "blameAnnotations") }
        set { UserDefaults.standard.set(newValue, forKey: "blameAnnotations") }
    }

    @objc func toggleBlameAnnotations(_ sender: Any?) {
        blameAnnotations.toggle()
        applyBlame(announce: blameAnnotations)
    }

    /// The caret line's last commit, dimmed after its text (off unless turned on).
    var currentLineBlame: Bool {
        get { UserDefaults.standard.bool(forKey: "currentLineBlame") }
        set { UserDefaults.standard.set(newValue, forKey: "currentLineBlame") }
    }

    @objc func toggleCurrentLineBlame(_ sender: Any?) {
        currentLineBlame.toggle()
        applyBlame(announce: currentLineBlame)
    }

    /// Current Line Blame on or off, as the menu sets it, without a word about a file that has none (an import).
    func setCurrentLineBlame(_ on: Bool) {
        currentLineBlame = on
        applyBlame(announce: false)
    }

    /// Turning blame on says so when the file in front has none (outside git, too large).
    private func applyBlame(announce: Bool) {
        controllers.forEach { $0.editorArea.applyBlame(announce: announce && $0.window?.isKeyWindow == true) }
    }

    /// View › Project Sidebar Position › Left or Right.
    @objc func chooseSidebarSide(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let side = SidebarSide(rawValue: raw), side != sidebarSide else { return }
        toggleSidebarSide(sender)
    }

    /// View › Window Column Position › Left or Right: on the sidebar's side, it follows the sidebar again.
    @objc func chooseWindowColumnSide(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let side = SidebarSide(rawValue: raw) else { return }
        setWindowColumnSide(side)
    }

    /// View › Project Sidebar Position › Move to the Other Side, and the sidebar's ⋯.
    @objc func toggleSidebarSide(_ sender: Any?) {
        sidebarSide = sidebarSide == .left ? .right : .left
        controllers.forEach { $0.applyLayout() }
    }

    /// View › Window Column Position › Move to the Other Side: the column to the other edge; on the sidebar's side again,
    /// it follows the sidebar again.
    @objc func toggleWindowColumnSide(_ sender: Any?) {
        setWindowColumnSide(windowColumnOnRight ? .left : .right)
    }

    /// The window column's side, when the user chose one apart from the project sidebar's; nil, it is on the sidebar's
    /// side, as it always was.
    var windowColumnSide: SidebarSide? {
        get { SidebarSide(rawValue: UserDefaults.standard.string(forKey: "windowColumnSide") ?? "") }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "windowColumnSide") }
    }

    /// Where the window column is: its own side, else the project sidebar's.
    var windowColumnOnRight: Bool { (windowColumnSide ?? sidebarSide) == .right }

    /// The window column to `side` in every window (View menu, set_layout): on the sidebar's side it follows the sidebar again.
    func setWindowColumnSide(_ side: SidebarSide) {
        // Moved, by any route: the hint on moving it is never needed again.
        if (side == .right) != windowColumnOnRight { MainActor.assumeIsolated { HintCenter.shared.retire(.columnSide, reason: .actionPerformed) } }
        windowColumnSide = side == sidebarSide ? nil : side
        controllers.forEach { $0.applyLayout() }
    }

    @objc func setTerminalTabs(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tabs = TerminalTabsSetting(rawValue: raw) else { return }
        moveTerminalTabs(to: tabs)
    }

    /// Settings › Terminal › Tabs follows the menus.
    static let terminalTabsChanged = Notification.Name("NextTermTerminalTabsChanged")

    /// Puts the terminal's tabs on top, or in a list down its left or right, in every window. Only the tabs move: the
    /// sidebar, the editor, the terminal's position and every split stay where they are, and a folded terminal stays
    /// folded. The place they have already changes nothing.
    func moveTerminalTabs(to tabs: TerminalTabsSetting) {
        guard tabs != terminalTabs else { return }
        terminalTabs = tabs
        controllers.forEach { $0.applyTerminalTabs() }
        NotificationCenter.default.post(name: Self.terminalTabsChanged, object: nil)
    }

    /// View › Terminal Tabs › Show Folders, in every window.
    @objc func toggleTabListFolders(_ sender: Any?) {
        tabListShowsFolders.toggle()
        controllers.forEach { $0.refresh() }
    }

    /// How much of the work area open files get; the terminal has the rest. Kept apart for the terminal beside
    /// the editor and above or below it, as a width dragged for one is no height for the other.
    func editorFraction(sideBySide: Bool) -> CGFloat {
        let defaults = UserDefaults.standard
        let own = defaults.object(forKey: EditorShare.key(sideBySide: sideBySide)) as? Double
        return EditorShare.share(own: own, shared: defaults.object(forKey: EditorShare.sharedKey) as? Double)
    }

    func setEditorFraction(_ share: CGFloat, sideBySide: Bool) {
        UserDefaults.standard.set(Double(EditorShare.kept(share)), forKey: EditorShare.key(sideBySide: sideBySide))
    }

    /// Notifications need a real bundle (`swift run` has none).
    private var notificationCenter: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    // MARK: lifecycle

    /// Where a launch reads Settings › General, and where the projects open at quit are kept: the user's defaults, or the
    /// relaunch harness's own suite (`SelfTest.keptDefaults`).
    let launchDefaults = SelfTest.keptDefaults ?? .standard
    /// Kept remote tabs (tmux, herdr) wait for the first terminal window: they never open one of their own while the
    /// Welcome window is up.
    private(set) var remoteRestorePending = false
    /// A folder or file came through `application(_:open:)`. Read once, as the launch finishes: the launch named one.
    private var openedAtLaunch = false
    /// What `application(_:open:)` names, by when it comes (R32): held until the launch hook has built the restored
    /// windows, then opened in front of them as `nxtrm` opens it until the launch has shown what it shows.
    private var requests = ProjectOpening.LaunchRequests()
    /// Links that came before the launch's windows were built; nil once they have been followed.
    private var pendingLinks: [URL]? = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single clicks in the sidebar: on for a new install, kept as it was for one used before. First, before this
        // launch writes any of the keys that tell the two apart (SidebarClick.usedInstallKeys). Not in the self-test,
        // whose defaults look new at every run: its clicks part sets the setting itself.
        if !SelfTest.isRequested { SidebarClick.settleDefault(in: .standard) }
        // "How do you like to work?": a new install's first launch only, read before the launch writes any of the keys that
        // tell a new install from one used before. Never in a self-test.
        if !SelfTest.isRequested { layoutPickerDue = LayoutPicker.isDue(in: .standard) }
        MainActor.assumeIsolated { ThemeWatch.start() } // the app's look, before any window opens (plan 049)
        MainActor.assumeIsolated { CommandW.start() } // every popover shown is known, for ⌘W to close it first
        UsersWindow.watchCloses() // a key panel's close leaves the keyboard in the tab in front (plan 032)
        // Secrets' marks first, with no crypto, so the first MCP answer and IDE message are already masked; then the
        // load check, off the main thread.
        MainActor.assumeIsolated { SecretsStore.shared.loadMarks() }
        MainActor.assumeIsolated { SecretReminders.start() } // key rotation reminders: first checked once the load is done
        if !SelfTest.isRequested { MainActor.assumeIsolated { AttentionMetrics.shared.start() } } // plan 050 R23: the minute's look
        syncBuiltInSkills()
        Task { @MainActor in await SecretsStore.shared.load() }
        // Every key in Next Term, in any of its windows: the typing an agent's window waits out (AgentArrival).
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            UserKeys.pressed()
            return event
        }
        // Tab and Return through every dialog's buttons, with Keyboard navigation off as it is by default (DialogKeys).
        MainActor.assumeIsolated { DialogKeys.install() }
        RemotePoller.shared.start() // status of remote tabs, from their hosts
        followAgentSpinner()
        MainActor.assumeIsolated { PanelWindowKeys.install() } // File and Window keys in a panel never reach the project behind
        MainActor.assumeIsolated { SecureKeyboard.start() } // Secure Keyboard Entry: the toggle, and on at a password
        // Claude Code's IDE link, before the first tab so every tab can use it.
        if shareWithClaude { startClaudeLink() }
        if shareWithCopilot { startCopilotLink() } // Copilot CLI's, in CopilotIDE.swift
        // The MCP socket too: tabs are told where it is. Off, the Claude app may still have the entry: it was
        // open when the setting was turned off, and closed after Next Term.
        if agentControl { startAgentControl() } else { MCPRegistration.update(on: false, claudeAppOnly: true) }
        MCPRegistration.watchClaudeApp()
        // An MCP server added to an agent's own config from now on: one calm offer to use it in every agent (MCPHubOffer).
        MainActor.assumeIsolated { MCPHubOffer.start() }
        // The menus as built are the defaults, read before they are the menu bar (which keeps one item per key).
        let menu = buildMenu()
        KeyboardShortcuts.shared.capture(menu)
        NSApp.mainMenu = menu
        setUpNotifications()
        MainActor.assumeIsolated { RemoteAccess.shared.launched() } // starts again if saved on
        // Fetches the open repositories now and then (Settings › Editor › Git); in the self-test, only its own.
        BackgroundFetcher.shared.start()
        // Write the shell integration before the first shell starts. Without it tabs fall back to process polling.
        if AppSupport.zshIntegrationDirectory == nil { NSLog("Next Term: could not install zsh integration") }
        #if DEBUG
        // The relaunch harness's shells read its own zsh config, from the first tab the restore opens.
        if SelfTest.mode == .relaunchHarness { SelfTestRestore.prepareShells() }
        #endif
        // The launch hook (KTD14): the sessions folder taken, unless another Next Term holds it, and what the last update,
        // quit or crash left brought back, as Settings › General and the restore step say. Its windows are built by the
        // time it returns, before the self-test branch and `--open-request`, so a request launch keeps the quit's session
        // too and opens in front of it (R32). From here on the session is saved, and at the quit.
        let restore = MainActor.assumeIsolated { SessionRestore.shared.launch(settings: LaunchSettings(defaults: launchDefaults)) }
        let named = requests.restored()
        if let links = pendingLinks {
            pendingLinks = nil
            DispatchQueue.main.async { links.forEach(LinkHandler.follow) }
        }
        NSApp.activate(ignoringOtherApps: true)
        // `nxtrm` in a terminal, while Next Term runs.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(commandLineRequest(_:)),
                                                            name: .init(CommandLineOpen.notificationName), object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        #if DEBUG
        // A step of the relaunch harness: a launch as the app's own, in the harness's folder and defaults, with no update
        // check, no `nxtrm` link and no clean-up in Application Support. SelfTestRestore drives the rest.
        if SelfTest.mode == .relaunchHarness {
            // A step launched as `nxtrm` launches the app opens what it names, as the app's own launch does.
            let command = Self.openRequest(in: CommandLine.arguments)
            if let command { handle(command) }
            open(named, asRequest: true)
            let kind: LaunchKind = command != nil || openedAtLaunch ? .request : .normal
            openAtLaunch(kind: kind, restore: restore, settings: LaunchSettings(defaults: launchDefaults), mayOfferImport: false)
            requests.shown()
            restoreRemoteTabsOnceAWindowOpens()
            GhostPreferences.testIsOn = false // its tabs record nothing, and → moves the cursor
            return SelfTestRestore.run(restore: restore)
        }
        #endif
        // Once the restore has shown its windows: any from before an update that did not come back (BeforeUpdate).
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { MainActor.assumeIsolated { BeforeUpdateControl.launchCheck() } }
        // And the agents that ran at the last quit and didn't come back: their worktrees' notice, as an agent ending gives.
        if !SelfTest.isRequested { DispatchQueue.main.asyncAfter(deadline: .now() + 15) { AgentPlaces.shared.offerAfterQuit() } }
        if SelfTest.isRequested {
            // A normal launch, with the Welcome window whatever is saved and no import offer. The self-test's first
            // check opens the window the others use.
            var welcomeFirst = LaunchSettings()
            welcomeFirst.opens = .welcome
            openAtLaunch(kind: .normal, restore: .notRun, settings: welcomeFirst, mayOfferImport: false)
            requests.shown()
            restoreRemoteTabsOnceAWindowOpens()
            SelfTest.run()
            return
        }
        // `nxtrm` started us: what it asked for opens, in front of what the restore brought back, and the launch shows
        // nothing more. So does a folder dropped on the app, `open -a "Next Term" dir` and Finder's Open With: those that
        // arrived before the hook open now, and those that arrive before the launch has shown what it shows open as they
        // come, each as `nxtrm` opens it (`application(_:open:)`).
        let command = Self.openRequest(in: CommandLine.arguments)
        let kind: LaunchKind = command != nil || openedAtLaunch ? .request : .normal
        // `nxtrm` in other terminals: linked where that needs no password, else offered once with one.
        CommandLineTool.registerQuietly()
        MainActor.assumeIsolated { Updater.shared.start() }
        // The supporter program (plan 051): the first launch on record, the monthly reminder's looks, the weekly refresh.
        // Dormant, showing and fetching nothing, while SupporterProgram.isLive is false.
        MainActor.assumeIsolated { Supporter.shared.start() }
        // An update's disk image and folder that a quit or a crash left mid-staging.
        Updater.removeLeftovers()
        // Images pasted as a path a day ago or more.
        DispatchQueue.global(qos: .utility).async { ImagePaste.removeOld(in: ImagePaste.parent, now: Date()) }
        // The window column hidden before its time was kept: the two weeks before it is offered again start now.
        WindowColumnOffer.stampHidden(shown: showsWindowColumn, now: Date(), .standard)
        // Each hint new to this install, once: those whose feature is in use already retire, and the rest wait for their trigger.
        MainActor.assumeIsolated { HintCenter.shared.seed(hintsInUse) }
        // Skill updates, once a day, for Agents › Skills…' count.
        MainActor.assumeIsolated { SkillsUpdateCheck.start() }
        // Settings › Agents' scheduled updates: every schedule is Off until the user picks one, and then nothing is read.
        MainActor.assumeIsolated { AgentCLIManager.shared.start() }
        if let command { handle(command) }
        open(named, asRequest: true)
        let show = { [self] in
            openAtLaunch(kind: kind, restore: restore)
            requests.shown()
            restoreRemoteTabsOnceAWindowOpens()
        }
        // A launch to open a document can get it just after this: a turn later, its window is open, and the launch
        // shows nothing more.
        let isDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if isDefault { show() } else { DispatchQueue.main.async { show() } }
    }

    /// What `nxtrm` asked for, when it started Next Term (`--open-request`).
    private static func openRequest(in arguments: [String]) -> OpenCommand? {
        guard let flag = arguments.firstIndex(of: "--open-request"), flag + 1 < arguments.count else { return nil }
        return try? JSONDecoder().decode(OpenCommand.self, from: Data(arguments[flag + 1].utf8))
    }

    /// What a launch shows, and a Dock click with no window (LaunchDecision): the projects to reopen, the Welcome
    /// window, or on the first run "Coming from another app?" and then the Welcome window. Nothing more once a
    /// terminal window is open: one the launch hook restored, or one a request opened. Settings › General is read each
    /// time, so a change applies from the next one.
    private func openAtLaunch(kind: LaunchKind, restore: LaunchRestoreResult = .notRun) {
        let settings = LaunchSettings(defaults: launchDefaults)
        let offered = UserDefaults.standard.bool(forKey: "importOffered")
        openAtLaunch(kind: kind, restore: restore, settings: settings, mayOfferImport: !offered && recentProjects.isEmpty)
    }

    private func openAtLaunch(kind: LaunchKind, restore: LaunchRestoreResult, settings: LaunchSettings, mayOfferImport: Bool) {
        let input = LaunchInput(kind: kind, restore: restore, terminalWindowOpen: !controllers.isEmpty, settings: settings,
                                sessionProjects: sessionProjects, recentProjects: recent.paths, mayOfferImport: mayOfferImport)
        // The layout picker comes only over the Welcome window this launch shows, never over a restore.
        let offersLayouts = layoutPickerDue
        layoutPickerDue = false
        switch LaunchDecision.opening(input, exists: isFolder) {
        case .nothing: break
        case .reopen(let paths):
            windowColumns.holdsOffers = true // the last session's projects, not windows the user opens now
            defer { windowColumns.holdsOffers = false }
            for path in paths { openWindow(directory: path, project: path) }
        case .welcome:
            showWelcome(nil)
            if offersLayouts { offerLayoutPicker() }
        case .importThenWelcome: offerImportThenWelcome(thenLayouts: offersLayouts)
        case .newTerminal: openWindow(directory: newWindowDirectory) // where Settings › Terminal › New tabs says, as ⌘N
        }
    }

    /// Kept remote tabs reattach once the launch has a terminal window: now if it opened one, else when the first one
    /// opens (`openWindow`).
    private func restoreRemoteTabsOnceAWindowOpens() {
        if controllers.isEmpty { remoteRestorePending = true } else { restoreRemoteTabs() }
    }

    private func restoreRemoteTabs() {
        remoteRestorePending = false
        // A turn later: the window may have closed by then, and the Welcome window come back, so the tabs wait for the
        // next one rather than open a window of their own. Each waits for its own project's window (RemoteConnection).
        DispatchQueue.main.async { [self] in
            if controllers.isEmpty { remoteRestorePending = true } else { RemoteConnection.restoreTabs() }
        }
    }

    // MARK: nxtrm

    @objc private func commandLineRequest(_ notification: Notification) {
        guard let text = notification.userInfo?["request"] as? String,
              let command = try? JSONDecoder().decode(OpenCommand.self, from: Data(text.utf8)),
              command.app == Bundle.main.bundlePath else { return } // another copy of Next Term's request
        handle(command)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Opens what `nxtrm` asked for: folders as projects, files in the editor at their line.
    func handle(_ command: OpenCommand) {
        if command.items.isEmpty {
            if command.newWindow || controllers.isEmpty { newWindow(nil) }
            return
        }
        for item in command.items {
            if item.isDirectory {
                openFolder(item.path, newWindow: command.newWindow)
            } else {
                openFile(item.path, line: item.line, column: item.column ?? 1, newWindow: command.newWindow)
            }
        }
    }

    /// A folder from outside (nxtrm, Finder, an agent): its window if it is open, an unused window, or a new one.
    /// A linked worktree's folder is kept out of Recent Projects, as Open in New Window keeps it (openWorktreeWindow).
    /// `forAgent`: an agent asked over MCP. Nothing comes forward here (the caller's presentForAgent brings it as
    /// AgentArrival says), a new window's first tab waits for the user's choice, the Welcome window stays while the user
    /// types in it, and the empty window the user is in is not taken for the project.
    @discardableResult
    func openFolder(_ path: String, newWindow: Bool, forAgent: Bool = false) -> TerminalWindowController {
        let path = canonicalPath(path)
        // An agent's temporary folder (its scratchpad) is never a recent project (AgentScratch).
        if WorktreeWindow.repository(ofLinkedWorktree: path) == nil, AgentScratch.isRemembered(path, byAgent: forAgent) { recent.add(path) }
        closeWelcome(forAgent: forAgent)
        if !newWindow, let open = controllers.first(where: { $0.project == path && !$0.hasClosed }) {
            if !forAgent { open.window?.makeKeyAndOrderFront(nil) }
            return open
        } else if !newWindow, let unused = controllers.first(where: { $0.isPristine && !$0.hasClosed && !(forAgent && $0.hasUsersKeyboard) }) {
            unused.adoptProject(path)
            if !forAgent { unused.window?.makeKeyAndOrderFront(nil) }
            return unused
        } else {
            return openWindow(directory: path, project: path, forAgent: forAgent)
        }
    }

    /// The Welcome window closes as a project opens, unless an agent opened it while the user types in the Welcome window.
    private func closeWelcome(forAgent: Bool) {
        if forAgent, let window = welcome?.window, window.isKeyWindow { return }
        welcome?.close()
    }

    /// A file from outside: in the window whose project holds it, else the front window, else a new window
    /// on the file's project (its git root, or its folder), or one with no project when its folder is never one.
    /// `forAgent`: open_in_editor. The file opens without taking the keyboard, and its window comes forward as
    /// AgentArrival says, not as a window the user went to.
    func openFile(_ path: String, line: Int?, column: Int, newWindow: Bool, forAgent: Bool = false) {
        let path = canonicalPath(path)
        let owners = controllers.filter { controller in !controller.hasClosed && (controller.project.map { path.hasPrefix($0 + "/") } ?? false) }
        let owner = owners.max { ($0.project?.count ?? 0) < ($1.project?.count ?? 0) }
        let front = (NSApp.keyWindow?.windowController as? TerminalWindowController) ?? controllers.last
        let target: TerminalWindowController
        if !newWindow, let window = owner ?? front {
            target = window
        } else if let root = ProjectRoot.project(from: (path as NSString).deletingLastPathComponent) {
            recent.add(root)
            target = openWindow(directory: root, project: root, forAgent: forAgent)
        } else {
            // A file in a folder that is never a project (~/notes.txt): a window with no project, in that folder.
            target = openWindow(directory: (path as NSString).deletingLastPathComponent, forAgent: forAgent)
        }
        closeWelcome(forAgent: forAgent)
        if forAgent {
            target.openFile(URL(fileURLWithPath: path), line: line, column: column, focus: false)
            target.presentForAgent(nil)
            return
        }
        target.window?.makeKeyAndOrderFront(nil)
        target.openFile(URL(fileURLWithPath: path), line: line, column: column)
    }

    private var settings: SettingsWindowController?
    /// The Settings window while it is open, for the self-test.
    var openSettings: SettingsWindowController? { settings?.window?.isVisible == true ? settings : nil }

    @objc func showSettings(_ sender: Any?) { showSettings(tab: nil) }

    /// Settings, on the tab it was left on, or on `tab` ("skills", SettingsWindowController's identifiers). `forAgent`
    /// (MCP show_settings): in front, but the keyboard stays where the user has it, as the approval window does.
    func showSettings(tab: String?, forAgent: Bool = false) {
        // The Claude app may have been opened since the last pass: what waits for it to quit, under the setting, is
        // worked out again (nothing is written while it is open).
        MCPRegistration.update(on: agentControl, claudeAppOnly: true)
        // An agent installed since the last look is added now, not at the next launch.
        MCPRegistration.refresh()
        if settings == nil { settings = SettingsWindowController() }
        settings?.reload()
        if let tab { settings?.showTab(tab) }
        guard !forAgent else {
            if settings?.window?.isMiniaturized == true { settings?.window?.deminiaturize(nil) }
            settings?.window?.orderFront(nil)
            return
        }
        settings?.showWindow(nil)
        settings?.window?.makeKeyAndOrderFront(nil)
    }

    #if DEBUG
    /// Settings › MCP Servers as it shows now, for the self-test.
    var showsMCPServersForTest: MCPServersSettingsView? { settings?.mcpServers }
    #endif

    /// A sign-in's lapse notice, clicked: Settings › MCP Servers with that server selected, Reconnect… beside it.
    func showMCPServer(url: String) {
        showSettings(tab: "mcp")
        settings?.mcpServers?.select(url: url)
    }

    /// What Agents › Suggest a Command… does while it is off: Settings › Terminal at its Suggestions row, which says so
    /// and how to turn it on.
    func showSuggestionSettings() {
        showSettings(tab: "terminal")
        settings?.showSuggestions()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        MainActor.assumeIsolated { Updater.shared.check(userInitiated: true) }
    }

    @objc func toggleAutomaticUpdates(_ sender: Any?) {
        MainActor.assumeIsolated { Updater.shared.automaticChecks.toggle() }
    }

    @objc func installCommandLineTool(_ sender: Any?) {
        CommandLineTool.install(from: NSApp.keyWindow)
    }

    /// The project windows open when Next Term last quit: a launch whose restore built no window reopens them when
    /// Settings › General says so, each with one fresh shell. Written at every quit, so changing the setting later works.
    /// What this install already shows of each hint's feature, read at launch for the hints' seeding: the settings each
    /// feature writes when used, a key the user rebound, and whether it was used before (Recent Projects, as kept).
    var hintsInUse: HintRules.InUse {
        let defaults = UserDefaults.standard
        return HintRules.InUse(columnSideChosen: windowColumnSide != nil,
                               columnExpandedEver: defaults.object(forKey: WindowColumnSettings.expandedKey) != nil,
                               terminalPositionChosen: defaults.object(forKey: "terminalPosition") != nil,
                               worktreesFoldedEver: defaults.object(forKey: WindowColumnSettings.foldedKey) != nil,
                               existingInstall: !(defaults.stringArray(forKey: "recentProjects") ?? []).isEmpty,
                               overrides: Set(KeyboardShortcuts.shared.bindings.overrides.keys))
    }

    private var sessionProjects: [String] {
        get { launchDefaults.stringArray(forKey: "sessionProjects") ?? [] }
        set { launchDefaults.set(newValue, forKey: "sessionProjects") }
    }

    private func isFolder(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// The first run: "Coming from another app?" when an app to import from is found (only once), then the Welcome
    /// window, which lists the projects brought over and their agents' sessions.
    private func offerImportThenWelcome(thenLayouts: Bool) {
        guard !ImportSources.detect().isEmpty else {
            showWelcome(nil)
            if thenLayouts { offerLayoutPicker() }
            return
        }
        UserDefaults.standard.set(true, forKey: "importOffered")
        ImportWindowController.shared.showChooser(firstRun: true) { [weak self] _ in
            // Not when a window opened meanwhile (`nxtrm`, a folder dropped on the Dock icon).
            guard let self, self.controllers.isEmpty else { return }
            self.showWelcome(nil)
            if thenLayouts { self.offerLayoutPicker() }
        }
    }

    /// "How do you like to work?" over the Welcome window, once it is up: shown once, then never again by itself.
    private func offerLayoutPicker() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.controllers.isEmpty, let window = self.welcome?.window, window.isVisible, window.attachedSheet == nil else { return }
            LayoutPicker.markShown(in: .standard)
            LayoutPickerSheet.present(over: window)
        }
    }

    /// No question at launch: macOS asks the first time a notification is due (`deliver`), when the user can see
    /// why, or from Settings › Notifications › Send Test Notification.
    private func setUpNotifications() {
        guard let center = notificationCenter, !SelfTest.isRequested else { return }
        center.delegate = self
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus != .notDetermined else { return }
            DispatchQueue.main.async { self.notificationsAnswered = true }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, welcome?.window?.isVisible != true else { return true }
        // Windows open but none visible (every one minimized): the one used last comes back, and nothing else
        // (no second window for its project, nor AppKit's own reopen on top).
        if let last = controllers.max(by: { $0.lastKey < $1.lastKey }), let window = last.window {
            if window.isMiniaturized { window.deminiaturize(nil) } else { window.makeKeyAndOrderFront(nil) }
            return false
        }
        // Only the Welcome window, minimized: it comes back (opening the last project would close it).
        if let window = welcome?.window, window.isMiniaturized {
            window.deminiaturize(nil)
            return false
        }
        // No windows open: what Settings › General says, the Welcome window or the most recent project. AppKit's own
        // reopen adds nothing. A moment later, as `nxtrm` with no window open sends its request and this reopen in
        // either order: when the request has opened its window, or the Welcome window is up, nothing more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            guard controllers.isEmpty, welcome?.window?.isVisible != true else { return }
            openAtLaunch(kind: .dockReopen)
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Set while a quit asks its questions. They are app-modal, and main-queue work still runs under them (a download
    /// that ends, an MCP call): a second quit then is cancelled, and the update sheet is not offered (`Updater`).
    var askingToQuit = false
    /// Why the quit that went ahead happens, read as it went ahead: the quit's last save and the install go by it.
    private var terminatingFor: QuitReason?
    /// The update consent the quit went ahead under, read as it went ahead: the update's intent and its relaunch.
    private var terminatingUpdate: UpdateConsent?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A second quit while the first asks: cancelled, and the first's answers, its quit consent among them, stay its own.
        guard !askingToQuit else { return .terminateCancel }
        // A database save under way finishes first, then the quit starts again and asks as things stand.
        let saving: [DatabasePane] = controllers.flatMap(\.editorArea.savingDatabases)
        if !saving.isEmpty {
            EditorArea.afterSaving(saving) { DispatchQueue.main.async { NSApp.terminate(nil) } }
            return .terminateCancel
        }
        askingToQuit = true
        defer { askingToQuit = false }
        // The quit consent comes only from a press in this quit's questions (R30): none is left from a quit cancelled
        // before, and a cancel clears what this one gave. The update consent is Updater's, cleared when this quit is
        // cancelled.
        MainActor.assumeIsolated { SessionRestore.shared.quitConsent = false }
        // Why it quits is read once, before the questions: a download that ends under them never turns an update quit into
        // a user quit.
        let update = MainActor.assumeIsolated { Updater.shared.validConsent }
        let reason = quitReason
        guard let asking = askBeforeQuitting(update: update, reason: reason) else {
            MainActor.assumeIsolated { SessionRestore.shared.quitConsent = false }
            return .terminateCancel
        }
        let now = MainActor.assumeIsolated { Updater.shared.validConsent }
        guard case .goAhead(let ending) = QuitPolicy.ending(reason: reason, consentBefore: update, consentNow: now) else {
            // Another version was staged while it asked: the consent covered the one before, so the sheet asks again.
            MainActor.assumeIsolated { SessionRestore.shared.quitConsent = false }
            DispatchQueue.main.async { MainActor.assumeIsolated { Updater.shared.offerStaged() } }
            return .terminateCancel
        }
        MainActor.assumeIsolated { SessionRestore.shared.quitConsent = asking.quitConsent }
        isTerminating = true
        terminatingFor = ending
        terminatingUpdate = update
        // A skill change part-way finishes, and records its Undo, before Next Term quits.
        SkillsStore.waitForChanges()
        return .terminateNow
    }

    /// The quit's questions (QuitPolicy), one at a time: the save-changes, unsaved-values and "Quitting stops…" alerts
    /// whenever they apply, as always, with the resume question on one of them, or else the plain quit dialog on its
    /// own. Under an update consent: the unsaved-files and unsaved-values questions alone, with no checkbox, and when the
    /// plan got worse than the one the consent covers, no question at all but the update sheet again (R16). Nil when the
    /// quit is cancelled. The answer is saved only once the quit goes ahead; the quit consent comes from it (QuitAsking).
    /// `standIn`, for the self-test: answers each question in place of the user, its alert built as it would show.
    func askBeforeQuitting(update consent: UpdateConsent?, reason: QuitReason,
                           standIn: ((QuitQuestion, NSAlert) -> QuitPress)? = nil) -> QuitAsking? {
        let dirty = controllers.flatMap(\.editorArea.dirtyDocuments)
        let drafts = controllers.flatMap(\.editorArea.draftDatabases)
        let projects = openProjects
        let settings = LaunchSettings(defaults: launchDefaults)
        let sheetAttached = NSApp.windows.contains { $0.attachedSheet != nil }
        let busyCount = controllers.flatMap(\.busyTabs).count
        // The update quit plans again, to compare with the plan its consent covers (KTD2).
        let update: UpdateQuit? = consent.map { (consent: UpdateConsent) -> UpdateQuit in
            UpdateQuit(consent: consent, current: MainActor.assumeIsolated { UpdatePlanning.plan() })
        }
        let input = QuitInput(unsavedFiles: dirty.count, unsavedValues: drafts.count, busyTabs: busyCount, terminalWindows: controllers.count,
                              sheetAttached: sheetAttached, reason: reason, settings: settings, update: update)
        let questions: [QuitQuestion] = QuitPolicy.questions(input)
        var asking = QuitAsking()
        guard !questions.isEmpty else { return asking }
        if questions == [.updateSheet], let update {
            // Worse than what the user agreed to: this quit is cancelled, and the sheet shows again once it has returned.
            DispatchQueue.main.async { MainActor.assumeIsolated { UpdateKeepSessions.shared.showAgain(update) } }
            return nil
        }
        // A quit from the Dock while Next Term is behind another app: its first question shows in front.
        if standIn == nil { NSApp.activate(ignoringOtherApps: true) }
        // Each question on its alert, or answered by the stand-in.
        func dialog(_ question: QuitQuestion, _ shown: QuitAlertDialog) -> any QuitDialog {
            guard let standIn else { return shown }
            return StandInQuitDialog(shown) { standIn(question, shown.alert) }
        }
        var plannedBusy: QuitQuestion?
        for question in questions {
            switch question {
            case .saveChanges(let checkbox):
                let alert = Self.saveBeforeQuittingAlert(dirty.map(\.name))
                let box = checkbox.map { QuitReopenPrompt.addCheckbox(to: alert, checked: $0, projects: projects) }
                // Save, Cancel, Don’t Save, as they were added. The box is read once a button is pressed (QuitAsking.ask).
                let shown = dialog(question, QuitAlertDialog(alert, presses: [.save, .cancel, .goOn], box: box))
                switch asking.ask(question, on: shown) {
                case .save:
                    guard controllers.allSatisfy({ $0.editorArea.saveAll() }) else { return nil }
                case .goOn:
                    break
                case .cancel:
                    return nil
                }
            case .unsavedValues(let checkbox):
                // No Save: a database's save is asynchronous and one value at a time, so its tab saves it (R22).
                // Cancel, Quit Anyway, as they were added; Cancel holds Return and ⎋.
                let alert = UnsavedValueAlert.make(drafts, .quit)
                let box = checkbox.map { QuitReopenPrompt.addCheckbox(to: alert, checked: $0, projects: projects) }
                let shown = dialog(question, QuitAlertDialog(alert, presses: [.cancel, .goOn], box: box))
                guard asking.ask(question, on: shown) == .goOn else { return nil }
            case .busy:
                plannedBusy = question // asked below, once the busy tabs are read again
            case .quit(let checkbox):
                guard askPlain(checked: checkbox, projects: projects, into: &asking, dialog: dialog) else { return nil }
            case .updateSheet:
                return nil
            }
        }
        if let update {
            // The update path asks nothing about busy tabs: the sheet showed what stops. A tab that turned busy under the
            // unsaved-files question makes the plan worse: the sheet again, never "Quitting stops…".
            let now = UpdateQuit(consent: update.consent, current: MainActor.assumeIsolated { UpdatePlanning.plan() })
            guard UpdateFlow.worse(now.current, than: now.consent) == nil else {
                DispatchQueue.main.async { MainActor.assumeIsolated { UpdateKeepSessions.shared.showAgain(now) } }
                return nil
            }
            return asking
        }
        // Read again, as today: a tab that turned busy under a question before still gets "Quitting stops…". Only the
        // alert the policy chose carries the checkbox, so the question is never asked twice; when no tab is busy any more
        // and that alert was to carry it, the plain dialog asks instead (AE22, QuitPolicy.lastQuestion).
        let busy = controllers.flatMap(\.busyTabs)
        switch QuitPolicy.lastQuestion(planned: plannedBusy, busyTabs: busy.count) {
        case .busy(let checkbox):
            let alert = Self.quitStopsAlert(busy)
            let box = checkbox.map { QuitReopenPrompt.addCheckbox(to: alert, checked: $0, projects: projects) }
            let question: QuitQuestion = .busy(resumeCheckbox: checkbox)
            guard asking.ask(question, on: dialog(question, QuitAlertDialog(alert, presses: [.goOn, .cancel], box: box))) == .goOn else { return nil }
        case .quit(let checkbox):
            guard askPlain(checked: checkbox, projects: projects, into: &asking, dialog: dialog) else { return nil }
        case .saveChanges, .unsavedValues, .updateSheet, nil:
            break
        }
        asking.settings(from: settings)?.save(to: launchDefaults)
        return asking
    }

    /// The plain quit dialog, "Quit Next Term?", its answer put into `asking`. False when it was cancelled.
    private func askPlain(checked: Bool, projects: [String], into asking: inout QuitAsking,
                          dialog: (QuitQuestion, QuitAlertDialog) -> any QuitDialog) -> Bool {
        let prompt = QuitReopenPrompt(projects: projects, checked: checked)
        let question: QuitQuestion = .quit(resumeCheckbox: checked)
        return asking.ask(question, on: dialog(question, prompt.dialog)) == .goOn
    }

    /// Why this quit happens: the plain self-test, the reason the relaunch harness sets, a valid update consent (the update
    /// sheet's "Update Now", or "Wait for Them" at its countdown's end), a logout, restart or shutdown (the quit Apple
    /// event), or else the user. The relaunch harness checks it.
    var quitReason: QuitReason {
        var harness: QuitReason?
        #if DEBUG
        harness = SelfTestRestore.quitReason
        #endif
        let consent = MainActor.assumeIsolated { Updater.shared.validConsent != nil }
        let code = QuitReopenPrompt.reasonCode(of: NSAppleEventManager.shared().currentAppleEvent)
        return QuitReason.of(plainSelfTest: SelfTest.mode == .plain, harness: harness, updateConsent: consent, appleEventReason: code)
    }

    /// The windows' projects, each once, in window order: what the resume checkbox's tooltip names.
    private var openProjects: [String] {
        var seen = Set<String>()
        return controllers.compactMap(\.project).filter { seen.insert($0).inserted }
    }

    /// "Save changes to … before quitting?", for the unsaved files' names: Save (Save All), Cancel, Don’t Save (⌘D).
    static func saveBeforeQuittingAlert(_ names: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = names.count == 1 ? "Save changes to “\(names[0])” before quitting?"
            : "Save changes to \(names.count) files before quitting?"
        alert.informativeText = "Your changes are lost if you don’t save them."
        alert.addButton(withTitle: names.count == 1 ? "Save" : "Save All")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save").keyEquivalent = "d"
        return alert
    }

    /// "Quit Next Term?", with what quitting stops: Quit, Cancel. Quit is not the default, so Return quits nothing (R29);
    /// NSAlert gives Cancel ⎋. Quit stops what runs, so it is marked destructive.
    static func quitStopsAlert(_ busy: [TerminalTab]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit Next Term?"
        alert.informativeText = TerminalWindowController.stopText("Quitting stops", busy)
        let quit = alert.addButton(withTitle: "Quit")
        quit.keyEquivalent = ""
        quit.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.returnCancels() // Return keeps everything running; Tab reaches Quit (DialogKeys)
        return alert
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { RemoteAccess.shared.stopForQuit() } // first: the public door closes
        controllers.forEach { $0.sidebar.flushKeptState() } // each project's sidebar as the person left it
        // Each MCP call in flight hears that Next Term quits, or that it restarts for the update (KTD17).
        var restart: UpdateConsent?
        if (terminatingFor ?? quitReason) == .updateRelaunch {
            restart = terminatingUpdate ?? MainActor.assumeIsolated { Updater.shared.validConsent }
        }
        MCPRestoredTabs.drainAtQuit(update: restart)
        ClaudeIDEServer.shared.stop() // removes the lock file
        MainActor.assumeIsolated { AttentionMetrics.shared.save() } // the attention metrics' last counts (plan 050 R23)
        controllers.forEach { $0.saveProjectFrame() } // each project's window at the size it quits at (ProjectLayoutStore)
        GeminiIDEServer.shared.stop()
        CopilotIDEServer.shared.stop()
        // The quit's last save (KTD18): the update's, under its consent, or what Settings › General says now, with the quit's
        // answer saved; scrollback only while "Keep scrollback" is on.
        let reason = terminatingFor ?? quitReason
        let settings = LaunchSettings(defaults: launchDefaults)
        let update = terminatingUpdate
        MainActor.assumeIsolated {
            let sessions = SessionRestore.shared
            var finished = SessionRestore.Finished()
            var intent = QuitIntent.ordinary(reason: reason, settings: settings, consent: sessions.quitConsent)
            if reason == .updateRelaunch, let consent = update ?? Updater.shared.validConsent {
                intent = QuitIntent.forUpdate(consent, from: Updater.shared.current?.description ?? "")
                // The open decisions the restart drops get a definite answer now.
                UpdateHolds.shared.cancelAll()
            }
            if let intent { finished = sessions.finishAtQuit(intent, keepScrollback: settings.keepScrollback) }
            #if DEBUG
            // The relaunch harness reads the quit's last save as it left the sessions folder, before the install.
            if SelfTest.mode == .relaunchHarness { SelfTestRestore.quitSaved() }
            #endif
            // A logout, restart or shutdown installs nothing: it could end the install part-way. It waits for the next quit.
            // Only the update's quit starts the new version; any other installs it alone (R17).
            let relaunch = intent?.relaunches ?? false
            if reason.installsStagedUpdate { Updater.shared.installStagedUpdateOnQuit(sessions: finished, relaunch: relaunch) }
        }
        if SelfTest.mode != .plain { sessionProjects = controllers.compactMap(\.project) }
        RemoteConnection.saveTabs(controllers)
        // Every tab from one snapshot taken before any signal; what outlives the hangup gets SIGTERM after one
        // shared second at most (no wait at all when nothing does), tabs closed just before included.
        let waiting = TerminalTab.terminate(controllers.flatMap(\.tabs), finishLater: false)
        RemoteConnection.shutdown() // the master connections; sessions kept by tmux or herdr stay on their hosts
        TabHangup.finishAtQuit(waiting)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        SidebarSizing.refresh() // As macOS: the Mac's sidebar size may have changed meanwhile
        controllers.forEach { $0.refreshVisibility() }
        controllers.forEach { $0.activityChanged() } // the window in front has its project's glow at full strength again
    }

    func applicationDidResignActive(_ notification: Notification) {
        controllers.forEach { $0.refreshVisibility() }
        controllers.forEach { $0.activityChanged() }
    }

    // MARK: windows

    /// `forAgent`: an agent asked over MCP. The window is placed but not shown here (the caller's presentForAgent brings
    /// it), and its first tab waits for the user's choice.
    @discardableResult
    /// `tabInto`: merged into that window as a tab (plan 032), else a window of its own, never merged by macOS by itself.
    /// `filling`: puts tabs in the window, placed at its size, before it shows (a tab moved in), in place of a first tab.
    func openWindow(directory: String?, project: String? = nil, forAgent: Bool = false,
                    tabInto: TerminalWindowController? = nil,
                    filling: ((TerminalWindowController) -> Void)? = nil) -> TerminalWindowController {
        let controller = TerminalWindowController(directory: directory, project: project, firstTab: filling == nil, byAgent: forAgent)
        controller.onClose = { [weak self] closed, welcome in self?.windowClosed(closed, welcome: welcome) }
        closeWelcome(forAgent: forAgent)
        // Cascade from the terminal window in front (not the About panel or a sheet), at its size unless it
        // is in full screen, and never below the minimum.
        let front = (NSApp.keyWindow?.windowController as? TerminalWindowController)?.window ?? controllers.last?.window
        if let previous = front, previous.isVisible, let window = controller.window {
            var frame = previous.styleMask.contains(.fullScreen) ? window.frame : previous.frame
            frame.size.width = max(frame.width, window.minSize.width)
            frame.size.height = max(frame.height, window.minSize.height)
            window.setFrame(frame, display: false)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX, y: previous.frame.maxY)))
        } else {
            controller.window?.center()
        }
        // A project opened before comes back at the size it had, wherever it is opened from (ProjectLayoutStore); off a
        // window of the same project already there, by a cascade.
        if tabInto == nil, let window = controller.window, let frame = ProjectLayoutStore.frame(for: controller.project) {
            window.setFrame(frame, display: false)
            let taken: Bool = controllers.contains { (other: TerminalWindowController) -> Bool in
                guard let shown = other.window, shown.isVisible else { return false }
                return abs(shown.frame.minX - frame.minX) < 1 && abs(shown.frame.maxY - frame.maxY) < 1
            }
            if taken { window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: frame.minX, y: frame.maxY))) }
            controller.placeKeptWidths()
        }
        controllers.append(controller)
        indexed(controller) // in every window's column, before it shows
        if remoteRestorePending { restoreRemoteTabs() } // the launch's first terminal window
        filling?(controller)
        projectsChanged()
        if forAgent { return controller }
        if let host = tabInto?.window, let window = controller.window, host.isVisible {
            host.addTabbedWindow(window, ordered: .above)
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            WindowTabbing.withoutAutomaticTabbing {
                controller.showWindow(nil)
                controller.window?.makeKeyAndOrderFront(nil)
            }
        }
        windowColumns.windowOpened() // a window the user opened: a notice about the column, if one is due
        return controller
    }

    /// A window the restore built, placed and filled (SessionRestore), taken in: listed in every window's column and ⌘O
    /// in the order the restore takes them, the order they opened before, and not shown yet (`presentRestored`).
    func adoptRestored(_ controller: TerminalWindowController) {
        controller.onClose = { [weak self] closed, welcome in self?.windowClosed(closed, welcome: welcome) }
        welcome?.close()
        controllers.append(controller)
        indexed(controller) // in every window's column, before it shows
        if remoteRestorePending { restoreRemoteTabs() } // the launch's first terminal window
        projectsChanged()
    }

    /// A restored window taken in (`adoptRestored`), shown as it is, with no cascade and no first tab, in front.
    func presentRestored(_ controller: TerminalWindowController) {
        // Apart, whatever macOS prefers: the restore merges what was merged itself (SessionRestoreBuild).
        WindowTabbing.withoutAutomaticTabbing {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
        }
    }

    /// A terminal window closed.
    private func windowClosed(_ closed: TerminalWindowController, welcome: Bool) {
        // Out of the index at once: Go to Next Agent Needing You and the Welcome window never go to a closed window.
        windowIndex.remove(window: closed.indexID)
        windowColumns.rebuild()
        self.welcome?.windowsChanged()
        // Defer: the window is still mid-close in this call.
        DispatchQueue.main.async { [self] in
            controllers.removeAll { $0 === closed }
            updateBadge()
            projectsChanged()
            // Closing the last project (or the last window's last tab) leaves the Welcome window, with
            // recent projects, like an IDE.
            if welcome && controllers.isEmpty && !isTerminating { showWelcome(nil) }
        }
    }

    /// New Terminal (File › New Window, ⌘N, the Welcome window's row): a window with no project, its shell where Settings ›
    /// Terminal › New tabs says, as ⌘T with no window open (the home folder unless a folder is chosen there).
    @objc func newWindow(_ sender: Any?) {
        openWindow(directory: newWindowDirectory)
    }

    /// A worktree's own window, with one shell tab in its folder, titled "xCloud ▸ 7027-sso": the window
    /// already open on it brought forward, else a new one. Kept out of Recent Projects, which a repository's
    /// many worktrees would fill.
    @discardableResult
    func openWorktreeWindow(_ path: String) -> TerminalWindowController {
        let path = canonicalPath(path)
        welcome?.close()
        if let open = controllers.first(where: { $0.project == path }) {
            open.window?.makeKeyAndOrderFront(nil)
            return open
        }
        return openWindow(directory: path, project: path)
    }

    /// The open window in front: the key one, else the first still open.
    var frontOpenController: TerminalWindowController? {
        let open = controllers.filter { !$0.hasClosed }
        return open.first { $0.window?.isKeyWindow == true } ?? open.first
    }

    /// The window `tab` is in.
    func controller(of tab: TerminalTab) -> TerminalWindowController? {
        controllers.first { $0.group(of: tab) != nil }
    }

    /// Open as Project for the linked worktree `tab`'s agent works in, from its strip, its menu or its agent (MCP
    /// open_project with its tab): the tab moves, live, into the worktree's own window (moveTab), which comes to the front
    /// with it selected, and the strip's offer is answered. When it can't move, the tab and its strip stay where they are
    /// and a notice in its window says why. Nil when the move couldn't happen.
    @discardableResult
    func openAsProject(tab: TerminalTab, worktree: String) -> TerminalWindowController? {
        if let why = moveRefusal(tab, toProject: worktree) {
            GitToast.show(why, in: controller(of: tab)?.window, isError: true)
            return nil
        }
        guard let destination = moveTab(tab, toProject: worktree) else { return nil }
        AgentPlaces.shared.offerOpened(tab, worktree: worktree)
        return destination
    }

    /// How Open with New Session starts another session of the agent `tab` runs: its name for the first prompt, and the
    /// line the new tab types given that prompt. A Next Term agent session (`nxtrm agent claude`) starts as one again; any
    /// other agent as the tab started it (WorktreeLifecycle.NewSession.launch: its assignments, wrapper, program word and
    /// account or profile options kept), or by its bare name when nothing came before that name. Nil when Next Term can't
    /// start it so, and the strip and the menu leave that choice out.
    func newSessionStart(of tab: TerminalTab) -> (name: String, line: (String) -> String?)? {
        let status = tab.status
        guard tab.remote == nil, status.running, status.kind == .agent else { return nil }
        let typed = status.expandedCommand.isEmpty ? status.command : status.expandedCommand
        if status.program == CommandClassifier.agentSessionProgram {
            guard let id = WorktreeLifecycle.NewSession.agentSessionID(in: typed),
                  case let .success(agent) = ACPSessionTabs.agent(named: id) else { return nil }
            return (agent.name, { agent.sessionLine(launcher: ACPSessionTabs.launcher, prompt: $0) })
        }
        guard let kind = WorktreeLifecycle.NewSession.agent(running: status.program, typed: CommandClassifier.programName(typed)),
              let launch = WorktreeLifecycle.NewSession.launch(from: typed, agent: kind)
                ?? WorktreeLifecycle.NewSession.bareProgram(in: typed, agent: kind) else { return nil }
        return (kind.name, { WorktreeLifecycle.NewSession.commandLine(agent: kind, launch: launch, prompt: $0) })
    }

    #if DEBUG
    /// The self-test's stand-in agent, by its full path, in place of the agent's program.
    static var newSessionProgramForTest: String?
    #endif

    /// Open with New Session for the linked worktree `tab`'s agent works in, from its strip or its menu: the worktree
    /// opens as a project where Open as Project would put it (the window already open on it, else where the "Open
    /// projects in" setting says), and a new tab there starts the same agent, asked first to get its bearings. `tab`
    /// stays where it is, working. The strip's offer is answered. Nil, with a notice, when the folder has gone, is no
    /// worktree of a repository any more, or the tab's agent has ended since the choice showed.
    @discardableResult
    func openWithNewSession(tab: TerminalTab, worktree: Checkout) -> TerminalTab? {
        let path = canonicalPath(worktree.path)
        let name = (path as NSString).lastPathComponent
        guard let source = controller(of: tab) else { return nil }
        guard MCPSettings.isFolder(path) else {
            GitToast.show("\u{201C}\(name)\u{201D} isn\u{2019}t there any more: its folder was moved or removed.", in: source.window, isError: true)
            return nil
        }
        guard let repository = WorktreeWindow.repository(ofLinkedWorktree: path) else {
            AgentPlaces.shared.dismissOffer(tab, worktree: worktree.path)
            source.refresh()
            GitToast.show("\u{201C}\(name)\u{201D} isn\u{2019}t a worktree of its repository any more, so no session starts there.",
                          in: source.window, isError: true)
            return nil
        }
        guard let start = newSessionStart(of: tab) else {
            GitToast.show("The agent in this tab has ended, so there is no session to start beside it.", in: source.window, isError: true)
            return nil
        }
        let prompt = WorktreeLifecycle.NewSession.prompt(worktree: worktree, repository: repository.name, agentName: start.name)
        guard var line = start.line(prompt) else { return nil }
        #if DEBUG
        if let program = Self.newSessionProgramForTest { line = ShellQuote.quote(program) + " " + ShellQuote.quote(prompt) }
        #endif
        let open = controllers.first { !$0.hasClosed && $0.project == path }
        let destination: TerminalWindowController
        switch ProjectOpening.openAsProject(windowOpen: open != nil, setting: projectTarget,
                                            systemPrefersTabs: WindowTabbing.systemPrefersTabs(over: source)) {
        case .existing: destination = open ?? openWindow(directory: path, project: path)
        case .newTab: destination = openWindow(directory: path, project: path, tabInto: source)
        case .newWindow: destination = openWindow(directory: path, project: path)
        }
        let session = destination.runInNewTab(directory: path, command: AgentLook.line(line), title: nil)
        destination.window?.makeKeyAndOrderFront(nil)
        AgentPlaces.shared.offerOpened(tab, worktree: worktree.path)
        source.refresh() // the strip goes: its offer is answered
        return session
    }

    /// Why `tab` can't move into the window of the project at `path` now, in a sentence for a notice or an agent; nil
    /// when it can. The folder must still be there (a worktree removed or moved since its strip showed would open a window
    /// on nothing), the tab's window must not be asking something (a sheet is up), and its shell must still run.
    func moveRefusal(_ tab: TerminalTab, toProject path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard MCPSettings.isFolder(path) else {
            return "\u{201C}\(name)\u{201D} isn\u{2019}t there any more: its folder was moved or removed. The tab stays here."
        }
        guard let source = controller(of: tab) else { return "That tab is gone." }
        if source.window?.attachedSheet != nil {
            return "Its window is asking something: answer that first, then open \u{201C}\(name)\u{201D} as a project."
        }
        if tab.exited { return "The tab\u{2019}s shell has ended, so there is nothing to move." }
        return nil
    }

    /// Moves a tab into the window of the project at `path`, live: its program keeps running, with its scrollback, title,
    /// chat and prompt box (TerminalWindowController.attach, then detach in the window it leaves). The window already open
    /// on the project takes it; else a new one opens with no tab of its own, where ProjectOpening.openAsProject puts it,
    /// never in place of the window the tab leaves. That window comes to the front with the tab selected, and the window
    /// it leaves selects the tab beside it. Nil, with a beep, when moveRefusal says why it can't.
    @discardableResult
    func moveTab(_ tab: TerminalTab, toProject path: String) -> TerminalWindowController? {
        let path = canonicalPath(path)
        guard moveRefusal(tab, toProject: path) == nil, let source = controller(of: tab) else {
            NSSound.beep()
            return nil
        }
        let open = controllers.first { $0.project == path }
        if let open, open === source {
            source.show(tab)
            return source
        }
        let placement = ProjectOpening.openAsProject(windowOpen: open != nil, setting: projectTarget,
                                                     systemPrefersTabs: WindowTabbing.systemPrefersTabs(over: source))
        let paneView = source.paneView(of: tab)
        let destination: TerminalWindowController
        switch (placement, open) {
        case (.existing, let open?):
            destination = open
            destination.attach(tab, paneView: paneView)
        case (.newTab, _):
            destination = openWindow(directory: path, project: path, tabInto: source) { $0.attach(tab, paneView: paneView) }
        default:
            destination = openWindow(directory: path, project: path) { $0.attach(tab, paneView: paneView) }
        }
        source.detach(tab)
        destination.window?.makeKeyAndOrderFront(nil)
        return destination
    }

    /// Where Open in New Worktree… puts new folders (Settings › Editor › Git): beside the repository, or in
    /// its `.claude/worktrees` when it ignores that folder.
    var worktreeLocation: WorktreeLocation {
        get { WorktreeLocation(rawValue: UserDefaults.standard.string(forKey: "worktreeLocation") ?? "") ?? .beside }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "worktreeLocation") }
    }

    /// Open in New Worktree's choice for the ignored files (Copy, Link or Leave Out), as it was last left for the
    /// repository whose main checkout is `main`: before there was a choice, Copy where "Copy ignored files too" was
    /// ticked; Leave Out for one never seen. Saved when Create is pressed; the choice is the setting.
    func ignoredFilesChoice(for main: String) -> WorktreeCopy.Choice {
        let path = canonicalPath(main)
        let saved = UserDefaults.standard.dictionary(forKey: "worktreeIgnoredFiles")?[path] as? String
        let before = UserDefaults.standard.dictionary(forKey: "worktreeCopiesIgnored")?[path] as? Bool
        return WorktreeCopy.Choice.remembered(saved, copiedBefore: before)
    }

    func setIgnoredFilesChoice(_ choice: WorktreeCopy.Choice, for main: String) {
        let path = canonicalPath(main)
        var choices = UserDefaults.standard.dictionary(forKey: "worktreeIgnoredFiles") ?? [:]
        choices = choices.filter { FileManager.default.fileExists(atPath: $0.key) } // repositories gone since
        choices[path] = choice.rawValue
        UserDefaults.standard.set(choices, forKey: "worktreeIgnoredFiles")
        // The checkbox's own setting, now the choice holds it.
        if var before = UserDefaults.standard.dictionary(forKey: "worktreeCopiesIgnored"), before.removeValue(forKey: path) != nil {
            if before.isEmpty {
                UserDefaults.standard.removeObject(forKey: "worktreeCopiesIgnored")
            } else {
                UserDefaults.standard.set(before, forKey: "worktreeCopiesIgnored")
            }
        }
    }

    // MARK: projects

    private var recent: RecentProjects {
        get { RecentProjects(UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []) }
        set {
            UserDefaults.standard.set(newValue.paths, forKey: "recentProjects")
            // A folder dropped as missing, Clear Menu, or an import under the Welcome window: it lists them as they are now.
            if welcome?.window?.isVisible == true { welcome?.reloadProjects() }
            // And every window's "No project open", which otherwise refreshes only when its window becomes key.
            let showing: [TerminalWindowController] = controllers.filter { (controller: TerminalWindowController) -> Bool in
                controller.sidebar.showsNoProject
            }
            guard !showing.isEmpty else { return }
            let shown: [String] = newValue.existing()
            for controller in showing { controller.sidebar.noProject.show(recent: shown) }
        }
    }

    var recentProjects: [String] { recent.existing() }

    /// Projects brought over by an import: after Next Term's own, never pushing them out.
    func importRecentProjects(_ paths: [String]) -> [String] {
        var list = recent
        let added = list.appendImported(paths)
        recent = list
        return added
    }

    /// Sets the list as given (Undo of an import gives today’s list less what the import added).
    func setRecentProjects(_ paths: [String]) {
        recent = RecentProjects(paths)
    }

    /// A worktree removed or forgotten (GitActions.runRemoval): it leaves the list, with any project inside it, as its
    /// folder is gone. `places` spells the folder each way it may have been kept (as git and as the kernel spell it).
    func forgetRecentProjects(under places: [String]) {
        var list = recent
        for project in list.paths where places.contains(where: { project == $0 || project.hasPrefix($0 + "/") }) { list.remove(project) }
        if list.paths != recent.paths { recent = list }
        // The Welcome window's history too, so a removed worktree is not kept there as a folder gone for now.
        MainActor.assumeIsolated { ProjectHistoryRecorder.shared.forget(under: places) }
    }

    /// Where Open Project goes when the current window is in use: ask, this window, or a new one.
    typealias ProjectTarget = ProjectOpening.Setting

    /// File › Open Projects In, Settings › General's Projects row, the Ask dialog's remembered choice or an import set
    /// `projectTarget`: the Settings row follows.
    static let projectTargetChanged = Notification.Name("NextTermProjectTargetChanged")

    var projectTarget: ProjectTarget {
        get { ProjectTarget(rawValue: UserDefaults.standard.string(forKey: "openProjectsIn") ?? "") ?? .ask }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "openProjectsIn")
            NotificationCenter.default.post(name: Self.projectTargetChanged, object: self)
        }
    }

    private(set) var welcome: WelcomeWindowController?
    /// This launch shows the layout picker over its Welcome window: a new install's first launch (LayoutPicker.isDue).
    private var layoutPickerDue = false
    /// For the self-test, and the card that says Next Term added its tools to the user's agents (MCPRegistrationAnnouncer).
    var welcomeController: WelcomeWindowController? { welcome }

    /// File › Open Project… (⌘O): the Welcome window, as at the first launch: your projects with a search, their agents'
    /// sessions and your servers, and Open… for a folder not listed. A project chosen there opens as if from the window
    /// you asked in (`welcomeOrigin`). Asked again with the Welcome window in front, it is that Open….
    @objc func openProjectPanel(_ sender: Any?) {
        if let window = welcome?.window, window.isVisible {
            if let sheet = window.attachedSheet { return sheet.makeKeyAndOrderFront(nil) } // the panel is up already
            if window.isKeyWindow { return chooseProjectFolder(sender) }
        }
        showWelcome(sender)
    }

    /// Open…: the panel to choose a folder as a project. On the Welcome window in front (its Open… button, ⌘O there,
    /// Return with no project chosen) it comes over it; otherwise over the terminal window in front, or on its own.
    @objc func chooseProjectFolder(_ sender: Any?) {
        let overWelcome = welcome?.window.flatMap { $0.isVisible && $0.isKeyWindow ? $0 : nil }
        let from = overWelcome == nil ? NSApp.keyWindow?.windowController as? TerminalWindowController : welcomeOrigin
        chooseProjectFolder(from: from, over: overWelcome)
    }

    /// The same panel for a window that asked itself, not the key one (a notice in it, which can't be key): over `sheet`,
    /// else over `from`'s window, or on its own with neither; the folder chosen opens as if from `from`.
    func chooseProjectFolder(from: TerminalWindowController?, over sheet: NSWindow? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        // A new project starts here too: New Folder makes its folder, and it opens as one.
        panel.canCreateDirectories = true
        panel.prompt = "Open"
        panel.message = "Choose a project folder, or make a new one with New Folder"
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openProject(at: url, from: from)
        }
        if let window = sheet ?? from?.window { panel.beginSheetModal(for: window, completionHandler: handler) } else { handler(panel.runModal()) }
    }

    /// The terminal window the Welcome window was last asked from, while it is open and shown: where a project chosen
    /// on the Welcome window opens (`openProject`'s “this window”). Nil when it was shown with none in front.
    var welcomeOrigin: TerminalWindowController? {
        guard let origin = welcomeOriginController, controllers.contains(where: { $0 === origin }), origin.window?.isVisible == true else { return nil }
        return origin
    }
    private weak var welcomeOriginController: TerminalWindowController?

    @objc func openRecentProject(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        openProject(at: URL(fileURLWithPath: path), from: NSApp.keyWindow?.windowController as? TerminalWindowController)
    }

    @objc func clearRecentProjects(_ sender: Any?) {
        MainActor.assumeIsolated { ProjectHistoryRecorder.shared.clear() }
        recent = RecentProjects()
    }

    @objc func setProjectTarget(_ sender: NSMenuItem) {
        if let target = sender.representedObject as? String, let value = ProjectTarget(rawValue: target) { projectTarget = value }
    }

    /// Opens a folder as a project. Reuses an untouched window; otherwise this window or a new one,
    /// as the user chooses (and may remember), like an IDE. A window the restore brought back is neither: while it holds
    /// what came back, the folder opens in a window of its own (ProjectOpening.placement).
    func openProject(at url: URL, from controller: TerminalWindowController?) {
        let path = canonicalPath(url.path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” is not a folder."
            alert.runModal()
            recent.remove(path)
            return
        }
        recent.add(path)
        welcome?.close()
        if let open = controllers.first(where: { $0.project == path }) {
            open.window?.makeKeyAndOrderFront(nil)
            return
        }
        let target = controller ?? controllers.last(where: { $0.window?.isShownFrame == true })
        let from = target.map { (target: TerminalWindowController) -> ProjectOpening.Target in
            ProjectOpening.Target(pristine: target.isPristine, holdsRestore: target.holdsRestore)
        }
        var choice = projectTarget
        let placement = ProjectOpening.placement(from: from, setting: choice, systemPrefersTabs: target.map(WindowTabbing.systemPrefersTabs(over:)) ?? false)
        guard let target, placement != .newWindow else {
            openWindow(directory: path, project: path)
            return
        }
        if placement == .newTab {
            openWindow(directory: path, project: path, tabInto: target)
            return
        }
        if placement == .adopt {
            target.adoptProject(path)
            target.window?.makeKeyAndOrderFront(nil)
            return
        }
        if choice == .ask {
            let alert = NSAlert()
            alert.messageText = "Where do you want to open “\(url.lastPathComponent)”?"
            alert.informativeText = "You can open it in a new window, as a new tab of this window, or in this window in place of its tabs."
            alert.addButton(withTitle: "New Window")
            alert.addButton(withTitle: "New Tab")
            alert.addButton(withTitle: "This Window")
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Remember my choice"
            let response = alert.runModal()
            switch response {
            case .alertFirstButtonReturn: choice = .newWindow
            case .alertSecondButtonReturn: choice = .newTab
            case .alertThirdButtonReturn: choice = .thisWindow
            default: return
            }
            if alert.suppressionButton?.state == .on { projectTarget = choice }
        }
        if choice == .newWindow {
            openWindow(directory: path, project: path)
            return
        }
        if choice == .newTab {
            openWindow(directory: path, project: path, tabInto: target)
            return
        }
        // This window: its tabs make way for the project's, so ask if that would stop anything.
        let busy = target.busyTabs
        if !busy.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = target.project == nil ? "Replace the tabs in this window?" : "Replace the project in this window?"
            alert.informativeText = TerminalWindowController.stopText("This stops", busy)
            alert.addButton(withTitle: "Replace").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.returnCancels() // replacing stops what runs: Return keeps it
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        target.adoptProject(path)
        target.window?.makeKeyAndOrderFront(nil)
    }

    /// Folders dropped on the Dock icon, or `open -a "Next Term" ~/Code/app`.
    func application(_ application: NSApplication, open urls: [URL]) {
        // nextterm:// links (a launcher's quick actions): followed once the launch's windows are built.
        let links = urls.filter { $0.scheme?.lowercased() == NextTermLink.scheme }
        if !links.isEmpty {
            if pendingLinks != nil { pendingLinks?.append(contentsOf: links) } else { links.forEach(LinkHandler.follow) }
        }
        let urls = urls.filter { $0.scheme?.lowercased() != NextTermLink.scheme }
        guard !urls.isEmpty else { return }
        // Read as the launch finishes: it named something, even when every item below is skipped. It then goes on
        // as a normal launch, without the first run's import offer.
        openedAtLaunch = true
        switch requests.arrive(urls) {
        case .held: break // until the restore has built its windows
        case .asRequest: open(urls, asRequest: true)
        case .asProject: open(urls, asRequest: false)
        }
    }

    /// Opens what `application(_:open:)` named. `asRequest`: the launch's own request (R32), which opens as `nxtrm` does,
    /// in front, each folder in its own window, its project's, an unused one or a new one, never in place of a window the
    /// restore brought back. Otherwise a folder opens as Open Project does (`openProject`): an unused key window is taken
    /// over and a used one may be replaced, as "Open Projects In" says, but one the restore brought back is neither.
    private func open(_ urls: [URL], asRequest: Bool) {
        for url in urls {
            var isDir: ObjCBool = false
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue && asRequest {
                openFolder(url.path, newWindow: false)
            } else if isDir.boolValue {
                openProject(at: url, from: NSApp.keyWindow?.windowController as? TerminalWindowController)
            } else {
                openFile(url.path, line: nil, column: 1, newWindow: false) // Finder's Open With
            }
        }
    }

    @objc func showWelcome(_ sender: Any?) {
        // Asked again from the Welcome window itself, it keeps the window it came from.
        if !(welcome?.window?.isKeyWindow ?? false) { welcomeOriginController = NSApp.keyWindow?.windowController as? TerminalWindowController }
        if welcome == nil { welcome = WelcomeWindowController() }
        welcome?.showWindow(nil)
        welcome?.window?.makeKeyAndOrderFront(nil)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        // The windows with a terminal or one of herdr's agents that needs you, first: the one Go to Next Agent Needing You
        // goes to at the top, each with its most urgent mark, as its tab bar or tab list shows it.
        refreshWindowIndex()
        for window in windowIndex.windowsWaiting {
            guard let waiting = windowIndex.firstWaiting(in: window.id) else { continue }
            let item = menu.addItem(withTitle: window.title, action: #selector(goToWaitingWindow(_:)), keyEquivalent: "")
            item.target = self
            item.tag = window.id
            item.image = StatusGlyph.image(for: waiting.state)
            item.toolTip = window.marks.spoken(working: false)
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "").target = self
        let projects = recentProjects
        if !projects.isEmpty {
            menu.addItem(.separator())
            for path in projects.prefix(8) {
                let item = menu.addItem(withTitle: (path as NSString).lastPathComponent, action: #selector(openRecentProject(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = path
                item.toolTip = path
            }
        }
        return menu
    }

    /// Open Recent and Open Projects In are rebuilt each time they open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == "Open Recent" {
            let projects = recentProjects
            for path in projects {
                let name: String = ProjectNames.name(of: path) ?? (path as NSString).lastPathComponent
                let item = menu.addItem(withTitle: name, action: #selector(openRecentProject(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = path
                let title = NSMutableAttributedString(string: name)
                title.append(Typography.gap(10, font: .menuFont(ofSize: 0)))
                title.append(NSAttributedString(string: RecentProjects.abbreviate(path), attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
                item.attributedTitle = title
                item.toolTip = path
            }
            if !projects.isEmpty { menu.addItem(.separator()) }
            // On while the Welcome window lists a closed project too: Recent Projects can be empty while it does.
            let clears: Bool = !projects.isEmpty || MainActor.assumeIsolated { ProjectHistoryRecorder.shared.canClear }
            let clearAction: Selector? = clears ? #selector(clearRecentProjects(_:)) : nil
            let clear = menu.addItem(withTitle: "Clear Menu", action: clearAction, keyEquivalent: "")
            clear.target = self
        } else if menu.title == "Open Projects In" {
            for value in ProjectTarget.allCases {
                let item = menu.addItem(withTitle: value.title, action: #selector(setProjectTarget(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = value.rawValue
                item.state = projectTarget == value ? .on : .off
            }
        }
    }

    /// ⌘T with no window open (every window closed, app still running), where Settings › Terminal › New tabs says.
    @objc func newTab(_ sender: Any?) {
        openWindow(directory: newWindowDirectory)
    }

    /// The terminal window used last, for a tab command given while another window is in front (Welcome,
    /// Settings).
    /// The terminal window the user went to last (one brought forward for an agent doesn't count: keyingForAgent).
    var lastUsedController: TerminalWindowController? { controllers.max { $0.lastKey < $1.lastKey } }

    /// ⌥⌘T with no terminal window in front, and the Welcome window's Connect to Server…. From the Welcome
    /// window (in front, or the only one open) the sheet comes over it: Connect opens a window for the tab,
    /// Cancel leaves things as they were. Otherwise it comes over the terminal window used last (Settings in
    /// front), or with no window at all, over a new one.
    @objc func newRemoteTab(_ sender: Any?) {
        if let window = welcome?.window, window.isVisible, window.isKeyWindow || controllers.isEmpty {
            return RemoteTabSheet.show(over: window) { [weak self] remote in self?.openWindow(remote: remote) }
        }
        if let last = lastUsedController {
            last.window?.makeKeyAndOrderFront(nil)
            return last.newRemoteTab(sender)
        }
        openWindow(directory: nil).newRemoteTab(sender)
    }

    /// A window for a tab on a server: the shell a new window starts with makes way for it.
    @discardableResult
    func openWindow(remote: RemoteTab) -> TerminalWindowController {
        let controller = openWindow(directory: nil)
        closeFirstShell(of: controller, keeping: controller.addRemoteTab(remote))
        return controller
    }

    /// The shell a new window starts with, closed for the tab the window was opened for. Only while the
    /// window holds just the two and nothing has run in that shell: no other tab, and nothing that runs,
    /// is ever closed this way.
    func closeFirstShell(of controller: TerminalWindowController, keeping tab: TerminalTab) {
        guard controller.tabs.count == 2, let first = controller.tabs.first, first !== tab, first.remote == nil else { return }
        guard first.userTitle == nil, first.status.commandsStarted == 0, !first.leftStartFolder, !first.status.running else { return }
        controller.remove(first)
    }

    /// A saved host on the Welcome window: a window with a tab on it, in its folder.
    func connect(to host: RemoteHost) {
        UserDefaults.standard.set(host.id, forKey: "lastRemoteHost") // the sheet offers it first next time
        openWindow(remote: RemoteTab(host: host))
    }

    /// ⇧⌘T with no terminal window in front: in the terminal window used last, else in a new window that
    /// holds the tab alone.
    @objc func reopenClosedTab(_ sender: Any?) {
        if let last = lastUsedController {
            last.window?.makeKeyAndOrderFront(nil)
            return last.reopenClosedTab(sender)
        }
        guard let entry = ClosedTabs.takeLast() else { return NSSound.beep() }
        let controller = openWindow(directory: nil)
        if let tab = controller.reopen(entry) { closeFirstShell(of: controller, keeping: tab) }
    }

    // MARK: Option as Meta

    @objc func toggleOptionAsMeta(_ sender: Any?) {
        Preferences.optionAsMeta.toggle()
        for controller in controllers { for tab in controller.tabs { tab.view.optionAsMetaKey = Preferences.optionAsMeta } }
    }

    /// Shown while windows from before the last update are missing (BeforeUpdateControl.changed).
    @objc private func beforeUpdateChanged() {
        MainActor.assumeIsolated { reopenBeforeUpdateItem?.isHidden = BeforeUpdateControl.missing.isEmpty }
    }

    /// File › Reopen Windows from Before the Update.
    @objc func reopenBeforeUpdate(_ sender: Any?) {
        MainActor.assumeIsolated { _ = BeforeUpdateControl.reopen() }
    }

    /// File › Close Window with a window of Next Term's own in front (Settings, Skills, Secrets, a panel): it closes, as
    /// AppKit's Close Window closes it. A project window answers it itself (TerminalWindowTabs).
    @objc func closeWindow(_ sender: Any?) {
        guard let key = NSApp.keyWindow, key.sheetParent == nil else { return NSSound.beep() }
        MainActor.assumeIsolated { CommandW.close(key, sender) }
    }

    /// File › Close Tab (⌘W) with no project window behind: what is in front closes, innermost first (CommandW): a
    /// popover, a sheet's Cancel, Settings or another window of Next Term's own. A project window answers Close Tab
    /// itself (TerminalWindowController.closeTab), asking CommandW first.
    @objc func closeTab(_ sender: Any?) {
        MainActor.assumeIsolated { _ = CommandW.closeFront(sender, project: nil) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(reopenBeforeUpdate(_:)) {
            let none: Bool = MainActor.assumeIsolated { BeforeUpdateControl.missing.isEmpty }
            item.isHidden = none
            return !none
        }
        if item.action == #selector(closeWindow(_:)) { return NSApp.keyWindow.map { $0.sheetParent == nil } ?? false }
        if item.action == #selector(closeTab(_:)) { return MainActor.assumeIsolated { CommandW.target(project: nil) != nil } }
        if item.action == #selector(reopenClosedTab(_:)) { return !ClosedTabs.isEmpty }
        if item.action == #selector(toggleOptionAsMeta(_:)) { item.state = Preferences.optionAsMeta ? .on : .off }
        if item.action == #selector(toggleSecureKeyboardEntry(_:)) {
            // Mixed: on just now by itself, for a password, with the toggle off.
            item.state = Preferences.secureKeyboardEntry ? .on : MainActor.assumeIsolated { SecureKeyboard.isAutomatic } ? .mixed : .off
        }
        if item.action == #selector(setTerminalPosition(_:)) {
            item.state = item.representedObject as? String == terminalPosition.rawValue ? .on : .off
        }
        if item.action == #selector(chooseSidebarSide(_:)) { item.state = item.representedObject as? String == sidebarSide.rawValue ? .on : .off }
        if item.action == #selector(chooseWindowColumnSide(_:)) {
            item.state = item.representedObject as? String == (windowColumnOnRight ? "right" : "left") ? .on : .off
        }
        if item.action == #selector(setTerminalTabs(_:)) {
            item.state = item.representedObject as? String == terminalTabs.rawValue ? .on : .off
        }
        if item.action == #selector(toggleTabListFolders(_:)) {
            item.state = tabListShowsFolders ? .on : .off
            return terminalTabs.listSide != nil // a second line for the list's rows: the bar has none
        }
        if item.action == #selector(toggleSidebarSingleClick(_:)) { item.state = sidebarSingleClickOpens ? .on : .off }
        if item.action == #selector(toggleHiddenFiles(_:)) { item.state = Preferences.showsHiddenFiles ? .on : .off }
        if item.action == #selector(toggleProjectColors(_:)) { item.state = ProjectColorStore.isShown ? .on : .off }
        if item.action == #selector(toggleWindowColumn(_:)) { item.title = showsWindowColumn ? "Hide Window Column" : "Show Window Column" }
        if item.action == #selector(toggleWindowColumnExpanded(_:)) {
            item.title = windowColumnExpanded ? "Collapse Window Column" : "Expand Window Column"
            return windowColumns.visible // only while the column shows: the setting on and two or more windows open
        }
        if item.action == #selector(toggleSoftWrap(_:)) { item.state = softWrap ? .on : .off }
        if item.action == #selector(toggleSuggestionsWhileTyping(_:)) { item.state = GhostPreferences.isOn ? .on : .off }
        if item.action == #selector(togglePrivateMode(_:)) { item.state = GhostPreferences.privateMode ? .on : .off }
        if item.action == #selector(toggleBlameAnnotations(_:)) { item.state = blameAnnotations ? .on : .off }
        if item.action == #selector(toggleCurrentLineBlame(_:)) { item.state = currentLineBlame ? .on : .off }
        if item.action == #selector(setSidebarTextSize(_:)) { item.state = item.representedObject as? String == SidebarSizing.scale.rawValue ? .on : .off }
        if item.action == #selector(setAgentSpinner(_:)) { item.state = item.representedObject as? String == AgentSpinner.current.rawValue ? .on : .off }
        if item.action == #selector(setLineHeight(_:)), let value = item.representedObject as? Double {
            item.state = abs(CGFloat(value) - editorLineHeight) < 0.001 ? .on : .off
        }
        if item.action == #selector(toggleAutomaticUpdates(_:)) {
            item.state = MainActor.assumeIsolated { Updater.shared.automaticChecks } ? .on : .off
        }
        return true
    }

    /// View › Project Color › Show Project Colors (and Settings › General): every window's colour, shown or not. Each
    /// project keeps its own while they are hidden.
    @objc func toggleProjectColors(_ sender: Any?) {
        ProjectColorStore.isShown.toggle()
    }

    /// View › Sidebar Text Size: As macOS, Small, Medium or Large, for every window at once.
    @objc func setSidebarTextSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let scale = SidebarTextScale(rawValue: raw) else { return }
        SidebarSizing.scale = scale
    }

    /// View › Agent Spinner: Spinning, Still or Off, for every window at once.
    @objc func setAgentSpinner(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = AgentSpinner(rawValue: raw) else { return }
        AgentSpinner.current = choice
    }

    /// The tabs' marks and titles drawn again when Agent Spinner (or Reduce Motion) changes.
    private func followAgentSpinner() {
        AgentSpinner.followSystemMotion()
        NotificationCenter.default.addObserver(forName: AgentSpinner.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.refresh() } }
        }
    }

    // MARK: font size

    // ⌘+, ⌘- and ⌘0 change the size of what has the keyboard: a terminal's own size while a terminal has the
    // keyboard and a size of its own, else the editor's (which terminals without their own follow).
    @objc func increaseFontSize(_ sender: Any?) { changeFontSize(by: 1) }
    @objc func decreaseFontSize(_ sender: Any?) { changeFontSize(by: -1) }
    @objc func resetFontSize(_ sender: Any?) { changeFontSize(by: nil) }

    /// nil: back to the default size.
    private func changeFontSize(by step: CGFloat?) {
        if let own = terminalOwnFontSize, NSApp.keyWindow?.firstResponder is NextTermView {
            setTerminalFontSize(step.map { own + $0 } ?? Theme.defaultFontSize)
        } else {
            setFontSize(step.map { fontSize + $0 } ?? Theme.defaultFontSize)
        }
    }

    /// The editor's size, in every editor, and in every terminal that has no size of its own.
    func setFontSize(_ size: CGFloat) {
        fontSize = Self.clampedFontSize(size)
        controllers.forEach { $0.applyFontSizes() }
    }

    /// The terminal's own size in every terminal (nil: terminals use the editor's size again).
    func setTerminalFontSize(_ size: CGFloat?) {
        terminalOwnFontSize = size.map(Self.clampedFontSize)
        controllers.forEach { $0.applyFontSizes() }
    }

    static func clampedFontSize(_ size: CGFloat) -> CGFloat {
        min(max(size, Theme.fontSizeRange.lowerBound), Theme.fontSizeRange.upperBound)
    }

    // MARK: every window's agents

    /// Every terminal window and what its terminals and herdr's agents show (WindowIndex): for Agents › Go to Next Agent
    /// Needing You, the Welcome window's rows and the Dock menu. Each window tells it as it refreshes, from its tabs' own
    /// status and what herdr's last checks left, so nothing is polled for it, and leaves it as it closes.
    private(set) var windowIndex = WindowIndex()

    /// A window refreshed: its entry as it is now. A change reaches the Welcome window while it shows.
    func indexed(_ controller: TerminalWindowController) {
        // A window being made is told once it is listed; one closing, never again.
        guard !controller.hasClosed, controllers.contains(where: { $0 === controller }) else { return }
        guard windowIndex.update(controller.indexEntry) else { return }
        windowColumns.windowChanged(controller.indexID)
        welcome?.windowsChanged()
    }

    /// Every window's entry as it is this moment, not at its last refresh (a window no one can see refreshes once a
    /// second): before a key or a menu reads the index.
    func refreshWindowIndex() {
        for controller in controllers where !controller.hasClosed {
            if windowIndex.update(controller.indexEntry) { windowColumns.windowChanged(controller.indexID) }
        }
    }

    /// Agents › Go to Next Agent Needing You: an approval panel that waits (oldest first, given the keyboard: Tab reaches its
    /// buttons, Return presses none until then), then the terminal or herdr agent that has waited longest for you (a
    /// decision, then a failure, then a finished agent or command), its window brought forward and its tab or pane
    /// selected, herdr's view moved to the agent's pane; pressed again there, the next one, round to the first
    /// (NeedingYouCycle). With none, a notice says so and nothing beeps.
    @objc func goToNextAgentNeedingYou(_ sender: Any?) {
        refreshWindowIndex()
        // Used, by the menu, its key or the Dock: the hint on it is never needed again.
        MainActor.assumeIsolated { HintCenter.shared.retire(.nextAgent, reason: .actionPerformed) }
        // A panel of the window's own has the keyboard (Peek, ⌘P, a sheet): that window is still the one in front.
        let keyWindow: NSWindow? = NSApp.keyWindow?.windowController == nil ? NSApp.mainWindow : NSApp.keyWindow
        let key = keyWindow?.windowController as? TerminalWindowController
        // The tab in front counts as gone to only while it shows; folded, what it holds is news like any other tab's.
        let front: TerminalTab? = key?.activeTab.flatMap { (tab: TerminalTab) -> TerminalTab? in
            key?.isOnScreen(tab) == true ? tab : nil
        }
        let panels: [NSWindow] = MainActor.assumeIsolated { WaitingApprovals.waiting }
        let terminals: [WindowIndex.Waiting] = windowIndex.waiting
        let keyPanel: Int? = NSApp.keyWindow.flatMap { (window: NSWindow) -> Int? in panels.firstIndex { $0 === window } }
        let frontTerminal: Int? = front.flatMap { (tab: TerminalTab) -> Int? in
            terminals.firstIndex { $0.tab == tab.id && $0.agent == nil }
        }
        switch NeedingYouCycle.step(panels: panels.count, keyPanel: keyPanel, frontTerminal: frontTerminal, terminals: terminals.count) {
        case .panel(let index):
            let panel: NSWindow = panels[index]
            MainActor.assumeIsolated { WaitingApprovals.go(to: panel) }
        case .firstTerminal:
            if let next = windowIndex.next(from: nil) { go(to: next) }
        case .terminals:
            if let next = windowIndex.next(from: front?.id) { go(to: next) }
        case .nothing:
            let shown: NSWindow? = NSApp.keyWindow ?? TerminalWindow.front
            GitToast.show(WindowIndex.nothingWaiting, in: shown)
        }
    }

    /// The Dock menu's item for a window waiting for you (its `tag`, the window's id): its terminal that needs you most;
    /// seen since, the window as it is.
    @objc func goToWaitingWindow(_ sender: NSMenuItem) {
        refreshWindowIndex()
        // Gone to from the Dock, as Go to Next Agent Needing You goes: its hint is never needed again.
        MainActor.assumeIsolated { HintCenter.shared.retire(.nextAgent, reason: .actionPerformed) }
        if let waiting = windowIndex.firstWaiting(in: sender.tag) { return go(to: waiting) }
        let controller = controllers.first { $0.indexID == sender.tag && !$0.hasClosed }
        NSApp.activate(ignoringOtherApps: true)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    /// `waiting`'s window in front, with its tab selected and its pane focused, as a click on its notification does. One
    /// of herdr's agents is gone to as choosing it in Go to Agent does: herdr's view moves to its pane, a server's with no
    /// herdr tab gets one, and one on a machine saved in herdr is peeked at.
    private func go(to waiting: WindowIndex.Waiting) {
        guard let controller = controllers.first(where: { $0.indexID == waiting.window && !$0.hasClosed }),
              let tab = controller.tabs.first(where: { $0.id == waiting.tab }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        // The herdr tab that opens for a server's agent comes forward, not the tab it was reached from.
        if let agent = waiting.agent, case .host = agent { return HerdrAgentMenu.go(to: agent) }
        controller.window?.makeKeyAndOrderFront(nil)
        controller.show(tab)
        if let agent = waiting.agent { HerdrAgentMenu.go(to: agent) }
    }

    // MARK: dock badge and notifications

    /// The tabs that need you, and each of herdr's agents that does (blocked, done and not seen, or kept unread) while
    /// its tab follows them: once per host, herdr session and pane, however many tabs show that session.
    func updateBadge() {
        let agents = herdrNeedingYou()
        let count = controllers.reduce(0) { $0 + $1.unseenTabCount } + agents.count
        guard count != lastBadge else { return }
        lastBadge = count
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
    }

    /// herdr's agents that need you and are not on screen, once each (the Dock badge's, and the attention metrics'
    /// unread stack).
    func herdrNeedingYou() -> Set<String> {
        var agents = Set<String>()
        // An agent that one tab of its session shows on screen counts in none.
        var shown = Set<String>()
        for tab in controllers.flatMap(\.tabs) where tab.followsHerdr {
            let tracker = tab.herdrTracker
            for pane in tracker.needsYou { agents.insert(tab.herdrPlace + "\u{0}" + pane) }
            guard tracker.tabVisible else { continue }
            for agent in tracker.agents where tracker.isOnScreen(agent.paneID) {
                shown.insert(tab.herdrPlace + "\u{0}" + agent.paneID)
            }
        }
        agents.subtract(shown)
        // Hosts with no herdr tab, counted once with any tab of the same session.
        for overview in RemotePoller.shared.overviews {
            for pane in overview.tracker.needsYou { agents.insert(overview.place + "\u{0}" + pane) }
        }
        // The machines saved in a herdr here: a pane id is a machine's own, so the machine is part of the key.
        for watch in LocalHerdrWatch.shared.allMachines {
            guard let tab = watch.tab else { continue }
            for machine in watch.machines {
                for pane in machine.tracker.needsYou { agents.insert("\(tab.herdrPlace) @\(machine.id)\u{0}" + pane) }
            }
        }
        return agents
    }

    /// Posts a system notification for a tab you are not looking at, as Settings › Notifications says. The
    /// settings are read each time, so a change applies at once. `appActive` stands in for whether Next Term
    /// is in front, for the self-test.
    /// Whether the "needs you" states are right (plan 050 R21): every tab tells it each beat (TerminalTab.checkStatus).
    var statusAccuracy = StatusAccuracy()

    func post(_ notice: TabNotice, tab: TerminalTab, in controller: TerminalWindowController, appActive: Bool? = nil) {
        let settings = NotificationSettings(defaults: .standard)
        #if DEBUG
        let active = appActive ?? appActiveStandIn ?? NSApp.isActive
        #else
        let active = appActive ?? NSApp.isActive
        #endif
        let visible = controller.isOnScreen(tab)
        let driven = MCPControl.isDriven(tab)
        guard settings.shouldNotify(notice, appActive: active, tabVisible: visible, drivenByAgent: driven) else {
            // Held only because the window was in front (M6): from another app it would have gone out.
            if settings.shouldNotify(notice, appActive: false, tabVisible: false, drivenByAgent: driven) {
                MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertHeld(at: Date()) } }
            }
            return
        }
        // A program's notice straight after Next Term's own for the tab says less: the decision, or the finish, stays.
        let uptime = ProcessInfo.processInfo.systemUptime
        if notice.fromProgram, ProgramNotice.isRepeat(lastOwnNoticeAt: ownNoticeAt[tab.id], now: uptime) { return }
        // An agent by its name, as its chat's header, Go to Agent and the tab bar name it (plan 050 U31): "Claude Code".
        let named = notice.kind == .agent ? AgentIdentity.of(program: notice.program)?.name : nil
        let program = Typography.shortened(named ?? notice.program, to: 60)
        let title = Typography.shortened(tab.title, to: 80)
        // Which project the tab is in (or its folder), unless its title says it already.
        let place = Typography.shortened(controller.placeName(of: tab), to: 60)
        let shownPlace = place == title ? nil : place
        let content = UNMutableNotificationContent()
        if let question = notice.question {
            // An agent is blocked on a decision: what it would do, when its chat knows, then the question (plan 050
            // R20). Clicking the notification opens the tab.
            content.title = TabNotice.decisionTitle(program)
            content.subtitle = [title, shownPlace].compactMap { $0 }.joined(separator: " — ")
            content.body = TabNotice.decisionBody(action: notice.action ?? tab.blockedAction, question: question)
        } else if let message = notice.message, notice.state != .failed {
            // A program's own words, under its name, as a decision's question is: an agent's that came as its turn ended
            // ride on its finish, which then reads as they would alone (the same notification is not posted twice).
            content.title = program.isEmpty ? title : program
            let under = program.isEmpty ? [shownPlace] : [title, shownPlace]
            content.subtitle = under.compactMap { $0 }.joined(separator: " — ")
            content.body = message
        } else {
            content.title = title
            content.subtitle = shownPlace ?? ""
            switch notice.state {
            case .done:
                // Only an agent that is still running is waiting; one that exited (`claude -p …`) finished.
                content.body = notice.kind == .agent && notice.stillRunning
                    ? "\(program) is waiting for you" : "\(program.isEmpty ? "Command" : program) finished"
            case .failed:
                // An agent still running stopped on an error, and can be told to go on (Reply).
                content.body = notice.stillRunning ? "\(program) stopped on an error" + (tab.status.turnFailure.map { ": \($0)" } ?? "")
                    : "\(program.isEmpty ? "Command" : program) failed" + (tab.status.exitCode.map { " (exit \($0))" } ?? "")
            case .attention:
                content.body = "\(program.isEmpty ? "The terminal" : program) needs your attention"
            case .idle, .working:
                return
            }
        }
        // One per tab every 10 s unless it says something new; each replaces the tab's previous one.
        let key = content.title + "\u{0}" + content.body
        if let last = lastNotified[tab.id], Date().timeIntervalSince(last.at) < 10, last.key == key { return }
        lastNotified[tab.id] = (Date(), key)
        if !notice.fromProgram { ownNoticeAt[tab.id] = uptime }
        MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertPosted(tab.id.uuidString, helper: driven, at: Date()) } }
        let audible = settings.sound && Date().timeIntervalSince(lastSoundAt) >= 3
        content.sound = audible ? .default : nil
        if audible { lastSoundAt = Date() }
        // A window's notifications stack together in Notification Center.
        content.threadIdentifier = controller.placeName(of: tab)
        content.userInfo = ["tab": tab.id.uuidString]
        // An agent's decision whose choices read off its screen carries them as buttons; a finish, Reply.
        if notice.kind == .agent, notice.stillRunning, tab.remote == nil || tab.remoteConnected {
            if let question = notice.question, let menu = MCPControl.fieldMenu(tab, question: question),
               let id = MCPControl.questionID(tab) {
                content.categoryIdentifier = noticeCategory(tab.id.uuidString, choices: menu.choices) ?? ""
                content.userInfo["question_id"] = id
            } else if notice.question == nil, notice.state == .done || notice.state == .failed {
                content.categoryIdentifier = noticeCategory(nil, choices: [])  ?? ""
            }
        }
        deliver(UNNotificationRequest(identifier: tab.id.uuidString, content: content, trigger: nil))
    }

    /// "PR #12 ready" or "PR #12 checks failed" for an agent tab's branch (plan 050 R42): a banner as Settings ›
    /// Notifications says for decisions, never for the tab the user is looking at; clicking it opens the tab. The queue
    /// and the tab's tooltip say it either way.
    func post(pullRequest: PRReadiness, tab: TerminalTab) {
        guard let words = pullRequest.words, let controller = MCPControl.controller(of: tab) else { return }
        let settings = NotificationSettings(defaults: .standard)
        guard settings.decisions, !controller.isOnScreen(tab) else { return }
        let title = Typography.shortened(tab.title, to: 80)
        let place = Typography.shortened(controller.placeName(of: tab), to: 60)
        let content = UNMutableNotificationContent()
        let program = Typography.shortened(TerminalWindowController.agentName(of: tab), to: 60)
        content.title = program.isEmpty ? title : program
        content.subtitle = (program.isEmpty ? [place == title ? nil : place] : [title, place == title ? nil : place])
            .compactMap { $0 }.joined(separator: " — ")
        content.body = words
        let audible = settings.sound && Date().timeIntervalSince(lastSoundAt) >= 3
        content.sound = audible ? .default : nil
        if audible { lastSoundAt = Date() }
        content.threadIdentifier = controller.placeName(of: tab)
        content.userInfo = ["tab": tab.id.uuidString]
        MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertPosted(tab.id.uuidString, helper: false, at: Date()) } }
        deliver(UNNotificationRequest(identifier: tab.id.uuidString + ".pr", content: content, trigger: nil))
    }

    /// A notice for one of herdr's agents (TerminalTab.herdrEvents): "codex needs your decision" with its question, or
    /// "codex is waiting for you", as Settings › Notifications says. None while that agent is on screen (a tab of its
    /// session is, and herdr shows the agent's own herdr tab there), and none for an agent whose notices the user muted.
    /// The subtitle says where: the host and the tab for an agent on a server. One notice per agent however many tabs
    /// show its session (TerminalTab.herdrPeers): the first of them posts it. Each agent's notice replaces its own earlier
    /// one, never another agent's, and is withdrawn once the agent no longer needs the user that way; a click brings the
    /// tab forward and moves herdr's view to the agent's pane.
    func post(herdrAgent agent: HerdrAgent, question: String?, duration: TimeInterval?, tab: TerminalTab,
              in controller: TerminalWindowController, appActive: Bool? = nil) {
        guard !tab.herdrTracker.isMuted(agent.paneID) else { return }
        let peers = tab.herdrPeers
        let ids = peers.map { HerdrTarget(tabID: $0.id.uuidString, pane: agent.paneID).id }
        let id = HerdrTarget(tabID: tab.id.uuidString, pane: agent.paneID).id
        // Another tab of the session posts it, or has a notice of this kind out for it already (posted while it was
        // the first, say while this tab reconnected).
        let decision = question != nil
        let postedElsewhere = ids.contains { $0 != id && herdrDelivered[$0]?.decision == decision }
        guard peers.first === tab, !postedElsewhere else { return }
        let settings = NotificationSettings(defaults: .standard)
        let active = appActive ?? NSApp.isActive
        // A turn only herdr's counts saw end is as long as the shortest that is news.
        let notice = TabNotice(state: question == nil ? .done : .attention, command: "", program: agent.name, kind: .agent,
                               stillRunning: true, question: question, duration: duration ?? TabStatus.notifyAfter)
        let onScreen = peers.contains { $0.herdrTracker.isOnScreen(agent.paneID) }
        // An agent an MCP agent drives (through any tab of its session) is quiet while Next Term is in front; its herdr
        // neighbours are not.
        let driven = ids.contains(where: HerdrMCP.isDriven)
        guard settings.shouldNotify(notice, appActive: active, tabVisible: onScreen, drivenByAgent: driven) else {
            if settings.shouldNotify(notice, appActive: false, tabVisible: false, drivenByAgent: driven) {
                MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertHeld(at: Date()) } }
            }
            return
        }
        let name = Typography.shortened(agent.name, to: 60)
        let title = Typography.shortened(tab.title, to: 80)
        let place = Typography.shortened(controller.placeName(of: tab), to: 60)
        // Where it runs: "web-1 — <tab>" on a server, the tab and its project here.
        let host = tab.remote.map { Typography.shortened($0.host.name, to: 40) }
        let whereShown = host.map { title.hasPrefix($0 + ":") ? [title] : [$0, title] } ?? [title, place == title ? nil : place].compactMap { $0 }
        let content = herdrNoticeContent(agent, name: name, question: question)
        content.subtitle = whereShown.joined(separator: " — ")
        let key = content.title + "\u{0}" + content.body
        if let last = lastHerdrNotified[id], Date().timeIntervalSince(last.at) < 10, last.key == key { return }
        lastHerdrNotified[id] = (Date(), key)
        MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertPosted(id, helper: HerdrMCP.isDriven(id), at: Date()) } }
        let audible = settings.sound && Date().timeIntervalSince(lastSoundAt) >= 3
        content.sound = audible ? .default : nil
        if audible { lastSoundAt = Date() }
        content.threadIdentifier = controller.placeName(of: tab)
        content.userInfo = ["tab": tab.id.uuidString, "herdr_pane": agent.paneID]
        // A decision whose choices were read from its pane carries them as buttons; a finish, Reply. None while the tab is
        // not connected: nothing could answer.
        if tab.remote == nil || tab.remoteConnected {
            if question != nil, let asked = tab.herdrTracker.question(agent.paneID) {
                content.categoryIdentifier = noticeCategory(id, choices: asked.choices) ?? ""
                content.userInfo["question_id"] = HerdrMCP.questionID(asked, pane: agent.paneID, in: tab)
            } else if question == nil {
                content.categoryIdentifier = noticeCategory(nil, choices: []) ?? ""
            }
        }
        herdrDelivered[id] = (tab.id.uuidString, agent.paneID, question != nil)
        deliver(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Withdraws one herdr agent's notice from Notification Center (and the self-test's sink).
    func withdrawHerdrNotice(_ id: String) {
        guard herdrDelivered.removeValue(forKey: id) != nil else { return }
        forgetNoticeCategory(id)
        lastHerdrNotified[id] = nil
        testNotifications.removeAll { $0.identifier == id }
        notificationCenter?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Withdraws the notices of `tab`'s agents that no longer need the user as their notice said: a decision's once the
    /// agent is not blocked, a finish's once it is neither done nor kept unread, and either once herdr no longer lists
    /// it or the agent is on screen.
    func withdrawStaleHerdrNotices(of tab: TerminalTab) {
        withdrawStaleHerdrNotices(owner: tab.id.uuidString, tracker: tab.herdrTracker)
    }

    /// The same for any owner of notices (a tab, or a host with no herdr tab), from its tracker.
    func withdrawStaleHerdrNotices(owner: String, tracker: HerdrAgents) {
        for (id, posted) in herdrDelivered where posted.owner == owner {
            let agent = tracker.agents.first { $0.paneID == posted.pane }
            let finished = agent.map { $0.status == .done || tracker.isUnread($0.paneID) } ?? false
            let still = posted.decision ? agent?.status == .blocked : finished && agent?.status != .blocked
            if !still || tracker.isOnScreen(posted.pane) { withdrawHerdrNotice(id) }
        }
    }

    /// Withdraws every notice of `tab`'s agents: the tab closed, or no longer follows herdr.
    func withdrawHerdrNotices(of tab: TerminalTab) {
        withdrawHerdrNotices(owner: tab.id.uuidString)
    }

    func withdrawHerdrNotices(owner: String) {
        for (id, posted) in herdrDelivered where posted.owner == owner { withdrawHerdrNotice(id) }
    }

    /// A notice for an agent on one of the machines saved in a herdr here (HerdrMachineWatch), as `post(herdrAgent:)`
    /// posts one: "Build machine (herdr)" in the subtitle, its own id, its question's choices as buttons and Reply on a
    /// finish (answered through that herdr, `--machine`), withdrawn as the agent moves on. A click peeks at it: herdr
    /// cannot be told which machine its screen shows.
    func post(machineAgent agent: HerdrAgent, question: String?, duration: TimeInterval?, machine: HerdrMachineWatch.Machine,
              owner: String, tab: TerminalTab, appActive: Bool? = nil) {
        guard !machine.tracker.isMuted(agent.paneID) else { return }
        let settings = NotificationSettings(defaults: .standard)
        let active = appActive ?? NSApp.isActive
        let notice = TabNotice(state: question == nil ? .done : .attention, command: "", program: agent.name, kind: .agent,
                               stillRunning: true, question: question, duration: duration ?? TabStatus.notifyAfter)
        let id = HerdrTarget(tabID: tab.id.uuidString, machine: machine.id, pane: agent.paneID).id
        guard settings.shouldNotify(notice, appActive: active, tabVisible: false, drivenByAgent: HerdrMCP.isDriven(id)) else { return }
        let name = Typography.shortened(agent.name, to: 60)
        let content = herdrNoticeContent(agent, name: name, question: question)
        content.subtitle = AgentQueue.onMachine(Typography.shortened(machine.label, to: 40))
        let key = content.title + "\u{0}" + content.body
        if let last = lastHerdrNotified[id], Date().timeIntervalSince(last.at) < 10, last.key == key { return }
        lastHerdrNotified[id] = (Date(), key)
        MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertPosted(id, helper: HerdrMCP.isDriven(id), at: Date()) } }
        let audible = settings.sound && Date().timeIntervalSince(lastSoundAt) >= 3
        content.sound = audible ? .default : nil
        if audible { lastSoundAt = Date() }
        content.threadIdentifier = machine.label
        content.userInfo = ["tab": tab.id.uuidString, "herdr_machine": machine.id, "herdr_pane": agent.paneID]
        if question != nil, let asked = machine.tracker.question(agent.paneID) {
            content.categoryIdentifier = noticeCategory(id, choices: asked.choices) ?? ""
            content.userInfo["question_id"] = HerdrMCP.questionID(asked, id: id)
        } else if question == nil {
            content.categoryIdentifier = noticeCategory(nil, choices: []) ?? ""
        }
        herdrDelivered[id] = (owner, agent.paneID, question != nil)
        deliver(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// A herdr agent's notice: its question (herdr reads it off the agent's pane, so no chat names its action), or that
    /// it is waiting.
    private func herdrNoticeContent(_ agent: HerdrAgent, name: String, question: String?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        if let question {
            content.title = TabNotice.decisionTitle(name)
            content.body = TabNotice.decisionBody(action: nil, question: question)
        } else {
            content.title = "\(name) is waiting for you"
            content.body = HerdrAgents.label(agent) + (agent.title.map { " · " + $0 } ?? "")
        }
        return content
    }

    /// A notice for an agent of a connected host with no herdr tab (HerdrOverview), as `post(herdrAgent:)` posts one: the
    /// host in the subtitle, its own id, withdrawn as the agent moves on. A click opens a herdr tab there, on that pane.
    func post(overviewAgent agent: HerdrAgent, question: String?, duration: TimeInterval?, overview: HerdrOverview,
              appActive: Bool? = nil) {
        guard !overview.tracker.isMuted(agent.paneID) else { return }
        let settings = NotificationSettings(defaults: .standard)
        let active = appActive ?? NSApp.isActive
        let notice = TabNotice(state: question == nil ? .done : .attention, command: "", program: agent.name, kind: .agent,
                               stillRunning: true, question: question, duration: duration ?? TabStatus.notifyAfter)
        guard settings.shouldNotify(notice, appActive: active, tabVisible: false) else { return }
        let name = Typography.shortened(agent.name, to: 60)
        let content = herdrNoticeContent(agent, name: name, question: question)
        content.subtitle = Typography.shortened(overview.host.name, to: 40) + " — no herdr tab"
        let id = overview.noticeID(agent.paneID)
        let key = content.title + "\u{0}" + content.body
        if let last = lastHerdrNotified[id], Date().timeIntervalSince(last.at) < 10, last.key == key { return }
        lastHerdrNotified[id] = (Date(), key)
        MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.alertPosted(id, helper: HerdrMCP.isDriven(id), at: Date()) } }
        let audible = settings.sound && Date().timeIntervalSince(lastSoundAt) >= 3
        content.sound = audible ? .default : nil
        if audible { lastSoundAt = Date() }
        content.threadIdentifier = overview.host.name
        content.userInfo = ["herdr_host": overview.host.id, "herdr_pane": agent.paneID]
        herdrDelivered[id] = (overview.owner, agent.paneID, question != nil)
        deliver(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// While the self-test runs, notifications land here instead of in Notification Center: it checks what
    /// would be shown, and shows you nothing.
    var testNotifications: [UNNotificationRequest] = []

    func deliver(_ request: UNNotificationRequest) {
        // A tab's title, a question or a command can hold a stored key's value: masked, in a copy.
        var request = request
        let mask = SecretMask.current
        if !mask.isEmpty, let content = request.content.mutableCopy() as? UNMutableNotificationContent {
            content.title = mask.mask(content.title)
            content.subtitle = mask.mask(content.subtitle)
            content.body = mask.mask(content.body)
            request = UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
        }
        if SelfTest.isRequested { return testNotifications.append(request) }
        guard let center = notificationCenter else { return }
        if notificationsAnswered { return center.add(request) }
        // The first one due (an agent in a tab the user is not looking at, a key’s reminder): macOS asks now, and posts it
        // once allowed. Once answered either way, it never asks again.
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else {
                DispatchQueue.main.async { self.notificationsAnswered = true }
                return center.add(request)
            }
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                DispatchQueue.main.async { self.notificationsAnswered = true }
                if granted { center.add(request) }
            }
        }
    }

    /// macOS has had its question about notifications answered (allowed or not), so `deliver` posts without asking.
    private var notificationsAnswered = false

    /// Settings › Notifications › Send Test Notification: one like a tab's, with the sound as set. Asks macOS
    /// first if it has not asked yet (once answered, asking again changes nothing). `done` says whether macOS
    /// took it: false when Next Term's notifications are off.
    func sendTestNotification(then done: @escaping (Bool) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "Next Term"
        content.body = "This is how Next Term tells you a tab needs you. Clicking a tab’s notification takes you to it."
        content.sound = NotificationSettings(defaults: .standard).sound ? .default : nil
        let request = UNNotificationRequest(identifier: "test", content: content, trigger: nil)
        if SelfTest.isRequested {
            deliver(request)
            return done(true)
        }
        guard let center = notificationCenter else { return done(false) }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return DispatchQueue.main.async { done(false) } }
            center.add(request) { error in
                DispatchQueue.main.async { done(error == nil) }
            }
        }
    }

    /// What macOS lets Next Term do (System Settings › Notifications), for Settings › Notifications.
    enum NotificationPermission {
        case allowed, off, notAsked
        /// Allowed, with the alert style None: they go to Notification Center without a banner.
        case quiet
        /// `swift run`: no app bundle, so no notifications.
        case unavailable

        init(_ status: UNAuthorizationStatus, alertStyle: UNAlertStyle) {
            switch status {
            case .denied: self = .off
            case .notDetermined: self = .notAsked
            case .authorized, .provisional: self = alertStyle == .none ? .quiet : .allowed
            default: self = .allowed
            }
        }
    }

    func notificationPermission(_ done: @escaping (NotificationPermission) -> Void) {
        guard let center = notificationCenter else { return done(.unavailable) }
        center.getNotificationSettings { settings in
            let permission = NotificationPermission(settings.authorizationStatus, alertStyle: settings.alertStyle)
            DispatchQueue.main.async { done(permission) }
        }
    }

    /// Show banners even while Next Term is in front (decisions and finished agents in tabs you are not looking at).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let tabID = response.notification.request.content.userInfo["tab"] as? String
        // One of herdr's agents: herdr's view moves to its pane too (the user clicked, so nothing asks).
        let pane = response.notification.request.content.userInfo["herdr_pane"] as? String
        // An agent of a host with no herdr tab: a herdr tab opens there, on its pane.
        let host = response.notification.request.content.userInfo["herdr_host"] as? String
        // An agent on one of a local herdr's machines: Peek at it.
        let machine = response.notification.request.content.userInfo["herdr_machine"] as? String
        let action = response.actionIdentifier
        if NoticeActions.choice(action) != nil || action == NoticeActions.reply {
            // A button on the notice: answered here, Next Term staying where it is.
            let request = response.notification.request
            let text = (response as? UNTextInputNotificationResponse)?.userText
            var info: [String: String] = [:]
            for (key, value) in request.content.userInfo {
                if let key = key as? String, let value = value as? String { info[key] = value }
            }
            return DispatchQueue.main.async { [self] in
                respond(to: request.identifier, title: request.content.title, info: info, action: action, text: text)
                completionHandler()
            }
        }
        // An agent's scheduled update (Settings › Agents): Show Log, or a click, opens its log.
        if let log = response.notification.request.content.userInfo[AgentCLIManager.logKey] as? String {
            return DispatchQueue.main.async {
                MainActor.assumeIsolated { AgentCLIManager.showLog(log) }
                completionHandler()
            }
        }
        let reminder = SecretReminder(userInfo: response.notification.request.content.userInfo)
        let signIn = response.notification.request.content.userInfo[MCPHubSignIns.noticeKey] as? String
        DispatchQueue.main.async { [self] in
            NSApp.activate(ignoringOtherApps: true)
            // A click on an agent's notice: an action on it (M4).
            if let tabID {
                let key = pane.map { HerdrTarget(tabID: tabID, pane: $0).id } ?? tabID
                MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.acted(key, at: Date()) } }
            }
            if let signIn { // a sign-in lapsed: Reconnect… in Settings
                showMCPServer(url: signIn)
                return completionHandler()
            }
            if let reminder { // a key rotation reminder: Rotate… for its key
                SecretReminders.open(reminder)
                return completionHandler()
            }
            if let host, let pane {
                HerdrAgentMenu.go(to: .host(id: host, pane: pane))
                return completionHandler()
            }
            if let machine, let pane, let tabID {
                HerdrAgentMenu.go(to: .machine(tab: tabID, machine: machine, pane: pane))
                return completionHandler()
            }
            for controller in controllers {
                if let tab = controller.tabs.first(where: { $0.id.uuidString == tabID }) {
                    if let pane {
                        HerdrAgentMenu.show(tab: tab, pane: pane)
                    } else {
                        controller.window?.makeKeyAndOrderFront(nil)
                        controller.show(tab)
                    }
                    break
                }
            }
            completionHandler()
        }
    }

    // MARK: menu

    @objc func showAcknowledgements(_ sender: Any?) {
        MainActor.assumeIsolated { AcknowledgementsWindowController.show() }
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Next Term")
        item(app, "About Next Term", #selector(showAbout(_:)), "", target: self) // the standard panel; "Supporter since …" for a supporter
        item(app, "Acknowledgements", #selector(showAcknowledgements(_:)), "", target: self)
        app.addItem(.separator())
        item(app, "Settings…", #selector(showSettings(_:)), ",", target: self)
        item(app, "Check for Updates…", #selector(checkForUpdates(_:)), "", target: self)
        item(app, "Check for Updates Automatically", #selector(toggleAutomaticUpdates(_:)), "", target: self)
        item(app, "Install Command Line Tool (nxtrm)…", #selector(installCommandLineTool(_:)), "", target: self)
        item(app, "Import Settings and Shortcuts…", #selector(showImport(_:)), "", target: self)
        // As in Terminal.app: no other app can read the keys typed while Next Term is in front. On by itself at a password.
        item(app, "Secure Keyboard Entry", #selector(toggleSecureKeyboardEntry(_:)), "", target: self)
        // Shown while an agent's setup (apply_setup) can be undone, across relaunches.
        undoAgentSetupItem = item(app, "Undo Agent Setup…", #selector(undoAgentSetup(_:)), "", target: self)
        agentSetupChanged(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(agentSetupChanged(_:)), name: AgentSetupUndo.changed, object: nil)
        // An import undone or replaced since can leave a setup that was only an import with nothing to put back.
        NotificationCenter.default.addObserver(self, selector: #selector(agentSetupChanged(_:)), name: ImportCoordinator.changed, object: nil)
        app.addItem(.separator())
        let services = NSMenu()
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        // A terminal's selection goes to Services as text (TerminalServices).
        NSApp.registerServicesMenuSendTypes([.string], returnTypes: [])
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Next Term", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Next Term", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // The standard ⌥ alternates (plan R27) show in place of the item above them while ⌥ is held. AppKit adds none
        // to a menu built in code; KeyboardShortcuts keeps each on its item's key with ⌥ added (`alternate`).
        alternate(app, "Quit and Keep Windows", #selector(quitKeepingWindows(_:)), target: self)

        let shell = submenu(main, "File") // tabs, projects and windows, where Mac apps keep them
        item(shell, "New Tab", #selector(TerminalWindowController.newTab(_:)), "t")
        item(shell, "New Window", #selector(newWindow(_:)), "n", target: self)
        item(shell, "New Remote Tab…", #selector(TerminalWindowController.newRemoteTab(_:)), "t", [.command, .option])
        // ⌘N is New Window; ⌥⌘N the project tree's New File, which makes a file on disk at once. This one is named when saved.
        item(shell, "New File", #selector(TerminalWindowController.newUntitledFile(_:)), "n", [.command, .control])
        item(shell, "Duplicate Tab", #selector(TerminalWindowController.duplicateTab(_:)), "")
        item(shell, "Reopen Closed Tab", #selector(TerminalWindowController.reopenClosedTab(_:)), "t", [.command, .shift])
        shell.addItem(.separator())
        item(shell, "Open Project…", #selector(openProjectPanel(_:)), "o", target: self)
        // ⌘K wherever a terminal doesn't have the keyboard; a terminal keeps ⌘K for Clear (plan 034, GoToAnythingPanel).
        item(shell, "Go to Anything…", #selector(goToAnything(_:)), "k", target: self)
        item(shell, "Go to File…", #selector(TerminalWindowController.goToFile(_:)), "p")
        // ⌘P keeps opening Go to File when a shortcut set moves it (JetBrains: ⇧⌘O), unless a command takes ⌘P.
        let goToFileAlias = item(shell, "Go to File…", #selector(TerminalWindowController.goToFile(_:)), "")
        goToFileAlias.isHidden = true
        goToFileAlias.allowsKeyEquivalentWhenHidden = true
        goToFileAlias.identifier = KeyboardShortcuts.goToFileAlias
        item(shell, "Open Served URL", #selector(TerminalWindowController.openServedURL(_:)), "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.delegate = self
        shell.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "").submenu = recentMenu
        let targetMenu = NSMenu(title: "Open Projects In")
        targetMenu.delegate = self
        shell.addItem(withTitle: "Open Projects In", action: nil, keyEquivalent: "").submenu = targetMenu
        item(shell, "Close Project", #selector(TerminalWindowController.closeProject(_:)), "")
        shell.addItem(.separator())
        item(shell, "Save", #selector(TerminalWindowController.saveDocument(_:)), "s")
        item(shell, "Save All", #selector(TerminalWindowController.saveAllDocuments(_:)), "s", [.command, .option])
        // The Mac's Duplicate on ⇧⌘S (free in every set), Save As… its ⌥ alternate as in TextEdit; Revert To as Mac apps have
        // it. For the file in front in the editor.
        item(shell, "Duplicate", #selector(TerminalWindowController.duplicateDocument(_:)), "s", [.command, .shift])
        alternate(shell, "Save As…", #selector(TerminalWindowController.saveDocumentAs(_:)))
        let revert = NSMenu(title: "Revert To")
        item(revert, "Last Saved", #selector(TerminalWindowController.revertDocumentToSaved(_:)), "")
        shell.addItem(withTitle: "Revert To", action: nil, keyEquivalent: "").submenu = revert
        // The file in front in the editor, as its tab's right-click menu has them.
        item(shell, "Reveal in Finder", #selector(TerminalWindowController.revealInFinder(_:)), "")
        item(shell, "Copy Path", #selector(TerminalWindowController.copyFilePath(_:)), "")
        item(shell, "Copy Relative Path", #selector(TerminalWindowController.copyRelativeFilePath(_:)), "")
        shell.addItem(.separator())
        // No keys: ⌘P is Go to File. The file in front while the editor has the keyboard, else the terminal's text.
        item(shell, "Print…", #selector(TerminalWindowController.printFront(_:)), "")
        item(shell, "Export as PDF…", #selector(TerminalWindowController.exportFrontAsPDF(_:)), "")
        shell.addItem(.separator())
        item(shell, "Split Right", #selector(TerminalWindowController.splitRight(_:)), "d")
        item(shell, "Split Down", #selector(TerminalWindowController.splitDown(_:)), "d", [.command, .shift])
        shell.addItem(.separator())
        item(shell, "Rename Tab…", #selector(TerminalWindowController.renameTab(_:)), "r", [.command, .option])
        // No default key (plan 045): the user can bind one in Settings › Keyboard Shortcuts.
        item(shell, "Pin Tab", #selector(TerminalWindowController.togglePinTab(_:)), "")
        // As the project's own row in the tree has it, so the keyboard reaches it too.
        item(shell, "Rename Project…", #selector(TerminalWindowController.renameProject(_:)), "")
        item(shell, "Use Option as Meta Key", #selector(toggleOptionAsMeta(_:)), "", target: self)
        shell.addItem(.separator())
        item(shell, "Close Tab", #selector(TerminalWindowController.closeTab(_:)), "w")
        item(shell, "Close Other Tabs", #selector(TerminalWindowController.closeOtherTabs(_:)), "")
        item(shell, "Close Tabs to the Right", #selector(TerminalWindowController.closeTabsToTheRight(_:)), "")
        // Next Term's own action, not AppKit's performClose:, which macOS renames "Close Tab" in a merged window and
        // gives its own Close Window beside: one Close Window, closing the whole window (TerminalWindowTabs).
        item(shell, "Close Window", #selector(TerminalWindowController.closeWindow(_:)), "w", [.command, .shift])
        // Shown while windows from before the last update did not come back (BeforeUpdate).
        reopenBeforeUpdateItem = item(shell, "Reopen Windows from Before the Update", #selector(reopenBeforeUpdate(_:)), "", target: self)
        reopenBeforeUpdateItem?.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(beforeUpdateChanged), name: BeforeUpdateControl.changed, object: nil)

        let edit = submenu(main, "Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift, .option])
        item(edit, "Delete", #selector(NSText.delete(_:)), "")
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        // The terminal's last command, found by its shell's prompt marks (TerminalCommandOutput); ⇧⌘A selects its output, as
        // in Terminal.app and iTerm2.
        item(edit, "Copy Output", #selector(TerminalWindowController.copyCommandOutput(_:)), "")
        item(edit, "Copy Command and Output", #selector(TerminalWindowController.copyCommandAndOutput(_:)), "")
        item(edit, "Select Output", #selector(TerminalWindowController.selectCommandOutput(_:)), "a", [.command, .shift])
        edit.addItem(.separator())
        let find = NSMenu(title: "Find")
        edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "").submenu = find
        findItem(find, "Find…", .showFindPanel, "f")
        item(find, "Replace…", #selector(CodeTextView.replaceInFile(_:)), "f", [.command, .option])
        findItem(find, "Find Next", .next, "g")
        findItem(find, "Find Previous", .previous, "g", [.command, .shift])
        findItem(find, "Use Selection for Find", .setFindString, "e")
        find.addItem(.separator())
        item(find, "Find in Files…", #selector(TerminalWindowController.findInFiles(_:)), "f", [.command, .shift])
        item(find, "Replace in Files…", #selector(TerminalWindowController.replaceInFiles(_:)), "r", [.command, .shift])
        // Find in Files' switches, while its panel is in front; there ⌥⌘C, ⌥⌘W and ⌥⌘R press them too (the panel's own keys).
        item(find, "Match Case", #selector(FindInFilesController.toggleSearchMatchCase(_:)), "")
        item(find, "Whole Words", #selector(FindInFilesController.toggleSearchWholeWords(_:)), "")
        item(find, "Regular Expression", #selector(FindInFilesController.toggleSearchRegularExpression(_:)), "")
        // AppKit's own submenus, with its selectors: any text view answers them, the code editor and the chat's composer
        // among them (plan R23). Spelling is on as you type in Markdown and plain-text files only (ProseFiles).
        let spelling = NSMenu(title: "Spelling and Grammar")
        item(spelling, "Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":")
        item(spelling, "Check Document Now", #selector(NSText.checkSpelling(_:)), ";")
        spelling.addItem(.separator())
        item(spelling, "Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)), "")
        item(spelling, "Check Grammar With Spelling", #selector(NSTextView.toggleGrammarChecking(_:)), "")
        item(spelling, "Correct Spelling Automatically", #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), "")
        edit.addItem(withTitle: "Spelling and Grammar", action: nil, keyEquivalent: "").submenu = spelling
        let substitutions = NSMenu(title: "Substitutions")
        item(substitutions, "Show Substitutions", #selector(NSTextView.orderFrontSubstitutionsPanel(_:)), "")
        substitutions.addItem(.separator())
        item(substitutions, "Smart Copy/Paste", #selector(NSTextView.toggleSmartInsertDelete(_:)), "")
        item(substitutions, "Smart Quotes", #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:)), "")
        item(substitutions, "Smart Dashes", #selector(NSTextView.toggleAutomaticDashSubstitution(_:)), "")
        item(substitutions, "Smart Links", #selector(NSTextView.toggleAutomaticLinkDetection(_:)), "")
        item(substitutions, "Data Detectors", #selector(NSTextView.toggleAutomaticDataDetection(_:)), "")
        item(substitutions, "Text Replacement", #selector(NSTextView.toggleAutomaticTextReplacement(_:)), "")
        edit.addItem(withTitle: "Substitutions", action: nil, keyEquivalent: "").submenu = substitutions
        let transformations = NSMenu(title: "Transformations")
        item(transformations, "Make Upper Case", #selector(NSResponder.uppercaseWord(_:)), "")
        item(transformations, "Make Lower Case", #selector(NSResponder.lowercaseWord(_:)), "")
        item(transformations, "Capitalize", #selector(NSResponder.capitalizeWord(_:)), "")
        edit.addItem(withTitle: "Transformations", action: nil, keyEquivalent: "").submenu = transformations
        let speech = NSMenu(title: "Speech")
        item(speech, "Start Speaking", #selector(NSTextView.startSpeaking(_:)), "")
        item(speech, "Stop Speaking", #selector(NSTextView.stopSpeaking(_:)), "")
        edit.addItem(withTitle: "Speech", action: nil, keyEquivalent: "").submenu = speech
        // A terminal's prompt jumps and scrolling (R18), as Terminal.app's Edit › Navigate: keys shown only while the menus
        // are open (TerminalPromptKeys.menuEntries), on only while a terminal has the keyboard.
        let navigate = NSMenu(title: "Navigate")
        for entry in TerminalPromptKeys.menuEntries {
            item(navigate, entry.title, entry.action, "", []).identifier = TerminalPromptKeys.menuIdentifier
        }
        navigate.insertItem(.separator(), at: 4)
        navigate.insertItem(.separator(), at: 2)
        edit.addItem(withTitle: "Navigate", action: nil, keyEquivalent: "").submenu = navigate
        edit.addItem(.separator())
        item(edit, "Go to Line…", #selector(TerminalWindowController.goToLine(_:)), "l")
        // ⇧⌘O, VS Code's Go to Symbol (headings, in a Markdown file); ⌘F12 under JetBrains' keys, whose ⇧⌘O is Go to File.
        item(edit, "Go to Heading…", #selector(TerminalWindowController.goToHeading(_:)), "o", [.command, .shift])
        item(edit, "Comment Line", #selector(CodeTextView.toggleComment(_:)), "/")
        item(edit, "Indent", #selector(CodeTextView.indentSelection(_:)), "]")
        item(edit, "Outdent", #selector(CodeTextView.outdentSelection(_:)), "[")
        // The editor's own: their keys work while it has the keyboard, so ⌘D splits the terminal everywhere else.
        let line = NSMenu(title: "Line")
        edit.addItem(withTitle: "Line", action: nil, keyEquivalent: "").submenu = line
        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        item(line, "Duplicate Line", #selector(CodeTextView.duplicateLine(_:)), "d")
        item(line, "Delete Line", #selector(CodeTextView.deleteLine(_:)), "k", [.command, .shift])
        item(line, "Move Line Up", #selector(CodeTextView.moveLineUp(_:)), up, [.command, .control])
        item(line, "Move Line Down", #selector(CodeTextView.moveLineDown(_:)), down, [.command, .control])
        line.addItem(.separator())
        item(line, "Copy Path with Line", #selector(CodeTextView.copyPathWithLine(_:)), "")
        // A Markdown file's, in the markers it already uses; their keys work while its editor has the keyboard, so ⌘B hides
        // the sidebar everywhere else. ⌥⌘0 to ⌥⌘6 for the headings, as ⌘1 to ⌘9 select tabs.
        let markdown = NSMenu(title: "Markdown")
        edit.addItem(withTitle: "Markdown", action: nil, keyEquivalent: "").submenu = markdown
        item(markdown, "Bold", #selector(CodeTextView.toggleMarkdownBold(_:)), "b")
        item(markdown, "Italic", #selector(CodeTextView.toggleMarkdownItalic(_:)), "i")
        item(markdown, "Strikethrough", #selector(CodeTextView.toggleMarkdownStrikethrough(_:)), "x", [.command, .shift])
        item(markdown, "Code", #selector(CodeTextView.toggleMarkdownCode(_:)), "")
        item(markdown, "Link", #selector(CodeTextView.insertMarkdownLink(_:)), "k")
        markdown.addItem(.separator())
        let headings = NSMenu(title: "Heading")
        markdown.addItem(withTitle: "Heading", action: nil, keyEquivalent: "").submenu = headings
        item(headings, "Body Text", #selector(CodeTextView.markdownBodyText(_:)), "0", [.command, .option])
        for level in 1...6 {
            item(headings, "Heading \(level)", #selector(CodeTextView.markdownHeading(_:)), "\(level)", [.command, .option]).tag = level
        }
        item(markdown, "Bulleted List", #selector(CodeTextView.toggleMarkdownBullets(_:)), "")
        item(markdown, "Numbered List", #selector(CodeTextView.toggleMarkdownNumbers(_:)), "")
        item(markdown, "Toggle Task", #selector(CodeTextView.toggleMarkdownTask(_:)), "l", [.command, .shift])
        item(markdown, "Quote", #selector(CodeTextView.toggleMarkdownQuote(_:)), "")
        item(markdown, "Code Block", #selector(CodeTextView.insertMarkdownCodeBlock(_:)), "")
        edit.addItem(.separator())
        item(edit, "Clear Buffer", #selector(TerminalWindowController.clearBuffer(_:)), "k")
        // While a suggestion shows after the cursor: that command leaves Next Term's record of yours.
        item(edit, "Forget This Suggestion", #selector(TerminalWindowController.forgetSuggestion(_:)), "\u{8}", [.command, .shift])

        let view = submenu(main, "View")
        view.delegate = ProjectTabMenuTitles.shared
        // What shows: the sidebar, the editor or terminal in front, the terminal folded, the window column. Then where each
        // goes, then a submenu per kind of setting, so the menu reads at a glance. Keys work in submenus as anywhere.
        // Built as each place's right-click builds them (LayoutItems), so the two can't differ.
        view.addItem(LayoutItems.projectSidebar(target: nil)) // title follows the state
        // Gives the file tree the keyboard (showing the sidebar if hidden); Escape there gives it back. VS Code's key.
        item(view, "Focus Project Sidebar", #selector(TerminalWindowController.focusProjectSidebar(_:)), "e", [.command, .shift])
        // Finder's key: what the tree leaves out (.git, .DS_Store, the patterns in Settings) is listed while it is on.
        item(view, "Show Hidden Files", #selector(toggleHiddenFiles(_:)), ".", [.command, .shift], target: self)
        item(view, "Focus Editor", #selector(TerminalWindowController.toggleEditorFocus(_:)), "`", [.control]) // title follows the focus
        view.addItem(LayoutItems.terminalCollapse(target: nil)) // title follows the state
        // The window column at the window's outer edge, while two or more windows are open; also Settings › General.
        // ⌃⇧⌘S hides it and brings it back, ⌃⌘S folds it.
        view.addItem(LayoutItems.windowColumn()) // title follows the setting
        view.addItem(LayoutItems.windowColumnFold()) // and the fold
        view.addItem(.separator())
        let sidebarSides = NSMenu(title: "Project Sidebar Position")
        let columnSides = NSMenu(title: "Window Column Position")
        for side in [SidebarSide.left, .right] {
            sidebarSides.addItem(LayoutItems.sidebarSide(side))
            columnSides.addItem(LayoutItems.windowColumnSide(side))
        }
        // The commands that were View › Project Sidebar on the Right and Window Column on the Right, by the same ids: a
        // key the user gave either (or VS Code's Toggle Primary Side Bar Position, imported) still switches the side.
        for (menu, action) in [(sidebarSides, #selector(toggleSidebarSide(_:))), (columnSides, #selector(toggleWindowColumnSide(_:)))] {
            menu.addItem(.separator())
            item(menu, "Move to the Other Side", action, "", target: self)
        }
        view.addItem(LayoutItems.submenuItem(sidebarSides))
        view.addItem(LayoutItems.submenuItem(columnSides))
        view.addItem(LayoutItems.submenuItem(LayoutItems.terminalPositions()))
        view.addItem(LayoutItems.submenuItem(TabListMenus.view(target: self)))
        view.addItem(.separator())
        item(view, "Show Changes", #selector(TerminalWindowController.showChanges(_:)), "g", [.command, .option])
        // F7 / ⇧F7 step a diff's changes, as in Xcode and VS Code (⌃⌘↑/↓ is Move Line here). Kept to a diff with the
        // keyboard (KeyBindings.editorCommands, DiffPane.performKeyEquivalent): a terminal and the editor keep F7.
        let f7 = String(Character(UnicodeScalar(NSF7FunctionKey)!))
        item(view, "Next Change", #selector(DiffPane.nextChange(_:)), f7, [])
        item(view, "Previous Change", #selector(DiffPane.previousChange(_:)), f7, [.shift])
        // Not "Git": the menu bar has a Git menu already.
        let gitView = NSMenu(title: "Diffs & Blame")
        // ⌃⌘ as Git Diff's ⌃⌘G: U for Unified. The blame toggles are A for Annotate (Xcode's Authors key) and L for Line.
        item(gitView, "Unified Diffs", #selector(DiffLayoutMenu.toggleUnifiedDiffs(_:)), "u", [.command, .control], target: DiffLayoutMenu.shared) // checked: one column
        item(gitView, "Annotate with Git Blame", #selector(toggleBlameAnnotations(_:)), "a", [.command, .shift, .control], target: self)
        item(gitView, "Current Line Blame", #selector(toggleCurrentLineBlame(_:)), "l", [.command, .shift, .control], target: self)
        view.addItem(withTitle: "Diffs & Blame", action: nil, keyEquivalent: "").submenu = gitView
        let editorView = NSMenu(title: "Editor")
        // ⌥⌘W, as TextMate has it: VS Code's ⌥Z types a letter on some keyboards (ż in Polish), so it can't be a default here.
        item(editorView, "Soft Wrap", #selector(toggleSoftWrap(_:)), "w", [.command, .option], target: self)
        // ⇧⌘V, the Markdown preview's key in VS Code. Checked for the file in front; off for any other file.
        item(editorView, "Markdown Live Preview", #selector(TerminalWindowController.toggleMarkdownPreview(_:)), "v", [.command, .shift])
        // The file read as the chat reads, in place of its text; ⇧⌘J (Show as Chat's key) switches it while the editor has the keyboard.
        item(editorView, "Markdown Preview", #selector(TerminalWindowController.toggleMarkdownReading(_:)), "")
        item(editorView, "Hide .env Values", #selector(TerminalWindowController.toggleEnvValues(_:)), "") // checked: the file in front
        item(editorView, "Show File in Project Sidebar", #selector(TerminalWindowController.revealInSidebar(_:)), "")
        view.addItem(withTitle: "Editor", action: nil, keyEquivalent: "").submenu = editorView
        let privacy = NSMenu(title: "Privacy")
        item(privacy, "Suggestions While Typing", #selector(toggleSuggestionsWhileTyping(_:)), "", target: self).toolTip =
            "A command you ran before, dimmed after the cursor at a zsh prompt. Off, none shows and no command is recorded."
        item(privacy, "Private Mode", #selector(togglePrivateMode(_:)), "", target: self).toolTip =
            "No suggestions while typing, and no command of yours recorded, until you turn it off or quit Next Term."
        view.addItem(withTitle: "Privacy", action: nil, keyEquivalent: "").submenu = privacy
        view.addItem(.separator())
        let heights = NSMenu(title: "Line Height")
        for value in Self.lineHeights {
            let title = ["1.0", "1.15", "1.25", "1.35 (default)", "1.5", "1.75", "2.0"][Self.lineHeights.firstIndex(of: value) ?? 0]
            let entry = item(heights, title, #selector(setLineHeight(_:)), "", target: self)
            entry.representedObject = Double(value)
        }
        view.addItem(withTitle: "Line Height", action: nil, keyEquivalent: "").submenu = heights
        // The project sidebar's text, rows and icons; also in Settings › General.
        let sidebarSizes = NSMenu(title: "Sidebar Text Size")
        for scale in SidebarTextScale.allCases {
            item(sidebarSizes, scale.title, #selector(setSidebarTextSize(_:)), "", target: self).representedObject = scale.rawValue
        }
        view.addItem(withTitle: "Sidebar Text Size", action: nil, keyEquivalent: "").submenu = sidebarSizes
        // How a terminal tab shows its agent working; also in Settings › Notifications.
        let spinner = NSMenu(title: "Agent Spinner")
        for choice in AgentSpinner.allCases {
            item(spinner, choice.title, #selector(setAgentSpinner(_:)), "", target: self).representedObject = choice.rawValue
        }
        view.addItem(withTitle: "Agent Spinner", action: nil, keyEquivalent: "").submenu = spinner
        // A native box under the terminal for writing to its agent (plan 039 U2); AgentPromptBox.swift.
        item(view, "Prompt Box", #selector(TerminalWindowController.togglePromptBox(_:)), "i", [.command, .shift])
        item(view, "Show as Chat", #selector(TerminalWindowController.toggleLiveChat(_:)), "j", [.command, .shift]) // plan 041
        // The window's colour along its top row; also a right-click there, and Show Project Colors in Settings › General.
        view.addItem(withTitle: ProjectColorMenu.title, action: nil, keyEquivalent: "").submenu = ProjectColorMenu.submenu()
        view.addItem(.separator())
        item(view, "Bigger", #selector(increaseFontSize(_:)), "+", target: self)
        let biggerAlt = item(view, "Bigger", #selector(increaseFontSize(_:)), "=", target: self)
        biggerAlt.isHidden = true
        biggerAlt.allowsKeyEquivalentWhenHidden = true
        item(view, "Smaller", #selector(decreaseFontSize(_:)), "-", target: self)
        item(view, "Actual Size", #selector(resetFontSize(_:)), "0", target: self)
        view.addItem(.separator())
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        // macOS's own items for its window tabs, named for projects (plan 032); with these in place it adds none.
        item(view, "Show Project Tab Bar", #selector(NSWindow.toggleTabBar(_:)), "")
        item(view, "Show All Project Tabs", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift])

        // The agents' own: their skills, their sessions, and what goes to them. Ids are the actions, so keys changed in
        // Settings before these moved here from File and Edit stay theirs. Window › Skills finds new skills.
        let agents = submenu(main, "Agents")
        let skills = item(agents, SkillsMenuItem.title, #selector(showSkillsSettings(_:)), "", target: self)
        MainActor.assumeIsolated { SkillsMenuItem.follow(skills) } // with the count of skill updates
        // The MCP servers every agent in Next Term reaches (Settings › MCP Servers), next to their skills.
        item(agents, "MCP Servers…", #selector(showMCPServersSettings(_:)), "", target: self)
        agents.addItem(.separator())
        // Across every window, the agent waiting longest, then the next. ⇧⌘U, U for Unread, as agent apps have it; free in
        // every shortcut set (MenuKeys).
        item(agents, "Go to Next Agent Needing You", #selector(goToNextAgentNeedingYou(_:)), "u", [.command, .shift], target: self)
        agents.addItem(.separator())
        // An agent run over ACP in a tab, followed exactly (plan 030, AgentSessionSheet). No key of its own.
        item(agents, "New Agent Session…", #selector(TerminalWindowController.newAgentSession(_:)), "")
        item(agents, "Resume Agent Session…", #selector(TerminalWindowController.resumeSession(_:)), "o", [.command, .option])
        item(agents, "Send to Agent", #selector(TerminalWindowController.sendToAgent(_:)), "k", [.command, .option])
        // The terminal's last command and what it printed, as Send Selection to Agent sends text (TerminalCommandOutput).
        item(agents, "Send Command and Output to Agent", #selector(TerminalWindowController.sendCommandOutputToAgent(_:)), "")
        item(agents, "Suggest a Command…", #selector(CommandSuggestionController.suggestCommand(_:)), "k", [.command, .control],
             target: CommandSuggestionController.shared)

        // Prompts as tasks in the project's todo folder, for tomorrow's agent.
        MainActor.assumeIsolated { TasksMenu.shared.fill(submenu(main, "Tasks")) }
        // Secrets, after Tasks, whose servers and commands use its keys. Show Secrets keeps Window › Secrets' action, so its key stays.
        MainActor.assumeIsolated { SecretsMenu.shared.fill(submenu(main, "Secrets")) }

        let git = submenu(main, "Git")
        item(git, "Branches…", #selector(TerminalWindowController.showBranches(_:)), "b", [.command, .option])
        // The branch popup at its Worktrees: where each is listed, opened, unlocked and removed.
        item(git, "Worktrees…", #selector(TerminalWindowController.showWorktrees(_:)), "")
        git.addItem(.separator())
        // Fetch is ⌘R, as in the branch popup (the same fetch of every remote). Update Project can change files without
        // asking (it fast-forwards), so it takes three keys, U for Update. Commit… is Tower's and Sourcetree's ⇧⌘C, New Branch… Fork's
        // and Sourcetree's ⇧⌘B; Push… is ⌥⌘P, P beside Branches… and Git Log (⇧⌘P is Push in some apps, Pull or the
        // command palette in others).
        item(git, "Fetch", #selector(TerminalWindowController.gitFetch(_:)), "r")
        item(git, "Update Project", #selector(TerminalWindowController.gitUpdate(_:)), "u", [.command, .option])
        item(git, "Commit…", #selector(TerminalWindowController.gitCommit(_:)), "c", [.command, .shift])
        item(git, "Push…", #selector(TerminalWindowController.gitPush(_:)), "p", [.command, .option])
        item(git, "New Branch…", #selector(TerminalWindowController.gitNewBranch(_:)), "b", [.command, .shift])
        git.addItem(.separator())
        // ⌥⌘Z, the JetBrains IDEs' Rollback: the file's uncommitted changes back to the last commit, with Undo.
        item(git, "Rollback…", #selector(TerminalWindowController.gitRollback(_:)), "z", [.command, .option])
        git.addItem(.separator())
        item(git, "Git Log", #selector(TerminalWindowController.showGitLog(_:)), "l", [.command, .option])
        item(git, "Git Diff", #selector(TerminalWindowController.showGitDiff(_:)), "g", [.command, .control])
        item(git, "Git Commands", #selector(TerminalWindowController.showGitCommands(_:)), "")

        // Settings › Notifications, in the menu bar: each choice with its checkmark.
        MainActor.assumeIsolated { NotificationsMenu.shared.fill(submenu(main, "Notifications")) }

        let window = submenu(main, "Window")
        item(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        alternate(window, "Minimize All", #selector(NSApplication.miniaturizeAll(_:)))
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        alternate(window, "Zoom All", Selector(("zoomAll:"))) // NSApplication's, not in its Swift interface
        window.addItem(.separator())
        item(window, "Show Next Tab", #selector(TerminalWindowController.showNextTab(_:)), "]", [.command, .shift])
        item(window, "Show Previous Tab", #selector(TerminalWindowController.showPreviousTab(_:)), "[", [.command, .shift])
        // The editor's files while it has the keyboard, the terminal's tabs elsewhere, as ⌃Tab. ⌃⇧⌘←/→: free in every set.
        let arrowKey = { (key: Int) in String(Character(UnicodeScalar(key)!)) }
        item(window, "Move Tab Left", #selector(TerminalWindowController.moveTabLeft(_:)), arrowKey(NSLeftArrowFunctionKey), [.command, .shift, .control])
        item(window, "Move Tab Right", #selector(TerminalWindowController.moveTabRight(_:)), arrowKey(NSRightArrowFunctionKey), [.command, .shift, .control])
        window.addItem(.separator())
        // Project windows merged as macOS's tabs (plan 032), with macOS's own actions: with these in place it adds none of
        // its tab items, so ⌃⇥ stays the terminal's.
        item(window, "Show Previous Project Tab", #selector(NSWindow.selectPreviousTab(_:)), "[", [.command, .control])
        item(window, "Show Next Project Tab", #selector(NSWindow.selectNextTab(_:)), "]", [.command, .control])
        item(window, "Move Project to New Window", #selector(NSWindow.moveTabToNewWindow(_:)), "")
        window.addItem(LayoutItems.mergeAllWindows(into: nil)) // as the window column's right-click has it
        window.addItem(.separator())
        let arrow = { (key: Int) in String(Character(UnicodeScalar(key)!)) }
        item(window, "Select Pane on the Left", #selector(TerminalWindowController.selectPaneLeft(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option])
        item(window, "Select Pane on the Right", #selector(TerminalWindowController.selectPaneRight(_:)), arrow(NSRightArrowFunctionKey), [.command, .option])
        item(window, "Select Pane Above", #selector(TerminalWindowController.selectPaneAbove(_:)), arrow(NSUpArrowFunctionKey), [.command, .option])
        item(window, "Select Pane Below", #selector(TerminalWindowController.selectPaneBelow(_:)), arrow(NSDownArrowFunctionKey), [.command, .option])
        item(window, "Select Next Pane", #selector(TerminalWindowController.selectNextPane(_:)), "]", [.command, .option])
        item(window, "Select Previous Pane", #selector(TerminalWindowController.selectPreviousPane(_:)), "[", [.command, .option])
        // ⌃⌘A: any agent, herdr's or a tab's, from the keyboard (⌃⇧⌘A is Annotate with Git Blame).
        item(window, "Go to Agent…", #selector(TerminalWindowController.goToAgent(_:)), "a", [.command, .control])
        item(window, "Maximize Pane", #selector(TerminalWindowController.toggleZoomPane(_:)), "\r", [.command, .shift])
        item(window, "Make Panes Equal", #selector(TerminalWindowController.equalizePanes(_:)), "")
        window.addItem(.separator())
        for n in 1...9 {
            let tabItem = item(window, n == 9 ? "Select Last Tab" : "Select Tab \(n)",
                               #selector(TerminalWindowController.selectTabByNumber(_:)), "\(n)")
            tabItem.tag = n
        }
        window.addItem(.separator())
        // Its ⌥ alternate, Arrange in Front, is AppKit's own: it adds that one (with Fill, Center and Move & Resize) to the
        // windows menu, never Minimize All or Zoom All (plan question 1); a copy of Next Term's made two ⌥ items there.
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        item(window, "Welcome to Next Term", #selector(showWelcome(_:)), "", target: self)
        item(window, "Skills", #selector(showSkills(_:)), "", target: self)
        NSApp.windowsMenu = window

        // macOS adds its search field to it. Show Tips Again is where Mac users look for tips they closed.
        let help = submenu(main, "Help")
        // No key: ⌘? stays the Help menu's search, as macOS gives it.
        item(help, "Next Term Help", #selector(showNextTermHelp(_:)), "", target: self)
        item(help, "Show Tips Again", #selector(showTipsAgain(_:)), "", target: self)
        NSApp.helpMenu = help

        return main
    }

    private func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    @discardableResult
    private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                      _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        menu.addItem(item)
        return item
    }

    /// The ⌥ alternate of the item above it: its key with ⌥ added (none when that item has none), shown in its place
    /// while ⌥ is held.
    @discardableResult
    private func alternate(_ menu: NSMenu, _ title: String, _ action: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let above = menu.items.last
        let item = self.item(menu, title, action, above?.keyEquivalent ?? "", (above?.keyEquivalentModifierMask ?? []).union(.option), target: target)
        item.isAlternate = true
        return item
    }

    private func findItem(_ menu: NSMenu, _ title: String, _ action: NSFindPanelAction, _ key: String,
                          _ modifiers: NSEvent.ModifierFlags = .command) {
        let item = self.item(menu, title, #selector(NSTextView.performFindPanelAction(_:)), key, modifiers)
        item.tag = Int(action.rawValue)
    }
}

// MARK: answering from a notice

extension AppDelegate {
    /// The category for a notice's buttons: its own (`agent.<notice id>`) for a decision whose choices fit, the shared
    /// one with Reply for a finish (`notice` nil); registered with every other one still delivered, 64 at most, the
    /// oldest first out. nil: no buttons (no choices, or more than fit).
    func noticeCategory(_ notice: String?, choices: [String]) -> String? {
        let category: String
        let actions: [UNNotificationAction]
        if let notice {
            guard let planned = NoticeActions.plan(choices: choices) else { return nil }
            category = NoticeActions.category(for: notice)
            actions = planned.map { UNNotificationAction(identifier: $0.id, title: $0.title, options: []) }
            noticeActions[category] = planned
        } else {
            category = NoticeActions.finishCategory
            actions = [UNTextInputNotificationAction(identifier: NoticeActions.reply, title: "Reply", options: [],
                                                     textInputButtonTitle: "Send", textInputPlaceholder: "A line for the agent")]
            noticeActions[category] = [NoticeActions.Action(id: NoticeActions.reply, title: "Reply")]
        }
        noticeCategories[category] = UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [], options: [])
        noticeCategoryOrder = NoticeActions.kept(noticeCategoryOrder, adding: category)
        registerNoticeCategories()
        return category
    }

    /// The category of an agent update's notification (Settings › Agents' schedules): its one button, Show Log.
    func showLogCategory() -> String {
        let category = "agent-cli-update"
        if noticeCategories[category] == nil {
            let show = UNNotificationAction(identifier: "show-log", title: "Show Log", options: [.foreground])
            noticeCategories[category] = UNNotificationCategory(identifier: category, actions: [show], intentIdentifiers: [], options: [])
        }
        noticeCategoryOrder = NoticeActions.kept(noticeCategoryOrder, adding: category)
        registerNoticeCategories()
        return category
    }

    /// A notice is gone: its own category goes with it.
    func forgetNoticeCategory(_ notice: String) {
        let category = NoticeActions.category(for: notice)
        guard noticeCategories.removeValue(forKey: category) != nil else { return }
        noticeActions[category] = nil
        noticeCategoryOrder.removeAll { $0 == category }
        registerNoticeCategories()
    }

    private func registerNoticeCategories() {
        let kept = Set(noticeCategoryOrder)
        for category in noticeCategories.keys where !kept.contains(category) {
            noticeCategories[category] = nil
            noticeActions[category] = nil
        }
        notificationCenter?.setNotificationCategories(Set(noticeCategories.values))
    }

    /// A notice's button was clicked (or the self-test's sink stands in for one): a choice answers the question the
    /// notice showed, the way answer_agent does, reading the screen again first; Reply sends its line as a prompt. Both
    /// are the user's own act and mark the agent seen. What could not be done replaces the notice, saying why: a question
    /// that changed types nothing.
    func respond(to notice: String, title: String, info: [String: String], action: String, text: String?) {
        guard let tabID = info["tab"], let tab = HerdrAgentMenu.tab(tabID) else { return }
        // Answered from the notification: an action on its tab or agent (M4).
        let attentionKey = info["herdr_pane"].map { HerdrTarget(tabID: tabID, pane: $0).id } ?? tabID
        MainActor.assumeIsolated { AttentionMetrics.shared.record { $0.acted(attentionKey, at: Date()) } }
        let name = title.components(separatedBy: " needs your decision").first?.components(separatedBy: " is waiting").first ?? title
        func replace(_ said: String) {
            let content = UNMutableNotificationContent()
            content.title = name
            content.body = said
            content.userInfo = info
            deliver(UNNotificationRequest(identifier: notice, content: content, trigger: nil))
        }
        if let pane = info["herdr_pane"] {
            // The tab's own herdr's agent, or one on a machine saved in it.
            let ref = HerdrAgentRef(tab: tab, machine: info["herdr_machine"], pane: pane)
            if let choice = NoticeActions.choice(action) {
                let expected = info["question_id"] ?? ""
                HerdrMCP.answer(ref, expected: expected, choice: choice, answer: nil, typing: { HerdrMCP.userActed(on: ref.id) }) { said in
                    switch said {
                    case .answered: ref.seen()
                    case .refused(.changed(let question, _)): replace("The question changed: \(question). Nothing was typed.")
                    case .refused(let refusal): replace(refusal.sentence)
                    case .failed(let problem): replace(problem)
                    }
                }
                return
            }
            let line = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }
            if let refusal = HerdrCommand.textRefusal(line) { return replace(refusal) }
            HerdrMCP.userActed(on: ref.id)
            ref.run(.prompt(pane: pane), input: line) { result in
                if let problem = HerdrMCP.problem(result, pane: pane) { return replace("The reply was not sent: " + problem) }
                ref.seen()
            }
            return
        }
        // An agent tab: answer_agent's own path, or a line typed and entered as send_to_tab types it.
        if let choice = NoticeActions.choice(action) {
            let arguments: [String: Any] = ["tab_id": tab.id.uuidString.lowercased(), "question_id": info["question_id"] ?? "", "choice": choice]
            MCPControl.call("answer_agent", arguments, caller: nil) { result in
                MCPControl.typedByUser(tab)
                if result.isError { replace(result.text) }
            }
            return
        }
        let line = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        guard MCPControl.canType(tab) else { return replace("The reply was not sent: that tab cannot take input now.") }
        MCPControl.type(line, into: tab, submit: true)
        MCPControl.typedByUser(tab)
    }
}
