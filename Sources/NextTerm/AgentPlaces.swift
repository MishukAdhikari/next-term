import AppKit
import NextTermCore

/// Where each local agent tab's agent works: its checkout and branch, for the one mark a tab gets when that is
/// not what its window shows or its branch was switched under it. Once a second while an agent in a local tab may
/// be moving, every 5 s while all of them wait at their prompts, not at all with none running (AgentPlacesPace):
/// each agent's own folder (its process's, or the one its session record names after a move the process didn't
/// make) and what its session record says it wrote since, git's worktree list for its repository (read again only
/// when a HEAD, its reflog or a git folder changed, or after AgentPlacesPace.refresh), then WorktreeLifecycle, the
/// one record of where each agent works. The reads run off the main thread; remote tabs get nothing.
/// Design: claudedocs/2026-10-09-brainstorm-branch-aware-agents (R1–R10, R30).
final class AgentPlaces {
    static let shared = AgentPlaces()

    /// Where each agent tab's agent works, as it counts (by tab id).
    private(set) var places: [String: AgentPlace] = [:]
    /// The linked worktrees each tab's agent worked in since this version first ran (by tab id), kept after it ends.
    private(set) var history: [String: [String]] = [:]
    /// How each agent tab's agent came to be where it is (by tab id): whether that was before this version first ran.
    private(set) var placements: [String: WorktreeLifecycle.Placement] = [:]
    /// Told, on the main thread, the tabs (by id) whose agents ended at the last look.
    var agentsEnded: ((Set<String>) -> Void)?
    /// Each agent tab's folder as last read, not held (by tab id), with the agent's process.
    private var folders: [String: (pid: Int32, folder: String, at: Date)] = [:]
    /// What each window shows, by the folder it shows: its repository and checkout.
    private var shown: [String: (repository: String, checkout: Checkout)] = [:]
    /// When Next Term itself last ran git that can move HEAD, by checkout: the developer's switches. And the
    /// branch each went to, when it named one.
    private var ownSwitches: [String: Date] = [:]
    private var ownTargets: [String: String] = [:]
    /// git commands that can move HEAD, run lately in shell tabs.
    private var shellCommands: [PlaceSighting.ShellCommand] = []
    private var commandsSeen: [String: Int] = [:]
    private var reading = false
    /// The next look, once; nil while no agent runs (`wake` starts them again).
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    /// When a look last saw an agent's place or folder change: the busy pace holds a while after.
    private var lastChange = Date.distantPast
    /// The local agent tabs running at the last beat: one gone brings the next look forward, as one started does.
    private var runningAgents: Set<UUID> = []

    // Read and written on `queue` only.
    private let queue = DispatchQueue(label: "nextterm.places", qos: .utility)
    private var lifecycle = WorktreeLifecycle(since: AgentPlaces.firstRun)
    /// Each agent's process folder, and since when it has been there.
    private var processFolders: [String: (pid: Int32, folder: String?, since: Date)] = [:]
    /// The repository each agent run is matched against: the one it started in.
    private var startRepositories: [String: (startedAt: Date, repository: String?)] = [:]
    private var repositoryCache: [String: (found: (commonDir: String, root: String)?, at: Date)] = [:]
    private var roots: [String: String] = [:]
    private var checkoutCache: [String: (signature: String, checkouts: [Checkout], read: Date)] = [:]
    /// Claude Code transcripts by session id, and when one was last looked for and not found.
    private var transcripts: [String: String] = [:]
    /// The agents' session records, followed as they grow.
    private var records = SessionRecords()
    private var missingTranscripts: [String: Date] = [:]
    /// When each Command Code or OpenCode run (by tab id) last looked for its session and found none.
    private var sessionLooks: [String: (startedAt: Date, looked: Date)] = [:]

    /// The moment this version first followed what agents write, kept once: what they did before it is the baseline,
    /// never offered.
    static let firstRun: Date = {
        let key = "agentWorktreesSince"
        if let stored = UserDefaults.standard.object(forKey: key) as? Date { return stored }
        let now = Date()
        UserDefaults.standard.set(now, forKey: key)
        return now
    }()

