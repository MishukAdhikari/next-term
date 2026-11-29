import AppKit
import Darwin
import NextTermCore

/// The chat of one agent session tab (plan 047 U3): the journal `nxtrm agent` writes as its session changes, named in its
/// report (AgentSessionSocket), replayed into a session of the app's own. The file is watched for what is appended (a
/// file event, the session's report of a new journal, and a slow look for one) and read off the main thread from where
/// the last read ended. Every text is masked as it is read. Nothing is read until a chat view asks. A thought is timed
/// as it streams in, from the read that first showed it to the last that made it longer ("Thought for 12 s").
@MainActor
final class AgentChatFeed {
    let tabID: UUID
    /// The journal read now, nil while the tab's session has reported none.
    private(set) var path: String?
    /// The session as the journal has built it so far.
    private(set) var session = ACPSession()
    /// Called on the main thread after the session changed; `reset` when it started again (a new journal).
    var onChange: ((_ reset: Bool) -> Void)?
    /// Each thought's length in seconds as it streamed in, by item index (ChatTranscript.blocks' `thoughtTimes`).
    private(set) var thoughtTimes: [Int: TimeInterval] = [:]
    /// When each thought still streaming was first read.
    private var thoughtStarts: [Int: TimeInterval] = [:]

    private var reader = ACPSessionJournal.Reader()
    private var offset = 0
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var reading = false
    private var again = false
    private static let queue = DispatchQueue(label: "nt.agent-chat", qos: .userInitiated)

    init(tabID: UUID) {
        self.tabID = tabID
    }

    /// Starts following the tab's journal.
    func start() {
        guard timer == nil else { return }
        schedule(every: Self.fallback)
        look()
    }

    /// How often the tab's report is looked at: the file event drives the reads, and a journal, the first or a new
    /// one, is followed as soon as the session reports it (AgentChatWatch.journalReported); this is only the fallback.
    private static let fallback: TimeInterval = 5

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

    func stop() {
        timer?.invalidate()
        timer = nil
        source?.cancel()
        source = nil
    }

    /// Follows the journal the tab's session reports now (a new one when the session started again), then reads.
    fileprivate func look() {
        let reported = AgentSessionSocket.reports[tabID]?.journal
        if reported != path {
            path = reported
            reader = ACPSessionJournal.Reader()
            offset = 0
            session = ACPSession()
            thoughtTimes = [:]
            thoughtStarts = [:]
            source?.cancel()
            source = nil
            if let reported { watch(reported) }
            onChange?(true)
        }
        read()
    }

    private func watch(_ path: String) {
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

    /// Reads what was appended since the last read, off the main thread, and replays it.
    private func read() {
        guard let path else { return }
        if reading {
            again = true
            return
        }
        reading = true
        let from = offset
        var reader = self.reader
        var session = self.session
        Self.queue.async { [weak self] in
            var data = Data()
            if let handle = FileHandle(forReadingAtPath: path) {
                try? handle.seek(toOffset: UInt64(from))
                data = (try? handle.readToEnd()) ?? Data()
                try? handle.close()
            }
            let ops = reader.feed(data)
            for op in ops {
                ACPSessionJournal.apply(ACPSessionJournal.masked(op) { MCPRedaction.redactSparingPaths($0) }, to: &session)
            }
            let read = data.count
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.take(session: session, reader: reader, read: read, changed: !ops.isEmpty, path: path)
                }
            }
        }
    }

    private func take(session: ACPSession, reader: ACPSessionJournal.Reader, read: Int, changed: Bool, path: String) {
        reading = false
        guard path == self.path else { return }
        self.reader = reader
        let before = self.session.items
        self.session = session
        offset += read
        if changed { time(before: before, after: session.items, now: ProcessInfo.processInfo.systemUptime) }
        if changed { onChange?(false) }
        if again {
            again = false
            self.read()
        }
    }
}

extension AgentChatFeed {
    /// Times the thoughts a read changed: one new is started, one that grew is as long as from its start to now. Only
    /// the items from the last one before the read on can have changed.
    fileprivate func time(before: [ACPSession.Item], after: [ACPSession.Item], now: TimeInterval) {
        for index in max(0, before.count - 1)..<after.count {
            guard case .thought(let text) = after[index] else { continue }
            if index < before.count, case .thought(let was) = before[index] {
                guard was != text, let start = thoughtStarts[index] else { continue }
                thoughtTimes[index] = now - start
            } else {
                thoughtStarts[index] = now
            }
        }
        thoughtStarts = thoughtStarts.filter { $0.key >= after.count - 1 }
    }
}

/// The feeds of the agent session tabs whose chat view is open, and the journals the app removes.
@MainActor
enum AgentChatWatch {
    fileprivate static var feeds: [UUID: AgentChatFeed] = [:]

