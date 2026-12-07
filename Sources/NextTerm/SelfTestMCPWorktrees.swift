import AppKit
import NextTermCore

/// list_worktrees and remove_worktrees over the MCP, in a repository of its own with a remote: each worktree's state
/// (main, can_go, why_not for changes and for a window open on it, the window's tab by id, size and free space when
/// asked); a decline removes nothing; an approval removes only those that can go, a nested one before the one around
/// it, keeps their branches, and says why the rest stayed.
extension SelfTest {
    static func mcpWorktreeChecks() async {
        guard let git = GitRunner.locateGit(), let app = AppDelegate.shared else { return note("MCP worktrees: skipped, no git") }
        guard MCPControlServer.shared.isRunning, let mcp = MCPTestClient(socket: MCPControlServer.shared.path) else {
            return check(false, "MCP worktrees: the control socket is up")
        }
        defer { mcp.close() }
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-mcpwt-\(getpid())"
        try? fm.removeItem(atPath: base)
        let repo = base + "/app", remote = base + "/remote.git"
        let clean = base + "/app-wt-clean", dirty = base + "/app-wt-dirty", open = base + "/app-wt-open", spare = base + "/app-wt-spare"
        let outer = base + "/app-wt-outer", inner = outer + "/.claude/worktrees/inner"
        try? fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
        @discardableResult func sh(_ args: String...) -> String { gitOutput(git, repo, args) }
        try? "one\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        try? ".claude/\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8) // as agents' worktrees are
        sh("init", "-q", "-b", "main")
        sh("add", "-A")
        sh("commit", "-q", "-m", "start")
        sh("init", "-q", "--bare", remote)
        sh("remote", "add", "origin", remote)
        sh("push", "-q", "origin", "main")
        for (path, branch) in [(clean, "wt/clean"), (dirty, "wt/dirty"), (open, "wt/open"), (spare, "wt/spare"), (outer, "wt/outer"), (inner, "wt/inner")] {
            sh("worktree", "add", "-q", "-b", branch, path)
            sh("push", "-q", "-u", "origin", branch)
        }
        try? "changed\n".write(toFile: dirty + "/a.txt", atomically: true, encoding: .utf8)
        let project = app.openWindow(directory: repo, project: repo), there = app.openWindow(directory: open, project: open)
        defer {
            for w in [project, there] where !w.hasClosed { w.window?.close() }
            for path in [inner, outer, clean, dirty, open, spare] { sh("worktree", "remove", "--force", path) }
            try? fm.removeItem(atPath: base)
        }
        guard let openTab = there.activeTab, await wait(20, { openTab.status.integrated }) else {
            return check(false, "MCP worktrees: a tab in the open worktree starts")
        }
        _ = await mcp.call(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "selftest", "version": "1"]])
        var nextID = 1
        func tool(_ name: String, _ arguments: [String: Any], timeout: Double = 60) async -> (json: [String: Any]?, text: String, isError: Bool) {
            nextID += 1
            let reply = await mcp.call(nextID, "tools/call", ["name": name, "arguments": arguments], timeout: timeout)
            let result = reply?["result"] as? [String: Any]
            let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "(no answer: \(reply ?? [:]))"
            return ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], text, result?["isError"] as? Bool ?? true)
        }

        // What each worktree holds.
        let listed = await tool("list_worktrees", ["folder": repo, "sizes": true])
        let repository = (listed.json?["repositories"] as? [[String: Any]])?.first
        let entries = repository?["worktrees"] as? [[String: Any]] ?? []
        func entry(_ path: String) -> [String: Any]? { entries.first { canonicalPath($0["path"] as? String ?? "") == canonicalPath(path) } }
        let parts: [(String, Bool)] = [
            ("main", entry(repo)?["main"] as? Bool == true && entry(repo)?["can_go"] as? Bool == false),
            ("clean goes", entry(clean)?["can_go"] as? Bool == true && entry(clean)?["branch"] as? String == "wt/clean"),
            ("upstream", entry(clean)?["upstream"] as? String == "origin/wt/clean"),
            ("dirty stays", entry(dirty)?["can_go"] as? Bool == false
                && ((entry(dirty)?["why_not"] as? [String])?.first?.contains("uncommitted change") ?? false)),
            ("open stays", entry(open)?["can_go"] as? Bool == false && (entry(open)?["windows"] as? [String])?.isEmpty == false),
            ("its tab", (entry(open)?["tabs"] as? [[String: Any]])?.contains { $0["id"] as? String == openTab.id.uuidString.lowercased() } == true),
            ("outer holds inner", entry(outer)?["can_go"] as? Bool == false),
            ("sizes", (entry(clean)?["size_bytes"] as? Int ?? 0) > 0 && entry(clean)?["size"] is String),
            ("disk_free", (repository?["disk_free_bytes"] as? Int ?? 0) > 0),
        ]
        check(!listed.isError && parts.allSatisfy(\.1), "MCP worktrees: list_worktrees gives each worktree's state, tabs, size and the space left",
              "not: " + parts.filter { !$0.1 }.map(\.0).joined(separator: ", ") + " | " + listed.text)
        let all = await tool("list_worktrees", [:])
        let repositories = (all.json?["repositories"] as? [[String: Any]] ?? []).compactMap { $0["repository"] as? String }.map(canonicalPath)
        check(repositories.contains(canonicalPath(repo)), "MCP worktrees: with no folder, every open project's repository", all.text.prefix(300).description)

        // A decline removes nothing.
        Task { @MainActor in
            if await wait(30, { MCPWriteControl.pending?.window != nil }) { MCPWriteControl.pending?.window?.declineButton.performClick(nil) }
        }
        let declined = await tool("remove_worktrees", ["paths": [spare]])
        check(declined.isError && fm.fileExists(atPath: spare), "MCP worktrees: a declined remove_worktrees removes nothing", declined.text)

        // Approved: only those that can go, the nested one first, branches kept.
        var asked = ""
        Task { @MainActor in
            if await wait(30, { MCPWriteControl.pending?.window != nil }) {
                asked = MCPWriteControl.pending?.holder.title ?? ""
                MCPWriteControl.pending?.window?.approveButton.performClick(nil)
            }
        }
        let removed = await tool("remove_worktrees", ["paths": [clean, dirty, open, outer, inner, base + "/nowhere"]], timeout: 120)
        let gone = (removed.json?["removed"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }.map(canonicalPath)
        let stayed = (removed.json?["stayed"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }.map(canonicalPath)
        let branches = sh("branch", "--list", "wt/*")
        let outcome: [(String, Bool)] = [
            ("asked once", asked.contains("remove 3 worktrees")),
            ("removed", gone == [inner, clean, outer].map(canonicalPath) || gone == [inner, outer, clean].map(canonicalPath)),
            ("inner first", gone.firstIndex(of: canonicalPath(inner)) ?? 9 < gone.firstIndex(of: canonicalPath(outer)) ?? 0),
            ("stayed", Set(stayed) == Set([dirty, open, base + "/nowhere"].map(canonicalPath))),
            ("folders", !fm.fileExists(atPath: clean) && !fm.fileExists(atPath: outer) && fm.fileExists(atPath: dirty) && fm.fileExists(atPath: open)),
            ("branches kept", ["wt/clean", "wt/outer", "wt/inner"].allSatisfy(branches.contains)),
            ("disk_free", (removed.json?["disk_free_bytes"] as? Int ?? 0) > 0),
        ]
        check(!removed.isError && outcome.allSatisfy(\.1),
              "MCP worktrees: remove_worktrees asks once, removes those that can go (nested first), keeps their branches, says why the rest stay",
              "not: " + outcome.filter { !$0.1 }.map(\.0).joined(separator: ", ") + " | asked: \(asked) | " + removed.text)
    }
}
