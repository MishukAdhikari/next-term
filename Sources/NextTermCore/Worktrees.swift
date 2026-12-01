import Foundation

// Open in New Worktree: a branch, tag or commit checked out in a folder of its own, so the checkout an
// agent works in is never touched. Where the folder goes and what it is called, the `git worktree add`
// that makes it, the ignored files `.worktreeinclude` copies into it, the window it opens in, the agent
// guard's words, and why Remove Worktree… refuses. Plan: claudedocs/2026-10-09-worktree-from-switch-guard-plan.md.

/// What a new worktree checks out.
public enum WorktreeTarget: Equatable, Sendable {
    /// A local branch.
    case branch(String)
    /// A remote branch, split by BranchModel.remoteAndBranch (a remote's name may hold a "/", so never
    /// BranchRef.shortName). With `localExists` the local branch of that name is used, as Checkout does;
    /// else it is made, tracking the remote one.
    case remoteBranch(remote: String, branch: String, localExists: Bool)
    /// A tag or a commit, detached: `revision` as git reads it (refs/tags/v2.9.0, a sha), `shown` as people do.
    case revision(String, shown: String)
    /// A new branch from `base` (nil: HEAD). `noTrack` as New Branch has it: a remote base under another name.
    case newBranch(String, base: String?, noTrack: Bool)

    /// What the sheet's title names: "fix/7027-sso", "origin/rakib/new-panel", "v2.9.0".
    public var shown: String {
        switch self {
        case let .branch(name): return name
        case let .remoteBranch(remote, branch, _): return remote + "/" + branch
        case let .revision(_, shown): return shown
        case let .newBranch(name, _, _): return name
        }
    }

    /// The branch the worktree is on; nil when it is detached.
    public var branchName: String? {
        switch self {
        case let .branch(name): return name
        case let .remoteBranch(_, branch, _): return branch
        case .revision: return nil
        case let .newBranch(name, _, _): return name
        }
    }

    /// The short part of the folder's name: a branch's last segment (`fix/7027-sso` gives `7027-sso`), a tag's
    /// own name, a commit's short sha.
    public var shortName: String {
        switch self {
        case let .branch(name), let .newBranch(name, _, _): return Self.lastSegment(name)
        case let .remoteBranch(_, branch, _): return Self.lastSegment(branch)
        case let .revision(_, shown):
            let isSHA = shown.count >= 8 && shown.count <= 64 && shown.allSatisfy(\.isHexDigit)
            return isSHA ? String(shown.prefix(7)) : shown.replacingOccurrences(of: "/", with: "-")
        }
    }

    private static func lastSegment(_ name: String) -> String {
        name.split(separator: "/").last.map(String.init) ?? name
    }

    /// The commit `git rev-parse --verify` printed (its last line that is a full object id), so a typed
    /// revision is checked out as the commit that was found, and never read as an option.
    public static func commit(in output: String) -> String? {
        output.split(whereSeparator: \.isNewline).reversed().map { $0.trimmingCharacters(in: .whitespaces) }
            .first { ($0.count == 40 || $0.count == 64) && $0.allSatisfy(\.isHexDigit) }
    }

    /// `git worktree add`'s arguments for a folder at `path` (absolute, so never read as an option).
    public func addArguments(path: String) -> [String] {
        switch self {
        case let .branch(name):
            return ["worktree", "add", path, name]
        case let .remoteBranch(remote, branch, localExists):
            if localExists { return ["worktree", "add", path, branch] }
            return ["worktree", "add", "--track", "-b", branch, path, remote + "/" + branch]
        case let .revision(revision, _):
            return ["worktree", "add", "--detach", path, revision]
        case let .newBranch(name, base, noTrack):
            return ["worktree", "add"] + (noTrack ? ["--no-track"] : []) + ["-b", name, path, base ?? "HEAD"]
        }
    }
}

/// Where new worktrees go (Settings › Editor › Git): beside the repository, `~/Code/xCloud-wt-<name>`, or
/// inside it under `.claude/worktrees/<name>`, which is used only for a repository that ignores that folder.
public enum WorktreeLocation: String, CaseIterable, Sendable {
    case beside
    case claudeWorktrees
}

public enum WorktreeFolder {
    /// The folder new worktrees go in, and what their names start with.
    public struct Place: Equatable, Sendable {
        public let folder: String
        public let prefix: String

        public init(folder: String, prefix: String) {
            self.folder = folder
            self.prefix = prefix
        }
    }

    /// The repository's main checkout, from git's own files (no git run): the folder that holds `.git`; the
    /// folder core.worktree names (a submodule, whose git folder is in the superproject's .git/modules); a
    /// bare repository's own folder; else `root` when its own git folder is the common one (a checkout whose
    /// git folder was moved out with --separate-git-dir). nil when it can't be told: a linked worktree of
    /// such a repository. git itself names the main worktree by its git folder in all but the first case.
    public static func mainCheckout(commonDir: String, gitDir: String, root: String) -> String? {
        let config = (try? String(contentsOfFile: commonDir + "/config", encoding: .utf8)) ?? ""
        return mainCheckout(commonDir: commonDir, gitDir: gitDir, root: root, config: config)
    }