    /// What a quit would lose of `history` (WorktreeLifecycle.Saved): the worktrees of the agents whose offers haven't
    /// been settled, kept in UserDefaults; a self-test's stays in memory.
    private var saved = WorktreeLifecycle.Saved(stored: SelfTest.isRequested ? nil
        : UserDefaults.standard.object(forKey: WorktreeLifecycle.Saved.defaultsKey))
    /// The launch's restore has shown its windows (offerAfterQuit ran): from then on each look judges the tabs kept from
    /// the last run that are not open (WorktreeLifecycle.Saved.gone).
    private var judgesKeptTabs = false

    /// Only the copy of Next Term that holds the sessions folder keeps and offers the saved record: a second copy (one
    /// opened with open -n, or translocated) has none of the first one's tabs, and would take them all for ended.
    private var ownsSaved: Bool { !SelfTest.isRequested && MainActor.assumeIsolated { SessionRestore.shared.files != nil } }

    private init() {
        // The record starts with what was kept, so a tab that comes back with its agent offers those worktrees too
        // when it ends.
        let kept = saved.history
        if !kept.isEmpty {
            history = kept
            queue.async { [self] in lifecycle.restore(kept) }
        }
        agentsEnded = { [weak self] ended in
            guard let history = self?.history else { return }
            MainActor.assumeIsolated { WorktreeEndOffer.agentsEnded(ended, history: history) }
        }
    }

    // MARK: what the app asks

    /// The folder `tab`'s agent works in: its process's own folder, or the one its session record names after
    /// a `cd` its process didn't make; never the shell's, which stays where the agent was started. The
    /// branch popup credits agents to worktrees by it, and its agent guard looks for agents by it.
    func agentFolder(of tab: TerminalTab) -> String {
        let pgid = tcgetpgrp(tab.view.process.childfd)
        if let seen = folders[tab.id.uuidString], seen.pid == pgid, Date().timeIntervalSince(seen.at) < 5 { return seen.folder }
        return Self.readFolder(of: tab, pid: pgid)
    }

    /// The agent's folder, read now: its process's (the agent leads the pty's foreground group), or the folder
    /// Claude Code's transcript names last when that was written since the agent started (its shell's `cd`).
    static func readFolder(of tab: TerminalTab, pid: Int32) -> String {
        let status = tab.status
        guard pid > 0, let since = status.runningSince else { return tab.liveDirectory }
        let started = SessionStore.startDate(of: tab, since: since)
        let agent = AgentKind(program: status.program) ?? AgentKind(program: CommandClassifier.programName(status.expandedCommand))
        let record = agent == .claude ? AgentLocation.claudeFolder(pid: pid, home: SessionStore.home) : nil
        let process = ProcessInspector.currentDirectory(of: pid)
        return AgentLocation.folder(process: process, processSince: started, record: record, startedAt: started) ?? tab.liveDirectory
    }

    /// `tab`'s mark in `controller`'s window, when its agent works in another checkout than the window
    /// shows or its branch was switched under it.
    func mark(for tab: TerminalTab, in controller: TerminalWindowController) -> PlaceMark? {
        guard let place = place(of: tab) else { return nil }
        let window = Self.shownFolder(of: controller).flatMap { shown[$0] }
        return PlaceMark.of(place, shownRepository: window?.repository, shown: window?.checkout)
    }

    /// list_tabs' fields for a local agent tab: the checkout its agent works in, its branch, and whether
    /// the window shows that ("same"), another checkout ("elsewhere"), or the chat's branch was switched under
    /// it ("switched_under").
    func fields(of tab: TerminalTab, in controller: TerminalWindowController) -> [String: Any] {
        guard let place = place(of: tab) else { return [:] }
        let window = Self.shownFolder(of: controller).flatMap { shown[$0] }
        var fields: [String: Any] = ["checkout": place.checkout.path,
                                     "sync": PlaceMark.sync(place, shownRepository: window?.repository, shown: window?.checkout)]
        switch place.checkout.head {
        case let .branch(name): fields["branch"] = name
        case let .detached(commit): fields["detached_at"] = String(commit.prefix(7))
        }
        if let switched = place.switched {
            fields["chat_branch"] = switched.from.name
            switch switched.by {
            case .you: fields["switched_by"] = "you"
            case .tab: fields["switched_by"] = "shell_tab"
            case .agent: fields["switched_by"] = "agent_tab"
            case .unknown: fields["switched_by"] = "unknown"
            }
            if let key = switched.by.tabKey { fields["switched_by_tab"] = key.lowercased() }
        }
        if let offer = offers.state(of: tab.id.uuidString, in: place.checkout.path) { fields["worktree_offer"] = offer.rawValue }
        return fields
    }

