import AppKit
import Darwin
import NextTermCore

/// The live chat of one agent tab (plan 041 U2): the session file its agent writes, found as the context gauge finds it
/// (AgentUsageWatch.transcriptPath) or, for Command Code, in its projects folder (LiveChat.commandCodeFile); watched
/// for what is appended (a file event, and a look every second until it is found, then every five for a file that
/// moved, and at once after the chat's composer sends, as /clear or a resume moves it), read off the main thread from where the last read ended, and handed on as items. A new session in the tab
/// (/clear, a resume) is a new file: the items start again. Nothing is read until a chat view asks for the feed; then
/// the feed lives as long as its tab (plan 050 R24), so a chat shown again after the terminal reads nothing again. The file's one tail (AgentFileTail) also folds the usage line and, once the
/// budget has caught up to it, the budget's total, so each line the agent appends is decoded once (plan 050 R29). A
/// Claude Code session's subagents write files of their own beside it (`<session>/subagents/agent-*.jsonl`): they are
/// looked for on each look and read the same way, and their items are their Task's (plan 050 R13). OpenCode keeps its
/// session in its store, not a file (plan 050 U24, KTD14): the session is found as the session list finds it (the one
/// the agent's line resumed or its title names, else the folder's newest written since the agent started), and the
/// store is read again every second while the chat shows and every five while it does not (LiveChat.Opencode).
@MainActor
final class LiveChatFeed {
    let tabID: UUID
    let agent: LiveChat.Agent
    /// The file read now, nil while none is found.
    private(set) var path: String?
    /// Every item read from it, in order.
    private(set) var items: [LiveChat.Item] = []
    /// Called on the main thread when items were read, or with `reset` when the items started again (a new file).
    var onChange: ((_ reset: Bool) -> Void)?
    /// Where `items` start in the file once Load earlier read the part before the tail's (plan 050 R10); nil while they
    /// start where the tail does.
    private var earlierStart: Int?
    /// Load earlier is reading.
    private(set) var loadingEarlier = false
    /// How many times Load earlier put items before the others: the view keeps its reading place when this changes.
    private(set) var earlierLoads = 0
    /// Counts the times the items started again, so a Load earlier that read the file before that is dropped.
    private var generation = 0

    private weak var tab: TerminalTab?
    /// The file's tail: the chat's items, the usage line and, while a budget is set, its total.
    private(set) var tail: AgentFileTail?
    /// A budget's total caught up from the file's first byte, to go onto `tail` on the next read (TokenBudgets).
    private var budgetCatchUp: AgentFileTail?
    /// Each subagent file's tail, by its path, while the session file is the same.
    private var subagentTails: [String: AgentFileTail] = [:]
    private var readingSubagents = false
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var reading = false
    private var again = false
    /// OpenCode's session as read so far, and the clock that reads it again.
    private var opencode: LiveChat.Opencode?
    private var pollTimer: Timer?
    private var polling = false
    /// Whether a chat view shows the feed: OpenCode's store is read more often then.
    var isShown = true {
        didSet { if isShown != oldValue, opencode != nil { schedulePoll() } }
    }
    private static let queue = DispatchQueue(label: "nt.live-chat", qos: .utility)

    init(tab: TerminalTab, agent: LiveChat.Agent) {
        self.tab = tab
        self.tabID = tab.id
        self.agent = agent
    }

    /// Starts finding and following the file.
    func start() {
        guard timer == nil else { return }
        schedule(every: Self.finding)
        look()
    }

    /// How often the file is looked for until it is found.
    private static let finding: TimeInterval = 1
    /// How often it is looked for once found: the file event drives the reads, the chat's composer asks for a look as
    /// it sends (`lookSoon`), and this notices the agent moving to another session from its own screen (/clear typed in
    /// the terminal, a resume) within a few seconds.
    private static let following: TimeInterval = 5

