import AppKit
import NextTermCore

#if DEBUG
/// What the windows' clock and the agents' places cost (WindowTicker, AgentPlaces), counted by the idle-power part.
enum PowerCounts {
    nonisolated(unsafe) static var beats = 0
    nonisolated(unsafe) static var placeLooks = 0
    nonisolated(unsafe) static var worktreeLists = 0
}

/// NEXTTERM_SELFTEST_ONLY=idlePower: four stand-in agents waiting at their prompts in a repository with 24 worktrees, then
/// NEXTTERM_IDLE_SECONDS (default 70) of nothing, for `top` to measure from outside once `<report>.ready` appears (it
/// holds the app's pid). Counts the beats, the looks where agents work and git's worktree lists meanwhile.
extension SelfTest {
    static func idlePowerChecks(_ c: TerminalWindowController) async {
        guard let app = AppDelegate.shared, let git = GitRunner.locateGit() else { return check(false, "idle power: git found") }
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-idle-\(getpid())"
        try? fm.removeItem(atPath: base)
        let repo = base + "/repo", bin = base + "/bin"
        for folder in [repo, bin] { try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(atPath: base) }
        func sh(_ args: [String]) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: git)
            p.arguments = ["-C", repo, "-c", "user.name=T", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        }
        sh(["init", "-q"])
        try? "hi\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        sh(["add", "a.txt"])
        sh(["commit", "-qm", "One"])
        for n in 1...24 { sh(["worktree", "add", "-q", "-b", "wt-\(n)", base + "/wt-\(n)"]) }
        // A stand-in agent waiting at its prompt: it draws the prompt once, then prints nothing.
        let script = "#!/bin/sh\n\(stopsOnCtrlC)\nprintf '> '\nwhile true; do \(standInWait("3600")); done\n"
        fm.createFile(atPath: bin + "/claude", contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        let holder = app.openWindow(directory: repo, project: canonicalPath(repo))
        var tabs: [TerminalTab] = holder.tabs
        while tabs.count < 4 { tabs.append(holder.addTab(directory: base + "/wt-\(tabs.count)")) }
        defer { for tab in tabs { tab.view.send(txt: "\u{03}") } }
        for tab in tabs {
            _ = await wait(20) { tab.status.integrated }
            tab.view.send(txt: "PATH=\(ShellQuote.quote(bin)):$PATH claude\r")
        }
        let started: Bool = await wait(20) { tabs.allSatisfy { $0.status.running && $0.status.kind == .agent } }
        await pause(20) // startup settles: the agents' first look, their done, the pace
        let seconds: Double = Double(ProcessInfo.processInfo.environment["NEXTTERM_IDLE_SECONDS"] ?? "") ?? 70
        let counts: (Int, Int, Int) = (PowerCounts.beats, PowerCounts.placeLooks, PowerCounts.worktreeLists)
        if let report = reportPath { try? String(getpid()).write(toFile: report + ".ready", atomically: true, encoding: .utf8) }
        await pause(seconds)
        let beats: Int = PowerCounts.beats - counts.0, looks: Int = PowerCounts.placeLooks - counts.1, lists: Int = PowerCounts.worktreeLists - counts.2
        note("idle power: in \(Int(seconds)) s, \(beats) beats of the windows' clock (pace \(WindowTicker.shared.pace.map { String($0.rawValue) } ?? "none")), "
             + "\(looks) looks where agents work, \(lists) git worktree lists; states \(tabs.map(\.status.state.rawValue))")
        check(started, "idle power: four stand-in agents wait at their prompts", "\(tabs.map { ($0.status.running, $0.status.kind) })")
    }
}
#endif