    // MARK: the offer to open a worktree as a project

    /// What the strip above each agent tab has offered (WorktreeLifecycle.Offers), kept in UserDefaults; a self-test's
    /// stays in memory.
    private(set) var offers = WorktreeLifecycle.Offers(stored: SelfTest.isRequested ? nil
        : UserDefaults.standard.object(forKey: WorktreeLifecycle.Offers.defaultsKey))

    /// The linked worktree `tab`'s agent works in, when it is not the checkout `controller`'s window shows nor the
    /// repository's main one, and git still lists it on disk.
    private func otherWorktree(of tab: TerminalTab, in controller: TerminalWindowController) -> (checkout: Checkout, shown: String?)? {
        guard let place = place(of: tab), !place.checkout.isMain else { return nil }
        let shown = Self.shownFolder(of: controller).flatMap { self.shown[$0] }?.checkout.path
        guard place.checkout.path != shown, FileManager.default.fileExists(atPath: place.checkout.path),
              !AgentScratch.isScratchWorktree(place.checkout.path, shown: shown ?? Self.shownFolder(of: controller),
                                              shownByAgent: controller.openedByAgent) else { return nil }
        return (place.checkout, shown)
    }

    /// The worktree whose strip shows above `tab` now, in front in `controller`'s window: offered once the person
    /// hasn't typed in that tab for HintRules' quiet interval.
    func worktreeStrip(for tab: TerminalTab, in controller: TerminalWindowController) -> Checkout? {
        guard let found = otherWorktree(of: tab, in: controller) else { return nil }
        let key = tab.id.uuidString
        return changingOffers { offers in
            offers.strip(for: key, placement: placements[key], isMain: false, shown: found.shown ?? Self.shownFolder(of: controller),
                         shownByAgent: controller.openedByAgent, sinceUserKey: TerminalTab.now - tab.lastUserInputAt) == found.checkout.path ? found.checkout : nil
        }
    }

    /// The worktree `tab`'s menu and its place mark may open as a project: offered, or held by Not Now.
    func offerableWorktree(of tab: TerminalTab, in controller: TerminalWindowController) -> Checkout? {
        guard let checkout = otherWorktree(of: tab, in: controller)?.checkout,
              offers.offerable(tab.id.uuidString, checkout.path) else { return nil }
        return checkout
    }

    /// Whether Not Now holds the strip for the worktree `tab`'s agent works in: its place mark brings it back.
    func offerHeld(_ tab: TerminalTab, in controller: TerminalWindowController) -> Bool {
        guard let checkout = otherWorktree(of: tab, in: controller)?.checkout else { return false }
        return offers.state(of: tab.id.uuidString, in: checkout.path) == .dismissed
    }

    /// Not Now on `tab`'s strip for `worktree`.
    func dismissOffer(_ tab: TerminalTab, worktree: String) {
        changingOffers { $0.dismiss(tab.id.uuidString, worktree) }
    }

    /// The place mark's click: the strip Not Now held shows again. False when none was held.
    @discardableResult
    func reoffer(_ tab: TerminalTab, worktree: String) -> Bool {
        changingOffers { $0.reoffer(tab.id.uuidString, worktree) }
    }

    /// `tab` was opened in `worktree`'s own window.
    func offerOpened(_ tab: TerminalTab, worktree: String) {
        changingOffers { $0.opened(tab.id.uuidString, worktree) }
    }

    /// Agents seen in a worktree before this version first ran keep it as the baseline, in tabs not in front too.
    private func noteOfferBaselines() {
        changingOffers { offers in
            for (key, placement) in placements where placement.baseline {
                offers.note(key, placement: placement, isMain: places[key]?.checkout.isMain ?? true)
            }
        }
    }