    static func mainCheckout(commonDir: String, gitDir: String, root: String, config: String) -> String? {
        let common = URL(fileURLWithPath: commonDir).standardized.path
        if (common as NSString).lastPathComponent == ".git" { return (common as NSString).deletingLastPathComponent }
        let core = coreSettings(config)
        if let worktree = core.worktree, !worktree.isEmpty {
            let path = worktree.hasPrefix("/") ? worktree : common + "/" + worktree
            return URL(fileURLWithPath: path).standardized.path
        }
        if core.bare { return common }
        if canonicalPath(gitDir) == canonicalPath(commonDir) { return URL(fileURLWithPath: root).standardized.path }
        return nil
    }

    /// core.worktree and core.bare in a git config file, as git writes them.
    static func coreSettings(_ config: String) -> (worktree: String?, bare: Bool) {
        var inCore = false, worktree: String?, bare = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = String(line.dropFirst().prefix { $0 != "]" }).trimmingCharacters(in: .whitespaces)
                inCore = header.lowercased() == "core"
                continue
            }
            guard inCore, !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let key = parts.first?.lowercased() else { continue }
            let value = parts.count > 1 ? unquoted(parts[1]) : "true"
            if key == "worktree" { worktree = value }
            if key == "bare" { bare = ["true", "yes", "on", "1"].contains(value.lowercased()) }
        }
        return (worktree, bare)
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// The outermost checkout holding `checkout`: itself, or for a submodule its superproject's, up to the top.
    public static func outermostCheckout(_ checkout: String, git: String) -> String {
        var current = checkout
        for _ in 0..<8 {
            guard let data = GitRunner.run(git, ["-C", current, "rev-parse", "--show-superproject-working-tree"], timeout: 10) else { break }
            let up = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !up.isEmpty, canonicalPath(up) != canonicalPath(current) else { break }
            current = up
        }
        return current
    }

    /// "xCloud" for ~/Code/xCloud, "app" for a bare ~/Code/app.git, and for a bare repository kept as
    /// ~/Code/app/.bare, its folder's name.
    public static func repositoryName(mainCheckout: String) -> String {
        let name = (mainCheckout as NSString).lastPathComponent
        if name.hasPrefix("."), name.count > 1 { return repositoryName(mainCheckout: (mainCheckout as NSString).deletingLastPathComponent) }
        return name.hasSuffix(".git") && name.count > 4 ? String(name.dropLast(4)) : name
    }

    /// Beside the main checkout (never beside a linked worktree the window shows), named `<repo>-wt-<name>`;
    /// for a submodule, beside its outermost superproject's checkout (`outermost`), so the folder is in no
    /// repository's files. Inside it under `.claude/worktrees` when Settings asks and the repository ignores
    /// that folder.
    public static func place(mainCheckout: String, outermost: String? = nil, location: WorktreeLocation, claudeWorktreesIgnored: Bool) -> Place {
        let bare = (mainCheckout as NSString).lastPathComponent.hasSuffix(".git")
        if location == .claudeWorktrees, claudeWorktreesIgnored, !bare {
            return Place(folder: mainCheckout + "/.claude/worktrees", prefix: "")
        }
        let beside = outermost ?? mainCheckout
        return Place(folder: (beside as NSString).deletingLastPathComponent, prefix: repositoryName(mainCheckout: mainCheckout) + "-wt-")
    }

    /// Whether the repository ignores `.claude/worktrees/` (its .gitignore, info/exclude or your global
    /// ignore file). Only reads; Next Term never edits an ignore file.
    public static func ignoresClaudeWorktrees(mainCheckout: String, git: String) -> Bool {
        GitRunner.run(git, ["-C", mainCheckout, "check-ignore", "-q", "--no-index", ".claude/worktrees/next-term-probe"], timeout: 10) != nil
    }

    /// The name the sheet starts with: `prefix` and the short part, then -2, -3… while that is taken.
    public static func suggestedName(prefix: String, short: String, isTaken: (String) -> Bool) -> String {
        var part = normalized(short)
        while let first = part.first, first == "." || first == "-" { part.removeFirst() }
        if part.isEmpty { part = "worktree" }
        let base = prefix + part
        guard isTaken(base) else { return base }
        var number = 2
        while isTaken("\(base)-\(number)") { number += 1 }
        return "\(base)-\(number)"
    }

    /// A "/" typed by habit becomes "-", as it is typed.
    public static func normalized(_ typed: String) -> String {
        typed.replacingOccurrences(of: "/", with: "-")
    }

    /// The name as it is used: spaces at either end go.
    public static func finalName(_ typed: String) -> String {
        normalized(typed).trimmingCharacters(in: .whitespaces)
    }

    /// Why `name` can't be the new folder in `folder`, shown under the field with Create off; nil when it can.
    /// `isTaken`: something is there (a folder, a file or a link); `isRegistered`: git lists a worktree there.
    public static func problem(_ name: String, in folder: String, isTaken: (String) -> Bool, isRegistered: (String) -> Bool,
                               home: String = NSHomeDirectory()) -> String? {
        let name = finalName(name)
        if name.isEmpty { return "The folder needs a name." }
        if name.hasPrefix(".") { return "A folder name can’t start with “.”." }
        if name.hasPrefix("-") { return "A folder name can’t start with “-”." }
        if let bad = name.first(where: { $0 == ":" || $0.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } }) {
            return bad == ":" ? "A folder name can’t contain “:”." : "A folder name can’t contain control characters."
        }
        if name.utf8.count > 255 || (folder + "/" + name).utf8.count >= 1024 { return "That name is too long for a folder." }
        if isRegistered(name) { return "Git still lists a worktree there whose folder is gone: choose Remove Worktree… on its row first." }
        if isTaken(name) { return "Already exists in " + RecentProjects.abbreviate(folder, home: home) }
        return nil
    }

    /// Makes the new worktree's folder, empty, before git runs (git takes an empty folder), so a folder that
    /// appeared since the sheet checked its name is never taken for the new worktree: git would fail on it
    /// after making the branch. The reason it can't, or nil once it is made.
    public static func claim(_ path: String, home: String = NSHomeDirectory()) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        guard mkdir(path, 0o755) != 0 else { return nil }
        let code = errno
        if code == EEXIST { return "Already exists in " + RecentProjects.abbreviate(parent, home: home) }
        return "Can’t make the folder: " + String(cString: strerror(code)) + "."
    }

    /// Removes a claimed folder git didn't make a worktree in: only while it is empty.
    public static func release(_ path: String) {
        rmdir(path)
    }

    /// Something is at `path`: a folder, a file, or a link (a broken one too).
    public static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    public static func sheetTitle(_ target: WorktreeTarget) -> String {
        "Open \(target.shown) in a New Worktree"
    }

    /// The sheet's footnote: the checkout and its changes stay; what the new folder gets.
    public static func sheetInfo(checkout: String, includes: Bool) -> String {
        let stays = "\(checkout) and its changes stay as they are. "
        if includes { return stays + "The new folder gets committed files, and copies of the ignored files .worktreeinclude lists." }
        return stays + "The new folder gets committed files only: no .env, vendor/ or node_modules/. List files in .worktreeinclude to copy them."
    }

    /// The full path under the field: "~/Code/xCloud-wt-7027-sso".
    public static func pathLine(folder: String, name: String, home: String = NSHomeDirectory()) -> String {
        RecentProjects.abbreviate(folder + "/" + finalName(name), home: home)
    }
}

