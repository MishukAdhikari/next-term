import Foundation
import Testing
@testable import NextTermCore

/// Open in New Worktree: the folder's place and name, the `git worktree add` per target, the window's title,
/// the agent guard's words, `.worktreeinclude`, and Remove Worktree's refusals. Git runs in temporary
/// repositories only.
@Suite struct WorktreesTests {
    // MARK: the target

    /// A branch another worktree holds: Remove Worktree (and Switch) only when the worktree can go, Forget when its
    /// folder is gone, else Open Worktree and why it stays.
    @Test func theQuestionAboutAHeldBranch() {
        let place = "~/Code/xCloud-wt-dev"
        let clean = WorktreeRemoval.heldQuestion(branch: "dev", folder: "xCloud-wt-dev", place: place, verdict: .remove, switching: true)
        #expect(clean.title == "“dev” is checked out in “xCloud-wt-dev”")
        #expect(clean.buttons == ["Remove Worktree and Switch", "Open Worktree", "Cancel"] && clean.actions == [.remove, .open, .cancel] && clean.destructive == 0)
        #expect(clean.info.hasPrefix(place + "\n\nIt has no changes and nothing open in it.") && clean.info.hasSuffix("and keeps dev."))
        #expect(WorktreeRemoval.heldQuestion(branch: "dev", folder: "w", place: place, verdict: .remove, switching: false).buttons.first == "Remove Worktree")
        let gone = WorktreeRemoval.heldQuestion(branch: "dev", folder: "w", place: place, verdict: .forget(losing: nil), switching: true)
        #expect(gone.buttons == ["Forget Worktree and Switch", "Cancel"] && gone.actions == [.forget, .cancel] && gone.destructive == nil)
        #expect(WorktreeRemoval.heldQuestion(branch: "dev", folder: "w", place: place, verdict: .forget(losing: "abc1234"), switching: true).destructive == 0)
        let dirty = WorktreeRemoval.heldQuestion(branch: "dev", folder: "w", place: place, verdict: .refuse("It has 3 changed files.", goTo: false), switching: true)
        #expect(dirty.buttons == ["Open Worktree", "Cancel"] && dirty.actions == [.open, .cancel])
        #expect(dirty.info == place + "\n\nIt has 3 changed files. So it stays: open it to work on dev there.")
        let locked = WorktreeRemoval.heldQuestion(branch: "dev", folder: "w", place: place, verdict: .unlockFirst("It is locked."), switching: false)
        #expect(locked.actions == [.open, .cancel] && locked.info.contains("Unlock is in its row’s menu"))
    }

