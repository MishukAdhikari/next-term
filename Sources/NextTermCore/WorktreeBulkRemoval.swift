import Foundation

/// The Branches popup's one line under its worktrees, "Remove 3 Worktrees That Can Go…": every linked worktree of the
/// repository that Remove Worktree… would remove without a word against it, or forget with nothing lost, removed after
/// one question, one at a time, never forced. Shown only when two or more can go: for one, its row's menu does it.
extension WorktreeRemoval {
    public enum Bulk {
        /// A worktree that can go, as the question names it.
        public struct Candidate: Equatable, Sendable {
            public let path: String
            public let branch: String?
            public let head: String?
            /// Its folder is gone: only git's record of it goes.
            public let isMissing: Bool
            /// Commits on its branch no remote branch has (the branch keeps them).
            public let unpushedCommits: Int

            public init(path: String, branch: String?, head: String?, isMissing: Bool, unpushedCommits: Int = 0) {
                self.path = path
                self.branch = branch
                self.head = head
                self.isMissing = isMissing
                self.unpushedCommits = unpushedCommits
            }

            public var folder: String { (path as NSString).lastPathComponent }
        }

        /// The line shows from this many.
        public static let minimum = 2
        /// How many the question names before "and N more".
        public static let shownInQuestion = 10

        /// Removed without a word against it, or its folder gone and forgotten with no commit lost.
        public static func canGo(_ verdict: Verdict) -> Bool {
            switch verdict {
            case .remove, .forget(losing: nil): return true
            default: return false
            }
        }

        /// The paths of those that can go, in the order given.
        public static func qualifying(_ verdicts: [(path: String, verdict: Verdict)]) -> [String] {
            verdicts.filter { canGo($0.verdict) }.map(\.path)
        }

        /// The popup's line; nil when fewer than two can go.
        public static func lineTitle(count: Int) -> String? {
            count >= minimum ? "Remove \(count) Worktrees That Can Go…" : nil
        }