/// A worktree's own window (D9): titled "xCloud ▸ 7027-sso", kept out of Recent Projects.
public enum WorktreeWindow {
    public struct Repository: Equatable, Sendable {
        public let name: String
        public let mainCheckout: String

        public init(name: String, mainCheckout: String) {
            self.name = name
            self.mainCheckout = mainCheckout
        }
    }

    /// Between the repository's name and the worktree's own in a worktree window's title.
    public static let separator = " ▸ "

    /// "xCloud ▸ 7027-sso": the repository's name and the folder's, without the "<repo>-wt-" it starts with
    /// (in any case: his own folders are xcloud-wt-aichat).
    public static func title(repository: String, folder: String) -> String {
        let prefix = repository + "-wt-"
        let short = folder.count > prefix.count && folder.lowercased().hasPrefix(prefix.lowercased()) ? String(folder.dropFirst(prefix.count)) : folder
        return repository + separator + short
    }

    /// The repository of the linked worktree whose top folder is `path`; nil for a main checkout or a folder
    /// outside a repository. Reads `.git` and git's own files, no git run.
    /// A checkout whose own git folder is the common one is a main checkout, though its `.git` is a file (a
    /// submodule, a git folder moved out). `mainCheckout` is the repository's git folder when that can't be told.
    public static func repository(ofLinkedWorktree path: String) -> Repository? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &isFolder), !isFolder.boolValue,
              let gitDir = AgentLocation.gitDir(ofCheckout: path), let common = GitRunner.commonGitDir(root: path),
              canonicalPath(gitDir) != canonicalPath(common) else { return nil }
        let main = WorktreeFolder.mainCheckout(commonDir: common, gitDir: gitDir, root: path)
        guard main.map({ canonicalPath($0) != canonicalPath(path) }) ?? true, FileManager.default.fileExists(atPath: common + "/worktrees") else { return nil }
        let named = main ?? common
        return Repository(name: WorktreeFolder.repositoryName(mainCheckout: named), mainCheckout: canonicalPath(named))
    }
}

