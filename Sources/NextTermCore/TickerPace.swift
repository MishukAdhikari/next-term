import Foundation

/// How often the windows' shared clock beats (WindowTicker), from what the windows show: as fast as a person can
/// notice only while they can see something running, and rarely when nothing runs at all.
public enum TickerPace: TimeInterval, Sendable {
    /// Next Term is the app in use and a window someone can see runs a command or an agent.
    case watching = 0.25
    /// Something runs, but in a window no one is looking at, or with another app in use.
    case background = 1
    /// Nothing runs anywhere.
    case idle = 2

    /// How long output keeps the beat at the watching pace, so what follows a keystroke (a command starting, a `cd`
    /// the sidebar follows, a file appearing) shows as quickly as it always has.
    public static let afterOutput: TimeInterval = 2

    /// The pace for these windows: each one whether it can be seen and whether something runs in it; `recentOutput`
    /// when a terminal printed within `afterOutput`.
    public static func pace(active: Bool, windows: [(seen: Bool, runs: Bool)], recentOutput: Bool = false) -> TickerPace {
        if active && windows.contains(where: { $0.seen && ($0.runs || recentOutput) }) { return .watching }
        return windows.contains(where: \.runs) ? .background : .idle
    }

    /// Whether a tab counts as running something for the pace. An agent waiting at its prompt (idle, done, or asking),
    /// quiet for `afterOutput` and with nothing of its own still to settle (a turn whose end its output has yet to show,
    /// a stop or its words waiting to go out), counts as nothing running: whatever it does next prints first, and
    /// output brings the pace back at once (WindowTicker.noteOutput). Anything else running counts.
    public static func counts(running: Bool, agent: Bool, state: TabState, settling: Bool, sinceOutput: TimeInterval) -> Bool {
        guard running else { return false }
        guard agent, state != .working, !settling else { return true }
        return sinceOutput < afterOutput
    }

    /// The beat's tolerance: a quarter of it, so macOS can fold the wakeup in with others.
    public var tolerance: TimeInterval { rawValue / 4 }
}