    /// The look's clock, at `interval`, replacing the one before.
    private func schedule(every interval: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The chat shows again: a look now, and the clock from now, as when the feed started.
    func lookAgain() {
        guard let timer else { return }
        schedule(every: timer.timeInterval)
        look()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        source?.cancel()
        source = nil
    }

    /// A look now, not at the next tick: the composer sent something that may start another session (/clear, a resume).
    /// A moment later, so the agent has written it.
    func lookSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    /// Finds the file (it may have changed), then reads what was appended.
    private func look() {
        guard let tab, tab.localAgent.flatMap(LiveChat.Agent.init) == agent else { return }
        let pid = tcgetpgrp(tab.view.process.childfd)
        guard pid > 0 else { return }
        let agent = self.agent, kind = tab.localAgent, resumed = tab.localAgent?.resumedID(in: tab.status.command)
        let folder = tab.directory, home = LiveChatWatch.home, key = tabID.uuidString
        if agent == .opencode { return lookOpencode(tab, pid: pid, named: tab.shownSessionID ?? resumed, folder: folder, home: home) }
        Self.queue.async { [weak self] in
            // A session written to since the agent started (its process's start, a little before): not an older one.
            let since = (ProcessInspector.startTime(of: pid) ?? .distantPast).addingTimeInterval(-5)
            let found: String?
            if agent == .commandCode {
                // Another agent in the same folder writes a session there too: the files other tabs claimed are theirs,
                // their chat shown or not (AgentSessionClaims).
                let session = LiveChatWatch.claims.find(key, pid: pid) { taken in
                    Self.locate(agent: agent, kind: kind, pid: pid, resumed: resumed, folder: folder, since: since, taken: taken.files,
                                home: home).map(AgentSessionClaims.Session.file)
                }
                if case .file(let path)? = session { found = path } else { found = nil }
            } else {
                found = Self.locate(agent: agent, kind: kind, pid: pid, resumed: resumed, folder: folder, since: since, home: home)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.follow(found) }
            }
        }
    }

    nonisolated static func locate(agent: LiveChat.Agent, kind: AgentKind?, pid: Int32, resumed: String?, folder: String,
                                   since: Date, taken: Set<String> = [], home: String) -> String? {
        switch agent {
        case .claude:
            guard let kind else { return nil }
            return AgentUsageWatch.transcriptPath(kind: .claude, agent: kind, pid: pid, resumed: resumed, home: home).path
        case .codex:
            guard let kind else { return nil }
            return AgentUsageWatch.transcriptPath(kind: .codex, agent: kind, pid: pid, resumed: resumed, home: home).path
        case .commandCode:
            return LiveChat.commandCodeFile(folder: folder, since: since, id: resumed, taken: taken, home: home)
        case .opencode:
            return nil // a store, not a file: lookOpencode
        }
    }

    // MARK: OpenCode

