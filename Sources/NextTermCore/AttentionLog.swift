import Foundation

/// How the user's attention is spent on agents, measured on this Mac only (plan 050 R23, KTD13): how long a question
/// waits for its answer, how many alerts are acted on, how often a glance at a working agent ends with nothing done.
/// It is told events (a card shown and answered, an alert posted or held, a tab focused and left, a turn's end, time
/// blocked or working, the unread stack, the needs-you check's counts) and folds them into one record per local
/// calendar day. What it keeps is kinds and numbers only: the keys it is told (a tab's id, a herdr agent's) stay in
/// memory to join an answer to its card, and never reach the file. Each value is shown as measured, with no target
/// (KD4). Days older than `keptDays` are dropped.
public struct AttentionLog: Equatable, Sendable {
    /// How many local days are kept: today and the 29 before it.
    public static let keptDays = 30
    /// A question open longer than this counts once in M2.
    public static let longQuestion: TimeInterval = 5 * 60
    /// An alert followed by a focus or an answer this soon was acted on (M4).
    public static let actedWindow: TimeInterval = 10 * 60
    /// An approval this fast is counted, for information only (M10).
    public static let quickAnswer: TimeInterval = 1.5
    /// Times kept a day for each split of M1, so the file stays small however busy the day.
    public static let timesKept = 2000

    /// One local day's counts. Every field is named for its metric; the file holds nothing else.
    public struct Day: Codable, Equatable, Sendable {
        /// M1: seconds from a card shown to its answer, sorted, with its window in front or behind when shown.
        public var m1Front: [Double] = []
        public var m1Behind: [Double] = []
        /// M2: questions open over 5 minutes, and the longest one open, in seconds.
        public var m2Long = 0
        public var m2Oldest: Double = 0
        /// M3: seconds agents spent blocked on the user, and working.
        public var m3Blocked: Double = 0
        public var m3Working: Double = 0
        /// M4: alerts posted, acted on within 10 minutes, repeated for one pane in one turn, from helper agents (ones
        /// another agent drives).
        public var m4Alerts = 0
        public var m4ActedOn = 0
        public var m4Duplicates = 0
        public var m4Helper = 0
        /// M6: alerts held because their window was in front.
        public var m6Held = 0
        /// M7: glances at a working agent that ended with nothing done, and turns that ended.
        public var m7Peeks = 0
        public var m7Turns = 0
        /// M9: the most agents blocked or finished-unread at once, and the oldest of them, in seconds.
        public var m9Unread = 0
        public var m9Oldest: Double = 0
        /// M10: answers, and those under 1.5 s.
        public var m10Answers = 0
        public var m10Quick = 0
        /// M12: needs-you states that cleared in time, and those that did not or never showed (StatusAccuracy).
        public var m12Cleared = 0
        public var m12Missed = 0

        public init() {}

