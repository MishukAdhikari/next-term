import AppKit
import Darwin
import NextTermCore

/// How full each local Claude Code and Codex tab's context is (`AgentUsage`), read every few seconds from the transcript
/// its own screen writes: its tail when first found, then only what was appended (an `AgentFileTail` folding the
/// records into the usage line). A tab whose chat view is open is read by its chat's feed instead, whose tail folds the
/// usage line too, so the file is decoded once (plan 050 R29). The tab shows it as a small gauge after its title and in
/// its tooltip; `list_tabs` gives it as `context`. Started by the first tab that asks; stopped when no agent tab is left.
@MainActor
final class AgentUsageWatch {
    static let shared = AgentUsageWatch()

    static let interval: TimeInterval = 5
    /// Whose `~/.claude` and `~/.codex` are read: the self-test's own home instead of the user's.
    var home = NSHomeDirectory()

    /// By tab id.
    private(set) var usage: [UUID: AgentUsage] = [:]
    /// The transcript last read for a tab, and where its reading is.
    private var read: [UUID: (path: String, tail: AgentFileTail)] = [:]
    /// A Claude session's transcript path, once found (a look through the project folders).
    private var claudePaths: [String: String] = [:]
    private var timer: Timer?
    private var busy = false

    private init() {}

    /// Starts the polling when a tab asks: the first time, and again after a poll found no agent tab and stopped it.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { AgentUsageWatch.shared.poll() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    private struct Probe: Sendable {
        let tab: UUID
        let kind: AgentTranscript.Kind
        let agent: AgentKind
        let pid: Int32
        let resumed: String?
        let known: (path: String, tail: AgentFileTail)?
        let home: String
    }

    private struct Found: Sendable {
        let tab: UUID
        let path: String?
        let tail: AgentFileTail?
        let claudeID: String?
    }

    func poll() {
        guard !busy, let app = AppDelegate.shared else { return }
        var probes: [Probe] = []
        var live = Set<UUID>()
        var agents = false
        var changed = false
        for tab in app.controllers.flatMap(\.tabs) {
            // Any local agent counts, as it does for contextUsage, so a tab that asks never restarts a clock this stops.
            if tab.localAgent != nil { agents = true }
            guard let agent = tab.localAgent, let kind = AgentTranscript.Kind(agent: agent.rawValue) else { continue }
            let pid = tcgetpgrp(tab.view.process.childfd)
            guard pid > 0 else { continue }
            live.insert(tab.id)
            // The chat's feed reads this file already, and folds the usage line as it does.
            if let feed = LiveChatWatch.existingFeed(tab.id), feed.path != nil, feed.agent == kind {
                read[tab.id] = nil
                if let found = feed.usage, usage[tab.id] != found { usage[tab.id] = found; changed = true }
                continue
            }
            probes.append(Probe(tab: tab.id, kind: kind, agent: agent, pid: pid, resumed: agent.resumedID(in: tab.status.command),
                                known: read[tab.id], home: home))
        }
        for id in Array(usage.keys) where !live.contains(id) { usage[id] = nil }
        for id in Array(read.keys) where !live.contains(id) { read[id] = nil }
        // No agent tab left: the clock stops, and the next tab that asks for its usage (contextUsage) starts it again.
        if !agents {
            timer?.invalidate()
            timer = nil
        }
        if changed { app.controllers.forEach { $0.refresh() } }
        guard !probes.isEmpty else { return }
        busy = true
        let paths = claudePaths
        Task.detached(priority: .utility) {
            let found = probes.map { Self.look($0, claudePaths: paths) }
            await MainActor.run { AgentUsageWatch.shared.take(found) }
        }
    }

    private func take(_ found: [Found]) {
        busy = false
        var changed = false
        for item in found {
            if let claudeID = item.claudeID, let path = item.path { claudePaths[claudeID] = path }
            guard let path = item.path else {
                if usage[item.tab] != nil { usage[item.tab] = nil; changed = true }
                read[item.tab] = nil
                continue
            }
            guard let tail = item.tail else { continue }
            read[item.tab] = (path, tail)
            let new = tail.projection(AgentUsage.Fold.self)?.usage
            if usage[item.tab] != new { usage[item.tab] = new; changed = true }
        }
        if claudePaths.count > 200 { claudePaths.removeAll() }
        if changed { AppDelegate.shared?.controllers.forEach { $0.refresh() } }
    }

    nonisolated private static func look(_ probe: Probe, claudePaths: [String: String]) -> Found {
        let found = transcriptPath(kind: probe.kind, agent: probe.agent, pid: probe.pid, resumed: probe.resumed, home: probe.home,
                                   claudePaths: claudePaths)
        let claudeID = found.claudeID
        guard let path = found.path else { return Found(tab: probe.tab, path: nil, tail: nil, claudeID: claudeID) }
        // The same file: only what it gained. A new one: its tail first.
        var tail = probe.known.flatMap { $0.path == path ? $0.tail : nil }
            ?? AgentFileTail(format: probe.kind, start: .last(AgentTranscript.tailBytes), projections: [AgentUsage.Fold(format: probe.kind)])
        tail.read(path: path)
        return Found(tab: probe.tab, path: path, tail: tail, claudeID: claudeID)
    }

    /// The transcript a running agent writes: Claude Code's from its session id (its own record of the process, else the
    /// id the tab's line resumed), Codex's rollout from the files its processes have open. Shared with the live chat
    /// (LiveChatWatch). `claudePaths`: paths already found, by session id.
    nonisolated static func transcriptPath(kind: AgentTranscript.Kind, agent: AgentKind, pid: Int32, resumed: String?, home: String,
                                           claudePaths: [String: String] = [:]) -> (path: String?, claudeID: String?) {
        switch kind {
        case .claude:
            guard let id = AgentSessions.sessionID(of: agent, pid: pid, home: home) ?? resumed else { return (nil, nil) }
            if let known = claudePaths[id], FileManager.default.fileExists(atPath: known) { return (known, id) }
            let environment = home == NSHomeDirectory() ? ProcessInfo.processInfo.environment : [:]
            if case .success(let only) = AgentTranscript.only(AgentTranscript.candidates(.claude(id: id), home: home, environment: environment)) {
                return (only, id)
            }
            return (nil, id)
        case .codex:
            for member in ProcessInspector.family(of: pid).prefix(12) {
                if let rollout = ProcessInspector.openFiles(of: member).first(where: { AgentLocation.isCodexRollout($0, home: home) }) {
                    return (rollout, nil)
                }
            }
            return (nil, nil)
        case .commandCode, .opencode:
            // Found by its folder instead (LiveChat.commandCodeFile, LiveChat.Opencode.locate).
            return (nil, nil)
        }
    }
}

