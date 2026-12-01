import Foundation
import Testing
@testable import NextTermCore

/// Remove N Worktrees That Can Go…: which worktrees qualify, the line shown only from two, the one question naming each
/// by folder and branch with the commits not pushed, and the one message at the end.
@Suite struct WorktreeBulkRemovalTests {
    typealias Bulk = WorktreeRemoval.Bulk

    @Test func whichCanGo() {
        #expect(Bulk.canGo(.remove))
        #expect(Bulk.canGo(.forget(losing: nil)))
        #expect(!Bulk.canGo(.forget(losing: "abc1234")))
        #expect(!Bulk.canGo(.refuse("It has 1 changed file.", goTo: false)))
        #expect(!Bulk.canGo(.refuse("The tab “zsh” is in it.", goTo: true)))
        #expect(!Bulk.canGo(.unlockFirst("It is locked, with no reason given.")))
        let verdicts: [(path: String, verdict: WorktreeRemoval.Verdict)] = [
            ("/r/a", .remove), ("/r/b", .refuse("x", goTo: false)), ("/r/c", .forget(losing: nil)), ("/r/d", .forget(losing: "1234567")),
            ("/r/e", .unlockFirst("y")), ("/r/f", .remove),
        ]
        #expect(Bulk.qualifying(verdicts) == ["/r/a", "/r/c", "/r/f"])
    }

    @Test func theVerdictDecides() {
        // Clean and nothing open: it can go. A main checkout, changes, an agent or a commit on no branch: it stays.
        #expect(Bulk.canGo(WorktreeRemoval.verdict(.init())))
        #expect(Bulk.canGo(WorktreeRemoval.verdict(.init(isMissing: true))))
        #expect(!Bulk.canGo(WorktreeRemoval.verdict(.init(isMissing: true, headOnNoBranch: true, head: "abcdef1234"))))
        #expect(!Bulk.canGo(WorktreeRemoval.verdict(.init(isMain: true))))
        #expect(!Bulk.canGo(WorktreeRemoval.verdict(.init(changedFiles: 2))))
        #expect(!Bulk.canGo(WorktreeRemoval.verdict(.init(agents: [.init(program: "claude", tab: "t")]))))
        #expect(!Bulk.canGo(WorktreeRemoval.verdict(.init(isMissing: true, lockReason: ""))))
        // Commits not pushed are never a reason to keep it.
        #expect(Bulk.canGo(WorktreeRemoval.verdict(.init(unpushedCommits: 3))))
    }

    @Test func theLineShowsFromTwo() {
        #expect(Bulk.lineTitle(count: 0) == nil)
        #expect(Bulk.lineTitle(count: 1) == nil)
        #expect(Bulk.lineTitle(count: 2) == "Remove 2 Worktrees That Can Go…")
        #expect(Bulk.lineTitle(count: 12) == "Remove 12 Worktrees That Can Go…")
    }

