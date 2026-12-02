import Foundation

/// Whether the supporter reminder shows now (plan 051 KTD5): at most once in 30 days, counted from the last time it
/// showed or was skipped; never in the first 15 days after the first launch; never at launch, never while an agent in any
/// tab is working or the user typed in the last 10 seconds, never during an update's restore; never for a supporter;
/// and never while the program isn't live. A pure decision: the app gathers the facts and shows a card, never a modal.
public enum SupportReminder {
    public static let interval: TimeInterval = 30 * 24 * 3600
    public static let firstDays: TimeInterval = 15 * 24 * 3600
    public static let quietAfterKey: TimeInterval = 10
    /// "Never at launch": the app has been up at least this long.
    public static let quietAfterLaunch: TimeInterval = 10 * 60

    public struct Facts: Equatable, Sendable {
        public var isLive: Bool
        public var now: Date
        /// The first launch on record; nil before it is recorded.
        public var firstLaunch: Date?
        /// The last time the reminder showed or was skipped.
        public var lastShown: Date?
        public var license: SupporterLicense.Status
        public var agentWorking: Bool
        public var sinceKey: TimeInterval
        public var sinceLaunch: TimeInterval
        public var restoring: Bool

        public init(isLive: Bool, now: Date, firstLaunch: Date?, lastShown: Date?, license: SupporterLicense.Status,
                    agentWorking: Bool, sinceKey: TimeInterval, sinceLaunch: TimeInterval, restoring: Bool) {
            self.isLive = isLive
            self.now = now
            self.firstLaunch = firstLaunch
            self.lastShown = lastShown
            self.license = license
            self.agentWorking = agentWorking
            self.sinceKey = sinceKey
            self.sinceLaunch = sinceLaunch
            self.restoring = restoring
        }
    }

    public enum Wait: Equatable, Sendable {
        case notLive, supporter, firstDays, recentlyShown, atLaunch, restoring, agentWorking, typing
    }

    /// nil: show it now. Otherwise why not.
    public static func wait(_ facts: Facts) -> Wait? {
        guard facts.isLive else { return .notLive }
        if facts.license.silencesReminder { return .supporter }
        // A date after now (a clock that was wrong and then set right) counts as now; the app keeps it so (`clamped`).
        guard let first = facts.firstLaunch, facts.now.timeIntervalSince(clamped(first, now: facts.now)) >= firstDays else { return .firstDays }
        if let last = facts.lastShown, facts.now.timeIntervalSince(clamped(last, now: facts.now)) < interval { return .recentlyShown }
        if facts.sinceLaunch < quietAfterLaunch { return .atLaunch }
        if facts.restoring { return .restoring }
        if facts.agentWorking { return .agentWorking }
        if facts.sinceKey < quietAfterKey { return .typing }
        return nil
    }

    public static func shows(_ facts: Facts) -> Bool { wait(facts) == nil }

    /// A kept date, never later than now. A clock set back past a license's end is an accepted risk: it only keeps the
    /// reminder away, and support unlocks nothing.
    public static func clamped(_ date: Date, now: Date) -> Date { min(date, now) }

    /// The first launch to keep: the one on record (never later than now); else, for someone who used an earlier
    /// version, the day Next Term's Application Support folder was made when that is earlier; else now. Recorded even
    /// while the program is dormant, so the first days count from first use (owner, 2026-12-02).
    public static func firstLaunch(stored: Date?, folderCreated: Date?, now: Date) -> Date {
        if let stored { return clamped(stored, now: now) }
        if let folderCreated { return clamped(folderCreated, now: now) }
        return now
    }

    /// A subscription's license is fetched fresh at most once a week (KTD4); a treat never.
    public static let refreshInterval: TimeInterval = 7 * 24 * 3600

    public static func refreshDue(_ license: SupporterLicense?, lastRefresh: Date?, now: Date) -> Bool {
        guard let license, license.kind.isSubscription else { return false }
        guard let lastRefresh, now >= lastRefresh else { return true }
        return now.timeIntervalSince(lastRefresh) >= refreshInterval
    }

    /// The card's words: plain, warm, short. Paying unlocks nothing; Skip is always there.
    public static let title = "Enjoying Next Term?"
    public static let message = "It\u{2019}s free, and it stays free. If it helps your work, you can support it monthly, "
        + "yearly or once. Nothing changes in the app either way, except this note goes away."
    public static let supportButton = "Support Next Term"
    public static let alreadyButton = "I Already Support"
    public static let skipButton = "Skip"
}