extension TerminalTab {
    /// How full this agent's context is, when Next Term has read it (local Claude Code and Codex tabs).
    var contextUsage: AgentUsage? {
        let agent = localAgent != nil
        let id = id
        return MainActor.assumeIsolated {
            let watch = AgentUsageWatch.shared
            if agent { watch.start() }
            return watch.usage[id]
        }
    }
}

/// The small gauge after an agent tab's title: an arc filled as far as its context is, amber from
/// `AgentUsage.warnPercent`.
final class ContextGaugeView: NSView {
    static let size: CGFloat = 11
    private let track = CAShapeLayer()
    private let fill = CAShapeLayer()

    var usage: AgentUsage? {
        didSet {
            guard usage != oldValue else { return }
            isHidden = usage == nil
            apply()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for shape in [track, fill] {
            shape.fillColor = nil
            shape.lineWidth = 2
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        isHidden = true
        setAccessibilityElement(false) // the tab's own help says it
        // A theme chosen in Settings keeps the look light or dark, so no appearance change reaches this view: its
        // rings take the new theme's colours here.
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: ThemeWatch.didChange, object: nil)
    }

    @objc private func themeChanged() { apply() }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let path = CGMutablePath()
        let inset = bounds.insetBy(dx: 1, dy: 1)
        // From twelve o'clock, clockwise (the view is not flipped: angles run counter-clockwise from three).
        path.addArc(center: CGPoint(x: inset.midX, y: inset.midY), radius: inset.width / 2, startAngle: .pi / 2,
                    endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [track, fill] {
            shape.frame = bounds
            shape.path = path
        }
        apply()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply()
    }

    private func apply() {
        guard let usage else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Theme.appearance(of: self).performAsCurrentDrawingAppearance {
            track.strokeColor = Theme.textDim.withAlphaComponent(0.3).cgColor
            fill.strokeColor = (usage.percent >= AgentUsage.warnPercent ? Theme.system(.orange) : Theme.textDim).cgColor
        }
        fill.strokeEnd = CGFloat(usage.percent) / 100
        CATransaction.commit()
    }

    /// For the self-test.
    var shownPercent: Int? { isHidden ? nil : usage?.percent }
}
