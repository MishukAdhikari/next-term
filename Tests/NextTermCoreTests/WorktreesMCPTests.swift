import Foundation
import Testing
@testable import NextTermCore

/// list_worktrees and remove_worktrees: each worktree's entry, whether it can go and why not, and the paths given.
@Suite struct WorktreesMCPTests {
    @Test func toolsAreListedAndTagged() throws {
        let list = try #require(MCPServer.tool(named: "list_worktrees"))
        let remove = try #require(MCPServer.tool(named: "remove_worktrees"))
        #expect(list.readOnly && !list.destructive)
        #expect(!remove.readOnly && remove.destructive)
        #expect(MCPServer.scopeTags["list_worktrees"] == .read)
        #expect(MCPServer.scopeTags["remove_worktrees"] == .write)
        #expect(MCPServer.families.contains("list_worktrees, remove_worktrees"))
        #expect(MCPServer.families.contains("commit, remove_worktrees, focus_tab"))
    }

    @Test func cleanWorktreeCanGo() {
        let w = Worktree(path: "/r/.claude/worktrees/fix", head: "abc1234def", branch: "fix/login")
        let upstream = BranchRef(name: "fix/login", isRemote: false, sha: "abc1234def", upstream: "origin/fix/login", ahead: 2, behind: 0)
        let tab = WorktreeListing.TabIn(id: "t1", title: "zsh", program: nil, agent: false)
        let entry = WorktreeListing.entry(w, isMain: false, facts: .init(unpushedCommits: 2), upstream: upstream, tabs: [tab], bytes: 3_000_000_000)
        #expect(entry["branch"] as? String == "fix/login")
        #expect(entry["can_go"] as? Bool == true)
        #expect(entry["why_not"] == nil)
        #expect(entry["unpushed_commits"] as? Int == 2)
        #expect(entry["upstream"] as? String == "origin/fix/login")
        #expect(entry["ahead"] as? Int == 2)
        #expect(entry["size"] as? String == "3 GB")
        #expect((entry["tabs"] as? [[String: Any]])?.first?["id"] as? String == "t1")
    }

    @Test func busyWorktreeSaysWhy() {
        let w = Worktree(path: "/r/wt", head: "abc1234def", branch: nil)
        let facts = WorktreeRemoval.Facts(tabs: ["zsh"], changedFiles: 1, changedPaths: ["a.txt"], unpushedCommits: 5)
        let entry = WorktreeListing.entry(w, isMain: false, facts: facts, upstream: nil, tabs: [], bytes: nil)
        #expect(entry["detached_at"] as? String == "abc1234")
        #expect(entry["can_go"] as? Bool == false)
        #expect(entry["why_not"] as? [String] == ["The tab “zsh” is in it.", "It has 1 uncommitted change: a.txt."])
        #expect(entry["unpushed_commits"] == nil)
        #expect(entry["size"] == nil)
    }

    @Test func mainCheckoutNeverGoes() {
        let w = Worktree(path: "/r", head: "abc", branch: "main")
        let entry = WorktreeListing.entry(w, isMain: true, facts: .init(isMain: true), upstream: nil, tabs: [], bytes: nil)
        #expect(entry["main"] as? Bool == true)
        #expect(entry["can_go"] as? Bool == false)
    }

    @Test func goneFolderLosingACommitStays() {
        let standing = WorktreeListing.standing(.init(isMissing: true, headOnNoBranch: true, head: "1234567890"))
        #expect(!standing.canGo)
        #expect(standing.whyNot.first?.contains("1234567") == true)
        #expect(WorktreeListing.standing(.init(isMissing: true)).canGo)
    }

    @Test func requestedPaths() throws {
        let home = NSHomeDirectory()
        let paths = try WorktreeListing.requested(["~/a/", "/b", "/b//"]).get()
        #expect(paths == [home + "/a", "/b"])
        #expect((try? WorktreeListing.requested([]).get()) == nil)
        #expect((try? WorktreeListing.requested(["relative"]).get()) == nil)
        #expect((try? WorktreeListing.requested(Array(repeating: "/x", count: 51)).get()) == nil)
        #expect((try? WorktreeListing.requested("/a").get()) == nil)
    }
}