    /// Changes the offers and keeps them when they changed, forgetting tabs that closed.
    @discardableResult
    private func changingOffers<T>(_ change: (inout WorktreeLifecycle.Offers) -> T) -> T {
        var changed = offers
        let result = change(&changed)
        guard changed != offers else { return result }
        if !SelfTest.isRequested, let app = AppDelegate.shared {
            changed.keep(only: Set(app.controllers.flatMap(\.tabs).map(\.id.uuidString)))
            UserDefaults.standard.set(changed.stored, forKey: WorktreeLifecycle.Offers.defaultsKey)
        }
        offers = changed
        return result
    }

    /// Keep Going: the branch now checked out becomes the chat's own.
    func keepGoing(_ tab: TerminalTab) {
        let key = tab.id.uuidString
        queue.async { [self] in
            lifecycle.keepGoing(key)
            let places = lifecycle.places
            DispatchQueue.main.async { self.places = places }
        }
    }

    /// Next Term is about to run git `steps` in the checkout at `root`, or just did: if they can move HEAD,
    /// a switch there now is the developer's.
    func noteOwnGit(_ steps: [[String]], in root: String) {
        guard !root.isEmpty, steps.contains(where: AgentLocation.movesHead(arguments:)) else { return }
        let path = canonicalPath(root)
        ownSwitches[path] = Date()
        ownTargets[path] = steps.compactMap(AgentLocation.switchTarget(arguments:)).last
    }

    private func place(of tab: TerminalTab) -> AgentPlace? {
        guard tab.remote == nil, tab.status.running, tab.status.kind == .agent else { return nil }
        return places[tab.id.uuidString]
    }

    /// The folder a window shows: its project, or the folder its sidebar follows.
    static func shownFolder(of controller: TerminalWindowController) -> String? {
        controller.project ?? controller.sidebar.root?.path
    }

    // MARK: the looks