    @Test func theQuestionNamesEach() {
        let q = Bulk.question([
            .init(path: "/code/app-wt-login", branch: "fix/login", head: "aaaaaaa1", isMissing: false, unpushedCommits: 3),
            .init(path: "/code/app-wt-old", branch: nil, head: "abc1234ffff", isMissing: false),
            .init(path: "/code/app-wt-gone", branch: "fix/gone", head: nil, isMissing: true),
            .init(path: "/code/app-wt-one", branch: "feat/one", head: nil, isMissing: false, unpushedCommits: 1),
        ])
        #expect(q.title == "Remove 4 worktrees?")
        #expect(q.buttons == ["Remove 4", "Cancel"] && q.destructive == 0)
        #expect(q.info == """
            app-wt-login · fix/login, 3 commits not pushed yet
            app-wt-old · detached at abc1234
            app-wt-gone · fix/gone, folder gone
            app-wt-one · feat/one, 1 commit not pushed yet

            Their folders are deleted, with the ignored files in them. The branches stay, with their commits. \
            The detached one’s commit stays: a branch or tag has it. Folders already gone are forgotten: only git’s record \
            of them goes. Only Next Term’s tabs are checked for agents: quit any agent working in one elsewhere first.
            """)
    }

    @Test func theQuestionWithoutMissingFoldersAndALongList() {
        let many = (1...13).map { Bulk.Candidate(path: "/c/wt-\($0)", branch: "b\($0)", head: nil, isMissing: false) }
        let q = Bulk.question(many)
        #expect(q.title == "Remove 13 worktrees?" && q.buttons.first == "Remove 13")
        let lines = q.info.components(separatedBy: "\n")
        #expect(lines.prefix(10) == ArraySlice((1...10).map { "wt-\($0) · b\($0)" }))
        #expect(lines[10] == "and 3 more")
        #expect(!q.info.contains("forgotten"))
        #expect(q.info.hasSuffix("Their folders are deleted, with the ignored files in them. Their branches stay, with their commits. "
            + "Only Next Term’s tabs are checked for agents: quit any agent working in one elsewhere first."))
        let gone = Bulk.question([.init(path: "/c/a", branch: "a", head: nil, isMissing: true), .init(path: "/c/b", branch: "b", head: nil, isMissing: true)])
        #expect(gone.info.hasSuffix("\n\nTheir branches stay, with their commits. Folders already gone are forgotten: only git’s record of them goes."))
    }

    @Test func detachedOnesClaimNoBranch() {
        let detached = Bulk.question([.init(path: "/c/a", branch: nil, head: "abc1234ff", isMissing: false)])
        #expect(detached.info.contains("Its commit stays: a branch or tag has it.") && !detached.info.contains("branch stays"))
        let two = Bulk.question([.init(path: "/c/a", branch: nil, head: "abc1234ff", isMissing: false),
                                 .init(path: "/c/b", branch: nil, head: "def5678ff", isMissing: false)])
        #expect(two.info.contains("The detached ones’ commits stay: a branch or tag has each.") && !two.info.contains("branches stay"))
        #expect(Bulk.summary([.init(folder: "a", failure: nil), .init(folder: "b", failure: nil)]).title == "Removed 2 worktrees.")
    }

    @Test func aWorktreeNestedInAnotherGoesFirstOrKeepsItsParent() {
        let w1 = "/c/w1", w2 = "/c/w1/.claude/worktrees/w2", w3 = "/c/w3"
        // Both can go: the nested one first.
        #expect(Bulk.going([(w1, .remove, [w2]), (w2, .remove, []), (w3, .remove, [])]) == [w2, w1, w3])
        // The nested one stays (changes): so does the one around it, which would delete it.
        #expect(Bulk.going([(w1, .remove, [w2]), (w2, .refuse("It has 1 changed file.", goTo: false), []), (w3, .remove, [])]) == [w3])
        // Two levels: the deepest first.
        let w4 = w2 + "/x/w4"
        #expect(Bulk.going([(w1, .remove, [w2, w4]), (w2, .remove, [w4]), (w4, .remove, [])]) == [w4, w2, w1])
        #expect(Bulk.going([(w1, .remove, [w2, w4]), (w2, .remove, [w4]), (w4, .unlockFirst("x"), [])]).isEmpty)
        // The single path names it.
        #expect(WorktreeRemoval.verdict(.init(nested: ["w2"]))
            == .refuse("The worktree “w2” is inside its folder and would be deleted with it: remove that one first.", goTo: false))
        #expect(WorktreeRemoval.nested(in: "/c/w1", among: [("/c/w1", false), (w2, false), ("/c/w10", false), ("/c/w1/gone", true)]) == [w2])
    }

    @Test func theSummary() {
        func went(_ folder: String) -> Bulk.Outcome { .init(folder: folder, failure: nil, branch: "b-" + folder) }
        let all = Bulk.summary((1...12).map { went("wt-\($0)") })
        #expect(all.title == "Removed 12 worktrees; their branches stay." && all.info == nil)
        #expect(Bulk.summary([went("a")]).title == "Removed 1 worktree; its branch stays.")
        let some = Bulk.summary([went("a"), .init(folder: "b", failure: "It has changes now: commit or discard them first."), went("c")])
        #expect(some.title == "Removed 2 worktrees; their branches stay. 1 could not be removed.")
        #expect(some.info == "b: It has changes now: commit or discard them first.")
        let none = Bulk.summary([.init(folder: "a", failure: "x"), .init(folder: "b", failure: "y")])
        #expect(none.title == "Could not remove the 2 worktrees" && none.info == "a: x\nb: y")
        #expect(Bulk.summary([.init(folder: "a", failure: "x")]).title == "Could not remove the worktree")
        // Forgotten ones are said so.
        let forgot = Bulk.summary([went("a"), .init(folder: "g", failure: nil, forgot: true, branch: "fix/g")])
        #expect(forgot.title == "Removed 1 worktree and forgot 1 whose folder was gone; their branches stay.")
        #expect(Bulk.summary([.init(folder: "g", failure: nil, forgot: true), .init(folder: "h", failure: nil, forgot: true)]).title
            == "Forgot 2 whose folders were gone.")
    }

    @Test func aLongListOfFailuresIsCappedAsTheQuestionIs() {
        let failed = (1...30).map { Bulk.Outcome(folder: "wt-\($0)", failure: "It is locked.") }
        let lines = Bulk.summary(failed).info?.components(separatedBy: "\n") ?? []
        #expect(lines.count == Bulk.shownInQuestion + 1 && lines.last == "and 20 more")
    }

    @Test func gitsRefusalsInNextTermsWords() {
        #expect(Bulk.reason(gitOutput: "fatal: '/c/wt' contains modified or untracked files, use --force to delete it\n")
            == "It has changes now: commit or discard them first.")
        #expect(!Bulk.reason(gitOutput: "fatal: '/c/wt' contains modified or untracked files, use --force to delete it").contains("--force"))
        #expect(Bulk.reason(gitOutput: "fatal: cannot remove a locked working tree, lock reason: x\nuse 'remove -f -f' to override") == "It is locked.")
        #expect(Bulk.reason(gitOutput: "fatal: '/c/wt' is not a working tree") == "It isn’t a worktree any more.")
        #expect(Bulk.reason(gitOutput: "") == "Git refused.")
        #expect(Bulk.reason(gitOutput: "fatal: something odd") == "Something odd")
    }
}