        /// Which of `weighed` go and in what order: each worktree's verdict as Remove Worktree… gives it with the worktrees
        /// nested in its folder left out (`verdict`), and those nested ones (`nested`, by path). One whose nested worktrees
        /// all go too goes after them, deepest first, as `git worktree remove` deletes a folder whole; one holding a
        /// worktree that stays, stays. The paths that go, in the order to remove them.
        public static func going(_ weighed: [(path: String, verdict: Verdict, nested: [String])]) -> [String] {
            var going = Set(weighed.filter { canGo($0.verdict) }.map(\.path))
            var changed = true
            while changed {
                changed = false
                for w in weighed where going.contains(w.path) && !w.nested.allSatisfy(going.contains) {
                    going.remove(w.path)
                    changed = true
                }
            }
            let order = Dictionary(weighed.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
            return going.sorted { a, b in
                let da = a.split(separator: "/").count, db = b.split(separator: "/").count
                return da != db ? da > db : (order[a] ?? 0) < (order[b] ?? 0)
            }
        }

        /// The one question before any goes: each by folder and branch, the commits not pushed yet, that the branches
        /// stay (a detached one's commit is a branch's or tag's already), and that only Next Term's own tabs were looked
        /// in for agents. Remove N is destructive and first; Cancel is Escape.
        public static func question(_ candidates: [Candidate]) -> (title: String, info: String, buttons: [String], destructive: Int) {
            let count = candidates.count
            let noun = count == 1 ? "worktree" : "worktrees"
            var lines = candidates.prefix(shownInQuestion).map(line)
            if count > shownInQuestion { lines.append("and \(count - shownInQuestion) more") }
            let present = candidates.filter { !$0.isMissing }.count
            let branched = candidates.filter { $0.branch != nil }.count
            var notes: [String] = []
            if present > 0 {
                notes.append(present == 1 ? "Its folder is deleted, with the ignored files in it." : "Their folders are deleted, with the ignored files in them.")
            }
            if branched > 0 {
                notes.append(count == 1 ? "Its branch stays, with its commits."
                    : branched == count ? "Their branches stay, with their commits."
                    : branched == 1 ? "The branch stays, with its commits." : "The branches stay, with their commits.")
            }
            if branched < count {
                let detached = count - branched
                notes.append(detached == 1 && count == 1 ? "Its commit stays: a branch or tag has it."
                    : detached == 1 ? "The detached one’s commit stays: a branch or tag has it."
                    : "The detached ones’ commits stay: a branch or tag has each.")
            }
            if present < count { notes.append("Folders already gone are forgotten: only git’s record of them goes.") }
            if present > 0 { notes.append("Only Next Term’s tabs are checked for agents: quit any agent working in one elsewhere first.") }
            let info = lines.joined(separator: "\n") + "\n\n" + notes.joined(separator: " ")
            return ("Remove \(count) \(noun)?", info, ["Remove \(count)", "Cancel"], 0)
        }

        /// "fix-login · fix/login, 3 commits not pushed yet", "old · detached at abc1234", "gone · fix/x, folder gone".
        static func line(_ c: Candidate) -> String {
            var parts = [c.branch ?? "detached at " + String((c.head ?? "").prefix(7))]
            if c.unpushedCommits > 0 { parts.append("\(c.unpushedCommits) commit\(c.unpushedCommits == 1 ? "" : "s") not pushed yet") }
            if c.isMissing { parts.append("folder gone") }
            return visible(c.folder) + " · " + parts.joined(separator: ", ")
        }

        /// What one removal came to: nil when it went, else why it stayed; `forgot`: its folder was gone, so only git's
        /// record of it went; `branch`: the branch it had.
        public struct Outcome: Equatable, Sendable {
            public let folder: String
            public let failure: String?
            public let forgot: Bool
            public let branch: String?
            public init(folder: String, failure: String?, forgot: Bool = false, branch: String? = nil) {
                self.folder = folder
                self.failure = failure
                self.forgot = forgot
                self.branch = branch
            }
        }

        /// Why one removal stayed, in Next Term's words for git's usual refusals (never its `--force` advice, which Next
        /// Term never takes): changes, a lock, a folder that is no worktree any more; else git's fatal line, without its
        /// "fatal: ".
        public static func reason(gitOutput: String) -> String {
            let lines = gitOutput.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let last = lines.last { $0.hasPrefix("fatal: ") || $0.hasPrefix("error: ") } ?? lines.last ?? ""
            let lower = gitOutput.lowercased()
            if lower.contains("contains modified or untracked files") || lower.contains("has changes") {
                return "It has changes now: commit or discard them first."
            }
            if lower.contains("is locked") || lower.contains("cannot remove a locked") { return "It is locked." }
            if lower.contains("is not a working tree") { return "It isn’t a worktree any more." }
            if lower.contains("is a main working tree") { return "It is the repository’s main checkout." }
            guard !last.isEmpty else { return "Git refused." }
            let plain = last.hasPrefix("fatal: ") ? String(last.dropFirst(7)) : last.hasPrefix("error: ") ? String(last.dropFirst(7)) : last
            return visible(plain.prefix(1).uppercased() + plain.dropFirst())
        }

        /// The one message at the end: a notice when every one went ("Removed 12 worktrees; their branches stay."), else a
        /// title with each that stayed and why under it, the first `shownInQuestion` of them and "and N more". A folder
        /// already gone was forgotten, not removed; branches are named only when some had one.
        public static func summary(_ outcomes: [Outcome]) -> (title: String, info: String?) {
            let went = outcomes.filter { $0.failure == nil }
            let failed = outcomes.filter { $0.failure != nil }
            let removed = went.filter { !$0.forgot }.count, forgot = went.count - removed
            var parts: [String] = []
            if removed > 0 { parts.append("Removed \(removed) worktree\(removed == 1 ? "" : "s")") }
            if forgot > 0 { parts.append((removed > 0 ? "forgot " : "Forgot ") + "\(forgot) whose folder\(forgot == 1 ? " was" : "s were") gone") }
            var done = parts.joined(separator: " and ")
            let branched = went.filter { $0.branch != nil }.count
            if branched == 0 { done += "." }
            else { done += went.count == 1 ? "; its branch stays." : branched == went.count ? "; their branches stay." : branched == 1 ? "; the branch stays." : "; the branches stay." }
            guard !failed.isEmpty else { return (done, nil) }
            var stayed = failed.prefix(shownInQuestion).map { "\(visible($0.folder)): \($0.failure ?? "")" }
            if failed.count > shownInQuestion { stayed.append("and \(failed.count - shownInQuestion) more") }
            let title = went.isEmpty
                ? "Could not remove \(failed.count == 1 ? "the worktree" : "the \(failed.count) worktrees")"
                : done + " \(failed.count) could not be removed."
            return (title, stayed.joined(separator: "\n"))
        }
    }
}