/// The question asked before changing the files under a working agent, for every caller: its title, the
/// line that names the agents and what would change, and the buttons. Only a switch offers a new worktree:
/// Update, Merge, Rebase and Continue act on the branch the agent has checked out, which git can't check
/// out a second time.
public enum AgentGuard {
    public struct Agent: Equatable, Sendable {
        /// The program as the tab runs it ("claude"); named with AgentName.
        public let program: String
        public let tab: String

        public init(program: String, tab: String) {
            self.program = program
            self.tab = tab
        }

        public var name: String { program.isEmpty ? "An agent" : AgentName.of(program: program) }
    }

    public enum Action: Equatable, Sendable {
        /// Checkout, Checkout and Update, a tag or revision, New Branch switching to it: to `target` when known.
        case switching(to: String?)
        case updating, merging, rebasing, continuing, skipping, aborting
        /// Git › Rollback…: the files put back to the last commit are ones the agent may be working on.
        case rollingBack
    }

    public static let openInNewWorktree = "Open in New Worktree…"

    public static func title(_ agents: [Agent]) -> String {
        agents.count > 1 ? "\(agents.count) agents are working in this folder" : "\(agents.first?.name ?? "An agent") is working in this folder"
    }

    /// "In the tab “✳ Fix it”. Switching to fix/7027-sso changes the files under it."; with several, each
    /// agent and its tab.
    public static func info(_ agents: [Agent], _ action: Action) -> String {
        let doing = phrase(action)
        guard agents.count > 1 else { return "In the tab “\(agents.first?.tab ?? "")”. \(doing) changes the files under it." }
        let each = agents.map { "\($0.name) in “\(shortened($0.tab))”" }
        let list = each.dropLast().joined(separator: ", ") + " and " + (each.last ?? "")
        return "\(list). \(doing) changes the files under them."
    }

    public static func anyway(_ action: Action) -> String {
        switch action {
        case .switching: return "Switch Anyway"
        case .updating: return "Update Anyway"
        case .merging: return "Merge Anyway"
        case .rebasing: return "Rebase Anyway"
        case .continuing: return "Continue Anyway"
        case .skipping: return "Skip Anyway"
        case .aborting: return "Abort Anyway"
        case .rollingBack: return "Roll Back Anyway"
        }
    }

    /// The safe way first (Return), then the risky one, then Cancel (Esc).
    public static func buttons(_ action: Action, worktree: Bool) -> [String] {
        if case .switching = action, worktree { return [openInNewWorktree, anyway(action), "Cancel"] }
        return [anyway(action), "Cancel"]
    }

    private static func phrase(_ action: Action) -> String {
        switch action {
        case let .switching(target): return target.map { "Switching to \($0)" } ?? "Switching branches"
        case .updating: return "Updating"
        case .merging: return "Merging"
        case .rebasing: return "Rebasing"
        case .continuing: return "Continuing"
        case .skipping: return "Skipping"
        case .aborting: return "Aborting"
        case .rollingBack: return "Rolling back"
        }
    }

