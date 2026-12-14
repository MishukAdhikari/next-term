import AppKit
import NextTermCore

/// list_worktrees and remove_worktrees (WorktreeListing has what they say). Each repository is read on its own, never
/// through a window's branch popup, and what decides a removal is read again at the moment it is decided: the facts
/// are those Remove Worktree… reads (GitActions.removalFacts), and the removal is the one Close and Remove Worktree
/// runs, from the main checkout, never forced.
@MainActor
enum WorktreesMCPControl {
    typealias Reply = MCPControl.Reply

    // MARK: list_worktrees

    static func list(_ arguments: [String: Any], reply: @escaping Reply) {
        guard let git = GitWriter.git else { return reply(MCPControl.fail("Git is not installed.")) }
        let named = (arguments["folder"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let folders: [String]
        if let named {
            guard let folder = folder(named: named) else {
                return reply(MCPControl.fail("No folder or open project “\(named)”: give a folder's absolute path, or an open project's name (list_projects)."))
            }
            folders = [folder]
        } else {
            folders = openProjects
            if folders.isEmpty { return reply(MCPControl.ok(["repositories": [[String: Any]](), "note": "No project is open: give folder."])) }
        }
        let sizes = arguments["sizes"] as? Bool ?? false
        Task { @MainActor in
            var repositories: [[String: Any]] = [], seen: Set<String> = [], outside: [String] = []
            for folder in folders {
                guard let model = await read(folder, git: git) else {
                    outside.append(folder)
                    continue
                }
                guard seen.insert(canonicalPath(model.commonDir)).inserted else { continue }
                repositories.append(await repository(model, sizes: sizes))
            }
            if repositories.isEmpty, named != nil { return reply(MCPControl.fail("Not in a git repository: \(folders[0])")) }
            var answer: [String: Any] = ["repositories": repositories]
            if !outside.isEmpty { answer["not_git"] = outside }
            reply(MCPControl.ok(answer))
        }
    }

    /// The open projects' folders, each once.
    private static var openProjects: [String] {
        var folders: [String] = []
        for folder in AppDelegate.shared.controllers.filter({ !$0.hasClosed }).compactMap(\.project) where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders
    }

    /// An absolute folder (~ expanded) that exists, or an open project by its folder's name.
    private static func folder(named raw: String) -> String? {
        let path = (raw as NSString).expandingTildeInPath
        if path.hasPrefix("/") {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue ? path : nil
        }
        return openProjects.first { ($0 as NSString).lastPathComponent == raw }
    }

    private static func read(_ folder: String, git: String) async -> BranchModel? {
        await Task.detached(priority: .userInitiated) { BranchModel.read(at: folder, git: git) }.value
    }

    private static func repository(_ model: BranchModel, sizes: Bool) async -> [String: Any] {
        let tabs = tabsByWorktree(model)
        var entries: [[String: Any]] = []
        for worktree in model.worktrees where !worktree.isBare {
            let isMain = model.isMainCheckout(worktree)
            var facts = WorktreeRemoval.Facts(isMain: isMain)
            if let row = BranchPopupController.worktreeRow(at: worktree.path, in: model) {
                facts = await removalFacts(row, in: model)
            }
            let upstream = worktree.branch.flatMap { model.local($0) }
            let bytes = sizes && !worktree.isPrunable ? await size(of: worktree.path) : nil
            entries.append(WorktreeListing.entry(worktree, isMain: isMain, facts: facts, upstream: upstream,
                                                 tabs: tabs[canonicalPath(worktree.path)] ?? [], bytes: bytes))
        }
        let place = model.mainCheckout ?? model.root
        var shown: [String: Any] = ["repository": place, "worktrees": entries]
        if let free = diskFree(place) {
            shown["disk_free_bytes"] = free
            shown["disk_free"] = WorktreeListing.size(free)
        }
        return shown
    }

    private static func removalFacts(_ row: BranchPopupController.WorktreeRow, in model: BranchModel) async -> WorktreeRemoval.Facts {
        await withCheckedContinuation { done in
            GitActions.removalFacts(row, in: model, countUnpushed: true) { facts, _ in done.resume(returning: facts) }
        }
    }

    /// The tabs on this Mac in each worktree of `model`, by its canonical path: a tab whose folder is there, or whose
    /// agent works there (its folder, or the record of where it writes).
    private static func tabsByWorktree(_ model: BranchModel) -> [String: [WorktreeListing.TabIn]] {
        let places = AgentPlaces.shared.places
        var found: [String: [WorktreeListing.TabIn]] = [:]
        let local = AppDelegate.shared.controllers.filter { !$0.hasClosed }.flatMap(\.tabs).filter { $0.remote == nil }
        for tab in local {
            let agent = tab.status.running && tab.status.kind == .agent
            var folders = [tab.liveDirectory]
            if agent {
                folders.append(AgentPlaces.shared.agentFolder(of: tab))
                if let checkout = places[tab.id.uuidString]?.checkout.path { folders.append(checkout) }
            }
            let paths = Set(folders.compactMap { model.worktree(containing: $0).map { canonicalPath($0.path) } })
            let shown = WorktreeListing.TabIn(id: tab.id.uuidString.lowercased(), title: tab.title,
                                              program: tab.status.running ? tab.status.program : nil, agent: agent)
            for path in paths { found[path, default: []].append(shown) }
        }
        return found
    }

    /// The space a folder takes on disk, every file in it counted (ignored ones too), read off the main thread.
    private static func size(of folder: String) async -> Int64? {
        await Task.detached(priority: .utility) { () -> Int64? in
            let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
            guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: keys) else { return nil }
            var total: Int64 = 0
            while let url = walk.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
            return total
        }.value
    }

    private static func diskFree(_ folder: String) -> Int64? {
        try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    // MARK: remove_worktrees

    private struct Request {
        let path: String
        let model: BranchModel
        let row: BranchPopupController.WorktreeRow
        var key: String { canonicalPath(row.worktree.path) }
    }

    static func remove(_ arguments: [String: Any], caller: TerminalTab?, requester: String?, connection: String?, reply: @escaping Reply) {
        guard let git = GitWriter.git else { return reply(MCPControl.fail("Git is not installed.")) }
        let paths: [String]
        switch WorktreeListing.requested(arguments["paths"]) {
        case .failure(let refusal): return reply(MCPControl.fail(refusal.text))
        case .success(let given): paths = given
        }
        Task { @MainActor in
            var stayed: [[String: Any]] = [], requests: [Request] = []
            for path in paths {
                // A folder already gone is read from the one around it, as git still lists it.
                var model = await read(path, git: git)
                if model == nil { model = await read((path as NSString).deletingLastPathComponent, git: git) }
                guard let model, let row = BranchPopupController.worktreeRow(at: path, in: model) else {
                    stayed.append(["path": path, "why": "Git lists no worktree there."])
                    continue
                }
                if model.isMainCheckout(row.worktree) {
                    stayed.append(["path": path, "why": "It is the repository’s main checkout."])
                    continue
                }
                requests.append(Request(path: path, model: model, row: row))
            }
            // Weighed as the bulk removal weighs them: each with its nested worktrees left out; one whose nested
            // worktrees don't all go stays, and the rest go deepest first.
            var weighed: [(path: String, verdict: WorktreeRemoval.Verdict, nested: [String])] = []
            var facts: [String: WorktreeRemoval.Facts] = [:]
            for request in requests {
                let read = await removalFacts(request.row, in: request.model)
                var alone = read
                alone.nested = []
                facts[request.key] = read
                weighed.append((request.key, WorktreeRemoval.verdict(alone), GitActions.nestedWorktrees(of: request.row.worktree, in: request.model)))
            }
            let going = WorktreeRemoval.Bulk.going(weighed)
            for request in requests where !going.contains(request.key) {
                let why = facts[request.key].map { WorktreeListing.standing($0).whyNot } ?? []
                stayed.append(["path": request.path, "why": why.isEmpty ? "It can’t go now." : why.joined(separator: " ")])
            }
            let byKey = Dictionary(requests.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            let ordered = going.compactMap { byKey[$0] }
            guard !ordered.isEmpty else { return reply(MCPControl.ok(["removed": [[String: Any]](), "stayed": stayed])) }
            let candidates = ordered.map { request in
                let w = request.row.worktree
                return WorktreeRemoval.Bulk.Candidate(path: w.path, branch: w.branch, head: w.head, isMissing: w.isPrunable,
                                                      unpushedCommits: facts[request.key]?.unpushedCommits ?? 0)
            }
            let question = WorktreeRemoval.Bulk.question(candidates)
            let staying = stayed.isEmpty ? "" : "\n\n\(stayed.count) more stay\(stayed.count == 1 ? "s" : ""): they can’t go now."
            let ask = MCPWriteControl.Ask(title: "An agent asks to remove \(ordered.count) worktree\(ordered.count == 1 ? "" : "s")",
                                          details: question.info + staying, approveTitle: question.buttons[0])
            // Asked on the Mac whatever a remote connection's grant: folders are deleted.
            let context = MCPWriteControl.context(arguments, caller: caller, approval: .askOnMac, requester: requester, connection: connection)
            MCPWriteControl.approve(ask, context, reply: reply) { _, window in
                window?.finish()
                removeInTurn(ordered, removed: [], stayed: stayed, reply: reply)
            }
        }
    }

    /// One after the other, as Remove N Worktrees That Can Go… does: just before each, what Next Term sees itself is
    /// read again (a tab, a window or an agent that came since the question, a nested worktree still there).
    private static func removeInTurn(_ left: [Request], removed: [[String: Any]], stayed: [[String: Any]], reply: @escaping Reply) {
        guard let request = left.first else {
            var answer: [String: Any] = ["removed": removed, "stayed": stayed]
            if let place = removed.isEmpty ? nil : lastRepository, let free = diskFree(place) {
                answer["disk_free_bytes"] = free
                answer["disk_free"] = WorktreeListing.size(free)
            }
            return reply(MCPControl.ok(answer))
        }
        let next = { (removed: [[String: Any]], stayed: [[String: Any]]) in
            removeInTurn(Array(left.dropFirst()), removed: removed, stayed: stayed, reply: reply)
        }
        let w = request.row.worktree, model = request.model
        if let why = WorktreeRemoval.refusals(GitActions.ownFacts(request.row, in: model).facts).first {
            return next(removed, stayed + [["path": request.path, "why": why]])
        }
        let main = model.mainCheckout ?? model.commonDir
        lastRepository = main
        let steps = [WorktreeRemoval.arguments(path: w.path)]
        let places = [w.path, canonicalPath(w.path)]
        AgentPlaces.shared.noteOwnGit(steps, in: main)
        GitWriter.shared.run("Remove worktree \((w.path as NSString).lastPathComponent)", in: main, repository: model.commonDir, steps: steps) { result in
            AgentPlaces.shared.noteOwnGit(steps, in: main)
            guard result.ok else {
                return next(removed, stayed + [["path": request.path, "why": WorktreeRemoval.Bulk.reason(gitOutput: result.output)]])
            }
            AppDelegate.shared.forgetRecentProjects(under: places)
            var gone: [String: Any] = ["path": request.path]
            if let branch = w.branch { gone["branch_kept"] = branch }
            if w.isPrunable { gone["forgot"] = true }
            next(removed + [gone], stayed)
        }
    }

    /// The main checkout of the last removal, for the space left after.
    private static var lastRepository: String?
}