    /// Finds the session OpenCode shows (`named`: the one its title names or its line resumed) off the main thread.
    /// A session another tab claimed (a second OpenCode in the same folder, its chat shown or not) is never this tab's
    /// newest.
    private func lookOpencode(_ tab: TerminalTab, pid: Int32, named: String?, folder: String, home: String) {
        let key = tabID.uuidString
        Self.queue.async { [weak self] in
            let since = (ProcessInspector.startTime(of: pid) ?? .distantPast).addingTimeInterval(-5)
            let session = LiveChatWatch.claims.find(key, pid: pid) { taken in
                LiveChat.Opencode.locate(folder: folder, since: since, named: named, taken: taken.opencode, home: home)
                    .map(AgentSessionClaims.Session.opencode)
            }
            var found: LiveChat.Opencode.Source?
            if case .opencode(let source)? = session { found = source }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.followOpencode(found) }
            }
        }
    }

    private func followOpencode(_ found: LiveChat.Opencode.Source?) {
        guard let timer else { return }
        let interval = found == nil && opencode == nil ? Self.finding : Self.following
        if timer.timeInterval != interval { schedule(every: interval) }
        guard let found else { return }
        if found != opencode?.source {
            path = Self.name(found)
            opencode = LiveChat.Opencode(source: found)
            generation += 1
            let had = !items.isEmpty
            items = []
            if had { onChange?(true) }
            schedulePoll()
        }
        poll()
    }

    /// A name for the session read, which tells one apart from another (what `path` is for a file).
    private static func name(_ source: LiveChat.Opencode.Source) -> String {
        switch source {
        case .database(let path, let session): return path + "#" + session
        case .storage(let folder, let session): return folder + "#" + session
        }
    }

    /// How often OpenCode's store is read: every second while the chat shows, every five while it does not.
    private func schedulePoll() {
        pollTimer?.invalidate()
        let interval: TimeInterval = isShown ? 1 : 5
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    /// Reads what OpenCode wrote since the last read, off the main thread.
    private func poll() {
        guard var reader = opencode, !polling, self.timer != nil else { return }
        polling = true
        let generation = self.generation
        Self.queue.async { [weak self] in
            let changed = reader.poll()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.tookOpencode(reader, changed: !changed.isEmpty, generation: generation) }
            }
        }
    }

    private func tookOpencode(_ reader: LiveChat.Opencode, changed: Bool, generation: Int) {
        polling = false
        guard generation == self.generation, reader.source == opencode?.source else { return }
        opencode = reader
        guard changed else { return }
        items = reader.items
        onChange?(false)
    }

    private func follow(_ found: String?) {
        // Stopped meanwhile: nothing is watched again.
        guard let timer else { return }
        // Found: the look slows down; lost: it looks every second again.
        let interval = found == nil ? Self.finding : Self.following
        if timer.timeInterval != interval { schedule(every: interval) }
        guard let found else { return }
        if found != path {
            path = found
            tail = nil
            budgetCatchUp = nil
            startAgain()
            let had = !items.isEmpty
            items = []
            if had { onChange?(true) }
            watch(found)
        }
        read()
        readSubagents()
    }

    private func watch(_ path: String) {
        source?.cancel()
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    /// Where the items start in the file: 0 when nothing before them is unread, nil until the tail's first line ended.
    var itemsStart: Int? { earlierStart ?? tail?.windowStart }

    /// The marker the chat opens with while it starts after the file's beginning.
    var earlierMarker: ChatMarker? { LiveChat.earlierMarker(start: itemsStart, loading: loadingEarlier) }

    /// Reads the part of the file before the items (LiveChat.startBytes of it, off the main thread) and puts its items
    /// first; a call before the old start now finds its answer after it. Nothing when the items start at the file's
    /// beginning or a read is under way.
    func loadEarlier() {
        guard let path, let tail, !loadingEarlier, let before = itemsStart, before > 0 else { return }
        loadingEarlier = true
        onChange?(false)
        let agent = self.agent, identity = tail.identity, generation = self.generation
        Self.queue.async { [weak self] in
            let earlier = LiveChat.earlier(path: path, before: before, agent: agent, identity: identity)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.takeEarlier(earlier, generation: generation, path: path) }
            }
        }
    }

    private func takeEarlier(_ earlier: LiveChat.Earlier?, generation: Int, path: String) {
        guard generation == self.generation, path == self.path else { return }
        loadingEarlier = false
        if let earlier {
            items = earlier.items + items
            earlierStart = earlier.start
            earlierLoads += 1
        }
        onChange?(false)
    }

    /// The items start again (another file, or this one rewritten): an earlier read under way is dropped.
    private func startAgain() {
        generation += 1
        earlierStart = nil
        loadingEarlier = false
        subagentTails = [:]
    }

    /// Looks for the session's subagent files and reads what each appended, off the main thread: a file new since the
    /// last look is read from its tail, as the session's is.
    private func readSubagents() {
        guard agent == .claude, let path, !readingSubagents else { return }
        readingSubagents = true
        let known = subagentTails, generation = self.generation
        Self.queue.async { [weak self] in
            var tails = known
            var added: [LiveChat.Item] = []
            var restarted: [String] = []
            for subagent in LiveChat.subagents(ofSession: path) {
                var tail = tails[subagent.path] ?? AgentFileTail(format: .claude, start: .last(LiveChat.startBytes),
                                                                 projections: [LiveChat.Projection(format: .claude, subagent: subagent)])
                if tail.read(path: subagent.path).reset { restarted.append("agent-" + subagent.agentID + ":") }
                added += tail.update(LiveChat.Projection.self) { $0.drain() } ?? []
                tails[subagent.path] = tail
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.takeSubagents(added, tails: tails, restarted: restarted, generation: generation, path: path)
                }
            }
        }
    }

    private func takeSubagents(_ added: [LiveChat.Item], tails: [String: AgentFileTail], restarted: [String], generation: Int,
                               path: String) {
        readingSubagents = false
        guard generation == self.generation, path == self.path else { return }
        subagentTails = tails
        // A subagent's file read again from its tail: its items start again.
        if !restarted.isEmpty { items.removeAll { (item: LiveChat.Item) -> Bool in restarted.contains { item.id.hasPrefix($0) } } }
        guard !added.isEmpty || !restarted.isEmpty else { return }
        items += added
        onChange?(false)
    }

    /// The tokens the budget counted so far, once it rides on this feed's tail.
    var spent: Int? { tail?.projection(TokenSpend.self)?.total }

    /// How full the agent's context is, from the same tail; nil for Command Code, whose usage line is not read.
    var usage: AgentUsage? { tail?.projection(AgentUsage.Fold.self)?.usage }

    /// The budget's total, read from the file's first byte to about where this feed is: it goes onto the feed's tail on
    /// the next read, once read up to the same place in the same file.
    func adoptBudget(_ caughtUp: AgentFileTail, path: String) {
        guard path == self.path, tail?.projection(TokenSpend.self) == nil else { return }
        budgetCatchUp = caughtUp
        read()
    }

    /// The budget was cleared: the tail stops counting it.
    func dropBudget() {
        budgetCatchUp = nil
        if !reading { tail?.remove(TokenSpend.self) }
    }

    /// The budget's total as far as it was read, to go on without this feed (its chat view closed).
    var budgetTail: AgentFileTail? { tail?.keeping(only: TokenSpend.self) }

    /// Reads from where the last read ended to the end, off the main thread. A file that got shorter was rewritten,
    /// and another file in its place is another: it is read again from its tail.
    private func read() {
        guard let path else { return }
        if reading {
            again = true
            return
        }
        reading = true
        let agent = self.agent
        let current = tail
        let catchUp = budgetCatchUp
        budgetCatchUp = nil
        #if DEBUG
        if current == nil { opens += 1 }
        #endif
        Self.queue.async { [weak self] in
            var tail = current ?? Self.tail(agent)
            let read = tail.read(path: path)
            var lostBudget = false
            if read.reset, tail.remove(TokenSpend.self) != nil {
                // The total would count only the new tail, not the session: the budget reads it from its start again.
                lostBudget = true
            }
            var adopted = false
            if let catchUp { adopted = tail.adopt(TokenSpend.self, from: catchUp, path: path) }
            let added = tail.update(LiveChat.Projection.self) { $0.drain() } ?? []
            let result = tail
            let budget = lostBudget || (catchUp != nil && !adopted)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.take(added, tail: result, path: path, reset: read.reset, budget: budget)
                }
            }
        }
    }

    #if DEBUG
    /// For the self-test: how many times the file was read from its tail rather than from where the last read ended.
    private(set) var opens = 0
    #endif

    /// A new tail: from `LiveChat.startBytes` before the file's end, with the usage line where it is read.
    nonisolated private static func tail(_ agent: LiveChat.Agent) -> AgentFileTail {
        var projections: [any AgentRecordProjection] = [LiveChat.Projection(format: agent)]
        if agent != .commandCode { projections.append(AgentUsage.Fold(format: agent)) }
        return AgentFileTail(format: agent, start: .last(LiveChat.startBytes), projections: projections)
    }

    private func take(_ added: [LiveChat.Item], tail: AgentFileTail, path: String, reset: Bool, budget: Bool) {
        reading = false
        guard path == self.path else { return }
        let moved = reset || tail.offset != self.tail?.offset
        self.tail = tail
        if TokenBudgets.budgets[tabID] == nil { self.tail?.remove(TokenSpend.self) }
        // The budget counts what the agent appended: on this tail once it caught up, else read by itself (TokenBudgets).
        if let tab, budget || moved && spent == nil { TokenBudgets.refresh(tab) }
        if reset {
            startAgain()
            items = added
            onChange?(true)
        } else if !added.isEmpty {
            items += added
            onChange?(false)
        }
        if again {
            again = false
            read()
        }
    }
}