    /// The next look in `seconds`, in place of any due.
    private func schedule(_ seconds: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            self?.timer = nil
            self?.tick()
        }
        timer.tolerance = seconds / 5 // its wakeups may join the system's others
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        timerInterval = seconds
    }

    /// Every beat of the windows' clock (WindowTicker): an agent started with no look due, or one waiting at its
    /// prompt started working or printing, brings the next look forward. Only reads the tabs' states.
    func wake() {
        guard let app = AppDelegate.shared else { return }
        let agents: [UUID: AgentPlacesPace.Agent] = Self.paceAgents(app.controllers)
        let running: Set<UUID> = Set(agents.keys)
        let ended: Bool = AgentPlacesPace.agentEnded(before: runningAgents, now: running)
        runningAgents = running
        // An agent gone: the look that drops its place, and tells WorktreeLifecycle, comes now, not at the quiet pace.
        if ended { schedule(0.05) }
        guard let wanted = AgentPlacesPace.interval(Array(agents.values), sinceChange: Date().timeIntervalSince(lastChange)) else {
            commandsSeen = [:] // no agent to credit a switch to: what shells ran meanwhile is never counted later
            return
        }
        noteShellCommands(app.controllers, at: Date()) // each beat, as quick shell commands come and go between looks
        if timer == nil, !reading { return schedule(0.05) }
        if wanted < timerInterval, let due = timer?.fireDate, due.timeIntervalSinceNow > wanted { schedule(wanted) }
    }

    /// The agents that count for the pace: the local ones running.
    private static func paceAgents(_ controllers: [TerminalWindowController]) -> [UUID: AgentPlacesPace.Agent] {
        let now: TimeInterval = TerminalTab.now
        var agents: [UUID: AgentPlacesPace.Agent] = [:]
        for tab in controllers.flatMap(\.tabs) {
            let status = tab.status
            guard tab.remote == nil, status.running, status.kind == .agent, let since = status.runningSince else { continue }
            agents[tab.id] = AgentPlacesPace.Agent(working: status.state == .working, sinceStart: now - since, sinceOutput: status.sinceOutput(at: now))
        }
        return agents
    }

    // MARK: each look

    /// One agent tab, as read on the main thread.
    private struct Probe {
        let key: String
        let title: String
        let agent: AgentKind?
        let pid: Int32
        let startedAt: Date
        let working: Bool
        let shellFolder: String
        /// OpenCode's session as its line resumed it or its title names it.
        var named: String? = nil
    }

    private func tick() {
        guard let app = AppDelegate.shared else { return }
        let now = Date()
        judgeKeptTabs()
        noteShellCommands(app.controllers, at: now)
        var probes: [Probe] = []
        var windows = Set<String>()
        for controller in app.controllers {
            if let folder = Self.shownFolder(of: controller) { windows.insert(folder) }
            for tab in controller.tabs {
                let status = tab.status
                guard tab.remote == nil, status.running, status.kind == .agent, let since = status.runningSince else { continue }
                let pid = tcgetpgrp(tab.view.process.childfd)
                guard pid > 0 else { continue }
                let agent = AgentKind(program: status.program) ?? AgentKind(program: CommandClassifier.programName(status.expandedCommand))
                probes.append(Probe(key: tab.id.uuidString, title: tab.title, agent: agent, pid: pid,
                                    startedAt: SessionStore.startDate(of: tab, since: since), working: status.state == .working,
                                    shellFolder: tab.directory,
                                    named: agent == .opencode ? tab.shownSessionID ?? tab.localAgent?.resumedID(in: status.command) : nil))
            }
        }
        // The next look, by how likely an agent is to be moving; none with no agent (the windows' beat wakes it).
        if let next = AgentPlacesPace.interval(Array(Self.paceAgents(app.controllers).values), sinceChange: now.timeIntervalSince(lastChange)) {
            schedule(next)
        }
        guard !probes.isEmpty else {
            AgentSessionClaims.shared.keep(only: [])
            if !places.isEmpty || !folders.isEmpty {
                places = [:]
                folders = [:]
                // The record outlives the agents: it is told none runs, never started over.
                queue.async { [self] in
                    lifecycle.update(PlaceSighting(), at: now) { _, _, _ in .none }
                    let history = lifecycle.history, ended = lifecycle.ended
                    DispatchQueue.main.async {
                        self.placements = [:]
                        self.publish(history: history, ended: ended, live: [])
                    }
                }
            }
            return
        }
        guard !reading, let git = GitWriter.git else { return }
        reading = true
        #if DEBUG
        PowerCounts.placeLooks += 1
        #endif
        ownSwitches = ownSwitches.filter { now.timeIntervalSince($0.value) < 60 }
        ownTargets = ownTargets.filter { ownSwitches[$0.key] != nil }
        shellCommands.removeAll { now.timeIntervalSince($0.at) > 60 }
        var sighting = PlaceSighting()
        sighting.ownSwitches = ownSwitches
        sighting.ownTargets = ownTargets
        sighting.shellCommands = shellCommands
        let home = SessionStore.home
        let live = Set(probes.map(\.key))
        queue.async { [self] in
            let read = self.read(probes, windows: windows, sighting: sighting, git: git, home: home, at: now)
            DispatchQueue.main.async { [self] in
                reading = false
                if read.places != places || read.folders.mapValues(\.folder) != folders.mapValues(\.folder) {
                    lastChange = Date()
                    wake() // a move seen: the next look comes at the busy pace
                }
                places = read.places
                folders = read.folders
                shown = read.shown
                placements = read.placements
                noteOfferBaselines()
                publish(history: read.history, ended: read.ended, live: live)
            }
        }
    }

    private func publish(history: [String: [String]], ended: Set<String>, live: Set<String>) {
        self.history = history
        if saved.record(history, ended: ended, live: live) { keepSaved() }
        if !ended.isEmpty { agentsEnded?(ended) }
    }

    private func keepSaved() {
        guard ownsSaved else { return }
        UserDefaults.standard.set(saved.stored, forKey: WorktreeLifecycle.Saved.defaultsKey)
    }

    /// Once at launch, after the restore has shown its windows, and at every look after it: the agents that ran at the
    /// last quit and whose tabs didn't come back ended then, and so did one whose tab came back with its agent not
    /// resumed and has closed since; their worktrees get the notice any agent ending gives (WorktreeEndOffer). A tab
    /// that came back keeps its id, and its agent's worktrees wait for that agent to end. The tabs of windows from before
    /// an update that didn't reopen wait until those are reopened or forgotten. Nothing is asked on Quit.
    func offerAfterQuit() {
        guard ownsSaved else { return }
        judgesKeptTabs = true
        judgeKeptTabs()
    }

    private func judgeKeptTabs() {
        guard judgesKeptTabs, ownsSaved, let app = AppDelegate.shared else { return }
        let tabs = Set(app.controllers.flatMap(\.tabs).map(\.id.uuidString))
        let held = MainActor.assumeIsolated { Set(BeforeUpdateControl.missing.flatMap { $0.groups.flatMap(\.panes) }.map(\.id.uuidString)) }
        let gone = saved.gone(tabs: tabs, held: held, busy: Set(places.values.map(\.checkout.path)))
        guard !gone.ended.isEmpty else { return }
        keepSaved()
        MainActor.assumeIsolated { WorktreeEndOffer.agentsEnded(gone.ended, history: gone.history) }
    }

    /// WorktreeEndOffer settled the offer for `worktree`: answered, or found not to be made. The ended tabs' record of
    /// it goes; until then a quit keeps it, and the next launch offers it again.
    func offerSettled(_ worktree: String) {
        if saved.settle(worktree) || saved.settle(canonicalPath(worktree)) { keepSaved() }
    }

    /// Shell tabs that started a git command that can move HEAD since the last look: a switch in that
    /// checkout is theirs.
    private func noteShellCommands(_ controllers: [TerminalWindowController], at now: Date) {
        var seen: [String: Int] = [:]
        for tab in controllers.flatMap(\.tabs) where tab.remote == nil && tab.status.kind != .agent {
            let key = tab.id.uuidString
            let count = tab.status.commandsStarted
            seen[key] = count
            guard let before = commandsSeen[key], count > before else { continue }
            if AgentLocation.movesHead(tab.status.command) || AgentLocation.movesHead(tab.status.expandedCommand) {
                shellCommands.append(PlaceSighting.ShellCommand(key: key, title: tab.title, folder: canonicalPath(tab.liveDirectory), at: now))
            }
        }
        commandsSeen = seen
    }

    // MARK: off the main thread

    private struct Read {
        var places: [String: AgentPlace] = [:]
        var folders: [String: (pid: Int32, folder: String, at: Date)] = [:]
        var shown: [String: (repository: String, checkout: Checkout)] = [:]
        var history: [String: [String]] = [:]
        var ended: Set<String> = []
        var placements: [String: WorktreeLifecycle.Placement] = [:]
    }

    private func read(_ probes: [Probe], windows: Set<String>, sighting start: PlaceSighting, git: String, home: String, at now: Date) -> Read {
        var sighting = start
        var result = Read()
        // The windows' repositories first: an agent that starts in one of their checkouts (or in a submodule
        // there) is matched against it.
        var windowRepositories: [String: String] = [:]
        for folder in windows {
            guard let found = repository(of: canonicalPath(folder), git: git, at: now) else { continue }
            windowRepositories[folder] = found.commonDir
            if sighting.repositories[found.commonDir] == nil {
                sighting.repositories[found.commonDir] = checkouts(of: found.commonDir, git: git, at: now)
            }
        }
        var sighted: [(probe: Probe, folder: String)] = []
        for probe in probes {
            let (folder, writes) = agentFolder(probe, home: home)
            sighted.append((probe, folder))
            guard let repository = startRepository(probe, folder: folder, known: sighting.repositories, git: git, at: now) else { continue }
            if sighting.repositories[repository] == nil {
                sighting.repositories[repository] = checkouts(of: repository, git: git, at: now)
            }
            sighting.agents.append(PlaceSighting.Agent(key: probe.key, title: probe.title, repository: repository, folder: folder,
                                                       working: probe.working, startedAt: probe.startedAt, writes: writes))
        }
        // Every read of this look is done (git's can take a while under load, between one agent's folder and the
        // next): what it saw is stamped now, after it was read, so no move or switch holds from before it happened.
        let seen = Date()
        for (probe, folder) in sighted { result.folders[probe.key] = (probe.pid, folder, seen) }
        let keys = Set(probes.map(\.key))
        processFolders = processFolders.filter { keys.contains($0.key) }
        startRepositories = startRepositories.filter { keys.contains($0.key) }
        sessionLooks = sessionLooks.filter { keys.contains($0.key) }
        AgentSessionClaims.shared.keep(only: keys)
        lifecycle.update(sighting, at: seen) { checkout, from, commit in
            AgentLocation.change(in: checkout, from: from, commit: commit, git: git)
        }
        result.places = lifecycle.places
        result.history = lifecycle.history
        result.placements = lifecycle.placements
        result.ended = lifecycle.ended
        for (folder, repository) in windowRepositories {
            if let checkout = AgentLocation.checkout(containing: canonicalPath(folder), in: sighting.repositories[repository] ?? []) {
                result.shown[folder] = (repository, checkout)
            }
        }
        return result
    }

    /// Where an agent works now: its process's folder, or its session record's when that is newer; and what the
    /// record says it wrote since the last look, its paths made canonical as the checkouts' are.
    private func agentFolder(_ probe: Probe, home: String) -> (folder: String, writes: [DatedWrite]) {
        let process = ProcessInspector.currentDirectory(of: probe.pid)
        var since = probe.startedAt
        if let last = processFolders[probe.key], last.pid == probe.pid {
            since = last.folder == process ? last.since : Date()
        }
        processFolders[probe.key] = (probe.pid, process, since)
        let record = recorded(probe, home: home)
        let folder = AgentLocation.folder(process: process, processSince: since, record: record?.folder, startedAt: probe.startedAt)
        let writes = (record?.writes ?? []).map { DatedWrite(signal: WriteSignal(path: canonicalPath($0.signal.path), kind: $0.signal.kind), at: $0.at) }
        return (canonicalPath(folder ?? probe.shellFolder), writes)
    }

    /// The agent's session record, for agents that record moves their process doesn't make (Claude Code's shell
    /// `cd`, Codex's `/cd`, Copilot CLI's workspace) and what they write (Claude Code, Codex, Command Code). Only
    /// what was written to the record since the last look is read; the folder named before holds until a newer
    /// line names another.
    private func recorded(_ probe: Probe, home: String) -> RecordRead? {
        switch probe.agent {
        case .claude?:
            guard let session = records.claudeSession(pid: probe.pid, home: home) else { return nil }
            if let known = transcripts[session.id], isRegularFile(known) { return records.follow(known, kind: .claude) }
            // Where it should be, each time; a look through every project folder at most every 10 s (a new
            // session has no transcript until its first message).
            let scanning = missingTranscripts[session.id].map { Date().timeIntervalSince($0) >= 10 } ?? true
            guard let found = AgentLocation.claudeTranscript(id: session.id, started: session.started, home: home, scanning: scanning) else {
                if missingTranscripts.count > 200 { missingTranscripts.removeAll() }
                if scanning { missingTranscripts[session.id] = Date() }
                return nil
            }
            if transcripts.count > 200 { transcripts.removeAll() }
            transcripts[session.id] = found
            return records.follow(found, kind: .claude)
        case .codex?:
            // The rollout its process holds open (node's child, when Codex runs through npm).
            for pid in ProcessInspector.family(of: probe.pid).prefix(12) {
                if let rollout = ProcessInspector.openFiles(of: pid).first(where: { AgentLocation.isCodexRollout($0, home: home) }) {
                    return records.follow(rollout, kind: .codex)
                }
            }
            return nil
        case .copilot?:
            return records.copilotFolder(pid: probe.pid, home: home).map { RecordRead(folder: $0) }
        case .commandCode?:
            // The newest session file started in its folder since it started that no other tab claimed (a second agent
            // in the same folder), kept once found, looked for again every 10 s until then.
            let session = settleSession(probe) { taken in
                LiveChat.commandCodeFile(folder: probe.shellFolder, since: probe.startedAt, taken: taken.files, home: home)
                    .map(AgentSessionClaims.Session.file)
            } holds: { session in
                if case .file(let path) = session { return isRegularFile(path) }
                return false
            }
            guard case .file(let path)? = session else { return nil }
            // Its folder is where it started, which its process says too: only its writes are wanted.
            return RecordRead(folder: nil, writes: records.follow(path, kind: .commandCode).writes)
        case .opencode?:
            // Only claimed, so a second OpenCode in the same folder never takes this one's session for its own, its
            // chat shown or not: the session its title names or its line resumed, else the folder's newest since it
            // started that no other tab claimed.
            let folder = ProcessInspector.currentDirectory(of: probe.pid) ?? probe.shellFolder
            settleSession(probe) { taken in
                LiveChat.Opencode.locate(folder: folder, since: probe.startedAt.addingTimeInterval(-5), named: probe.named,
                                         taken: taken.opencode, home: home).map(AgentSessionClaims.Session.opencode)
            } holds: { session in
                guard let named = probe.named, case .opencode(let source) = session else { return true }
                return source.session == named
            }
            return nil
        default:
            return nil
        }
    }

    /// The session a Command Code or OpenCode tab's agent writes (AgentSessionClaims): the one it claimed, or the chat's
    /// feed claimed for it, while `holds` says it still is; else `find`'s, looked for every 10 s until found.
    @discardableResult
    private func settleSession(_ probe: Probe, find: @escaping (AgentSessionClaims.Taken) -> AgentSessionClaims.Session?,
                               holds: (AgentSessionClaims.Session) -> Bool) -> AgentSessionClaims.Session? {
        var look = sessionLooks[probe.key]
        if look?.startedAt != probe.startedAt { look = nil }
        let due = Date().timeIntervalSince(look?.looked ?? .distantPast) >= 10
        let found = AgentSessionClaims.shared.settle(probe.key, pid: probe.pid, holds: holds, find: due ? find : nil)
        if found == nil, due { sessionLooks[probe.key] = (probe.startedAt, Date()) }
        if found != nil { sessionLooks[probe.key] = nil }
        return found
    }

    /// The repository an agent run is matched against: the one holding the folder it started in, kept for
    /// the run (a folder in another repository later is no move). A window's repository wins when the
    /// folder is in one of its checkouts.
    private func startRepository(_ probe: Probe, folder: String, known: [String: [Checkout]], git: String, at now: Date) -> String? {
        if let start = startRepositories[probe.key], start.startedAt == probe.startedAt { return start.repository }
        // The repository whose checkout holding the folder is the deepest (a clone kept inside another's folder).
        let holding = known.compactMap { repository, checkouts in
            AgentLocation.checkout(containing: folder, in: checkouts).map { (repository: repository, depth: $0.path.count) }
        }
        let found = holding.max { $0.depth < $1.depth }?.repository ?? repository(of: folder, git: git, at: now)?.commonDir
        startRepositories[probe.key] = (probe.startedAt, found)
        return found
    }

    /// The repository holding `folder`, kept (a folder outside one is asked about again after 30 s).
    private func repository(of folder: String, git: String, at now: Date) -> (commonDir: String, root: String)? {
        if let cached = repositoryCache[folder], cached.found != nil || now.timeIntervalSince(cached.at) < 30 { return cached.found }
        let found = AgentLocation.repository(of: folder, git: git)
        if repositoryCache.count > 200 { repositoryCache.removeAll() }
        repositoryCache[folder] = (found, now)
        if let found, roots[found.commonDir] == nil { roots[found.commonDir] = found.root }
        return found
    }

    /// A repository's checkouts: `git worktree list` again only when a HEAD, its reflog (a branch's own commits) or a
    /// git folder changed, or once AgentPlacesPace.refresh has passed.
    private func checkouts(of repository: String, git: String, at now: Date) -> [Checkout] {
        let signature = AgentLocation.signature(commonDir: repository)
        let cached = checkoutCache[repository]
        if let cached, !AgentPlacesPace.rereads(signature: signature, cached: cached.signature, sinceRead: now.timeIntervalSince(cached.read)) {
            return cached.checkouts
        }
        let root = cached?.checkouts.first(where: \.isMain)?.path ?? roots[repository] ?? repository
        guard let fresh = AgentLocation.checkouts(in: root, git: git) else { return cached?.checkouts ?? [] }
        #if DEBUG
        PowerCounts.worktreeLists += 1 // off the main thread, one look at a time: a count, not a race worth a lock
        #endif
        checkoutCache[repository] = (signature, fresh, now)
        return fresh
    }
}
