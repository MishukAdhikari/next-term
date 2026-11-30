import AppKit
import NextTermCore

/// The app's attention log (plan 050 R23): AttentionLog fed from the notice, answer and tab taps, kept in
/// `attention.json` while Settings › Notifications › Attention is on. Saved at most every 30 s and at quit. Off stops
/// collecting and deletes the file; Reset empties it and collecting goes on.
@MainActor final class AttentionMetrics {
    static let shared = AttentionMetrics()

    /// Where the days are kept. A self-test run keeps its own in a temporary folder, never the user's.
    var url: URL {
        didSet { log = enabled ? Self.read(url) : AttentionLog() }
    }
    private(set) var log: AttentionLog
    /// Read from the defaults at launch and set by the switch (`setEnabled`).
    private(set) var enabled: Bool
    /// Posted when the counts change, for the Settings section; at most once a second.
    static let changed = Notification.Name("NextTermAttentionChanged")

    private var saveScheduled = false
    private var changeScheduled = false
    private var timer: Timer?
    /// The needs-you check's counts already told (M12).
    private var toldStatus = (cleared: 0, missed: 0)
    /// herdr's agents in the unread stack: when each was first seen there (their tabs say no time).
    private var unreadSince: [String: Date] = [:]

    private init() {
        url = SelfTest.isRequested
            ? FileManager.default.temporaryDirectory.appendingPathComponent("next-term-selftest-attention.json") : AttentionLog.defaultURL
        enabled = NotificationSettings(defaults: .standard).attention
        log = AttentionLog()
        if enabled { log = Self.read(url) }
    }

    private static func read(_ url: URL) -> AttentionLog {
        guard let data = try? Data(contentsOf: url) else { return AttentionLog() }
        return AttentionLog.decoded(data)
    }

    /// Starts the minute's look (open questions, the unread stack, the needs-you check).
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { AttentionMetrics.shared.minute() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// One change to the log, when collecting.
    func record(_ change: (inout AttentionLog) -> Void) {
        guard enabled else { return }
        change(&log)
        saveSoon()
        announceSoon()
    }

    /// The switch: off deletes the file and records nothing more.
    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: NotificationSettings.Key.attention)
        enabled = on
        if !on {
            log = AttentionLog()
            try? FileManager.default.removeItem(at: url)
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Reset: the file is emptied, and collecting goes on.
    func reset() {
        log.reset()
        if enabled { save() }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Writes what is counted now (at quit, and the self-test).
    func save() {
        saveScheduled = false
        guard enabled else { return }
        try? log.save(to: url)
    }

    private func saveSoon() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            MainActor.assumeIsolated { if AttentionMetrics.shared.saveScheduled { AttentionMetrics.shared.save() } }
        }
    }

    private func announceSoon() {
        guard !changeScheduled else { return }
        changeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                AttentionMetrics.shared.changeScheduled = false
                NotificationCenter.default.post(name: AttentionMetrics.changed, object: nil)
            }
        }
    }

    /// The minute's look: questions now open over 5 minutes, the unread stack, the needs-you check's new counts.
    func minute(now: Date = Date()) {
        guard enabled, let app = AppDelegate.shared else { return }
        let accuracy = app.statusAccuracy
        let cleared = accuracy.cleared - toldStatus.cleared, missed = accuracy.missCount - toldStatus.missed
        toldStatus = (accuracy.cleared, accuracy.missCount)
        let uptime = TerminalTab.now
        var ages: [TimeInterval] = []
        for tab in app.controllers.flatMap(\.tabs) where !tab.exited && !tab.followsHerdr && tab.status.kind == .agent {
            guard tab.status.question != nil || tab.status.unseen != nil else { continue }
            ages.append(tab.needsSince.map { max(0, uptime - $0) } ?? 0)
        }
        let agents = app.herdrNeedingYou()
        unreadSince = unreadSince.filter { agents.contains($0.key) }
        for agent in agents where unreadSince[agent] == nil { unreadSince[agent] = now }
        ages += unreadSince.values.map { now.timeIntervalSince($0) }
        record { log in
            log.tick(at: now)
            log.status(cleared: max(0, cleared), missed: max(0, missed), at: now)
            log.unread(ages.count, oldest: ages.max() ?? 0, at: now)
        }
    }

    // MARK: the Settings section's words

    /// The last 7 days' values, each a line: the metric's name and its measured value, with no target (KD4).
    func lines(now: Date = Date()) -> [(name: String, value: String)] {
        let week = log.total(last: 7, upTo: now)
        func seconds(_ value: Double?) -> String { value.map(Self.duration) ?? "—" }
        func percent(_ value: Double?) -> String { value.map { "\(Int(($0 * 100).rounded()))%" } ?? "—" }
        let answered = "in front \(seconds(AttentionLog.percentile(0.5, of: week.m1Front))) · \(seconds(AttentionLog.percentile(0.9, of: week.m1Front)))"
            + ", behind \(seconds(AttentionLog.percentile(0.5, of: week.m1Behind))) · \(seconds(AttentionLog.percentile(0.9, of: week.m1Behind)))"
        let open = log.oldestOpen(at: now).map { ", oldest open now \(Self.duration($0))" } ?? ""
        let peeks = week.m7Turns > 0 ? String(format: "%.1f", Double(week.m7Peeks) / Double(week.m7Turns)) : "—"
        return [
            ("Time to answer (p50 · p90)", answered),
            ("Questions open over 5 min", "\(week.m2Long), longest \(seconds(week.m2Oldest > 0 ? week.m2Oldest : nil))" + open),
            ("Blocked on you", percent(AttentionLog.share(week.m3Blocked, of: week.m3Blocked + week.m3Working)) + " of agents’ time"),
            ("Alerts", "\(week.m4Alerts), acted on within 10 min \(percent(AttentionLog.share(Double(week.m4ActedOn), of: Double(week.m4Alerts))))"
                + ", repeats \(week.m4Duplicates), from helper agents \(percent(AttentionLog.share(Double(week.m4Helper), of: Double(week.m4Alerts))))"),
            ("Held while in front", "\(week.m6Held)"),
            ("Peeks per turn", peeks),
            ("Unread at once", "now \(log.unreadNow), most \(week.m9Unread), oldest \(seconds(week.m9Oldest > 0 ? week.m9Oldest : nil))"),
            ("Approvals under 1.5 s", "\(week.m10Quick) of \(week.m10Answers)"),
            ("Status check", "\(week.m12Cleared) cleared in time, \(week.m12Missed) missed"),
        ]
    }

    /// Alerts each of the last 7 days, oldest first, as a bar line (▁ to █), with the counts for VoiceOver.
    func trend(now: Date = Date()) -> (bars: String, counts: [Int]) {
        let counts: [Int] = log.dayKeys(last: 7, upTo: now).map { log.days[$0]?.m4Alerts ?? 0 }
        let top = counts.max() ?? 0
        let marks: [Character] = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
        let bars = String(counts.map { count -> Character in
            guard top > 0 else { return marks[0] }
            return marks[min(marks.count - 1, Int((Double(count) / Double(top) * Double(marks.count - 1)).rounded()))]
        })
        return (bars, counts)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return seconds < 10 ? String(format: "%.1f s", seconds) : "\(Int(seconds.rounded())) s" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded())) min" }
        return String(format: "%.1f h", seconds / 3600)
    }
}