    /// Whether `tab` can show a native chat: an agent session tab whose session reported its journal.
    static func offers(_ tab: TerminalTab) -> Bool {
        tab.status.running && tab.status.program == CommandClassifier.agentSessionProgram
            && AgentSessionSocket.reports[tab.id]?.journal != nil
    }

    /// The tab's feed, if its chat view started one; never starts one.
    static func existingFeed(_ tabID: UUID) -> AgentChatFeed? { feeds[tabID] }

    /// The feed of `tab`, started on first use.
    static func feed(for tab: TerminalTab) -> AgentChatFeed {
        if let feed = feeds[tab.id] { return feed }
        let feed = AgentChatFeed(tabID: tab.id)
        feeds[tab.id] = feed
        feed.start()
        return feed
    }

    /// The tab closed: its feed stops and its session's journal is removed.
    static func closed(_ tabID: UUID) {
        feeds.removeValue(forKey: tabID)?.stop()
        forgetStart(tabID)
        TokenBudgets.forget(tabID)
        if let journal = AgentSessionSocket.reports[tabID]?.journal { try? FileManager.default.removeItem(atPath: journal) }
    }

    /// At launch: journals left by sessions of an earlier run (nothing replays them) are removed.
    nonisolated static func removeLeftovers(socket: String) {
        let folder = ACPSessionJournal.folder(socket: socket)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".jsonl") {
            try? FileManager.default.removeItem(atPath: (folder as NSString).appendingPathComponent(name))
        }
    }
}

extension AgentChatWatch {
    /// The tab's session reported a journal other than the one it reported before: its feed, if one runs, follows it
    /// now rather than at its next look.
    static func journalReported(_ tabID: UUID) {
        feeds[tabID]?.look()
    }

    /// The tab's chat view closed: its feed stops; the journal stays for the next time it opens.
    static func release(_ tabID: UUID) {
        feeds.removeValue(forKey: tabID)?.stop()
    }
}

extension LiveChatView {
    /// Whether `tab` can show a chat: an agent's own screen with its session file (plan 041), or an agent session that
    /// reports its journal (plan 047).
    static func offers(_ tab: TerminalTab) -> Bool {
        AgentChatWatch.offers(tab) || LiveChatWatch.offers(tab)
    }

    /// What `tab`'s chat reads, started when first asked for; nil for a tab that offers none.
    static func source(for tab: TerminalTab) -> Source? {
        if AgentChatWatch.offers(tab) { return .session(AgentChatWatch.feed(for: tab)) }
        return LiveChatWatch.feed(for: tab).map(Source.live)
    }

    /// The tab's chat view closed: whichever feed it read stops.
    static func release(_ tab: TerminalTab) {
        // A session's feed stays while its tab does (AgentChatWatch.closed ends it): the chat comes back at once, whole,
        // with no read from the journal's start.
        LiveChatWatch.release(tab)
    }
}

/// How an agent tab first shows (plan 047 D5): its agent's "Opens as" in Settings › Agents (ChatFirst), unless the tab
/// was started with a view of its own (the New Agent Session sheet's "Show as chat", new_tab's `view`). New sessions
/// only: a tab brought back at launch keeps its terminal. The tab shows its chat once it can (Panes.updateChatStrip),
/// without taking the keyboard, and only that once: the user's own switch to the terminal stays.
extension AgentChatWatch {
    /// The view a tab was started with, by tab id; a tab not in it follows the setting.
    private static var startViews: [UUID: Bool] = [:]
    /// Tabs whose first view was given already.
    private static var decided: Set<UUID> = []

    /// new_tab's `view`, checked before any tab opens: nil when it is fine or not given.
    static func viewRefusal(_ arguments: [String: Any]) -> String? {
        guard let view = arguments["view"] else { return nil }
        guard let text = view as? String, text == "chat" || text == "terminal" else { return "view must be \"chat\" or \"terminal\"." }
        if arguments["agent_session"] == nil { return "view goes with agent_session: it says how that session first shows." }
        return nil
    }

    /// `tab` was started with this view.
    static func started(_ tab: TerminalTab, asChat: Bool) {
        startViews[tab.id] = asChat
    }

    /// Whether `tab`, offering a chat for the first time, shows it: its own start view, else the setting. Asked once a
    /// tab: nil after that.
    static func firstView(_ tab: TerminalTab) -> Bool? {
        guard !decided.contains(tab.id) else { return nil }
        decided.insert(tab.id)
        if let given = startViews.removeValue(forKey: tab.id) { return given }
        return tab.restoredRecord == nil && LiveChatView.opensAsChat(tab)
    }

    static func forgetStart(_ tabID: UUID) {
        startViews.removeValue(forKey: tabID)
        decided.remove(tabID)
    }
}
