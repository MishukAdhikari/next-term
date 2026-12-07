import Foundation

/// list_worktrees and remove_worktrees: an agent sees each repository's worktrees as Next Term weighs them (what is
/// open in each, its changes, whether it can go and why not, its size on disk and the space left), and removes the
/// ones that can go through the same rules as Remove N Worktrees That Can Go…: weighed again just before each goes,
/// never forced, never a branch deleted, after one question on the Mac.
extension MCPServer {
    static let worktreeTools: [Tool] = [
        Tool(name: "list_worktrees", title: "List worktrees",
             description: "The git worktrees of the open projects' repositories (or folder's): branch, upstream, changed_files, the tabs (id) and windows in each, and can_go, or why_not (a tab, agent or window in it, changes, a lock, a nested worktree). sizes: true adds size on disk. Each repository has disk_free. Changes nothing.",
             inputSchema: #"{"type": "object", "properties": {"folder": {"type": "string", "description": "A folder in a repository, or an open project's name. Default: every open project."}, "sizes": {"type": "boolean", "description": "Default false."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 120),
        Tool(name: "remove_worktrees", title: "Remove worktrees",
             description: "Removes linked worktrees that can go (list_worktrees' can_go), each weighed again first: one that can't stays, with why. Never forced; branches stay. The user is asked once on the Mac. Answers removed, stayed and disk_free.",
             inputSchema: #"{"type": "object", "properties": {"paths": {"type": "array", "items": {"type": "string"}, "minItems": 1, "maxItems": 50, "description": "Folders, as list_worktrees gives them."}, \#(reasonArgument)}, "required": ["paths"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 300),
    ]
}

/// What list_worktrees and remove_worktrees say of a worktree, made from what the app read (pure, so it is tested).
public enum WorktreeListing {
    /// A tab in a worktree, as list_worktrees names it.
    public struct TabIn: Equatable, Sendable {
        public let id: String
        public let title: String
        public let program: String?
        public let agent: Bool
        public init(id: String, title: String, program: String?, agent: Bool) {
            self.id = id
            self.title = title
            self.program = program
            self.agent = agent
        }
    }

    /// Whether remove_worktrees would remove it now, and every reason it would not: those Remove Worktree… gives, and
    /// for a folder already gone, the commit on no branch that would go with git's record of it.
    public static func standing(_ facts: WorktreeRemoval.Facts) -> (canGo: Bool, whyNot: [String]) {
        let verdict = WorktreeRemoval.verdict(facts)
        if WorktreeRemoval.Bulk.canGo(verdict) { return (true, []) }
        var why = WorktreeRemoval.refusals(facts)
        if case let .forget(losing?) = verdict {
            why.append("Its folder is gone, and its commit \(losing) is on no branch or tag: forgetting it would lose that commit. Make a branch at \(losing) first.")
        }
        return (false, why)
    }

    /// One worktree's entry. `upstream`: its branch's, with ahead and behind; `bytes`: its size on disk, when asked.
    public static func entry(_ worktree: Worktree, isMain: Bool, facts: WorktreeRemoval.Facts, upstream: BranchRef?, tabs: [TabIn],
                             bytes: Int64?) -> [String: Any] {
        var entry: [String: Any] = ["path": worktree.path]
        if let branch = worktree.branch { entry["branch"] = branch } else if let head = worktree.head { entry["detached_at"] = String(head.prefix(7)) }
        if isMain { entry["main"] = true }
        if worktree.isPrunable { entry["missing"] = true }
        if let lock = worktree.lockReason { entry["locked"] = lock.isEmpty ? true : lock as Any }
        if let ref = upstream, let name = ref.upstream {
            entry["upstream"] = name
            if ref.upstreamGone { entry["upstream_gone"] = true } else {
                entry["ahead"] = ref.ahead
                entry["behind"] = ref.behind
            }
        }
        if !worktree.isPrunable { entry["changed_files"] = facts.changedFiles }
        if !tabs.isEmpty {
            entry["tabs"] = tabs.map { tab -> [String: Any] in
                var shown: [String: Any] = ["id": tab.id, "title": tab.title]
                if let program = tab.program { shown["program"] = program }
                if tab.agent { shown["agent"] = true }
                return shown
            }
        }
        if !facts.windows.isEmpty { entry["windows"] = facts.windows }
        if isMain {
            entry["can_go"] = false
        } else {
            let (canGo, whyNot) = standing(facts)
            entry["can_go"] = canGo
            if !whyNot.isEmpty { entry["why_not"] = whyNot }
            if canGo, facts.unpushedCommits > 0 { entry["unpushed_commits"] = facts.unpushedCommits }
        }
        if let bytes {
            entry["size_bytes"] = bytes
            entry["size"] = size(bytes)
        }
        return entry
    }

    /// "4.2 GB", "310 MB", "12 KB", as Finder counts (1000 to a kilobyte).
    public static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The paths remove_worktrees was given, each made absolute (a leading ~ expanded) with the trailing slash gone,
    /// in order, each once; nil with why when one is not a folder path.
    public static func requested(_ raw: Any?) -> Result<[String], MCPToolError> {
        guard let list = raw as? [Any], !list.isEmpty else { return .failure(MCPToolError("Give paths: the worktrees' folders, as list_worktrees gives them.")) }
        guard list.count <= 50 else { return .failure(MCPToolError("At most 50 worktrees at a time.")) }
        var paths: [String] = []
        for item in list {
            guard let text = item as? String, !text.isEmpty else { return .failure(MCPToolError("Each path is a folder's path, as text.")) }
            var path = (text as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { return .failure(MCPToolError("Not an absolute path: \(text). Give each worktree's folder as list_worktrees does.")) }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            if !paths.contains(path) { paths.append(path) }
        }
        return .success(paths)
    }
}