/// The feeds of the tabs whose chat view has shown, by tab id.
@MainActor
enum LiveChatWatch {
    private static var feeds: [UUID: LiveChatFeed] = [:]
    /// Whose agent folders are read: the self-test's own home instead of the user's.
    static var home = NSHomeDirectory()

    /// Whether `tab` can show a live chat: a local tab running Claude Code, Codex, Command Code or OpenCode.
    static func offers(_ tab: TerminalTab) -> Bool {
        tab.localAgent.flatMap(LiveChat.Agent.init) != nil
    }

    /// The feed of `tab`, started when first asked for; nil for a tab that offers none.
    static func feed(for tab: TerminalTab) -> LiveChatFeed? {
        guard let agent = tab.localAgent.flatMap(LiveChat.Agent.init) else { return nil }
        if let feed = feeds[tab.id], feed.agent == agent {
            // Kept while the terminal showed (plan 050 R24): it looks for a moved file at once.
            feed.isShown = true
            feed.lookAgain()
            return feed
        }
        feeds[tab.id]?.stop()
        let feed = LiveChatFeed(tab: tab, agent: agent)
        feeds[tab.id] = feed
        feed.start()
        return feed
    }

    /// The session each agent tab's agent writes, whether its chat shows or not: the feeds find theirs among those the
    /// other tabs claimed, and AgentPlaces claims the rest.
    nonisolated static var claims: AgentSessionClaims { AgentSessionClaims.shared }

    /// The tab's feed, if a chat view started one; never starts one.
    static func existingFeed(_ tabID: UUID) -> LiveChatFeed? { feeds[tabID] }

    /// The tab's chat view closed. Its feed goes on while the tab still offers the chat, so showing it again reads
    /// nothing again (plan 050 R24); with the agent gone, it stops.
    static func release(_ tab: TerminalTab) {
        guard let feed = feeds[tab.id] else { return }
        guard tab.localAgent.flatMap(LiveChat.Agent.init) != feed.agent else {
            feed.isShown = false
            return
        }
        stop(tab.id)
    }

    /// The tab closed: its feed stops.
    static func closed(_ tabID: UUID) {
        stop(tabID)
        claims.release(tabID.uuidString)
    }

    private static func stop(_ tabID: UUID) {
        guard let feed = feeds.removeValue(forKey: tabID) else { return }
        feed.stop()
        feed.onChange = nil
        // The budget's total goes on from where the feed read it, when the chat shows again.
        if let path = feed.path, let budget = feed.budgetTail { TokenBudgets.keep(tabID, path: path, tail: budget) }
    }
}
