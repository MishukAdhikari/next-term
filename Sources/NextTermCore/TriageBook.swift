import Foundation

/// What the user did about the agents that need them (plan 050 R22, KTD12): acknowledged one, snoozed one, opened one.
/// Kept in memory for the app's run, keyed by `AgentQueue.Item.key`, so an agent shown by two tabs is one entry. It is
/// fed what each agent shows as the queue and the window index are built (`observe`), and it alone says what counts as
/// new activity: a new question, a turn's end (a new finish) or a failure; never streamed text, which changes none of
/// those.
///
/// - Acknowledge clears the urgency and keeps the agent listed.
/// - Opening it marks it read, and leaves the urgency.
/// - Snooze hides it from Needs You until new activity.
/// - New activity undoes an acknowledgement or a snooze, and the wait starts again from it.
/// - An agent that needs the user no more (answered, or its turn resumed) leaves the book.
public struct TriageBook: Equatable, Sendable {
    /// What an agent showed when the book last looked: what new activity is measured against.
    struct Seen: Equatable, Sendable {
        var state: TabState
        var needsSince: TimeInterval?
        var question: String?
        /// The question's own id (a tab's question id, herdr's serial): the same words asked again are a new question.
        var questionID: String?
    }

    public struct Entry: Equatable, Sendable {
        /// When the user acknowledged it; nil when not, or new activity came since.
        public var acknowledgedAt: TimeInterval?
        /// Hidden from Needs You until new activity.
        public var snoozed: Bool
        /// When it last began to need the user: the start of its wait.
        public var lastActivity: TimeInterval
        /// When the user last opened it.
        public var readAt: TimeInterval?
        var seen: Seen
    }

    public private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// The state shown by the agent at `key` now. True when that is new activity: it began to need the user, or needs
    /// them in a new way (another state, a new question, a new finish). An agent that needs the user no more is
    /// forgotten. `questionID` tells a question asked again in the same words from the one before it.
    @discardableResult
    public mutating func observe(key: String, state: TabState, needsSince: TimeInterval?, question: String?,
                                 questionID: String? = nil, now: TimeInterval) -> Bool {
        guard Self.needsYou(state) else {
            entries[key] = nil
            return false
        }
        let seen = Seen(state: state, needsSince: needsSince, question: question, questionID: questionID)
        guard var entry = entries[key] else {
            entries[key] = Entry(acknowledgedAt: nil, snoozed: false, lastActivity: needsSince ?? now, readAt: nil, seen: seen)
            return true
        }
        let before = entry.seen
        let reworded = question != nil && before.question != nil && question != before.question
        let reasked = questionID != nil && before.questionID != nil && questionID != before.questionID
        let asked = state == .attention && (reworded || reasked)
        let finished = needsSince != nil && before.needsSince != nil && needsSince != before.needsSince
        let fresh = state != before.state || asked || finished
        entry.seen = Seen(state: state, needsSince: needsSince ?? before.needsSince, question: question ?? before.question,
                          questionID: questionID ?? before.questionID)
        if fresh {
            entry.acknowledgedAt = nil
            entry.snoozed = false
            entry.lastActivity = finished ? (needsSince ?? now) : now
        }
        entries[key] = entry
        return fresh
    }

    /// Every item as it shows now, then those no longer given are forgotten (the agent's tab closed).
    public mutating func observe(_ items: [AgentQueue.Item], now: TimeInterval) {
        var given: Set<String> = []
        for item in items where given.insert(item.key).inserted {
            observe(key: item.key, state: item.state, needsSince: item.needsSince, question: item.question,
                    questionID: item.questionID, now: now)
        }
        entries = entries.filter { (entry: (key: String, value: Entry)) -> Bool in given.contains(entry.key) }
    }

    /// Acknowledge: the urgency goes, the agent stays listed. Nothing for an agent that does not need the user.
    public mutating func acknowledge(_ key: String, now: TimeInterval) {
        entries[key]?.acknowledgedAt = now
    }

    /// Snooze: hidden from Needs You until new activity.
    public mutating func snooze(_ key: String) {
        entries[key]?.snoozed = true
    }

    /// The user opened it: read, still urgent.
    public mutating func read(_ key: String, now: TimeInterval) {
        entries[key]?.readAt = now
    }

    /// Forgets what the user did about it, as new activity would.
    public mutating func reset(_ key: String) {
        guard var entry = entries[key] else { return }
        entry.acknowledgedAt = nil
        entry.snoozed = false
        entries[key] = entry
    }

    public func isAcknowledged(_ key: String) -> Bool { entries[key]?.acknowledgedAt != nil }
    public func isSnoozed(_ key: String) -> Bool { entries[key]?.snoozed ?? false }
    public func isRead(_ key: String) -> Bool { entries[key]?.readAt != nil }

    /// Needs the user and was neither acknowledged nor snoozed.
    public func isUrgent(_ key: String) -> Bool {
        guard let entry = entries[key] else { return false }
        return entry.acknowledgedAt == nil && !entry.snoozed
    }

    /// When its wait began, as the book counts it: from its last new activity.
    public func since(_ key: String) -> TimeInterval? { entries[key]?.lastActivity }

    /// The state its marks show (tab bar, window column, Welcome window, Go to Next Agent Needing You): what needs the
    /// user shows as idle once acknowledged or snoozed, so its urgency mark goes; anything else as it is.
    public func shownState(_ key: String, _ state: TabState) -> TabState {
        guard Self.needsYou(state), let entry = entries[key], entry.acknowledgedAt != nil || entry.snoozed else { return state }
        return .idle
    }

    static func needsYou(_ state: TabState) -> Bool { state == .attention || state == .done || state == .failed }
}
