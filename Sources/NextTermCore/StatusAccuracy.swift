import Foundation

/// Whether Next Term's "needs you" states are right (plan 050 R21, M12): each must clear within `window` of what should
/// clear it (an answer, the turn's end, a cancel), and a subagent's question must show one. It is told when a needs-you
/// is set and cleared and when something happened that should clear it, and counts what did not happen in time. It keeps
/// only kinds and numbers, never text, ids or paths: the last `kept` misses, each the kind of tab and how old the state
/// was, for the attention metrics (U21).
public struct StatusAccuracy: Equatable, Sendable {
    /// How long a needs-you may stay after what should clear it.
    public static let window: TimeInterval = 2
    /// How many misses are kept.
    public static let kept = 20

    /// Where the state was shown.
    public enum Kind: String, Equatable, Sendable {
        /// A terminal tab whose agent's screen is read.
        case terminal
        /// A terminal tab whose live chat reads the agent's file.
        case liveChat
        /// An agent session tab (`nxtrm agent`).
        case session
        /// One of herdr's agents.
        case herdr
    }

    /// What should have happened and did not.
    public enum Missed: String, Equatable, Sendable {
        /// A needs-you still set `window` after an answer, a turn's end or a cancel.
        case notCleared
        /// A subagent asked a question and no needs-you showed within `window`.
        case noState
    }

    public struct Miss: Equatable, Sendable {
        public let kind: Kind
        public let missed: Missed
        /// How long the state had been set (notCleared), or the question had waited (noState), when it was counted.
        public let age: TimeInterval

        public init(kind: Kind, missed: Missed, age: TimeInterval) {
            self.kind = kind
            self.missed = missed
            self.age = age
        }
    }

    /// Needs-you states that cleared in time after what should clear them.
    public private(set) var cleared = 0
    /// Misses of each kind, however many were kept.
    public private(set) var notCleared = 0
    public private(set) var noState = 0
    /// The newest misses, oldest first, at most `kept`.
    public private(set) var misses: [Miss] = []

    /// A needs-you now shown, by its owner's key (a tab's id, a herdr agent's): when it was set, its kind, and when
    /// something said it should clear.
    private struct Open: Equatable, Sendable {
        var kind: Kind
        var setAt: TimeInterval
        var clearDue: TimeInterval?
    }
    private var open: [String: Open] = [:]
    /// Subagent questions waiting for a needs-you, by the question's id: its owner, its kind and when it was asked.
    private struct Asked: Equatable, Sendable {
        var owner: String
        var kind: Kind
        var at: TimeInterval
    }
    private var asked: [String: Asked] = [:]
    /// Questions already settled (they had their state, or were counted): told again, they count nothing.
    private var settled: Set<String> = []

    public init() {}

    /// Misses of both kinds.
    public var missCount: Int { notCleared + noState }

    /// `key` shows needs-you from `now`. Set again while shown, it keeps its first time.
    public mutating func set(_ key: String, kind: Kind, at now: TimeInterval) {
        if open[key] == nil { open[key] = Open(kind: kind, setAt: now, clearDue: nil) }
        // The questions its subagents asked have their state.
        for (question, waiting) in asked where waiting.owner == key {
            asked[question] = nil
            settled.insert(question)
        }
    }

    /// `key`'s needs-you went away at `now`: in time, if something had said it should.
    public mutating func clear(_ key: String, at now: TimeInterval) {
        guard let state = open.removeValue(forKey: key) else { return }
        guard let due = state.clearDue else { return }
        if now - due <= Self.window { cleared += 1 } else { miss(Miss(kind: state.kind, missed: .notCleared, age: now - state.setAt)) }
    }

    /// Something happened at `now` that should clear `key`'s needs-you: the user answered, the turn ended, or it was
    /// cancelled. Nothing when none is shown; the first such event counts.
    public mutating func shouldClear(_ key: String, at now: TimeInterval) {
        guard var state = open[key], state.clearDue == nil else { return }
        state.clearDue = now
        open[key] = state
    }

    /// A subagent of `owner` asked the user `question` (its id) at `now`: a needs-you should show within `window`. Told
    /// again while it waits, it keeps its first time; one that had its state or was counted counts nothing more.
    public mutating func subagentAsked(_ question: String, owner: String, kind: Kind, at now: TimeInterval) {
        guard asked[question] == nil, !settled.contains(question) else { return }
        if open[owner] != nil {
            settled.insert(question)
            return
        }
        asked[question] = Asked(owner: owner, kind: kind, at: now)
    }

