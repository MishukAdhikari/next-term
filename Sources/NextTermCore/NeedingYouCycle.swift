import Foundation

/// Where Go to Next Agent Needing You goes when approval panels wait as well as terminals (plan mac-keyboard R11): the
/// panels first, oldest first, then the terminals in the index's own order (WindowIndex.next), then round to the panels.
/// A panel blocks its agent until answered, so it comes before a terminal that only tells.
public enum NeedingYouCycle {
    public enum Step: Equatable, Sendable {
        /// The waiting panel at this index (oldest first).
        case panel(Int)
        /// The terminals: WindowIndex.next from the tab in front.
        case terminals
        /// The terminals, from the first that waits (the panels' round just ended).
        case firstTerminal
        /// Nothing waits.
        case nothing
    }

    /// `panels`: how many approval panels wait. `keyPanel`: the one with the keyboard now, if any. `frontTerminal`: the
    /// tab in front's place among the waiting terminals (nil: it waits for nothing). `terminals`: how many terminals wait.
    public static func step(panels: Int, keyPanel: Int?, frontTerminal: Int?, terminals: Int) -> Step {
        if let keyPanel, keyPanel >= 0, keyPanel < panels {
            if keyPanel + 1 < panels { return .panel(keyPanel + 1) }
            if terminals > 0 { return .firstTerminal }
            return .panel(0)
        }
        // Among the terminals, until the last of them: then the panels' turn again.
        if let frontTerminal, frontTerminal >= 0, frontTerminal < terminals {
            if frontTerminal + 1 < terminals || panels == 0 { return .terminals }
            return .panel(0)
        }
        if panels > 0 { return .panel(0) }
        return terminals > 0 ? .terminals : .nothing
    }
}