    @Test func addArgumentsPerTarget() {
        let path = "/Users/me/Code/xCloud-wt-7027-sso"
        #expect(WorktreeTarget.branch("fix/7027-sso").addArguments(path: path) == ["worktree", "add", path, "fix/7027-sso"])
        // Remote-only: the local branch is made, tracking it; the remote's name may hold a "/".
        #expect(WorktreeTarget.remoteBranch(remote: "origin", branch: "rakib/new-panel", localExists: false).addArguments(path: path)
            == ["worktree", "add", "--track", "-b", "rakib/new-panel", path, "origin/rakib/new-panel"])
        #expect(WorktreeTarget.remoteBranch(remote: "my/fork", branch: "x", localExists: false).addArguments(path: path)
            == ["worktree", "add", "--track", "-b", "x", path, "my/fork/x"])
        // A local branch of that name is used, as Checkout does.
        #expect(WorktreeTarget.remoteBranch(remote: "origin", branch: "rakib/new-panel", localExists: true).addArguments(path: path)
            == ["worktree", "add", path, "rakib/new-panel"])
        #expect(WorktreeTarget.revision("refs/tags/v2.9.0", shown: "v2.9.0").addArguments(path: path) == ["worktree", "add", "--detach", path, "refs/tags/v2.9.0"])
        #expect(WorktreeTarget.newBranch("feat/x", base: "main", noTrack: false).addArguments(path: path) == ["worktree", "add", "-b", "feat/x", path, "main"])
        #expect(WorktreeTarget.newBranch("feat/x", base: "origin/main", noTrack: true).addArguments(path: path)
            == ["worktree", "add", "--no-track", "-b", "feat/x", path, "origin/main"])
        #expect(WorktreeTarget.newBranch("feat/x", base: nil, noTrack: false).addArguments(path: path) == ["worktree", "add", "-b", "feat/x", path, "HEAD"])
    }

    @Test func aTypedRevisionIsPinnedToTheCommitGitFound() {
        let sha = "4f2a9c1d0b7e6a5f4e3d2c1b0a9f8e7d6c5b4a39"
        #expect(WorktreeTarget.commit(in: sha + "\n") == sha)
        #expect(WorktreeTarget.commit(in: "warning: refname 'main' is ambiguous.\n" + sha + "\n") == sha)
        #expect(WorktreeTarget.commit(in: "fatal: bad revision\n") == nil)
        #expect(WorktreeTarget.commit(in: "") == nil)
        // What is typed is never read as an option.
        #expect(BranchName.revisionProblem("v1.2.0") == nil)
        #expect(BranchName.revisionProblem("main~3") == nil)
        #expect(BranchName.revisionProblem("-q") == "A revision can’t start with “-”.")
        #expect(BranchName.revisionProblem("a b") == "No spaces in a revision.")
    }

    @Test func whatTheTargetIsCalled() {
        #expect(WorktreeTarget.branch("fix/7027-sso").shortName == "7027-sso")
        #expect(WorktreeTarget.branch("main").shortName == "main")
        #expect(WorktreeTarget.remoteBranch(remote: "my/fork", branch: "rakib/new-panel", localExists: false).shortName == "new-panel")
        #expect(WorktreeTarget.revision("refs/tags/v2.9.0", shown: "v2.9.0").shortName == "v2.9.0")
        #expect(WorktreeTarget.revision("refs/tags/release/2.9", shown: "release/2.9").shortName == "release-2.9")
        let sha = "4f2a9c1d0b7e6a5f4e3d2c1b0a9f8e7d6c5b4a39"
        #expect(WorktreeTarget.revision(sha, shown: sha).shortName == "4f2a9c1")
        #expect(WorktreeTarget.revision("main~3", shown: "main~3").shortName == "main~3")
        #expect(WorktreeTarget.newBranch("feat/new-idea", base: "main", noTrack: false).shortName == "new-idea")
        // The branch it is on, and what the sheet names.
        #expect(WorktreeTarget.remoteBranch(remote: "origin", branch: "a/b", localExists: false).branchName == "a/b")
        #expect(WorktreeTarget.remoteBranch(remote: "origin", branch: "a/b", localExists: false).shown == "origin/a/b")
        #expect(WorktreeTarget.revision("refs/tags/v1", shown: "v1").branchName == nil)
        #expect(WorktreeTarget.newBranch("feat/x", base: "main", noTrack: false).shown == "feat/x")
        #expect(WorktreeFolder.sheetTitle(WorktreeTarget.branch("fix/7027-sso")) == "Open fix/7027-sso in a New Worktree")
    }

    // MARK: where it goes

    @Test func theMainCheckoutAndTheRepositorysName() {
        let code = "/Users/me/Code"
        func main(_ common: String, gitDir: String? = nil, root: String = "/Users/me/Code/xCloud-wt-x", config: String = "") -> String? {
            WorktreeFolder.mainCheckout(commonDir: common, gitDir: gitDir ?? common + "/worktrees/x", root: root, config: config)
        }
        #expect(main(code + "/xCloud/.git") == code + "/xCloud")
        #expect(main(code + "/xCloud/.git", gitDir: code + "/xCloud/.git", root: code + "/xCloud") == code + "/xCloud")
        // A submodule's git folder is in the superproject's .git/modules: its core.worktree names the checkout.
        let modules = code + "/xCloud/.git/modules/vendor/lib"
        let submodule = "[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tworktree = ../../../../vendor/lib\n[remote \"origin\"]\n\turl = ../lib\n"
        #expect(main(modules, config: submodule) == code + "/xCloud/vendor/lib")
        #expect(main(modules, gitDir: modules, root: code + "/xCloud/vendor/lib", config: submodule) == code + "/xCloud/vendor/lib")
        #expect(main("/srv/lib", config: "[core]\n\tworktree = \"/Users/me/Code/lib\"\n") == code + "/lib")
        // Bare: its own folder.
        #expect(main(code + "/app.git", config: "[core]\n\tbare = true\n") == code + "/app.git")
        // A git folder moved out with --separate-git-dir: the checkout whose own git folder it is; from a linked
        // worktree of it, nothing can tell.
        #expect(main(code + "/sep.git", gitDir: code + "/sep.git", root: code + "/repo", config: "[core]\n\tbare = false\n") == code + "/repo")
        #expect(main(code + "/sep.git", config: "[core]\n\tbare = false\n") == nil)
        // Only [core]'s keys count.
        #expect(main(code + "/sep.git", config: "[remote \"origin\"]\n\tworktree = /x\n[Core]\n\tBare\n") == code + "/sep.git")
        #expect(WorktreeFolder.coreSettings("[core]\n=\n;c\n#c\n\n").worktree == nil)

        #expect(WorktreeFolder.repositoryName(mainCheckout: code + "/xCloud") == "xCloud")
        #expect(WorktreeFolder.repositoryName(mainCheckout: code + "/app.git") == "app")
        #expect(WorktreeFolder.repositoryName(mainCheckout: code + "/app/.bare") == "app") // a bare repository kept in its project's folder
    }

    @Test func theLocationRule() {
        let main = "/Users/me/Code/xCloud"
        // Beside the main checkout, never beside a linked worktree the window shows: the main checkout is all it is given.
        #expect(WorktreeFolder.place(mainCheckout: main, location: .beside, claudeWorktreesIgnored: true) == .init(folder: "/Users/me/Code", prefix: "xCloud-wt-"))
        #expect(WorktreeFolder.place(mainCheckout: main, location: .claudeWorktrees, claudeWorktreesIgnored: true)
            == .init(folder: main + "/.claude/worktrees", prefix: ""))
        // Asked for, but the repository doesn't ignore the folder: beside it after all.
        #expect(WorktreeFolder.place(mainCheckout: main, location: .claudeWorktrees, claudeWorktreesIgnored: false) == .init(folder: "/Users/me/Code", prefix: "xCloud-wt-"))
        // A bare repository has no checkout to nest in.
        #expect(WorktreeFolder.place(mainCheckout: "/srv/app.git", location: .claudeWorktrees, claudeWorktreesIgnored: true) == .init(folder: "/srv", prefix: "app-wt-"))
        // A submodule's go beside its outermost superproject's checkout, in no repository's files.
        #expect(WorktreeFolder.place(mainCheckout: main + "/vendor/lib", outermost: main, location: .beside, claudeWorktreesIgnored: false)
            == .init(folder: "/Users/me/Code", prefix: "lib-wt-"))
        #expect(WorktreeFolder.place(mainCheckout: main + "/vendor/lib", outermost: main, location: .claudeWorktrees, claudeWorktreesIgnored: true)
            == .init(folder: main + "/vendor/lib/.claude/worktrees", prefix: ""))
        #expect(WorktreeLocation(rawValue: "beside") == .beside && WorktreeLocation(rawValue: "claudeWorktrees") == .claudeWorktrees)
    }

    @Test func thePrefillAndItsNumbers() {
        var taken: Set<String> = []
        func name(_ prefix: String, _ short: String) -> String { WorktreeFolder.suggestedName(prefix: prefix, short: short) { taken.contains($0) } }
        #expect(name("xCloud-wt-", "7027-sso") == "xCloud-wt-7027-sso")
        taken = ["xCloud-wt-7027-sso"]
        #expect(name("xCloud-wt-", "7027-sso") == "xCloud-wt-7027-sso-2")
        taken = ["xCloud-wt-7027-sso", "xCloud-wt-7027-sso-2"]
        #expect(name("xCloud-wt-", "7027-sso") == "xCloud-wt-7027-sso-3")
        // The short part never starts the folder with "." or "-", and a "/" becomes "-".
        #expect(name("", ".hidden") == "hidden" && name("", "-x") == "x" && name("", "a/b") == "a-b")
        #expect(name("", "") == "worktree")
    }

    @Test func namesAndTheirReasons() {
        let folder = "/Users/me/Code"
        let taken: Set<String> = ["xCloud-wt-7027-sso"]
        let registered: Set<String> = ["xCloud-wt-gone"]
        func problem(_ name: String) -> String? {
            WorktreeFolder.problem(name, in: folder, isTaken: { taken.contains($0) }, isRegistered: { registered.contains($0) }, home: "/Users/me")
        }
        #expect(problem("xCloud-wt-aichat2") == nil)
        #expect(problem("") == "The folder needs a name.")
        #expect(problem("   ") == "The folder needs a name.")
        #expect(problem("xCloud-wt-7027-sso") == "Already exists in ~/Code")
        #expect(problem("xCloud-wt-gone") == "Git still lists a worktree there whose folder is gone: choose Remove Worktree… on its row first.")
        #expect(problem(".hidden") == "A folder name can’t start with “.”.")
        #expect(problem("..") == "A folder name can’t start with “.”.")
        #expect(problem("-x") == "A folder name can’t start with “-”.")
        #expect(problem("a:b") == "A folder name can’t contain “:”.")
        #expect(problem(String(repeating: "a", count: 256)) == "That name is too long for a folder.")
        #expect(problem(String(repeating: "é", count: 128)) == "That name is too long for a folder.") // 256 bytes
        #expect(problem(String(repeating: "a", count: 255)) == nil)
        // A "/" typed by habit becomes "-", as it is typed; spaces at either end go.
        #expect(WorktreeFolder.normalized("fix/7027") == "fix-7027")
        #expect(WorktreeFolder.finalName("  my folder ") == "my folder")
    }

    @Test func whatTheSheetSays() {
        #expect(WorktreeFolder.sheetInfo(checkout: "xCloud", includes: false)
            == "xCloud and its changes stay as they are. The new folder gets committed files only: no .env, vendor/ or node_modules/. List files in .worktreeinclude to copy them.")
        #expect(WorktreeFolder.sheetInfo(checkout: "next-term", includes: true)
            == "next-term and its changes stay as they are. The new folder gets committed files, and copies of the ignored files .worktreeinclude lists.")
        #expect(WorktreeFolder.pathLine(folder: "/Users/me/Code", name: "xCloud-wt-7027-sso", home: "/Users/me") == "~/Code/xCloud-wt-7027-sso")
    }

    /// The folder is made before git runs, so one that appeared since the sheet checked is never taken for
    /// the new worktree (git leaves a branch behind when it finds the folder there).
    @Test func theFolderIsClaimedBeforeGitRuns() throws {
        let base = canonicalPath(FileManager.default.temporaryDirectory.path) + "/nt-claim-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let path = base + "/.claude/worktrees/7027-sso"
        #expect(WorktreeFolder.claim(path, home: "/nowhere") == nil)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: path)) == [])
        #expect(WorktreeFolder.claim(path, home: "/nowhere") == "Already exists in \(base)/.claude/worktrees")
        WorktreeFolder.release(path)
        #expect(!WorktreeFolder.exists(path))
        // Only an empty folder goes: never one git (or anyone) has put something in.
        #expect(WorktreeFolder.claim(path, home: "/nowhere") == nil)
        try "x".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)
        WorktreeFolder.release(path)
        #expect(FileManager.default.fileExists(atPath: path + "/a.txt"))
    }

    @Test func whetherTheRepositoryIgnoresClaudeWorktrees() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        #expect(!WorktreeFolder.ignoresClaudeWorktrees(mainCheckout: repo.path, git: git))
        try repo.write(".gitignore", ".claude/worktrees/\n")
        #expect(WorktreeFolder.ignoresClaudeWorktrees(mainCheckout: repo.path, git: git))
        try repo.write(".gitignore", ".claude/\n")
        #expect(WorktreeFolder.ignoresClaudeWorktrees(mainCheckout: repo.path, git: git))
        try repo.write(".gitignore", "")
        try repo.write(".git/info/exclude", ".claude/worktrees\n")
        #expect(WorktreeFolder.ignoresClaudeWorktrees(mainCheckout: repo.path, git: git))
    }

    // MARK: the window

    @Test func theWindowsTitle() {
        #expect(WorktreeWindow.title(repository: "xCloud", folder: "xCloud-wt-7027-sso") == "xCloud ▸ 7027-sso")
        #expect(WorktreeWindow.title(repository: "xCloud", folder: "xcloud-wt-aichat") == "xCloud ▸ aichat") // his own folders are lower case
        #expect(WorktreeWindow.title(repository: "next-term", folder: "n-worktree") == "next-term ▸ n-worktree")
        #expect(WorktreeWindow.title(repository: "xCloud", folder: "xCloud-wt-") == "xCloud ▸ xCloud-wt-")
    }

    @Test func aLinkedWorktreeKnowsItsRepository() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        let linked = repo.base + "/xCloud-wt-7027-sso", nested = repo.path + "/.claude/worktrees/side"
        repo.run(["worktree", "add", "-q", "-b", "fix/7027-sso", linked])
        repo.run(["worktree", "add", "-q", "-b", "side", nested])
        #expect(WorktreeWindow.repository(ofLinkedWorktree: linked) == .init(name: "xCloud", mainCheckout: repo.path))
        #expect(WorktreeWindow.repository(ofLinkedWorktree: nested)?.name == "xCloud")
        #expect(WorktreeWindow.repository(ofLinkedWorktree: repo.path) == nil) // the main checkout
        #expect(WorktreeWindow.repository(ofLinkedWorktree: repo.base) == nil) // no repository
    }

    @Test func aSubmodulesMainCheckoutIsItsFolderNotItsGitFolder() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git), lib = try TemporaryRepository(git: git)
        defer { repo.remove(); lib.remove() }
        repo.run(["-c", "protocol.file.allow=always", "submodule", "add", "-q", lib.path, "vendor/lib"])
        let checkout = repo.path + "/vendor/lib", linked = repo.base + "/lib-wt-feat"
        repo.run(["-C", checkout, "worktree", "add", "-q", "-b", "feat", linked])
        // git names its main worktree by its git folder, .git/modules/vendor/lib: the model says the checkout.
        let model = try #require(BranchModel.read(at: checkout, git: git))
        #expect(model.mainCheckout.map(canonicalPath) == checkout)
        #expect(model.worktrees.first.map { canonicalPath($0.path) } == checkout)
        #expect(model.worktrees.first.map(model.isMainCheckout) == true)
        #expect(model.local("main").flatMap(model.otherWorktree) == nil) // checked out here, not elsewhere
        let fromLinked = try #require(BranchModel.read(at: linked, git: git))
        #expect(fromLinked.mainCheckout.map(canonicalPath) == checkout)
        #expect(fromLinked.local("main").flatMap(fromLinked.otherWorktree).map(canonicalPath) == checkout)
        #expect(fromLinked.worktrees.last.map(fromLinked.isMainCheckout) == false)
        // New worktrees go beside the superproject, not into its files or its .git.
        #expect(canonicalPath(WorktreeFolder.outermostCheckout(checkout, git: git)) == repo.path)
        #expect(WorktreeFolder.outermostCheckout(repo.path, git: git) == repo.path)
        // Its window: the submodule's checkout is a main checkout, though its .git is a file.
        #expect(WorktreeWindow.repository(ofLinkedWorktree: checkout) == nil)
        #expect(WorktreeWindow.repository(ofLinkedWorktree: linked) == .init(name: "lib", mainCheckout: checkout))
    }

    @Test func aGitFolderMovedOutOfItsCheckout() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        let checkout = repo.base + "/repo", linked = repo.base + "/repo-wt-y"
        repo.run(["-C", repo.base, "init", "-q", "--separate-git-dir=" + repo.base + "/sep.git", checkout])
        repo.run(["-C", checkout, "commit", "-q", "--allow-empty", "-m", "One"])
        repo.run(["-C", checkout, "worktree", "add", "-q", "-b", "y", linked])
        let model = try #require(BranchModel.read(at: checkout, git: git))
        #expect(model.mainCheckout.map(canonicalPath) == checkout)
        #expect(model.worktrees.first.map { canonicalPath($0.path) } == checkout)
        // From the linked worktree nothing says where the checkout is: none is made up.
        #expect(try #require(BranchModel.read(at: linked, git: git)).mainCheckout == nil)
        #expect(WorktreeWindow.repository(ofLinkedWorktree: checkout) == nil)
        #expect(WorktreeWindow.repository(ofLinkedWorktree: linked)?.name == "sep")
    }

    // MARK: the guard

    @Test func theGuardsWordsForEveryCaller() {
        let claude = AgentGuard.Agent(program: "claude", tab: "✳ Slack thread discussion")
        let codex = AgentGuard.Agent(program: "codex", tab: "v2.9.0 / #7027 session")
        #expect(AgentGuard.title([claude]) == "Claude Code is working in this folder")
        #expect(AgentGuard.title([AgentGuard.Agent(program: "", tab: "zsh")]) == "An agent is working in this folder")
        #expect(AgentGuard.title([claude, codex]) == "2 agents are working in this folder")
        #expect(AgentGuard.info([claude], .switching(to: "fix/7027-sso"))
            == "In the tab “✳ Slack thread discussion”. Switching to fix/7027-sso changes the files under it.")
        #expect(AgentGuard.info([claude, codex], .switching(to: "fix/7027-sso"))
            == "Claude Code in “✳ Slack thread…” and Codex in “v2.9.0 / #7027 session”. Switching to fix/7027-sso changes the files under them.")
        let third = AgentGuard.Agent(program: "claude", tab: "tests")
        #expect(AgentGuard.info([claude, codex, third], .updating).hasPrefix("Claude Code in “✳ Slack thread…”, Codex in “v2.9.0 / #7027 session” and Claude Code in “tests”. Updating"))
        #expect(AgentGuard.info([claude], .continuing) == "In the tab “✳ Slack thread discussion”. Continuing changes the files under it.")
        #expect(AgentGuard.info([claude], .skipping).contains("Skipping changes the files"))
        #expect(AgentGuard.info([claude], .switching(to: nil)).contains("Switching branches changes the files"))
        #expect(AgentGuard.info([claude], .rollingBack) == "In the tab “✳ Slack thread discussion”. Rolling back changes the files under it.")
        // Each caller's button, and the worktree button only for a switch.
        let anyway: [(AgentGuard.Action, String)] = [(.switching(to: "x"), "Switch Anyway"), (.updating, "Update Anyway"), (.merging, "Merge Anyway"),
                                                      (.rebasing, "Rebase Anyway"), (.continuing, "Continue Anyway"), (.skipping, "Skip Anyway"),
                                                      (.aborting, "Abort Anyway"), (.rollingBack, "Roll Back Anyway")]
        for (action, label) in anyway {
            #expect(AgentGuard.anyway(action) == label)
            #expect(AgentGuard.buttons(action, worktree: false) == [label, "Cancel"])
        }
        #expect(AgentGuard.buttons(.switching(to: "x"), worktree: true) == ["Open in New Worktree…", "Switch Anyway", "Cancel"])
        #expect(AgentGuard.buttons(.updating, worktree: true) == ["Update Anyway", "Cancel"]) // git can't check its branch out twice
    }

    // MARK: .worktreeinclude

    @Test func onlyIgnoredFilesItListsInsideTheRepository() {
        let listed = [".env", "config/local.json", "untracked.txt", "../outside", "/etc/passwd", "a/../../b", ".git/config", "", "./x"]
        let ignored: Set<String> = [".env", "config/local.json", "../outside", "/etc/passwd", "a/../../b", ".git/config", "./x"]
        #expect(WorktreeInclude.select(listed: listed, ignored: ignored) == [".env", "config/local.json"])
    }

    @Test func copiesRegularFilesAndNeverThroughALink() throws {
        let base = canonicalPath(FileManager.default.temporaryDirectory.path) + "/nt-include-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let source = base + "/src", destination = base + "/dst", outside = base + "/outside"
        let fm = FileManager.default
        for folder in [source + "/config", source + "/linked", destination + "/escape", outside] { try fm.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try "SECRET=1\n".write(toFile: source + "/.env", atomically: true, encoding: .utf8)
        try "{}\n".write(toFile: source + "/config/local.json", atomically: true, encoding: .utf8)
        try "out\n".write(toFile: outside + "/secret", atomically: true, encoding: .utf8)
        // A link in the source to a file outside it, and a folder in the destination that is a link out.
        try fm.createSymbolicLink(atPath: source + "/link.env", withDestinationPath: outside + "/secret")
        try fm.removeItem(atPath: destination + "/escape")
        try fm.createSymbolicLink(atPath: destination + "/escape", withDestinationPath: outside)
        try "x\n".write(toFile: source + "/escape-file", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: source + "/escape", withIntermediateDirectories: true)
        try "y\n".write(toFile: source + "/escape/inside", atomically: true, encoding: .utf8)
        // Already there: kept.
        try "mine\n".write(toFile: destination + "/kept.txt", atomically: true, encoding: .utf8)
        try "theirs\n".write(toFile: source + "/kept.txt", atomically: true, encoding: .utf8)

        let result = WorktreeInclude.copy([".env", "config/local.json", "link.env", "escape/inside", "kept.txt", "missing"], from: source, to: destination)
        #expect(result.copied == [".env", "config/local.json"])
        #expect(result.skipped == ["link.env", "escape/inside", "kept.txt", "missing"])
        #expect((try? String(contentsOfFile: destination + "/.env", encoding: .utf8)) == "SECRET=1\n")
        #expect((try? String(contentsOfFile: destination + "/config/local.json", encoding: .utf8)) == "{}\n")
        #expect(!fm.fileExists(atPath: outside + "/inside")) // nothing written through the link
        #expect((try? String(contentsOfFile: destination + "/kept.txt", encoding: .utf8)) == "mine\n")
    }

    @Test func theFilesARepositorysWorktreeIncludeMatches() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        #expect(!WorktreeInclude.exists(in: repo.path))
        #expect(WorktreeInclude.files(in: repo.path, git: git).isEmpty)
        try repo.write(".gitignore", ".env\nnode_modules/\n")
        try repo.write(".env", "SECRET=1\n")
        try repo.write("node_modules/x/index.js", "m\n")
        try repo.write("notes.txt", "untracked, not ignored\n")
        try repo.write(".worktreeinclude", ".env\nnotes.txt\n")
        #expect(WorktreeInclude.exists(in: repo.path))
        #expect(WorktreeInclude.files(in: repo.path, git: git) == [".env"]) // listed and ignored; notes.txt is only listed
        try repo.write(".worktreeinclude", ".env\nnode_modules/\n")
        #expect(WorktreeInclude.files(in: repo.path, git: git) == [".env", "node_modules/x/index.js"])
    }

    // MARK: Remove Worktree…

    @Test func removeWorktreesRefusals() {
        typealias F = WorktreeRemoval.Facts
        #expect(WorktreeRemoval.verdict(F()) == .remove)
        #expect(WorktreeRemoval.verdict(F(isMain: true)) == .refuse("It is the repository’s main checkout.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(isMissing: true)) == .forget(losing: nil))
        #expect(WorktreeRemoval.verdict(F(agents: [AgentGuard.Agent(program: "claude", tab: "✳ Fix it")]))
            == .refuse("Claude Code is working in it, in the tab “✳ Fix it”.", goTo: true))
        #expect(WorktreeRemoval.verdict(F(windows: ["xCloud ▸ 7027-sso"])) == .refuse("The window “xCloud ▸ 7027-sso” is open on it.", goTo: true))
        #expect(WorktreeRemoval.verdict(F(tabs: ["zsh"])) == .refuse("The tab “zsh” is in it.", goTo: true))
        let holder = LockHolder(pid: 7639, started: nil, program: "claude")
        #expect(WorktreeRemoval.verdict(F(lockReason: "claude agent a (pid 7639)", holder: holder, holderAlive: true))
            == .refuse("Claude Code (pid 7639) holds it.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(lockReason: "claude agent a (pid 7639)", holder: holder, holderAlive: false))
            == .unlockFirst("It is locked by Claude Code (pid 7639), which has ended."))
        #expect(WorktreeRemoval.verdict(F(lockReason: "moving it to the new disk")) == .unlockFirst("It is locked: moving it to the new disk."))
        #expect(WorktreeRemoval.verdict(F(lockReason: "")) == .unlockFirst("It is locked, with no reason given."))
        #expect(WorktreeRemoval.verdict(F(changedFiles: 3)) == .refuse("It has 3 changed files.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(changedFiles: 1)) == .refuse("It has 1 changed file.", goTo: false))
        // A missing folder that is locked isn't forgotten: git keeps a locked entry.
        #expect(WorktreeRemoval.verdict(F(isMissing: true, lockReason: "on a disk that is out")) == .unlockFirst("It is locked: on a disk that is out."))
        // The first reason wins: an agent before the changes it made.
        #expect(WorktreeRemoval.verdict(F(agents: [AgentGuard.Agent(program: "codex", tab: "t")], changedFiles: 4))
            == .refuse("Codex is working in it, in the tab “t”.", goTo: true))
        // What git is in the middle of there goes with it, and so does a commit no branch or tag has.
        let rebase = GitInProgress.rebase(branch: "fix/x", onto: nil, step: 2, total: 5)
        #expect(WorktreeRemoval.verdict(F(inProgress: rebase))
            == .refuse("A rebase of fix/x is in progress there: finish or abort it there first.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(inProgress: .merge, changedFiles: 2))
            == .refuse("A merge is in progress there: finish or abort it there first.", goTo: false))
        let sha = "4f2a9c1d0b7e6a5f4e3d2c1b0a9f8e7d6c5b4a39"
        #expect(WorktreeRemoval.verdict(F(headOnNoBranch: true, head: sha))
            == .refuse("It is detached at 4f2a9c1, a commit no branch or tag has: removing the worktree would lose it. New Branch… there keeps it.",
                       goTo: false))
        #expect(WorktreeRemoval.verdict(F(changedFiles: 1, headOnNoBranch: true, head: sha)) == .refuse("It has 1 changed file.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(head: sha)) == .remove)
        #expect(WorktreeRemoval.verdict(F(isMissing: true, headOnNoBranch: true, head: sha)) == .forget(losing: "4f2a9c1"))
        #expect(WorktreeRemoval.arguments(path: "/w") == ["worktree", "remove", "/w"]) // never --force
        // The popup reads agents' busy worktrees: never the index lock.
        #expect(WorktreeRemoval.statusArguments(path: "/w").starts(with: ["-C", "/w", "--no-optional-locks", "status"]))
        // git status's entries: a rename's old path is no entry of its own.
        #expect(WorktreeRemoval.countStatus(Data(" M a.txt\0?? new.txt\0R  b.txt\0old b.txt\0".utf8)) == 3)
        #expect(WorktreeRemoval.countStatus(Data()) == 0)
    }

    @Test func theRefusalNamesTheFilesThatBlockIt() {
        typealias F = WorktreeRemoval.Facts
        #expect(WorktreeRemoval.verdict(F(changedFiles: 4, changedPaths: [".brief/", "phpunit.12134.xml", "tests/Foo.php"]))
            == .refuse("It has 4 uncommitted changes: .brief/, phpunit.12134.xml, tests/Foo.php and 1 more.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(changedFiles: 1, changedPaths: ["new.txt"]))
            == .refuse("It has 1 uncommitted change: new.txt.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(changedFiles: 2, changedPaths: ["a.txt", "b/"]))
            == .refuse("It has 2 uncommitted changes: a.txt and b/.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(changedFiles: 3, changedPaths: ["a", "b", "c"]))
            == .refuse("It has 3 uncommitted changes: a, b and c.", goTo: false))
        // Without the names, only the count, as before.
        #expect(WorktreeRemoval.verdict(F(changedFiles: 2)) == .refuse("It has 2 changed files.", goTo: false))
        #expect(WorktreeRemoval.refusals(F(lockReason: "moving", changedFiles: 5, changedPaths: ["a", "b", "c"]))
            == ["It is locked: moving.", "It has 5 uncommitted changes: a, b, c and 2 more."])
        // git status's names: a rename by its new name, an untracked folder with its slash, at most `limit`.
        let status = Data(" M a.txt\0R  b.txt\0old b.txt\0?? .brief/\0?? x y.xml\0".utf8)
        #expect(WorktreeRemoval.statusPaths(status, limit: 3) == ["a.txt", "b.txt", ".brief/"])
        #expect(WorktreeRemoval.statusPaths(status, limit: 10) == ["a.txt", "b.txt", ".brief/", "x y.xml"])
        #expect(WorktreeRemoval.statusPaths(Data(), limit: 3).isEmpty)
        // A rename only in the work tree (Y: `git add -N` of a moved file) has its old path after it too.
        let workTreeRename = Data(" R moved.txt\0src_a.txt\0".utf8)
        #expect(WorktreeRemoval.statusPaths(workTreeRename, limit: 3) == ["moved.txt"])
        #expect(WorktreeRemoval.countStatus(workTreeRename) == 1)
        #expect(WorktreeRemoval.countStatus(Data(" C copy.txt\0orig.txt\0?? n\0".utf8)) == 2)
        // A name that would break or turn the sentence is shown escaped.
        #expect(WorktreeRemoval.verdict(F(changedFiles: 2, changedPaths: ["a\nb.txt", "x\u{202E}gpj.exe"]))
            == .refuse("It has 2 uncommitted changes: a\\nb.txt and x\\u{202E}gpj.exe.", goTo: false))
        #expect(WorktreeRemoval.visible("plain é 👩‍💻.txt") == "plain é 👩‍💻.txt")
        // git status that can't be read keeps the worktree.
        #expect(WorktreeRemoval.verdict(F(changesUnread: true)) == .refuse("Git couldn’t read its changes, so it stays.", goTo: false))
        #expect(WorktreeRemoval.verdict(F(isMissing: true, changesUnread: true)) == .forget(losing: nil))
    }

    @Test func aWorkTreeRenameIsReadAsGitGivesIt() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        try repo.write("src_a.txt", "a\n")
        repo.run(["add", "src_a.txt"])
        repo.run(["commit", "-qm", "a"])
        try FileManager.default.moveItem(atPath: repo.path + "/src_a.txt", toPath: repo.path + "/moved.txt")
        repo.run(["add", "-N", "moved.txt"])
        let changes = try #require(WorktreeRemoval.changes(at: repo.path, git: git))
        #expect(!changes.paths.contains("_a.txt"))
        #expect(changes.paths.contains("moved.txt"))
    }

    @Test func aWorktreesChangesAreReadByName() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        try repo.write("a.txt", "changed\n")
        try repo.write(".brief/notes.md", "x\n")
        try repo.write("phpunit.12134.xml", "<x/>\n")
        let changes = try #require(WorktreeRemoval.changes(at: repo.path, git: git))
        #expect(changes.count == 3 && Set(changes.paths) == [".brief/", "phpunit.12134.xml", "a.txt"])
        #expect(WorktreeRemoval.changedFiles(at: repo.path, git: git) == 3)
    }

    @Test func whatRemoveAndForgetSayGoes() {
        #expect(WorktreeRemoval.removeInfo(branch: "fix/7027-sso", head: "4f2a9c1d0b")
            == "Its folder is deleted, with the ignored files in it. The branch fix/7027-sso stays, with its commits.")
        #expect(WorktreeRemoval.removeInfo(branch: nil, head: "4f2a9c1d0b")
            == "Its folder is deleted, with the ignored files in it. It is detached at 4f2a9c1, which a branch or tag keeps.")
        // Forgetting deletes git's record of it, and with it the worktree's HEAD and reflog: never "nothing on disk".
        #expect(WorktreeRemoval.forgetInfo(branch: "fix/x", losing: nil)
            == "Its folder is gone, but git still lists it, and keeps fix/x checked out there. Forgetting it deletes only git’s record of it.")
        #expect(WorktreeRemoval.forgetInfo(branch: nil, losing: "4f2a9c1")
            == "Its folder is gone, but git still lists it. Forgetting it deletes only git’s record of it. Its commit 4f2a9c1 is on no branch or tag and goes with it: make a branch at 4f2a9c1 first to keep it.")
    }

    @Test func closeAndRemoveWorktreeSaysWhatGoesAndWhyItStays() {
        #expect(WorktreeRemoval.closingInfo(branch: "claude/auto-danger")
            == "Deletes its folder, with the ignored files in it. The branch claude/auto-danger stays, with its commits.")
        #expect(WorktreeRemoval.closingInfo(branch: nil) == "Deletes its folder, with the ignored files in it.")
        #expect(WorktreeRemoval.whyItStays(.remove) == nil)
        #expect(WorktreeRemoval.whyItStays(.refuse("It has 3 changed files.", goTo: false))
            == "It has 3 changed files. Commit or discard them first: Remove Worktree never deletes changes.")
        #expect(WorktreeRemoval.whyItStays(.refuse("The tab “zsh” is in it.", goTo: true)) == "The tab “zsh” is in it. Close it there first.")
        #expect(WorktreeRemoval.whyItStays(.refuse("A merge is in progress there: finish or abort it there first.", goTo: false))
            == "A merge is in progress there: finish or abort it there first.")
        #expect(WorktreeRemoval.whyItStays(.unlockFirst("It is locked: in use."))?.hasSuffix("unlock it from its row in Git › Worktrees… first.") == true)
        #expect(WorktreeRemoval.whyItStays(.forget(losing: nil)) == "Its folder is gone already: Git › Worktrees… forgets it.")
    }

    @Test func aDetachedWorktreesCommitOnNoBranch() throws {
        guard let git = GitRunner.locateGit() else { return }
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        let detached = repo.base + "/xCloud-wt-det"
        repo.run(["worktree", "add", "-q", "--detach", detached, "HEAD"])
        let head = { repo.output(["-C", detached, "rev-parse", "HEAD"]) }
        // At a commit main has: kept.
        #expect(!WorktreeRemoval.isOnNoBranch(head(), in: repo.path, git: git))
        // A commit made there: only the worktree has it.
        try "two\n".write(toFile: detached + "/a.txt", atomically: true, encoding: .utf8)
        repo.run(["-C", detached, "commit", "-qam", "Two"])
        let made = head()
        #expect(made.count == 40)
        #expect(WorktreeRemoval.isOnNoBranch(made, in: repo.path, git: git))
        // A tag keeps it, and so would a branch.
        repo.run(["tag", "keep", made])
        #expect(!WorktreeRemoval.isOnNoBranch(made, in: repo.path, git: git))
        // git can't say: not shown to be kept.
        #expect(WorktreeRemoval.isOnNoBranch(String(repeating: "0", count: 40), in: repo.path, git: git))
    }

    // MARK: closing a worktree's window

    /// The one question closing a linked worktree's window asks: Close Window (Return), Cancel (Escape) and, set
    /// apart, Close and Remove Worktree when nothing would be lost; else only the first two, with every reason it stays.
    @Test func closingAWorktreesWindowAsksOneQuestion() {
        typealias F = WorktreeRemoval.Facts
        // Idle, clean and pushed: offered, with what goes and that the branch stays.
        let clean = WorktreeRemoval.closeQuestion(facts: F(), stops: "", branch: "agent/x")
        #expect(clean.title == "Close this window?")
        #expect(clean.buttons == ["Close Window", "Cancel"] && clean.alternative == "Close and Remove Worktree")
        #expect(clean.info == "")
        #expect(clean.note == "Deletes its folder, with the ignored files in it. The branch agent/x stays, with its commits.")
        // One changed file: said, and only Close Window and Cancel.
        let dirty = WorktreeRemoval.closeQuestion(facts: F(changedFiles: 1), stops: "", branch: "agent/x")
        #expect(dirty.buttons == ["Close Window", "Cancel"] && dirty.alternative == nil && dirty.note == nil)
        #expect(dirty.info == "The worktree can’t be removed now:\nIt has 1 changed file.")
        // Commits not pushed never refuse it: a note line says how many the branch keeps.
        let unpushed = WorktreeRemoval.closeQuestion(facts: F(unpushedCommits: 3), stops: "", branch: "agent/x")
        #expect(unpushed.alternative == "Close and Remove Worktree")
        #expect(unpushed.note == "Deletes its folder, with the ignored files in it. The branch agent/x stays, with its commits."
            + "\nIt keeps 3 commits not pushed yet.")
        #expect(WorktreeRemoval.closeQuestion(facts: F(unpushedCommits: 1), stops: "", branch: "agent/x").note?
            .hasSuffix("\nIt keeps 1 commit not pushed yet.") == true)
        // A busy window: what closing stops, and removal, on the one question.
        let busy = WorktreeRemoval.closeQuestion(facts: F(), stops: "Closing it stops “sleep 300”.", branch: "agent/x")
        #expect(busy.info == "Closing it stops “sleep 300”." && busy.alternative == "Close and Remove Worktree")
        // An agent elsewhere working in it, a window, a lock and changes: every reason, in that order, under what closing stops.
        let holder = LockHolder(pid: 7639, started: nil, program: "claude")
        let many = WorktreeRemoval.closeQuestion(facts: F(agents: [AgentGuard.Agent(program: "claude", tab: "✳ Fix it")], windows: ["xCloud ▸ dev"],
                                                          lockReason: "agent", holder: holder, holderAlive: true, changedFiles: 2, unpushedCommits: 4),
                                                 stops: "Closing it stops “npm test”.", branch: "agent/x")
        #expect(many.buttons == ["Close Window", "Cancel"] && many.alternative == nil && many.note == nil)
        #expect(many.info == "Closing it stops “npm test”.\n\nThe worktree can’t be removed now:\n"
            + "Claude Code is working in it, in the tab “✳ Fix it”.\nThe window “xCloud ▸ dev” is open on it.\n"
            + "Claude Code (pid 7639) holds it.\nIt has 2 changed files.")
        // Detached: no branch to name, and a commit only it has keeps it.
        let sha = "4f2a9c1d0b7e6a5f4e3d2c1b0a9f8e7d6c5b4a39"
        #expect(WorktreeRemoval.closeQuestion(facts: F(head: sha), stops: "", branch: nil).note == "Deletes its folder, with the ignored files in it.")
        #expect(WorktreeRemoval.closeQuestion(facts: F(headOnNoBranch: true, head: sha), stops: "", branch: nil).alternative == nil)
        // Its folder gone: nothing to delete, so nothing offered.
        let gone = WorktreeRemoval.closeQuestion(facts: F(isMissing: true), stops: "", branch: "agent/x")
        #expect(gone.alternative == nil && gone.info.hasSuffix("Its folder is gone already: Git › Worktrees… forgets it."))
    }

    /// Every reason removal is refused, in the verdict's order; none exactly when the verdict removes it.
    @Test func everyReasonAWorktreeStays() {
        typealias F = WorktreeRemoval.Facts
        #expect(WorktreeRemoval.refusals(F()).isEmpty && WorktreeRemoval.refusals(F(unpushedCommits: 9)).isEmpty)
        #expect(WorktreeRemoval.refusals(F(lockReason: "moving", changedFiles: 1)) == ["It is locked: moving.", "It has 1 changed file."])
        #expect(WorktreeRemoval.refusals(F(tabs: ["zsh", "npm"], inProgress: .merge))
            == ["The tab “zsh” is in it.", "The tab “npm” is in it.", "A merge is in progress there: finish or abort it there first."])
        #expect(WorktreeRemoval.refusals(F(isMain: true)) == ["It is the repository’s main checkout."])
    }

    /// The commits on a worktree's branch that no remote branch has: counted, never a reason to keep it.
    @Test func commitsNoRemoteBranchHas() throws {
        guard let git = GitRunner.locateGit() else { return }
        #expect(WorktreeRemoval.unpushedArguments(branch: "agent/x") == ["rev-list", "--count", "refs/heads/agent/x", "--not", "--remotes"])
        let repo = try TemporaryRepository(git: git)
        defer { repo.remove() }
        let remote = repo.base + "/remote.git"
        repo.run(["init", "-q", "--bare", remote])
        repo.run(["remote", "add", "origin", remote])
        let tree = repo.base + "/xCloud-wt-agent"
        repo.run(["worktree", "add", "-q", "-b", "agent/x", tree])
        repo.run(["push", "-q", "origin", "agent/x"])
        #expect(WorktreeRemoval.unpushedCommits(branch: "agent/x", in: repo.path, git: git) == 0)
        for n in 1...3 {
            try "\(n)\n".write(toFile: tree + "/a.txt", atomically: true, encoding: .utf8)
            repo.run(["-C", tree, "commit", "-qam", "Step \(n)"])
        }
        #expect(WorktreeRemoval.unpushedCommits(branch: "agent/x", in: repo.path, git: git) == 3)
        #expect(WorktreeRemoval.unpushedCommits(branch: "no/such", in: repo.path, git: git) == nil)
    }

    @Test func gitsAlreadyExistsIsItsOwnFailure() {
        #expect(GitOutput.classify("Preparing worktree (new branch 'b2')\nfatal: '/Users/me/Code/xCloud-wt-x' already exists")
            == .pathExists(path: "/Users/me/Code/xCloud-wt-x"))
        #expect(GitOutput.classify("fatal: a branch named 'b2' already exists") == nil)
    }
}

/// A repository of its own in a temporary folder, named xCloud, with one commit.
struct TemporaryRepository {
    let git: String
    let base: String
    var path: String { base + "/xCloud" }

    init(git: String) throws {
        self.git = git
        base = canonicalPath(FileManager.default.temporaryDirectory.path) + "/nt-worktrees-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: base + "/xCloud", withIntermediateDirectories: true)
        run(["init", "-q"])
        try write("a.txt", "hi\n")
        run(["add", "a.txt"])
        run(["commit", "-qm", "One"])
    }

    @discardableResult
    func run(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", path, "-c", "user.name=T", "-c", "user.email=t@t", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false",
                       "-c", "core.hooksPath=/dev/null"] + args
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// What git prints, trimmed.
    func output(_ args: [String]) -> String {
        guard let data = GitRunner.run(git, ["-C", path] + args, timeout: 10) else { return "" }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func write(_ name: String, _ text: String) throws {
        let url = URL(fileURLWithPath: path).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(atPath: base) }
}