    /// The subagent's question was answered or withdrawn: nothing to wait for any more.
    public mutating func subagentDone(_ question: String) {
        guard asked.removeValue(forKey: question) != nil else { return }
        settled.insert(question)
    }

    /// Counts what is overdue at `now`: a state still set `window` after it should have cleared (once; its clear later
    /// counts nothing more), a subagent's question with no state.
    public mutating func tick(at now: TimeInterval) {
        for (key, state) in open {
            guard let due = state.clearDue, now - due > Self.window else { continue }
            open[key] = nil
            miss(Miss(kind: state.kind, missed: .notCleared, age: now - state.setAt))
        }
        for (question, waiting) in asked where now - waiting.at > Self.window {
            asked[question] = nil
            settled.insert(question)
            miss(Miss(kind: waiting.kind, missed: .noState, age: now - waiting.at))
        }
    }

    /// The owner went away (its tab closed): nothing of it is counted after.
    public mutating func forget(_ key: String) {
        open[key] = nil
        asked = asked.filter { $0.value.owner != key }
    }

    /// `key` shows needs-you now.
    public func isSet(_ key: String) -> Bool { open[key] != nil }

    private mutating func miss(_ miss: Miss) {
        switch miss.missed {
        case .notCleared: notCleared += 1
        case .noState: noState += 1
        }
        misses.append(miss)
        if misses.count > Self.kept { misses.removeFirst(misses.count - Self.kept) }
    }
}

/// What a decision would let the agent do, read from the chat's own records (plan 050 R20), and what in them says the
/// decision is over.
public enum BlockedAction {
    /// The main conversation's newest call still open in a live chat's items: its id and its action ("Bash: swift
    /// build -c release"). The turn's end, an interrupt or a new prompt close every call before it.
    public static func live(_ items: [LiveChat.Item]) -> (callID: String?, action: String)? {
        var answered = Set<String>()
        for item in items.reversed() where item.isMain {
            switch item.kind {
            case .result(let id, _, _), .ended(let id, _):
                if let id { answered.insert(id) }
            case .user, .turnEnd, .interrupted:
                return nil
            case .tool(let call):
                if let id = call.id, answered.contains(id) { continue }
                guard let action = ChatProgress.action(title: LiveChat.title(call), kind: LiveChat.toolKind(call.name)) else { continue }
                return (call.id, action)
            default:
                continue
            }
        }
        return nil
    }

    /// Whether the live chat's items from `start` on say the decision about `callID` is over: that call has its answer
    /// or its end, the turn ended, the user stopped it, or a new prompt came.
    public static func liveMovedOn(_ items: [LiveChat.Item], from start: Int, callID: String?) -> Bool {
        guard start < items.count else { return false }
        for item in items[max(0, start)...] where item.isMain {
            switch item.kind {
            case .result(let id, _, _), .ended(let id, _):
                if let callID, id == callID { return true }
            case .user, .turnEnd, .interrupted:
                return true
            default:
                continue
            }
        }
        return false
    }

    /// The ids of the questions subagents asked (their AskUserQuestion calls) that have no answer yet.
    public static func subagentQuestions(_ items: [LiveChat.Item]) -> [String] {
        var answered = Set<String>()
        var open: [String] = []
        for item in items.reversed() where !item.isMain {
            switch item.kind {
            case .result(let id, _, _), .ended(let id, _):
                if let id { answered.insert(id) }
            case .tool(let call) where call.name == "AskUserQuestion":
                let id = call.id ?? item.id
                if !answered.contains(id) { open.append(id) }
            default:
                continue
            }
        }
        return open.reversed()
    }

    /// The ids of the calls the items answer or end (a subagent's or the main conversation's).
    public static func answeredCalls(_ items: [LiveChat.Item]) -> [String] {
        items.compactMap { item in
            switch item.kind {
            case .result(let id, _, _), .ended(let id, _): return id
            default: return nil
            }
        }
    }

    /// An agent session's open request as its action: the call it asks about, in the same words; a question has none
    /// (its words are the question).
    public static func session(_ session: ACPSession) -> String? {
        guard let pending = session.pending, !pending.isQuestion else { return nil }
        let kind = pending.toolCallID.flatMap { session.tools[$0]?.kind } ?? "other"
        return ChatProgress.action(title: pending.action, kind: kind)
    }
}