    /// A tab's title in a list of several: cut at a word, with an ellipsis.
    static func shortened(_ title: String, to limit: Int = 24) -> String {
        guard title.count > limit else { return title }
        var cut = String(title.prefix(limit - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: space, to: cut.endIndex) <= 10 { cut = String(cut[..<space]) }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// `.worktreeinclude` (as Claude Code reads it): gitignore patterns for the ignored files a new worktree gets
/// copies of. A file is copied only when the repository ignores it too, only from inside the checkout,
/// never through a link, and never over a file that is there. Nothing else is copied and no script runs.
/// With Copy or Link chosen for the ignored files (WorktreeCopy), what it lists brings back what a rule leaves
/// out, cloned or linked as the rest.
public enum WorktreeInclude {
    public static let fileName = ".worktreeinclude"

    public static func exists(in root: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: root + "/" + fileName, isDirectory: &isFolder) && !isFolder.boolValue
    }

    /// The paths to copy: listed by the file's patterns, ignored by the repository, and inside the checkout.
    public static func select(listed: [String], ignored: Set<String>) -> [String] {
        listed.filter { ignored.contains($0) && isInside($0) }
    }

    /// A path relative to the checkout that stays in it: no "..", ".", empty or absolute part, never in .git.
    static func isInside(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." } && parts.first != ".git"
    }

    /// The untracked files the checkout's `.worktreeinclude` matches that the repository ignores, sorted.
    /// Two reads with git: the files the patterns match, then which of them are ignored.
    public static func files(in root: String, git: String) -> [String] {
        guard exists(in: root) else { return [] }
        guard let listed = GitRunner.run(git, ["-C", root, "ls-files", "-z", "--others", "--ignored", "--exclude-from=" + root + "/" + fileName],
                                         timeout: 60) else { return [] }
        let paths = split(listed)
        guard !paths.isEmpty else { return [] }
        let input = Data(paths.joined(separator: "\0").utf8) + Data([0])
        let ignored = GitRunner.run(git, ["-C", root, "check-ignore", "-z", "--stdin"], timeout: 60, acceptedStatus: [0, 1], input: input).map(split) ?? []
        return select(listed: paths, ignored: Set(ignored)).sorted()
    }

    private static func split(_ data: Data) -> [String] {
        data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Copies each path from `source` to the same place under `destination`. Regular files only; a link on
    /// either side (the file, or a folder on its way) is skipped, so nothing is read or written outside the
    /// two checkouts; a file already at the destination is kept.
    public static func copy(_ paths: [String], from source: String, to destination: String) -> (copied: [String], skipped: [String]) {
        var copied: [String] = [], skipped: [String] = []
        for path in paths {
            if copyOne(path, from: source, to: destination) { copied.append(path) } else { skipped.append(path) }
        }
        return (copied, skipped)
    }

    private static func copyOne(_ path: String, from source: String, to destination: String) -> Bool {
        guard isInside(path) else { return false }
        let parts = path.split(separator: "/").map(String.init)
        // The source: real folders on the way, and a regular file.
        var from = source
        for part in parts.dropLast() {
            from += "/" + part
            guard kind(of: from) == S_IFDIR else { return false }
        }
        from += "/" + parts[parts.count - 1]
        guard kind(of: from) == S_IFREG else { return false }
        // The destination: real folders on the way (made when missing), and nothing at the file's place.
        var to = destination
        for part in parts.dropLast() {
            to += "/" + part
            switch kind(of: to) {
            case .some(S_IFDIR): continue
            case nil: guard mkdir(to, 0o755) == 0 else { return false }
            default: return false
            }
        }
        to += "/" + parts[parts.count - 1]
        guard kind(of: to) == nil else { return false }
        return (try? FileManager.default.copyItem(atPath: from, toPath: to)) != nil
    }

    /// The type bits of what is at `path`, without following a link; nil when nothing is there.
    private static func kind(of path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }
}

/// Remove Worktree… (D14): `git worktree remove <path>`, never forced, so the branch stays and so do changes.
/// It is refused, with the reason, while anything is in it; a folder deleted by hand is forgotten instead.
public enum WorktreeRemoval {
    public struct Facts: Equatable, Sendable {
        public var isMain = false
        /// Its folder is gone ("missing" in the popup).
        public var isMissing = false
        /// Live agents working in it.
        public var agents: [AgentGuard.Agent] = []
        /// Windows open on it, by title.
        public var windows: [String] = []
        /// Tabs in it, by title.
        public var tabs: [String] = []
        /// nil when it isn't locked.
        public var lockReason: String?
        public var holder: LockHolder?
        public var holderAlive = false
        /// What git is in the middle of there (a rebase stopped at a step, a merge): its state goes with it.
        public var inProgress: GitInProgress?
        /// Changed and untracked files, as `git status` counts them.
        public var changedFiles = 0
        /// The first few of them (`shownPaths` at most), as `git status` names them: a folder with nothing tracked in
        /// it as one, with a trailing slash. Empty: the refusal gives only the count.
        public var changedPaths: [String] = []
        /// git status failed or timed out there: its changes are not known, so it stays.
        public var changesUnread = false
        /// The live linked worktrees inside its folder (`.claude/worktrees/x` an agent made from it), by folder name:
        /// removing it would delete them too, changes and all, so it stays until they go.
        public var nested: [String] = []
        /// Detached at `head`, a commit no branch, remote branch or tag has: only the worktree's own reflog,
        /// which goes with it, still has it, and git's gc then deletes it.
        public var headOnNoBranch = false
        public var head: String?
        /// The commits on its branch that no remote branch has. Never a reason to keep it: the branch keeps them.
        public var unpushedCommits = 0

        public init(isMain: Bool = false, isMissing: Bool = false, agents: [AgentGuard.Agent] = [], windows: [String] = [], tabs: [String] = [],
                    lockReason: String? = nil, holder: LockHolder? = nil, holderAlive: Bool = false, inProgress: GitInProgress? = nil,
                    changedFiles: Int = 0, changedPaths: [String] = [], changesUnread: Bool = false, nested: [String] = [], headOnNoBranch: Bool = false,
                    head: String? = nil, unpushedCommits: Int = 0) {
            self.unpushedCommits = unpushedCommits
            self.isMain = isMain
            self.isMissing = isMissing
            self.agents = agents
            self.windows = windows
            self.tabs = tabs
            self.lockReason = lockReason
            self.holder = holder
            self.holderAlive = holderAlive
            self.inProgress = inProgress
            self.changedFiles = changedFiles
            self.changedPaths = changedPaths
            self.changesUnread = changesUnread
            self.nested = nested
            self.headOnNoBranch = headOnNoBranch
            self.head = head
        }

        /// The commit that would be lost, short; nil when none would be.
        var lostCommit: String? { headOnNoBranch ? String((head ?? "").prefix(7)) : nil }
    }

    public enum Verdict: Equatable, Sendable {
        case remove
        /// Its folder is gone: forget git's entry for it (`worktree remove` of that one only). `losing`: the
        /// short sha of a commit on no branch that goes with that entry.
        case forget(losing: String?)
        /// Not now, and why; `goTo`: a window or tab is in it, to bring forward.
        case refuse(String, goTo: Bool)
        /// Locked, by nothing that still runs: it can be unlocked first.
        case unlockFirst(String)
    }

    /// The first reason that holds, in this order: main checkout, a lock on a missing folder, agents, windows,
    /// tabs, a lock, something in progress, changes, a commit on no branch.
    public static func verdict(_ facts: Facts) -> Verdict {
        if facts.isMissing, !facts.isMain, facts.lockReason == nil { return .forget(losing: facts.lostCommit) }
        return stays(facts).first ?? .remove
    }

    /// Every reason removal is refused, in the verdict's order: none exactly when it can go (or, its folder gone,
    /// be forgotten). Commits not pushed are never one.
    public static func refusals(_ facts: Facts) -> [String] {
        stays(facts).compactMap { verdict in
            switch verdict {
            case let .refuse(reason, _), let .unlockFirst(reason): return reason
            case .remove, .forget: return nil
            }
        }
    }

    /// Each reason the worktree stays, in order: main checkout, each agent, window and tab in it, a lock, something in
    /// progress, changes, a commit on no branch.
    private static func stays(_ facts: Facts) -> [Verdict] {
        var found: [Verdict] = []
        if facts.isMain { found.append(.refuse("It is the repository’s main checkout.", goTo: false)) }
        for agent in facts.agents { found.append(.refuse("\(agent.name) is working in it, in the tab “\(agent.tab)”.", goTo: true)) }
        for window in facts.windows { found.append(.refuse("The window “\(window)” is open on it.", goTo: true)) }
        for tab in facts.tabs { found.append(.refuse("The tab “\(tab)” is in it.", goTo: true)) }
        for inner in facts.nested {
            found.append(.refuse("The worktree “\(visible(inner))” is inside its folder and would be deleted with it: remove that one first.", goTo: false))
        }
        if let reason = facts.lockReason {
            if let holder = facts.holder {
                let who = "\(AgentName.of(program: holder.program)) (pid \(holder.pid))"
                found.append(facts.holderAlive ? .refuse("\(who) holds it.", goTo: false) : .unlockFirst("It is locked by \(who), which has ended."))
            } else {
                found.append(.unlockFirst(reason.isEmpty ? "It is locked, with no reason given." : "It is locked: \(reason)."))
            }
        }
        if let doing = facts.inProgress { found.append(.refuse("\(operation(doing)) is in progress there: finish or abort it there first.", goTo: false)) }
        if facts.changedFiles > 0 {
            found.append(.refuse(changes(facts.changedFiles, facts.changedPaths), goTo: false))
        } else if facts.changesUnread, !facts.isMissing {
            found.append(.refuse("Git couldn’t read its changes, so it stays.", goTo: false))
        }
        if let lost = facts.lostCommit {
            found.append(.refuse("It is detached at \(lost), a commit no branch or tag has: removing the worktree would lose it. New Branch… there keeps it.",
                                 goTo: false))
        }
        return found
    }

    /// How many changed and untracked files the refusal names, at most.
    public static let shownPaths = 3

    /// "It has 4 uncommitted changes: .brief/, a.xml, tests/Foo.php and 1 more.", as git status lists them (an untracked
    /// folder is one, by its name with a slash), or without the names (none read), "It has 4 changed files."
    static func changes(_ count: Int, _ paths: [String]) -> String {
        let plural = count == 1 ? "" : "s"
        let named = paths.prefix(min(shownPaths, count)).map(visible)
        guard !named.isEmpty else { return "It has \(count) changed file\(plural)." }
        let more = count - named.count
        let list = more > 0 ? named.joined(separator: ", ") + " and \(more) more"
            : named.count == 1 ? named[0] : named.dropLast().joined(separator: ", ") + " and " + named[named.count - 1]
        return "It has \(count) uncommitted change\(plural): \(list)."
    }

    /// A file or folder name as a sentence can show it: a line break, a tab, a bidi control or another character that
    /// draws as nothing or moves the text around it is written as `\n`, `\t` or `\u{202E}`, so the sentence reads as
    /// it says (git status -z gives names as they are).
    public static func visible(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: hides) else { return name }
        var shown = ""
        for scalar in name.unicodeScalars {
            guard hides(scalar) else {
                shown.unicodeScalars.append(scalar)
                continue
            }
            switch scalar {
            case "\n": shown += "\\n"
            case "\t": shown += "\\t"
            case "\r": shown += "\\r"
            default: shown += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            }
        }
        return shown
    }

    private static func hides(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return scalar != "\u{200D}" // emoji are made with ZWJ
        default: return false
        }
    }

    /// The live linked worktrees inside `path`'s folder, of `worktrees` (the repository's, as git lists them, with
    /// whether each one's folder is gone): `git worktree remove` deletes the folder whole, theirs with it.
    public static func nested(in path: String, among worktrees: [(path: String, isMissing: Bool)]) -> [String] {
        let place = path.hasSuffix("/") ? String(path.dropLast()) : path
        return worktrees.filter { !$0.isMissing && $0.path.hasPrefix(place + "/") }.map(\.path)
    }

    /// "A rebase of fix/x", "A merge".
    static func operation(_ doing: GitInProgress) -> String {
        switch doing {
        case let .rebase(branch, _, _, _): return "A rebase" + (branch.map { " of \($0)" } ?? "")
        case .merge: return "A merge"
        case .cherryPick: return "A cherry-pick"
        case .revert: return "A revert"
        case .bisect: return "A bisect"
        }
    }

    /// What Remove asks under its title: what goes, and that the branch, or the commit it is detached at, stays.
    public static func removeInfo(branch: String?, head: String?) -> String {
        let keeps = branch.map { "The branch \($0) stays, with its commits." }
            ?? "It is detached at \(String((head ?? "").prefix(7))), which a branch or tag keeps."
        return "Its folder is deleted, with the ignored files in it. " + keeps
    }

    /// The third button of a worktree window's Close Window question.
    public static let closeAndRemove = "Close and Remove Worktree"

    /// What that question says under the button: what goes besides the window, and that the branch stays.
    public static func closingInfo(branch: String?) -> String {
        "Deletes its folder, with the ignored files in it." + (branch.map { " The branch \($0) stays, with its commits." } ?? "")
    }

    /// Why Close and Remove Worktree keeps the worktree, from the verdict with the closing window's own tabs and agents
    /// left out; nil when it can go. Closing the window alone is still offered.
    public static func whyItStays(_ verdict: Verdict) -> String? {
        switch verdict {
        case .remove:
            return nil
        case let .refuse(reason, there):
            if there { return reason + " Close it there first." }
            return reason + (reason.hasPrefix("It has") ? " Commit or discard them first: Remove Worktree never deletes changes." : "")
        case let .unlockFirst(reason):
            return reason + " A lock keeps git from removing a worktree: unlock it from its row in Git › Worktrees… first."
        case .forget:
            return "Its folder is gone already: Git › Worktrees… forgets it."
        }
    }

    /// The one question closing a linked worktree's window asks, from the facts with that window's own tabs and agents
    /// left out (they end with it).
    public struct CloseQuestion: Equatable, Sendable {
        public let title: String
        public let info: String
        /// Close Window (Return) and Cancel (Escape).
        public let buttons: [String]
        /// Close and Remove Worktree, set apart and never the default; nil when removing it would lose something.
        public let alternative: String?
        /// Under the alternative: what goes, that the branch stays, and the commits on it not pushed yet.
        public let note: String?
    }

    /// Asked on every close of a linked worktree's window, busy or not: the verdict comes first, so it offers
    /// removal or says every reason it stays, never a second question. `stops`: what closing stops, empty when nothing
    /// runs or a merged window's close asked already.
    public static func closeQuestion(facts: Facts, stops: String, branch: String?) -> CloseQuestion {
        let title = "Close this window?", buttons = ["Close Window", "Cancel"]
        let decided = verdict(facts)
        guard decided == .remove else {
            let reasons = refusals(facts)
            let why = reasons.isEmpty ? whyItStays(decided).map { [$0] } ?? [] : reasons
            let info = [stops, "The worktree can’t be removed now:\n" + why.joined(separator: "\n")].filter { !$0.isEmpty }.joined(separator: "\n\n")
            return CloseQuestion(title: title, info: info, buttons: buttons, alternative: nil, note: nil)
        }
        let count = facts.unpushedCommits
        let unpushed = count > 0 ? "\nIt keeps \(count) commit\(count == 1 ? "" : "s") not pushed yet." : ""
        return CloseQuestion(title: title, info: stops, buttons: buttons, alternative: closeAndRemove, note: closingInfo(branch: branch) + unpushed)
    }

    /// What the question about a branch another worktree holds offers, button by button.
    public enum HeldAction: Equatable, Sendable { case remove, forget, open, cancel }

    /// The question when `branch` can't be checked out because the worktree `folder` (at `place`, as shown) has it,
    /// from the verdict on removing that worktree: Remove Worktree when it can go (clean, nothing open in it, not
    /// locked), Forget Worktree when its folder is gone, else Open Worktree and why it stays. Never a forced remove,
    /// never two checkouts of one branch. `switching`: asked by a switch, which follows the remove ("… and Switch").
    /// The first button is the default.
    public static func heldQuestion(branch: String, folder: String, place: String, verdict: Verdict, switching: Bool)
        -> (title: String, info: String, buttons: [String], actions: [HeldAction], destructive: Int?) {
        let title = "“\(branch)” is checked out in “\(folder)”"
        let then = switching ? " and Switch" : ""
        switch verdict {
        case .remove:
            return (title, "\(place)\n\nIt has no changes and nothing open in it. Remove Worktree\(then) deletes its folder, with the ignored files in it (such as .env and node_modules), and keeps \(branch).",
                    ["Remove Worktree\(then)", "Open Worktree", "Cancel"], [.remove, .open, .cancel], 0)
        case let .forget(losing):
            let lost = losing.map { " Its commit \($0) is on no branch or tag and goes with it." } ?? ""
            return (title, "\(place)\n\nIts folder is gone, but git still lists it, so \(branch) stays checked out there. Forget Worktree\(then) deletes only git’s record of it." + lost,
                    ["Forget Worktree\(then)", "Cancel"], [.forget, .cancel], losing == nil ? nil : 0)
        case let .refuse(reason, _):
            return (title, "\(place)\n\n\(reason) So it stays: open it to work on \(branch) there.", ["Open Worktree", "Cancel"], [.open, .cancel], nil)
        case let .unlockFirst(reason):
            return (title, "\(place)\n\n\(reason) Unlock is in its row’s menu in Branches (⌥⌘B); then it can be removed.",
                    ["Open Worktree", "Cancel"], [.open, .cancel], nil)
        }
    }

    /// What Forget asks under its title: only git's record of the worktree goes (its HEAD and reflog), and a
    /// commit on no branch goes with it.
    public static func forgetInfo(branch: String?, losing: String?) -> String {
        let held = branch.map { ", and keeps \($0) checked out there" } ?? ""
        let lost = losing.map { " Its commit \($0) is on no branch or tag and goes with it: make a branch at \($0) first to keep it." } ?? ""
        return "Its folder is gone, but git still lists it\(held). Forgetting it deletes only git’s record of it." + lost
    }

    /// Whether no branch, remote branch or tag has `commit`: then a detached worktree at it is all that keeps
    /// it. True when git can't say.
    public static func isOnNoBranch(_ commit: String, in root: String, git: String) -> Bool {
        guard let out = GitRunner.run(git, ["-C", root, "--no-optional-locks", "rev-list", "-n", "1", commit, "--not", "--branches", "--remotes", "--tags"],
                                      timeout: 30) else { return true }
        return !String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Counts the commits on `branch` that no remote branch has.
    public static func unpushedArguments(branch: String) -> [String] {
        ["rev-list", "--count", "refs/heads/\(branch)", "--not", "--remotes"]
    }

    /// The commits on `branch` that no remote branch has; nil when git can't say.
    public static func unpushedCommits(branch: String, in root: String, git: String) -> Int? {
        GitRunner.run(git, ["-C", root, "--no-optional-locks"] + unpushedArguments(branch: branch), timeout: 30)
            .flatMap { Int(String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Never --force: git refuses a worktree with changes, and the branch stays.
    public static func arguments(path: String) -> [String] {
        ["worktree", "remove", path]
    }

    /// git status for `changes`, without the optional index lock: the Branches popup reads every linked worktree, agents'
    /// busy ones too, and a git add or commit there must never meet a lock this read holds.
    public static func statusArguments(path: String) -> [String] {
        ["-C", path, "--no-optional-locks", "status", "--porcelain", "-z", "--untracked-files=normal"]
    }

    /// The changed and untracked files in the worktree at `path` (git status's count); nil when git can't say.
    public static func changedFiles(at path: String, git: String) -> Int? {
        changes(at: path, git: git)?.count
    }

    /// The changed and untracked files in the worktree at `path`: git status's count, and the first `shownPaths` of
    /// them by name; nil when git can't say.
    public static func changes(at path: String, git: String) -> (count: Int, paths: [String])? {
        GitRunner.run(git, statusArguments(path: path), timeout: 30)
            .map { (countStatus($0), statusPaths($0, limit: shownPaths)) }
    }

    /// The first `limit` paths in `git status --porcelain -z`, as git names them: a renamed or copied file by its new
    /// name, an untracked folder with its trailing slash.
    public static func statusPaths(_ data: Data, limit: Int) -> [String] {
        let fields = data.split(separator: 0)
        var paths: [String] = [], index = fields.startIndex
        while index < fields.endIndex, paths.count < limit {
            let field = fields[index]
            if field.count > 3 { paths.append(String(decoding: field.dropFirst(3), as: UTF8.self)) }
            index += hasOriginalPath(field) ? 2 : 1
        }
        return paths
    }

    /// The entries in `git status --porcelain -z`: "XY path", and after a rename or copy its old path, which
    /// is no entry of its own.
    public static func countStatus(_ data: Data) -> Int {
        let fields = data.split(separator: 0)
        var count = 0, index = fields.startIndex
        while index < fields.endIndex {
            count += 1
            index += hasOriginalPath(fields[index]) ? 2 : 1
        }
        return count
    }

    /// A rename or copy, in the index (X) or only in the work tree (Y, `git add -N` of a moved file): its old path comes
    /// as the next field, which is no entry of its own.
    static func hasOriginalPath(_ field: Data.SubSequence) -> Bool {
        field.prefix(2).contains { $0 == UInt8(ascii: "R") || $0 == UInt8(ascii: "C") }
    }
}