        /// Any field missing reads as nothing counted, so a file from an older build still loads.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            m1Front = try c.decodeIfPresent([Double].self, forKey: .m1Front) ?? []
            m1Behind = try c.decodeIfPresent([Double].self, forKey: .m1Behind) ?? []
            m2Long = try c.decodeIfPresent(Int.self, forKey: .m2Long) ?? 0
            m2Oldest = try c.decodeIfPresent(Double.self, forKey: .m2Oldest) ?? 0
            m3Blocked = try c.decodeIfPresent(Double.self, forKey: .m3Blocked) ?? 0
            m3Working = try c.decodeIfPresent(Double.self, forKey: .m3Working) ?? 0
            m4Alerts = try c.decodeIfPresent(Int.self, forKey: .m4Alerts) ?? 0
            m4ActedOn = try c.decodeIfPresent(Int.self, forKey: .m4ActedOn) ?? 0
            m4Duplicates = try c.decodeIfPresent(Int.self, forKey: .m4Duplicates) ?? 0
            m4Helper = try c.decodeIfPresent(Int.self, forKey: .m4Helper) ?? 0
            m6Held = try c.decodeIfPresent(Int.self, forKey: .m6Held) ?? 0
            m7Peeks = try c.decodeIfPresent(Int.self, forKey: .m7Peeks) ?? 0
            m7Turns = try c.decodeIfPresent(Int.self, forKey: .m7Turns) ?? 0
            m9Unread = try c.decodeIfPresent(Int.self, forKey: .m9Unread) ?? 0
            m9Oldest = try c.decodeIfPresent(Double.self, forKey: .m9Oldest) ?? 0
            m10Answers = try c.decodeIfPresent(Int.self, forKey: .m10Answers) ?? 0
            m10Quick = try c.decodeIfPresent(Int.self, forKey: .m10Quick) ?? 0
            m12Cleared = try c.decodeIfPresent(Int.self, forKey: .m12Cleared) ?? 0
            m12Missed = try c.decodeIfPresent(Int.self, forKey: .m12Missed) ?? 0
        }
    }

    /// The days, by local calendar date ("2026-11-29"): a time-zone change keeps the day it is in.
    public private(set) var days: [String: Day] = [:]
    /// The calendar whose time zone names the day an event lands in. Not saved.
    public var calendar = Calendar.autoupdatingCurrent

    /// A card (a question) shown and not answered yet: when, and whether its window was in front.
    private struct Card: Equatable, Sendable {
        var shownAt: Date
        var front: Bool
        var countedLong = false
    }
    private var cards: [String: Card] = [:]
    /// Alerts not acted on yet, by key, each when it was posted.
    private var alertsWaiting: [String: [Date]] = [:]
    /// Keys alerted since their turn began.
    private var alertedThisTurn: Set<String> = []
    /// A working agent focused: since when, and whether the user did something there.
    private var glances: [String: Bool] = [:]
    /// The unread stack at the last look.
    public private(set) var unreadNow = 0
    public private(set) var unreadOldestNow: TimeInterval = 0

    public init() {}

    // MARK: events

    /// `key`'s question shows at `now`, its window in front or not. Shown again while open, it keeps its first time.
    public mutating func cardShown(_ key: String, front: Bool, at now: Date) {
        guard cards[key] == nil else { return }
        cards[key] = Card(shownAt: now, front: front)
    }

    /// The user answered `key`'s question at `now` (M1, M2, M10). It counts as an action on the key (M4, M7).
    public mutating func cardAnswered(_ key: String, at now: Date) {
        acted(key, at: now)
        guard let card = cards.removeValue(forKey: key) else { return }
        let waited = max(0, now.timeIntervalSince(card.shownAt))
        update(now) { day in
            if card.front { Self.insert(Self.rounded(waited), into: &day.m1Front) } else { Self.insert(Self.rounded(waited), into: &day.m1Behind) }
            day.m10Answers += 1
            if waited < Self.quickAnswer { day.m10Quick += 1 }
            day.m2Oldest = max(day.m2Oldest, Self.rounded(waited))
            if waited > Self.longQuestion, !card.countedLong { day.m2Long += 1 }
        }
    }

    /// `key`'s question went with no answer (its agent exited, its tab closed).
    public mutating func cardGone(_ key: String, at now: Date) {
        guard let card = cards.removeValue(forKey: key) else { return }
        let waited = max(0, now.timeIntervalSince(card.shownAt))
        update(now) { day in
            day.m2Oldest = max(day.m2Oldest, Self.rounded(waited))
            if waited > Self.longQuestion, !card.countedLong { day.m2Long += 1 }
        }
    }

    /// A notification went out for `key` at `now` (M4); `helper`: another agent drives it.
    public mutating func alertPosted(_ key: String, helper: Bool, at now: Date) {
        let repeated = alertedThisTurn.contains(key)
        alertedThisTurn.insert(key)
        alertsWaiting[key, default: []].append(now)
        update(now) { day in
            day.m4Alerts += 1
            if repeated { day.m4Duplicates += 1 }
            if helper { day.m4Helper += 1 }
        }
    }

    /// A notice that would have gone out was held because its window was in front (M6).
    public mutating func alertHeld(at now: Date) {
        update(now) { $0.m6Held += 1 }
    }

    /// The user brought `key` in front at `now`: its alerts are acted on (M4); a working agent's glance starts (M7).
    public mutating func focused(_ key: String, working: Bool, at now: Date) {
        settleAlerts(key, at: now)
        if working, glances[key] == nil { glances[key] = false }
    }

    /// The user did something in `key`: typed, sent a prompt, answered.
    public mutating func acted(_ key: String, at now: Date) {
        settleAlerts(key, at: now)
        if glances[key] != nil { glances[key] = true }
    }

    /// `key` went out of sight at `now`: a glance with nothing done is a peek (M7).
    public mutating func left(_ key: String, at now: Date) {
        guard let did = glances.removeValue(forKey: key) else { return }
        if !did { update(now) { $0.m7Peeks += 1 } }
    }

    /// `key`'s turn ended at `now` (M7's turns); its next alert starts a new turn (M4).
    public mutating func turnEnded(_ key: String, at now: Date) {
        alertedThisTurn.remove(key)
        update(now) { $0.m7Turns += 1 }
    }

    /// Agents spent `seconds` blocked on the user, or working, up to `now` (M3).
    public mutating func spent(_ seconds: TimeInterval, blocked: Bool, at now: Date) {
        guard seconds > 0 else { return }
        update(now) { day in
            if blocked { day.m3Blocked += seconds } else { day.m3Working += seconds }
        }
    }

    /// The unread stack at `now`: how many agents are blocked or finished-unread, and how long the oldest has been (M9).
    public mutating func unread(_ count: Int, oldest: TimeInterval, at now: Date) {
        unreadNow = count
        unreadOldestNow = count > 0 ? oldest : 0
        update(now) { day in
            day.m9Unread = max(day.m9Unread, count)
            if count > 0 { day.m9Oldest = max(day.m9Oldest, Self.rounded(oldest)) }
        }
    }

    /// What the needs-you check counted since it was last told (M12).
    public mutating func status(cleared: Int, missed: Int, at now: Date) {
        guard cleared > 0 || missed > 0 else { return }
        update(now) { day in
            day.m12Cleared += max(0, cleared)
            day.m12Missed += max(0, missed)
        }
    }

    /// Counts the questions that have now been open over 5 minutes, once each, and lets alerts too old to be acted on go.
    public mutating func tick(at now: Date) {
        for (key, card) in cards where !card.countedLong && now.timeIntervalSince(card.shownAt) > Self.longQuestion {
            cards[key]?.countedLong = true
            update(now) { $0.m2Long += 1 }
        }
        for (key, times) in alertsWaiting {
            let kept = times.filter { now.timeIntervalSince($0) <= Self.actedWindow }
            alertsWaiting[key] = kept.isEmpty ? nil : kept
        }
    }

    /// `key` went away (its tab closed): its open question goes with no answer, and nothing more of it is joined.
    public mutating func forget(_ key: String, at now: Date) {
        cardGone(key, at: now)
        alertsWaiting[key] = nil
        alertedThisTurn.remove(key)
        glances[key] = nil
    }

    /// Everything counted goes; collecting goes on (Reset).
    public mutating func reset() {
        days = [:]
    }

    /// How long the oldest open question has waited at `now`.
    public func oldestOpen(at now: Date) -> TimeInterval? {
        cards.values.map { now.timeIntervalSince($0.shownAt) }.max()
    }

    // MARK: reading

    /// The local date key for `date` in `calendar`'s time zone.
    public static func dayKey(_ date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The last `count` day keys up to `now`'s, oldest first.
    public func dayKeys(last count: Int, upTo now: Date) -> [String] {
        guard let today = Self.ordinal(Self.dayKey(now, in: calendar)) else { return [] }
        return (0..<max(0, count)).reversed().map { Self.key(ordinal: today - $0) }
    }

    /// The counts of the last `count` days up to `now`, summed (M1's times merged).
    public func total(last count: Int, upTo now: Date) -> Day {
        var sum = Day()
        for key in dayKeys(last: count, upTo: now) {
            guard let day = days[key] else { continue }
            sum.m1Front = Self.merged(sum.m1Front, day.m1Front)
            sum.m1Behind = Self.merged(sum.m1Behind, day.m1Behind)
            sum.m2Long += day.m2Long
            sum.m2Oldest = max(sum.m2Oldest, day.m2Oldest)
            sum.m3Blocked += day.m3Blocked
            sum.m3Working += day.m3Working
            sum.m4Alerts += day.m4Alerts
            sum.m4ActedOn += day.m4ActedOn
            sum.m4Duplicates += day.m4Duplicates
            sum.m4Helper += day.m4Helper
            sum.m6Held += day.m6Held
            sum.m7Peeks += day.m7Peeks
            sum.m7Turns += day.m7Turns
            sum.m9Unread = max(sum.m9Unread, day.m9Unread)
            sum.m9Oldest = max(sum.m9Oldest, day.m9Oldest)
            sum.m10Answers += day.m10Answers
            sum.m10Quick += day.m10Quick
            sum.m12Cleared += day.m12Cleared
            sum.m12Missed += day.m12Missed
        }
        return sum
    }

    /// The value at `fraction` (0.5, 0.9) of sorted `values`, by nearest rank; nil for none.
    public static func percentile(_ fraction: Double, of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let rank = Int((fraction * Double(values.count)).rounded(.up))
        return values[min(values.count, max(1, rank)) - 1]
    }

    /// A share of a whole, nil when there is no whole.
    public static func share(_ part: Double, of whole: Double) -> Double? {
        whole > 0 ? part / whole : nil
    }

    // MARK: the file

    private struct File: Codable {
        var version: Int
        var days: [String: Day]
    }

    /// `~/Library/Application Support/Next Term/attention.json`.
    public static var defaultURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Next Term/attention.json")
    }

    /// The days as JSON: date keys and metric names, nothing else as text.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(File(version: 1, days: days))
    }

    /// Days read from `data`; nothing for a file that does not read. Days past `keptDays` before `now` go.
    public static func decoded(_ data: Data, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> AttentionLog {
        var log = AttentionLog()
        log.calendar = calendar
        if let file = try? JSONDecoder().decode(File.self, from: data) {
            log.days = file.days.filter { ordinal($0.key) != nil }
        }
        log.prune(now: now)
        return log
    }

    /// Writes the days to `url`, readable by this user only.
    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded().write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Drops the days more than `keptDays - 1` before `now`'s.
    public mutating func prune(now: Date) {
        guard let today = Self.ordinal(Self.dayKey(now, in: calendar)) else { return }
        days = days.filter { key, _ in
            guard let day = Self.ordinal(key) else { return false }
            return today - day < Self.keptDays
        }
    }

    // MARK: private

    private mutating func update(_ now: Date, _ change: (inout Day) -> Void) {
        let key = Self.dayKey(now, in: calendar)
        let isNew = days[key] == nil
        var day = days[key] ?? Day()
        change(&day)
        days[key] = day
        if isNew { prune(now: now) }
    }

    private mutating func settleAlerts(_ key: String, at now: Date) {
        guard let times = alertsWaiting.removeValue(forKey: key) else { return }
        let acted = times.filter { now.timeIntervalSince($0) <= Self.actedWindow }.count
        if acted > 0 { update(now) { $0.m4ActedOn += acted } }
    }

    private static func rounded(_ seconds: TimeInterval) -> Double { (seconds * 10).rounded() / 10 }

    private static func insert(_ value: Double, into sorted: inout [Double]) {
        guard sorted.count < timesKept else { return }
        var low = 0, high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] <= value { low = mid + 1 } else { high = mid }
        }
        sorted.insert(value, at: low)
    }

    private static func merged(_ a: [Double], _ b: [Double]) -> [Double] {
        var out: [Double] = []
        out.reserveCapacity(a.count + b.count)
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if j >= b.count || (i < a.count && a[i] <= b[j]) { out.append(a[i]); i += 1 } else { out.append(b[j]); j += 1 }
        }
        return out
    }

    /// A date key as a count of days, for spans between days whatever the time zone; nil for a key that is not one.
    static func ordinal(_ key: String) -> Int? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, key.count == 10, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? utc.timeZone
        guard let date = utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    static func key(ordinal: Int) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? utc.timeZone
        return dayKey(Date(timeIntervalSince1970: TimeInterval(ordinal) * 86_400), in: utc)
    }
}
