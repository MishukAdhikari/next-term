import Foundation

/// Every agent the user may need to get to, in one queue: each of herdr's agents and each Next Term tab whose program is
/// an agent, so the user never has to know which kind is waiting. Window › Go to Agent… is made from it; the tab list is
/// not (its rows keep their place). Agents › Go to Next Agent Needing You and the Dock menu go through the index of every
/// window (WindowIndex), which holds herdr's agents by the same keys and targets. Built from what the last checks left:
/// nothing runs to make it.
///
/// Needs You comes first: what waits on a decision (a blocked herdr agent, a tab whose agent asks), then what failed (a
/// pull request whose checks failed with it), then a pull request ready and not seen, then what finished and is not seen (herdr's done, what Next Term keeps unread, a tab's done mark), oldest first within each, as herdr's
/// own priority sort orders them; the agent on screen is left out. The rest follow under one heading per place ("This
/// Mac" first, then each host and herdr session), in the order they were given: herdr's agents in herdr's order, tabs in
/// tab order.
public struct AgentQueue: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// What choosing it goes to.
        public enum Target: Equatable, Hashable, Sendable {
            /// A Next Term tab whose program is an agent: the tab's id.
            case tab(String)
            /// One of herdr's agents: the id of a Next Term tab that shows its herdr, and herdr's pane id.
            case herdr(tab: String, pane: String)
            /// One of herdr's agents on a connected host with no herdr tab: the host's id and herdr's pane id. Choosing
            /// it opens a herdr tab there.
            case host(id: String, pane: String)
            /// A saved host kept with herdr that is not connected: choosing it opens a herdr tab there.
            case saved(id: String)
            /// One of the agents on a machine saved in a herdr on this Mac: the tab that runs that herdr, herdr's id for
            /// the machine, and herdr's pane id there. Choosing it peeks at it: herdr cannot be told which machine its
            /// screen shows.
            case machine(tab: String, machine: String, pane: String)
        }

        public var target: Target
        /// One per agent however many tabs show it: a tab's id, or herdr's place (host and session) and pane.
        public var key: String
        public var name: String
        /// The heading it goes under: "This Mac", "web-1", "web-1 — review".
        public var group: String
        public var state: TabState
        /// Its state in words: "Needs your decision", "Done", "Working".
        public var words: String
        /// When it began to need the user (a decision, or a finish not seen), and when it began to work, as Next Term
        /// saw them; nil when not known.
        public var needsSince: TimeInterval?
        public var workSince: TimeInterval?
        /// The user is looking at it.
        public var onScreen: Bool
        /// The question it waits on, and its choices when they were read.
        public var question: String?
        /// The question's own id, so the same words asked again count as a new question (TriageBook).
        public var questionID: String?
        public var choices: [String]
        /// What the decision would let it do, when the chat knows (plan 050 R20): "Bash: swift build -c release".
        public var action: String?
        /// Its tooltip in the menu.
        public var tooltip: String
        /// The user acknowledged it (plan 050 R22): listed, without urgency. Set from the TriageBook.
        public var acknowledged: Bool = false
        /// The user snoozed it: out of Needs You until new activity. Set from the TriageBook.
        public var snoozed: Bool = false
        /// Its branch's pull request became ready or its checks failed, and the user has not looked since (plan 050 R42).
        public var pullRequest: PRReadiness = .none

        public init(target: Target, key: String, name: String, group: String, state: TabState, words: String,
                    needsSince: TimeInterval? = nil, workSince: TimeInterval? = nil, onScreen: Bool = false,
                    question: String? = nil, choices: [String] = [], action: String? = nil, tooltip: String = "",
                    pullRequest: PRReadiness = .none) {
            self.target = target
            self.key = key
            self.name = name
            self.group = group
            self.state = state
            self.words = words
            self.needsSince = needsSince
            self.workSince = workSince
            self.onScreen = onScreen
            self.question = question
            self.choices = choices
            self.action = action
            self.tooltip = tooltip
            self.pullRequest = pullRequest
        }

        /// What it waits on in words, where a line names it: the action when known, else the question (plan 050 R20).
        public var decision: String? {
            guard state == .attention else { return nil }
            return TabNotice.decisionState(action: action, question: question)
        }

        /// 0: waits on a decision; 1: failed, or its pull request's checks failed, and not seen; 2: its pull request is
        /// ready and not seen; 3: finished and not seen; 4: works; 5: idle.
        public var rank: Int {
            if state == .attention { return 0 }
            if state == .failed { return 1 }
            switch pullRequest {
            case .checksFailed: return 1
            case .ready: return 2
            case .none, .pending: break
            }
            switch state {
            case .done: return 3
            case .working: return 4
            case .attention, .failed, .idle: return 5
            }
        }

        /// It needs the user: a decision, a failure, a pull request's news or a finish not seen.
        public var needsYou: Bool { rank <= 3 }

        /// It needs the user and was neither acknowledged nor snoozed: it carries the urgency mark.
        public var urgent: Bool { needsYou && !acknowledged && !snoozed }

        /// How long it has waited ("waiting 4 min") or worked ("working 12 min") at `now`; nil under a minute.
        public func time(now: TimeInterval) -> String? {
            if needsYou, let since = needsSince, let said = HerdrAgents.duration(now - since) { return "waiting " + said }
            if state == .working, let since = workSince, let said = HerdrAgents.duration(now - since) { return "working " + said }
            return nil
        }

        /// Its line in Go to Agent: "codex — Needs your decision · waiting 4 min". It starts with the name, so typing
        /// the name selects it.
        public func menuTitle(now: TimeInterval?) -> String {
            let time = now.flatMap { self.time(now: $0) }
            let quiet: String? = !needsYou ? nil : snoozed ? "snoozed" : acknowledged ? "acknowledged" : nil
            let pull: String? = pullRequest.tells ? pullRequest.words : nil
            return "\(name) — " + ([words, pull, time, quiet].compactMap { $0 }.joined(separator: " · "))
        }
    }

    /// One heading of Go to Agent and the agents under it.
    public struct Section: Equatable, Sendable {
        public var title: String
        public var items: [Item]

        public init(title: String, items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    /// The heading of this Mac's own agents, which comes before every host's.
    public static let thisMac = "This Mac"
    /// The heading of the saved herdr hosts that are not connected.
    public static let notConnected = "Not Connected"

    /// The heading of the agents on one of a local herdr's saved machines: "Build machine (herdr)".
    public static func onMachine(_ label: String) -> String { "\(label) (herdr)" }

    /// The heading of a connected host's agents while no tab shows its herdr: "web-2 (no herdr tab)".
    public static func noHerdrTab(_ host: String) -> String { "\(host) (no herdr tab)" }

    /// One item per saved host kept with herdr that has no connection ("web-3 — not connected"), in the hosts' order;
    /// none for a host kept another way, or connected. Nothing is run for them.
    public static func notConnected(_ hosts: [(id: String, name: String, keep: KeepMode)], connected: Set<String>) -> [Item] {
        hosts.filter { $0.keep == .herdr && !connected.contains($0.id) }.map { host in
            Item(target: .saved(id: host.id), key: "saved \(host.id)", name: host.name, group: notConnected, state: .idle,
                 words: "not connected", tooltip: "Opens a herdr tab on \(host.name)")
        }
    }
    /// The heading of what needs the user.
    public static let needsYouTitle = "Needs You"

    /// Each agent once, in the order given.
    public private(set) var items: [Item]
    /// What needs the user and is not on screen, most urgent first, oldest first within each.
    public private(set) var needsYou: [Item]
    /// The rest, under their headings.
    public private(set) var groups: [Section]

    /// The queue of `items`, given tabs in tab order and each herdr's agents in herdr's order. An agent given twice (two
    /// tabs on one herdr session) is one, on screen if either says so. With `book`, what the user did about each (plan 050
    /// R22): an acknowledged agent stays in Needs You after the urgent ones, a snoozed one goes under its place, and each
    /// waits from its last new activity.
    public init(_ given: [Item], book: TriageBook? = nil) {
        var kept: [Item] = []
        var index: [String: Int] = [:]
        for item in given {
            if let at = index[item.key] {
                if item.onScreen { kept[at].onScreen = true }
                continue
            }
            index[item.key] = kept.count
            kept.append(item)
        }
        if let book {
            for at in kept.indices where kept[at].needsYou {
                let key = kept[at].key
                kept[at].acknowledged = book.isAcknowledged(key)
                kept[at].snoozed = book.isSnoozed(key)
                if let since = book.since(key), since > (kept[at].needsSince ?? -.infinity) { kept[at].needsSince = since }
            }
        }
        items = kept
        let waiting = Self.ordered(kept.filter { (item: Item) -> Bool in item.needsYou && !item.snoozed })
        needsYou = waiting.filter { !$0.onScreen }
        let listed = Set(needsYou.map(\.key))
        var sections: [Section] = []
        for item in kept where !listed.contains(item.key) {
            if let at = sections.firstIndex(where: { $0.title == item.group }) {
                sections[at].items.append(item)
            } else {
                sections.append(Section(title: item.group, items: [item]))
            }
        }
        // This Mac first; the others as they came.
        let mine = sections.filter { $0.title == Self.thisMac }
        groups = mine + sections.filter { $0.title != Self.thisMac }
    }

    /// Urgent before acknowledged, then most urgent kind first, then oldest first (an agent with no time after those
    /// with one), then as given.
    static func ordered(_ items: [Item]) -> [Item] {
        items.enumerated().sorted { left, right in
            let (a, b) = (left.element, right.element)
            if a.acknowledged != b.acknowledged { return !a.acknowledged }
            if a.rank != b.rank { return a.rank < b.rank }
            let (x, y) = (a.needsSince ?? .infinity, b.needsSince ?? .infinity)
            if x != y { return x < y }
            return left.offset < right.offset
        }.map(\.element)
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Go to Agent's headings: Needs You first, when anything does, then the places.
    public var sections: [Section] {
        (needsYou.isEmpty ? [] : [Section(title: Self.needsYouTitle, items: needsYou)]) + groups
    }

    /// The items in the order Go to Agent shows them, for its digits: the first nine take 1-9.
    public var shownItems: [Item] { sections.flatMap(\.items) }

    /// Go to Agent's key for the item at `index` of `shownItems`: "1" to "9", then none.
    public static func digit(_ index: Int) -> String? { (0..<9).contains(index) ? String(index + 1) : nil }
}
