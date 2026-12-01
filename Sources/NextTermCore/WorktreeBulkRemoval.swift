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

        /// The one question before any goes: each by folder and branch, the commits not pushed yet, and that the branches
        /// stay. Remove N is destructive and first; Cancel is Escape.
        public static func question(_ candidates: [Candidate]) -> (title: String, info: String, buttons: [String], destructive: Int) {
            let count = candidates.count
            let noun = count == 1 ? "worktree" : "worktrees"
            var lines = candidates.prefix(shownInQuestion).map(line)
            if count > shownInQuestion { lines.append("and \(count - shownInQuestion) more") }
            let present = candidates.filter { !$0.isMissing }.count
            var notes: [String] = []
            if present > 0 {
                notes.append(present == 1 ? "Its folder is deleted, with the ignored files in it." : "Their folders are deleted, with the ignored files in them.")
            }
            notes.append(count == 1 ? "Its branch stays, with its commits." : "Their branches stay, with their commits.")
            if present < count { notes.append("Folders already gone are forgotten: only git’s record of them goes.") }
            let info = lines.joined(separator: "\n") + "\n\n" + notes.joined(separator: " ")
            return ("Remove \(count) \(noun)?", info, ["Remove \(count)", "Cancel"], 0)
        }

        /// "fix-login · fix/login, 3 commits not pushed yet", "old · detached at abc1234", "gone · fix/x, folder gone".
        static func line(_ c: Candidate) -> String {
            var parts = [c.branch ?? "detached at " + String((c.head ?? "").prefix(7))]
            if c.unpushedCommits > 0 { parts.append("\(c.unpushedCommits) commit\(c.unpushedCommits == 1 ? "" : "s") not pushed yet") }
            if c.isMissing { parts.append("folder gone") }
            return c.folder + " · " + parts.joined(separator: ", ")
        }

        /// What one removal came to: nil when it went, else git's reason.
        public struct Outcome: Equatable, Sendable {
            public let folder: String
            public let failure: String?
            public init(folder: String, failure: String?) {
                self.folder = folder
                self.failure = failure
            }
        }

        /// The one message at the end: a notice when every one went ("Removed 12 worktrees; their branches stay."), else a
        /// title with each that stayed and why under it.
        public static func summary(_ outcomes: [Outcome]) -> (title: String, info: String?) {
            let removed = outcomes.filter { $0.failure == nil }.count
            let failed = outcomes.filter { $0.failure != nil }
            let went = removed == 1 ? "Removed 1 worktree; its branch stays." : "Removed \(removed) worktrees; their branches stay."
            guard !failed.isEmpty else { return (went, nil) }
            let stayed = failed.map { "\($0.folder): \($0.failure ?? "")" }.joined(separator: "\n")
            let title = removed == 0
                ? "Could not remove \(failed.count == 1 ? "the worktree" : "the \(failed.count) worktrees")"
                : went + " \(failed.count) could not be removed."
            return (title, stayed)
        }
    }
}
