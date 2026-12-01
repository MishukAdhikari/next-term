import Foundation

/// How often Next Term looks where local agents work (AgentPlaces): once a second while one of them may be moving (it
/// works, prints, just started, or a look just saw a place change), every few seconds while all of them wait at their
/// prompts, and not at all with no agent running.
public enum AgentPlacesPace {
    /// Seconds between looks while an agent may be moving.
    public static let busy: TimeInterval = 1
    /// Seconds between looks while every agent waits at its prompt.
    public static let quiet: TimeInterval = 5
    /// How long an agent's start, its output, or a place change seen keeps the busy pace.
    public static let settle: TimeInterval = 15
    /// git's worktree list is read again at least this often, though no git folder, HEAD or reflog changed (a change
    /// the cheap signature cannot see, such as a worktree's folder moved by hand).
    public static let refresh: TimeInterval = 300

    /// One agent, as the look before the next one sees it.
    public struct Agent: Sendable {
        public let working: Bool
        /// Seconds since it started, and since its terminal last printed.
        public let sinceStart: TimeInterval
        public let sinceOutput: TimeInterval

        public init(working: Bool, sinceStart: TimeInterval, sinceOutput: TimeInterval) {
            self.working = working
            self.sinceStart = sinceStart
            self.sinceOutput = sinceOutput
        }
    }

    /// Seconds until the next look; nil with no agent running (no look until one starts). `sinceChange`: since a look
    /// last saw an agent's place or folder change.
    public static func interval(_ agents: [Agent], sinceChange: TimeInterval) -> TimeInterval? {
        guard !agents.isEmpty else { return nil }
        let moving: Bool = sinceChange < settle
            || agents.contains { $0.working || $0.sinceStart < settle || $0.sinceOutput < settle }
        return moving ? busy : quiet
    }

    /// Whether an agent running at the last beat is gone (ended, or its tab closed): the look that drops its place comes
    /// at once, at either pace, even with no agent left.
    public static func agentEnded<ID: Hashable>(before: Set<ID>, now: Set<ID>) -> Bool {
        !before.isSubset(of: now)
    }

    /// Whether git's worktree list is read again: the signature changed, or `refresh` passed since the last read.
    public static func rereads(signature: String, cached: String?, sinceRead: TimeInterval) -> Bool {
        signature != cached || sinceRead >= refresh
    }
}
