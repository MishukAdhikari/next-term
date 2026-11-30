import AppKit
import NextTermCore

/// Each agent tab's token budget (the owner: "if they ask budget, a very light budget indicator may stay in bottom"):
/// set when the user asks, through an agent (set_token_budget) or the chat's usage line, kept while the tab is open,
/// shown under the chat's composer, never enforced. What it counts is the session's running total as its agent
/// recorded it (TokenSpend), read from the transcript the chat follows, only what was appended since the last read:
/// from its first byte when the budget is set (or from where it was last read), off the main thread, and then on the
/// chat feed's own tail (`LiveChatFeed`), so each line the agent appends is decoded once for the chat, the usage line
/// and the budget. A file cut short or replaced counts again from its start (AgentFileTail).
@MainActor
enum TokenBudgets {
    /// By tab id.
    private(set) static var budgets: [UUID: Int] = [:]
    private static var reads: [UUID: (path: String, tail: AgentFileTail)] = [:]
    private static var reading: Set<UUID> = []
    /// Tabs whose file grew while a read of it ran: read again once it ends.
    private static var again: Set<UUID> = []
    private static let queue = DispatchQueue(label: "nt.token-budget", qos: .utility)

    /// The transcript a tab's running total is read from: a live Claude Code or Codex tab's (plan 041), once its chat
    /// has found it. Command Code and agent sessions record no running total Next Term reads.
    static func source(_ tab: TerminalTab) -> (path: String?, kind: AgentTranscript.Kind)? {
        guard let agent = tab.localAgent.flatMap(LiveChat.Agent.init) else { return nil }
        let kind: AgentTranscript.Kind
        switch agent {
        case .claude: kind = .claude
        case .codex: kind = .codex
        case .commandCode, .opencode: return nil
        }
        return (LiveChatWatch.existingFeed(tab.id)?.path, kind)
    }

    /// Sets `tab`'s budget, or clears it with nil or 0.
    static func set(_ tokens: Int?, for tab: TerminalTab) {
        if let tokens, tokens > 0 { budgets[tab.id] = tokens } else { budgets.removeValue(forKey: tab.id) }
        if budgets[tab.id] == nil {
            reads.removeValue(forKey: tab.id)
            LiveChatWatch.existingFeed(tab.id)?.dropBudget()
        } else {
            refresh(tab)
        }
    }

    /// The tokens counted so far, when known: on the chat feed's tail once it carries the total, else as read here.
    static func spent(_ tab: TerminalTab) -> Int? {
        guard let path = source(tab)?.path else { return nil }
        if let feed = LiveChatWatch.existingFeed(tab.id), feed.path == path, let spent = feed.spent { return spent }
        guard let read = reads[tab.id], read.path == path else { return nil }
        return read.tail.projection(TokenSpend.self)?.total
    }

    /// Catches the total up with the tab's transcript, off the main thread, and hands it to the chat's feed to count on
    /// from there: when the budget is set, and when the feed read an append it does not count yet. Nothing to do once
    /// the feed counts it. The chat view shows the new total on its next look.
    static func refresh(_ tab: TerminalTab) {
        guard budgets[tab.id] != nil, let source = source(tab), let path = source.path else { return }
        if LiveChatWatch.existingFeed(tab.id)?.spent != nil { return }
        read(tab.id, path: path, kind: source.kind)
    }

    /// The total as the chat's feed had read it, its chat view closing: read on from there next time.
    static func keep(_ tabID: UUID, path: String, tail: AgentFileTail) {
        guard budgets[tabID] != nil else { return }
        reads[tabID] = (path, tail)
    }

    private static func read(_ id: UUID, path: String, kind: AgentTranscript.Kind) {
        guard !reading.contains(id) else {
            again.insert(id)
            return
        }
        reading.insert(id)
        let known: AgentFileTail = reads[id].flatMap { $0.path == path ? $0.tail : nil }
            ?? AgentFileTail(format: kind, projections: [TokenSpend(kind: kind)])
        queue.async {
            var tail = known
            tail.read(path: path)
            let result = tail
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    reading.remove(id)
                    let more = again.remove(id) != nil
                    guard budgets[id] != nil else { return }
                    reads[id] = (path, result)
                    if let feed = LiveChatWatch.existingFeed(id), feed.path == path {
                        // From here on the feed's reads count it too.
                        feed.adoptBudget(result, path: path)
                    } else if more {
                        read(id, path: path, kind: kind)
                    }
                }
            }
        }
    }

    /// The tab closed.
    static func forget(_ tabID: UUID) {
        budgets.removeValue(forKey: tabID)
        reads.removeValue(forKey: tabID)
        again.remove(tabID)
    }

    /// list_tabs: `budget` with its `tokens`, and `spent` once counted.
    static func fields(_ tab: TerminalTab) -> [String: Any] {
        guard let tokens = budgets[tab.id] else { return [:] }
        var budget: [String: Any] = ["tokens": tokens]
        if let spent = spent(tab) { budget["spent"] = spent }
        return ["budget": budget]
    }

    /// set_token_budget: a tab's budget, or none. Refused, with why, where nothing would count it.
    static func setFromMCP(_ tab: TerminalTab, _ arguments: [String: Any]) -> MCPServer.CallResult {
        guard let raw = arguments["tokens"], let tokens = TokenBudget.parse(raw) else {
            return MCPControl.fail("tokens takes a number of tokens, or words such as \"2M\" or \"500k\"; 0 clears the budget.")
        }
        if tokens > 0, source(tab) == nil {
            return MCPControl.fail("That tab's agent records no running total of its tokens that Next Term reads (only local Claude Code and Codex tabs do), so a budget there would count nothing.")
        }
        set(tokens, for: tab)
        LiveChatMCP.pane(of: tab)?.liveChat?.refresh()
        var answer: [String: Any] = ["id": tab.id.uuidString.lowercased()]
        answer["budget"] = tokens > 0 ? (fields(tab)["budget"] ?? NSNull()) : NSNull()
        return MCPControl.ok(answer)
    }
}

/// The budget's hairline: a quiet track the column's width, filled as far as the session has spent, amber from
/// `TokenBudget.warnFraction`, full and amber past it.
final class BudgetBar: NSView {
    static let height: CGFloat = 2
    private let track = CALayer()
    private let fill = CALayer()
    private(set) var fraction: Double = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(fill)
        track.cornerRadius = Self.height / 2
        fill.cornerRadius = Self.height / 2
        setAccessibilityElement(false) // the usage line says it in words
        // A theme chosen in Settings keeps the look light or dark, so no appearance change reaches this view: its
        // layers take the new theme's colours here.
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: ThemeWatch.didChange, object: nil)
    }

    @objc private func themeChanged() { updateColours() }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(fraction: Double) {
        self.fraction = max(0, fraction)
        needsLayout = true
        updateColours()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = bounds
        fill.frame = NSRect(x: 0, y: 0, width: bounds.width * CGFloat(min(1, fraction)), height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColours()
    }

    private func updateColours() {
        Theme.appearance(of: self).performAsCurrentDrawingAppearance {
            track.backgroundColor = Theme.system(.separator).withAlphaComponent(0.5).cgColor
            fill.backgroundColor = (fraction >= TokenBudget.warnFraction ? Theme.system(.orange) : Theme.textDim).cgColor
        }
    }
}
