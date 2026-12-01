import AppKit
import NextTermCore

/// What the branch popup and the Git menu do. Each is a few git commands with fixed flags (run by
/// GitWriter, so each is in Git Commands as it would be typed), with the rules from the design: never
/// change files under a working agent without asking, never discard without a way back (a stash is kept, by
/// its id; a rollback keeps every file and its index entry for Undo), say what an error means and offer a
/// terminal when a person is needed.
struct GitActions {
    let popup: BranchPopupController
    init(_ popup: BranchPopupController) { self.popup = popup }

    var controller: TerminalWindowController? { popup.window }
    var window: NSWindow? { controller?.window }
    var model: BranchModel? { popup.model }
    var root: String { model?.root ?? "" }

    /// A sheet is over the window. The Git menu's commands are off while one is; a second press of the same command
    /// before it is up does nothing (TerminalWindowController.gitAsking). Two different commands pressed together pass
    /// both: where one would ask, it asks nothing while a sheet is up, so no second question waits.
    var sheetIsUp: Bool { window?.attachedSheet != nil }

    /// Called once the command's question or sheet is up, or it ended without one: the Git menu's key gives back its
    /// claim (TerminalWindowController.gitAsking). Nothing for the branch popup's own calls.
    var settle: () -> Void = {}

    /// `place`: the worktree and repository to run in, when they must be those of an earlier step (a rollback's Undo),
    /// not what the window shows now.
    func run(_ title: String, _ steps: [[String]], in place: (root: String, repository: String)? = nil, activity: GitWriter.Activity? = nil,
             then: @escaping (GitWriter.Result) -> Void) {
        let popup = self.popup
        let controller = self.controller
        let root = place?.root ?? self.root
        AgentPlaces.shared.noteOwnGit(steps, in: root) // a switch it makes is yours, not an agent's
        GitWriter.shared.run(title, in: root, repository: place?.repository ?? model?.commonDir ?? root, steps: steps, activity: activity) { result in
            AgentPlaces.shared.noteOwnGit(steps, in: root)
            controller?.sidebar.git.refresh()
            popup.reload()
            then(result)
        }
    }

    /// `begun`: GitToast's count as the work began, for a notice that waits for the branches to be read again (an Undo
    /// that came up meanwhile stays).
    func toast(_ text: String, begun: Int? = nil) { GitToast.show(text, in: window, begun: begun) }

    // MARK: agents

    /// Agents running in tabs in this worktree (not in a worktree nested inside it), by the folder each agent
    /// works in, not its shell's.
    func agentsHere() -> [TerminalTab] {
        let root = canonicalPath(self.root)
        let nested = (model?.worktrees ?? []).map { canonicalPath($0.path) }.filter { $0 != root && $0.hasPrefix(root + "/") }
        return AppDelegate.shared.controllers.flatMap(\.tabs).filter { tab in
            guard tab.remote == nil, tab.status.running, tab.status.kind == .agent else { return false }
            let folder = canonicalPath(AgentPlaces.shared.agentFolder(of: tab))
            guard folder == root || folder.hasPrefix(root + "/") else { return false }
            return !nested.contains { folder == $0 || folder.hasPrefix($0 + "/") }
        }
    }

    /// Asks first when agents work here: switching or updating changes the files under them. A switch to
    /// `worktree` offers it in a new worktree first (Return), which leaves this folder as it is; `update`: then
    /// brought up to its upstream there (Checkout and Update).
    private func confirmAgents(_ action: AgentGuard.Action, worktree: WorktreeTarget? = nil, update: Bool = false, then go: @escaping () -> Void) {
        let tabs = agentsHere()
        guard !tabs.isEmpty else { return go() }
        let agents = tabs.map { AgentGuard.Agent(program: $0.status.program, tab: $0.title) }
        let buttons = AgentGuard.buttons(action, worktree: worktree != nil)
        GitPrompt.ask(AgentGuard.title(agents), info: AgentGuard.info(agents, action), buttons: buttons, style: .warning, over: window) { choice in
            guard buttons.first == AgentGuard.openInNewWorktree, let worktree else {
                if choice == 0 { go() }
                return
            }
            if choice == 0 { openInNewWorktree(worktree, update: update) }
            if choice == 1 { go() }
        }
    }

    /// The target of a switch to `ref`, in a new worktree: nil for the branch checked out here, or one
    /// checked out in another worktree (git checks a branch out once).
    func worktreeTarget(_ ref: BranchRef) -> WorktreeTarget? {
        guard let model, !ref.isHead else { return nil }
        guard ref.isRemote else { return model.otherWorktree(of: ref) == nil ? .branch(ref.name) : nil }
        guard let parts = model.remoteAndBranch(of: ref.name) else { return nil }
        let local = model.local(parts.branch)
        if let local, local.isHead || model.otherWorktree(of: local) != nil { return nil }
        return .remoteBranch(remote: parts.remote, branch: parts.branch, localExists: local != nil)
    }

    // MARK: switching

    func checkout(_ ref: BranchRef) {
        // A remote's name may hold a "/" ("my/fork"): split by the remotes, not at the first "/".
        let target = ref.isRemote ? (model?.remoteAndBranch(of: ref.name)?.branch ?? ref.shortName) : ref.name
        let steps: [[String]]
        if ref.isRemote {
            steps = model?.local(target) != nil ? [["switch", target]] : [["switch", "-c", target, "--track", ref.name]]
        } else {
            steps = [["switch", target]]
        }
        // Checked out in another worktree: git can't switch to it here. Ask what to do with that worktree; the switch
        // follows a remove without reading the branches again (they'd still show the worktree holding it).
        let local = ref.isRemote ? model?.local(target) : ref
        if let local, let elsewhere = model?.otherWorktree(of: local) {
            return held(target, at: elsewhere) { switchNow(target, steps: steps, worktree: nil) }
        }
        let worktree = worktreeTarget(ref)
        confirmAgents(.switching(to: target), worktree: worktree) { switchNow(target, steps: steps, worktree: worktree) }
    }

    /// The switch itself, once the agents here were asked about.
    private func switchNow(_ target: String, steps: [[String]], worktree: WorktreeTarget?) {
        run("Checkout \(target)", steps) { result in
            if result.ok { return toast("Switched to \(target)") }
            switchFailed(result, to: target, steps: steps, worktree: worktree)
        }
    }

    /// "“dev” is checked out in “app-wt-dev”": what can be done with that worktree, decided from the same facts as
    /// its row's Remove Worktree… (WorktreeRemoval.heldQuestion): Remove Worktree and Switch when it can go, Forget
    /// Worktree and Switch when its folder is gone, else Open Worktree and why it stays. `switchHere`: the switch, run
    /// once the worktree is gone, the agents here asked about first unless `agentsAsked`; nil: the worktree only.
    func held(_ target: String, at path: String?, agentsAsked: Bool = false, switchHere: (() -> Void)? = nil) {
        guard let path, let model, let row = BranchPopupController.worktreeRow(at: path, in: model) else {
            return GitPrompt.ask("“\(target)” is checked out in another worktree", info: path.map { RecentProjects.abbreviate($0) } ?? "",
                                 buttons: ["Open Worktree", "Cancel"], over: window) { choice in
                if choice == 0, let path { openWorktree(path) }
            }
        }
        removalVerdict(row) { verdict, _ in
            let asked = WorktreeRemoval.heldQuestion(branch: target, folder: row.folder, place: RecentProjects.abbreviate(path), verdict: verdict,
                                                     switching: switchHere != nil)
            GitPrompt.ask(asked.title, info: asked.info, buttons: asked.buttons, destructive: asked.destructive, over: window) { choice in
                switch asked.actions[safe: choice] {
                case .remove?, .forget?:
                    let done = (asked.actions[choice] == .remove ? "Removed " : "Forgot ") + "\(row.folder): \(target) is free"
                    let remove = { runRemoval(row.worktree, folder: row.folder, done: done, then: switchHere) }
                    if switchHere == nil || agentsAsked { return remove() }
                    // Before the remove: backing out here must leave that worktree as it is.
                    confirmAgents(.switching(to: target)) { remove() }
                case .open?:
                    openWorktree(path)
                default:
                    break
                }
            }
        }
    }

    /// `shown` names it in messages: a tag by its name, checked out as refs/tags/<name> (never a branch
    /// of the same name).
    func checkoutRevision(_ revision: String, shown: String? = nil) {
        let name = shown ?? revision
        run("Check “\(name)”", [["rev-parse", "--verify", "--quiet", "--end-of-options", revision + "^{commit}"]]) { found in
            guard found.ok else {
                return GitPrompt.ask("“\(name)” isn’t a tag or revision here", info: "Try a tag (v1.2.0), a commit (abc1234) or something like main~3.",
                                     buttons: ["OK"], over: window) { _ in }
            }
            let steps = [["switch", "--detach", revision]]
            // In a new worktree, the commit that was found: exactly what was checked, never read as an option.
            let worktree = WorktreeTarget.revision(WorktreeTarget.commit(in: found.output) ?? revision, shown: name)
            confirmAgents(.switching(to: name), worktree: worktree) {
                run("Checkout \(name)", steps) { result in
                    if result.ok { return toast("At \(name), detached: New Branch… keeps work made here") }
                    switchFailed(result, to: name, steps: steps, worktree: worktree)
                }
            }
        }
    }

    /// A tag from the popup's search: checked out detached.
    func checkoutTag(_ tag: String) { checkoutRevision("refs/tags/" + tag, shown: tag) }

    /// New Branch from a tag, switched to.
    func newBranch(fromTag tag: String) {
        let existing = Set(model?.locals.map(\.name) ?? [])
        GitPrompt.text("New Branch", info: "From the tag “\(tag)”. Next Term switches to it.", placeholder: "fix/after-\(tag)", button: "Create", over: window,
                       check: { BranchName.problem($0, existing: existing) }) { name in
            if let name { createBranch(name, base: BranchRef(name: "refs/tags/" + tag, isRemote: false, sha: ""), switching: true) }
        }
    }

    func askRevision() {
        GitPrompt.text("Checkout Tag or Revision", info: "A tag, a commit, or any revision git understands, such as v1.2.0, abc1234 or main~3. You’ll be on it detached.",
                       placeholder: "v1.2.0", button: "Checkout", over: window, check: BranchName.revisionProblem) { revision in
            if let revision { checkoutRevision(revision) }
        }
    }

    /// `then` runs once the switch is made after a stash (Checkout and Update brings the branch forward).
    /// `worktree`: the target in a new worktree, the way out when an agent's changes are in the way.
    private func switchFailed(_ result: GitWriter.Result, to target: String, steps: [[String]], worktree: WorktreeTarget? = nil,
                              update: Bool = false, then: (() -> Void)? = nil) {
        switch result.failure {
        case let .localChanges(files)?:
            let list = files.prefix(8).joined(separator: "\n") + (files.count > 8 ? "\n…and \(files.count - 8) more" : "")
            guard agentsHere().isEmpty else {
                let way = worktree == nil ? "Commit them, or let the agent finish first." : "Open “\(target)” in a new worktree, which leaves this folder as it is, or let the agent finish first."
                return GitPrompt.ask("Your changes would be overwritten", info: "\(list)\n\nAn agent is working in this folder, so Next Term won’t move its changes aside. " + way,
                                     buttons: worktree == nil ? ["OK"] : [AgentGuard.openInNewWorktree, "Cancel"], over: window) { choice in
                    if choice == 0, let worktree { openInNewWorktree(worktree, update: update) }
                }
            }
            GitPrompt.ask("Switching to “\(target)” would overwrite your changes", info: "\(list)\n\nNext Term can put them in a stash, switch, and put them back. If they don’t fit there, they stay safe in the stash.",
                          buttons: ["Stash, Switch and Reapply", "Cancel"], over: window) { choice in
                if choice == 0 { stashSwitch(to: target, steps: steps, then: then) }
            }
        case let .heldByWorktree(path)?:
            // The agents here were asked about before this switch.
            held(target, at: path, agentsAsked: true) {
                run("Checkout \(target)", steps) { result in
                    guard result.ok else { return switchFailed(result, to: target, steps: steps, worktree: worktree, update: update, then: then) }
                    if let then { then() } else { toast("Switched to \(target)") }
                }
            }
        default:
            failed("Could not switch to “\(target)”", result, retry: steps.last)
        }
    }

    /// Stash (kept by its id, never "the newest"), switch, put the changes back. On any trouble the stash
    /// stays and says where the changes are.
    private func stashSwitch(to target: String, steps: [[String]], then: (() -> Void)? = nil) {
        let from = model?.current ?? String((model?.headSHA ?? "HEAD").prefix(7))
        let message = "Next Term: switching from \(from) to \(target)"
        run("Stash changes", [["stash", "push", "--include-untracked", "--message", message], ["rev-parse", "--verify", "--quiet", "refs/stash"]]) { stashed in
            let sha = stashed.output.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard stashed.ok, sha.count >= 40 else { return failed("Could not put your changes aside", stashed, retry: nil) }
            run("Checkout \(target)", steps) { switched in
                guard switched.ok else {
                    // Back where it was, with the changes.
                    return reapply(sha) { _ in failed("Could not switch to “\(target)”", switched, retry: steps.last) }
                }
                reapply(sha) { clean in
                    if clean {
                        if let then { return then() }
                        toast("Switched to \(target), with your changes")
                    } else {
                        GitPrompt.ask("Switched to “\(target)”; some changes conflict", info: "Your changes are safe in the stash “\(message)”. The files with conflicts are marked in the sidebar.",
                                      buttons: ["Ask Agent to Resolve", "OK"], over: window) { choice in
                            if choice == 0 { askAgent("Resolve the conflicts from re-applying my stashed changes (`git status` lists them), keeping what I meant, then stage the files. Don't commit, and keep the stash.") }
                        }
                    }
                }
            }
        }
    }

    /// `stash apply --index` (without --index when the index can't be restored); drops the stash only
    /// after a clean apply, found by its id.
    private func reapply(_ sha: String, done: @escaping (_ clean: Bool) -> Void) {
        run("Put changes back", [["stash", "apply", "--index", sha]]) { applied in
            let finish = { (result: GitWriter.Result) in
                let clean = result.ok && result.failure != .conflicts
                if clean { drop(sha) }
                done(clean)
            }
            if !applied.ok, applied.output.contains("--index") {
                run("Put changes back", [["stash", "apply", sha]], then: finish)
            } else {
                finish(applied)
            }
        }
    }

    private func drop(_ sha: String) {
        run("Find the stash", [["stash", "list", "--format=%gd %H"]]) { list in
            guard let entry = list.output.split(separator: "\n").first(where: { $0.hasSuffix(" " + sha) })?.split(separator: " ").first else { return }
            run("Drop the stash", [["stash", "drop", String(entry)]]) { _ in }
        }
    }

    func openWorktree(_ path: String) {
        guard let controller else { return }
        controller.addTab(directory: path)
    }

    /// Unlock a worktree. A stale lock (the process that took it has ended) goes at once; any other only
    /// after asking, since whatever locked it may still need it. Undo locks it again, with its reason.
    func unlock(_ worktree: Worktree, stale: Bool) {
        guard let reason = worktree.lockReason else { return NSSound.beep() }
        let folder = (worktree.path as NSString).lastPathComponent
        let go = {
            run("Unlock \(folder)", [BranchCommand.unlock(worktree: worktree.path)]) { result in
                guard result.ok else { return failed("Could not unlock “\(folder)”", result, retry: nil) }
                GitToast.showUndo("Unlocked \(folder)", in: window, named: "Unlock Worktree") {
                    run("Lock \(folder)", [BranchCommand.lock(worktree: worktree.path, reason: reason)]) { locked in
                        locked.ok ? toast("Locked \(folder) again") : failed("Could not lock “\(folder)”", locked, retry: nil)
                    }
                }
            }
        }
        if stale { return go() }
        GitPrompt.ask("Unlock “\(folder)”?", info: (reason.isEmpty ? "It is locked, with no reason given." : "It is locked: \(reason)")
                      + "\n\nA lock keeps git from pruning or removing the worktree. Unlock it only when whatever locked it is done with it.",
                      buttons: ["Unlock", "Cancel"], over: window) { choice in
            if choice == 0 { go() }
        }
    }

    // MARK: comparing

    /// Compare with Current: the commits only on `ref` and only on what is checked out, then the files
    /// `ref` changed, in an editor tab. Only reads (GitRunner, never GitWriter).
    func compare(_ ref: BranchRef) {
        controller?.openBranchComparison(root: root, branch: ref.fullName, mode: .compare, current: model?.current)
    }

    /// Show Diff with Working Tree: the files on disk that differ from `ref`, in an editor tab, each
    /// opening side by side (the branch's version left, the disk's right). Only reads.
    func diffWithWorkingTree(_ ref: BranchRef) {
        controller?.openBranchComparison(root: root, branch: ref.fullName, mode: .workingTree, current: model?.current)
    }

    // MARK: branches

    func askNewBranch(base: BranchRef?) {
        defer { settle() } // the name's sheet is up as this returns
        guard !sheetIsUp else { return }
        let existing = Set(model?.locals.map(\.name) ?? [])
        let from = base.map { "From “\($0.name)”." } ?? "From what’s checked out now" + (model?.current.map { " (\($0))" } ?? "") + "."
        GitPrompt.text("New Branch", info: from + " Next Term switches to it.", placeholder: "feat/my-change", button: "Create", over: window,
                       check: { BranchName.problem($0, existing: existing) }) { name in
            if let name { createBranch(name, base: base, switching: true) }
        }
    }

    func newBranch(from ref: BranchRef) { askNewBranch(base: ref) }

    /// New Branch from Here… on a commit in the Git Log: made there, and switched to.
    func askNewBranch(atCommit sha: String, subject: String) {
        let existing = Set(model?.locals.map(\.name) ?? [])
        GitPrompt.text("New Branch", info: "From commit \(sha.prefix(7)), “\(Typography.shortened(subject, to: 60))”. Next Term switches to it.",
                       placeholder: "feat/my-change", button: "Create", over: window, check: { BranchName.problem($0, existing: existing) }) { name in
            if let name { createBranch(name, base: BranchRef(name: sha, isRemote: false, sha: sha), switching: true) }
        }
    }

    /// Checkout… on a commit in the Git Log: says first that it leaves you detached.
    func askCheckout(commit sha: String, subject: String) {
        GitPrompt.ask("Check out \(sha.prefix(7))?", info: "“\(Typography.shortened(subject, to: 80))”. You’ll be on it detached: New Branch… keeps work made there.",
                      buttons: ["Checkout", "Cancel"], over: window) { choice in
            if choice == 0 { checkoutRevision(sha, shown: String(sha.prefix(7))) }
        }
    }

    func createBranch(_ name: String, base: BranchRef?, switching: Bool) {
        // A branch made from a remote one with another name doesn't track it (feat/x from origin/main).
        let noTrack = base.map { $0.isRemote && $0.shortName != name } ?? false
        var args = switching ? ["switch", "-c", name] : ["branch", name]
        if noTrack { args.append("--no-track") }
        if let base { args.append(base.name) }
        let go = {
            run("New branch \(name)", [args]) { result in
                if result.ok { return toast(switching ? "Created and switched to \(name)" : "Created \(name)") }
                failed("Could not create “\(name)”", result, retry: args)
            }
        }
        // From where we are, nothing changes on disk; from elsewhere, the files do.
        guard switching, let base, !base.isHead else { return go() }
        confirmAgents(.switching(to: name), worktree: .newBranch(name, base: base.name, noTrack: noTrack), then: go)
    }

    func rename(_ ref: BranchRef) {
        let others = Set((model?.locals.map(\.name) ?? []).filter { $0 != ref.name })
        GitPrompt.text("Rename “\(ref.name)”", info: "Its upstream and settings move with it.", initial: ref.name, button: "Rename", over: window,
                       check: { $0 == ref.name ? nil : BranchName.problem($0, existing: others) }) { name in
            guard let name, name != ref.name else { return }
            run("Rename \(ref.name)", [["branch", "-m", ref.name, name]]) { result in
                result.ok ? toast("Renamed to \(name)") : failed("Could not rename “\(ref.name)”", result, retry: nil)
            }
        }
    }

    func delete(_ ref: BranchRef) {
        guard !ref.isHead, !ref.isRemote else { return NSSound.beep() }
        run("Delete \(ref.name)", [["branch", "-d", ref.name]]) { result in
            if result.ok { return deleted(ref) }
            guard result.failure == .notFullyMerged else { return failed("Could not delete “\(ref.name)”", result, retry: nil) }
            let base = ref.upstreamGone ? (model?.defaultBranch ?? "HEAD") : (ref.upstream ?? model?.defaultBranch ?? "HEAD")
            run("Commits only on \(ref.name)", [["log", "--format=%h %s", "--max-count=12", ref.name, "--not", base]]) { log in
                let commits = log.output.trimmingCharacters(in: .whitespacesAndNewlines)
                GitPrompt.ask("“\(ref.name)” has commits that aren’t merged", info: (commits.isEmpty ? "" : commits + "\n\n") + "Undo puts the branch back for a while after.",
                              buttons: ["Delete Anyway", "Cancel"], destructive: 0, style: .warning, over: window) { choice in
                    guard choice == 0 else { return }
                    run("Delete \(ref.name)", [["branch", "-D", ref.name]]) { forced in
                        forced.ok ? deleted(ref) : failed("Could not delete “\(ref.name)”", forced, retry: nil)
                    }
                }
            }
        }
    }

    // MARK: rollback

    /// Git › Rollback…: `paths` (relative to the root, "" for all of it; a folder takes every change under it) back to
    /// the last commit, after asking, and after the agents working here are asked about. The plan is git's status and
    /// the disk read now (Rollback.plan): changes and deletions come back from HEAD, a file HEAD doesn't have leaves the
    /// index and goes to the Trash, and anything a checkout would overwrite is refused. Every file and its index entry
    /// are kept first (RollbackBackup), so Undo puts them back exactly, what was staged staged again. Also refused: a
    /// file with unsaved edits in the editor (save or close it first).
    func rollback(_ paths: [String]) {
        let root = self.root, repository = model?.commonDir ?? root
        guard let git = GitWriter.git, !paths.isEmpty, !root.isEmpty, !sheetIsUp else { return NSSound.beep() }
        DispatchQueue.global(qos: .userInitiated).async {
            let snapshot = GitRunner.snapshot(for: root, git: git)
            let planned = snapshot.map { status in Rollback.plan(paths, in: status) { Rollback.diskKind($0, root: root) } }
            DispatchQueue.main.async {
                guard let planned else { return toast("Could not read the changes to roll back") }
                switch planned {
                case .failure(.unchanged):
                    toast("Nothing to roll back: no uncommitted changes there")
                case let .failure(refusal):
                    let said = Rollback.refusal(refusal)
                    GitPrompt.ask(said.title, info: said.info, buttons: ["OK"], over: window) { _ in }
                case let .success(plan):
                    if let unsaved = unsavedEdits(in: Rollback.touched(plan.steps), root: root) {
                        return GitPrompt.ask("“\((unsaved as NSString).lastPathComponent)” has unsaved edits", info: "Save or close it before rolling it back.",
                                             buttons: ["OK"], over: window) { _ in }
                    }
                    let asked = Rollback.question(plan, named: paths, root: root)
                    GitPrompt.ask(asked.title, info: asked.info, buttons: ["Roll Back", "Cancel"], destructive: 0, style: .warning, over: window) { choice in
                        guard choice == 0 else { return }
                        confirmAgents(.rollingBack) {
                            performRollback(plan, named: paths, in: (root, repository), git: git)
                        }
                    }
                }
            }
        }
    }

    /// The first open file with unsaved edits at one of `paths` (relative to `root`) or under one (a folder).
    private func unsavedEdits(in paths: [String], root: String) -> String? {
        let places = paths.map { canonicalPath(root + "/" + $0) }
        return (controller?.editorArea.dirtyDocuments ?? []).map { canonicalPath($0.path) }.first { path in
            places.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }

    /// The rollback itself, once asked: the plan read again (what the question named must still be what is there), the
    /// copies kept, the new files to the Trash (a file the Trash refuses stops it all, before git changes anything), then
    /// git, then the notice with Undo. The copying and the Trash run off the main thread.
    private func performRollback(_ plan: Rollback.Plan, named paths: [String], in place: (root: String, repository: String), git: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let now = GitRunner.snapshot(for: place.root, git: git)
            let again = now.map { status in Rollback.plan(paths, in: status) { Rollback.diskKind($0, root: place.root) } }
            guard again == .success(plan), let now else {
                return DispatchQueue.main.async { toast("The changes moved on while you were asked, so nothing was rolled back") }
            }
            let backup = RollbackBackup(plan: plan, root: place.root, repository: place.repository, git: git, snapshot: now)
            let refused = backup?.trash()
            DispatchQueue.main.async {
                guard let backup else { return toast("Could not keep a copy of the files, so nothing was rolled back") }
                if let refused {
                    backup.discard()
                    return GitPrompt.ask("“\((refused as NSString).lastPathComponent)” couldn’t go to the Trash", info: "Nothing was rolled back.",
                                         buttons: ["OK"], over: window) { _ in }
                }
                let commands = Rollback.commands(plan.steps)
                run("Rollback", commands.unstage, in: place) { unstaged in
                    guard unstaged.ok else {
                        failed("Could not roll back", unstaged, retry: nil)
                        return undoRollback(backup, quietly: true)
                    }
                    run("Rollback", commands.restore, in: place) { restored in
                        controller?.editorArea.checkDisk()
                        guard restored.ok else {
                            failed("Could not roll back", restored, retry: nil)
                            return undoRollback(backup, quietly: true)
                        }
                        backup.noteAfter()
                        GitToast.showUndo(Rollback.done(plan.files), in: window, named: "Rollback") { undoRollback(backup, quietly: false) }
                    }
                }
            }
        }
    }

    /// The files back as they were before the rollback, then the index, in the repository rolled back; refused when one
    /// changed since. `quietly`: a rollback that failed part way, put back with nothing said unless that fails too.
    private func undoRollback(_ backup: RollbackBackup, quietly: Bool) {
        if !quietly, let changed = backup.changedSince() {
            return GitPrompt.ask("“\((changed as NSString).lastPathComponent)” changed since the rollback", info: "Undo would overwrite that change, so nothing was undone.",
                                 buttons: ["OK"], over: window) { _ in }
        }
        let missed = backup.restoreFiles()
        let commands = Rollback.undoIndexCommands(backup.touched, before: backup.entries, intentToAdd: backup.intentToAdd)
        run("Undo Rollback", commands, in: (backup.root, backup.repository)) { result in
            controller?.editorArea.checkDisk()
            if !result.ok { return failed("Could not undo the rollback", result, retry: nil) }
            guard missed.isEmpty else {
                let names = missed.prefix(10).joined(separator: "\n") + (missed.count > 10 ? "\nand \(missed.count - 10) more" : "")
                let info = names + "\n\nSomething is in their place now, or they left the Trash. The copies of the changed files are kept for a week."
                return GitPrompt.ask(missed.count == 1 ? "“\((missed[0] as NSString).lastPathComponent)” couldn’t come back" : "\(missed.count) files couldn’t come back",
                                     info: info, buttons: ["Show Copies", "OK"], over: window) { choice in
                    if choice == 0 { NSWorkspace.shared.activateFileViewerSelecting([backup.folder]) }
                }
            }
            backup.discard()
            if !quietly { toast("Undone: the changes are back") }
        }
    }

    /// "Deleted feat/x (was abc1234)", with Undo: the branch comes back at that commit, tracking what it tracked.
    private func deleted(_ ref: BranchRef) {
        GitToast.showUndo("Deleted \(ref.name) (was \(ref.shortSHA))", in: window, named: "Delete Branch") {
            var steps = [["branch", ref.name, ref.sha]]
            if let upstream = ref.upstream, !ref.upstreamGone { steps.append(["branch", "--set-upstream-to=" + upstream, ref.name]) }
            run("Restore \(ref.name)", steps) { result in
                result.ok ? toast("Restored \(ref.name)") : failed("Could not restore “\(ref.name)”", result, retry: nil)
            }
        }
    }

    // MARK: remotes

    /// A fetch you started worked, of `remote` or (nil) of every remote: background fetch counts it, and
    /// takes the remote up again if git had needed a password for it.
    private func fetchedByHand(remote: String? = nil) {
        BackgroundFetcher.shared.fetchedByHand(repository: model?.commonDir ?? root, remote: remote)
    }

    func fetch() {
        let begun = GitToast.count
        run("Fetch", [["fetch", "--all", "--prune"]], activity: .fetching) { result in
            guard result.ok else { return failed("Fetch failed", result, retry: ["fetch", "--all", "--prune"]) }
            fetchedByHand()
            popup.reload {
                let behind = popup.model?.currentRef?.behind ?? 0
                toast(behind > 0 ? "Fetched: \(behind) new commit\(behind == 1 ? "" : "s") on the upstream" : "Fetched: up to date", begun: begun)
            }
        }
    }

    /// Delete on Remote: asks first, naming the remote and the branch, and never for a shared branch (the
    /// remote's default branch, main, master, release/*), as Force Push. It deletes only the commit it
    /// showed: if someone pushed since your last fetch, nothing is deleted. Undo puts it back at that
    /// commit, which is still here.
    func deleteOnRemote(_ ref: BranchRef) {
        guard ref.isRemote, let parts = model?.remoteAndBranch(of: ref.name) else { return NSSound.beep() }
        let remote = parts.remote, branch = parts.branch
        if model?.isShared(branch, on: remote) ?? true {
            return GitPrompt.ask("Deleting \(branch) on \(remote) is off", info: "\(branch) is shared: delete branches of your own, not \(remote)’s default branch, main, master or release/*.",
                                 buttons: ["OK"], over: window) { _ in }
        }
        var info = "This deletes the branch \(branch) on \(remote) for everyone who uses \(remote). It is at \(ref.shortSHA) as last fetched; if someone has pushed to it since, nothing is deleted. Undo puts it back there for a while after."
        let trackers = (model?.locals ?? []).filter { $0.upstream == ref.name }.map(\.name)
        if !trackers.isEmpty { info += "\n\nHere, \(trackers.map { "“\($0)”" }.joined(separator: ", ")) tracks it and stays as it is." }
        if model?.remoteHeads[remote] == nil {
            info += "\n\n\(remote)/HEAD isn’t set here, so Next Term can’t tell whether \(branch) is \(remote)’s default branch."
        }
        GitPrompt.ask("Delete \(branch) on \(remote)?", info: info, buttons: ["Delete on \(remote)", "Cancel"], destructive: 0, style: .warning, over: window) { choice in
            guard choice == 0 else { return }
            let args = BranchCommand.deleteOnRemote(remote: remote, branch: branch, sha: ref.sha)
            run("Delete \(ref.name)", [args], activity: .pushing) { result in
                if result.failure == .leaseFailed { return deleteOnRemoteChanged(branch, on: remote) }
                guard result.ok else { return failed("Could not delete \(branch) on \(remote)", result, retry: args) }
                GitToast.showUndo("Deleted \(ref.name) (was \(ref.shortSHA))", in: window, named: "Delete Branch") {
                    run("Restore \(ref.name)", [BranchCommand.restoreOnRemote(remote: remote, branch: branch, sha: ref.sha)], activity: .pushing) { restored in
                        restored.ok ? toast("Restored \(ref.name)") : failed("Could not restore \(branch) on \(remote)", restored, retry: nil)
                    }
                }
            }
        }
    }

    /// Delete on Remote's lease failed: the branch there isn't the commit you were shown.
    private func deleteOnRemoteChanged(_ branch: String, on remote: String) {
        GitPrompt.ask("\(branch) on \(remote) changed since you looked",
                      info: "Someone pushed to it after your last fetch, so nothing was deleted. Fetch, look at the new commits, and try again.",
                      buttons: ["Fetch", "OK"], over: window) { choice in if choice == 0 { fetch() } }
    }

    func updateProject() {
        // Given back as it asks or ends here, or once the fetch and the read after it are done.
        var settles = true
        defer { if settles { settle() } }
        guard let current = model?.currentRef else {
            return GitPrompt.ask("Not on a branch", info: "HEAD is detached. New Branch… keeps work made here.", buttons: ["OK"], over: window) { _ in }
        }
        guard let upstream = current.upstream, !current.upstreamGone, let remote = upstream.split(separator: "/").first.map(String.init) else {
            return GitPrompt.ask("“\(current.name)” isn’t tracking a remote branch", info: "Push… publishes it, and then it can be updated.",
                                 buttons: ["OK"], over: window) { _ in }
        }
        let begun = GitToast.count
        settles = false
        run("Update Project", [["fetch", remote]], activity: .pulling) { fetched in
            guard fetched.ok else {
                settle()
                return failed("Could not fetch from \(remote)", fetched, retry: ["fetch", remote])
            }
            fetchedByHand(remote: remote)
            popup.reload {
                defer { settle() }
                guard let fresh = popup.model?.currentRef else { return }
                guard fresh.behind > 0 else { return toast("Already up to date", begun: begun) }
                confirmAgents(.updating) { bringUp(fresh) }
            }
        }
    }

    /// The branch checked out, brought up to its upstream as last fetched: forward when it is only behind,
    /// else the question of how (Rebase or Merge).
    private func bringUp(_ fresh: BranchRef) {
        guard let upstream = fresh.upstream else { return }
        if fresh.ahead == 0 { return integrate("Update \(fresh.name)", BranchCommand.fastForward, activity: .pulling) }
        guard !sheetIsUp else { return } // a second Update Project's, under the first's question
        GitPrompt.ask("“\(fresh.name)” and “\(upstream)” have both changed",
                      info: "\(fresh.ahead) commit\(fresh.ahead == 1 ? "" : "s") here, \(fresh.behind) there. Rebase puts yours on top of theirs; Merge joins them with a merge commit.",
                      buttons: ["Rebase", "Merge", "Cancel"], over: window) { choice in
            if choice == 0 { integrate("Rebase \(fresh.name)", ["rebase", "--autostash", "@{upstream}"], activity: .pulling) }
            if choice == 1 { integrate("Merge \(upstream)", ["merge", "--no-edit", "--autostash", "@{upstream}"], activity: .pulling) }
        }
    }

    /// Checkout and Update: switch to a branch, then bring it up to its upstream as last fetched (forward;
    /// diverged, the question of how, as Update Project asks).
    func checkoutAndUpdate(_ ref: BranchRef) {
        guard !ref.isRemote, !ref.isHead, model?.upstream(of: ref) != nil else { return checkout(ref) }
        let steps = [BranchCommand.checkoutAndUpdate(ref.name)[0]]
        let begun = GitToast.count
        let update = {
            popup.reload {
                guard let fresh = popup.model?.currentRef, fresh.name == ref.name else { return }
                guard fresh.behind > 0 else { return toast("Switched to \(ref.name), already up to date", begun: begun) }
                bringUp(fresh)
            }
        }
        let worktree = worktreeTarget(ref)
        confirmAgents(.switching(to: ref.name), worktree: worktree, update: true) {
            run("Checkout \(ref.name)", steps) { result in
                guard result.ok else { return switchFailed(result, to: ref.name, steps: steps, worktree: worktree, update: true, then: update) }
                update()
            }
        }
    }

    /// Update a branch that isn't checked out: its upstream fetched into it, which only ever moves it
    /// forward. When the two have diverged, says so plainly: rebasing or merging needs it checked out.
    func update(_ ref: BranchRef) {
        guard !ref.isRemote, !ref.isHead, let tracking = model?.upstream(of: ref) else { return NSSound.beep() }
        if let elsewhere = ref.worktree {
            return GitPrompt.ask("“\(ref.name)” is checked out in another worktree", info: "Update it there: \(RecentProjects.abbreviate(elsewhere)).",
                                 buttons: ["Open Worktree", "OK"], over: window) { choice in if choice == 0 { openWorktree(elsewhere) } }
        }
        let remote = tracking.remote, tracked = "\(remote)/\(tracking.branch)"
        let args = BranchCommand.fetchInto(local: ref.name, remote: remote, upstream: tracking.branch)
        let begun = GitToast.count
        run("Update \(ref.name)", [args], activity: .pulling) { result in
            if result.ok { fetchedByHand(remote: remote) }
            popup.reload {
                let fresh = popup.model?.local(ref.name) ?? ref
                if result.ok { return toast(fresh.sha == ref.sha ? "\(ref.name) is up to date with \(tracked)" : "Updated \(ref.name) from \(tracked)", begun: begun) }
                let notForward = result.failure == .pushRejected && result.output.contains("non-fast-forward")
                guard notForward else { return failed("Could not update “\(ref.name)”", result, retry: args) }
                // Refused as not forward: nothing new there (only yours to push), or both changed.
                if fresh.behind == 0 {
                    return toast("\(ref.name) has nothing new from \(tracked)" + (fresh.ahead > 0 ? "; \(fresh.ahead) of its commits aren’t pushed" : ""), begun: begun)
                }
                let here = "\(fresh.ahead) commit\(fresh.ahead == 1 ? "" : "s") here", there = "\(fresh.behind) on \(tracked)"
                GitPrompt.ask("“\(ref.name)” and “\(tracked)” have both changed",
                              info: "\(here) and \(there), so Next Term can’t just move it forward, and nothing was changed. Check it out, then Update Project rebases or merges them.",
                              buttons: ["Checkout", "OK"], over: window) { choice in
                    if choice == 0 { checkout(fresh) }
                }
            }
        }
    }

    func merge(_ branch: String) {
        confirmAgents(.merging) { integrate("Merge \(branch)", ["merge", "--no-edit", "--autostash", branch]) }
    }

    func rebase(onto branch: String) {
        confirmAgents(.rebasing) { integrate("Rebase onto \(branch)", ["rebase", "--autostash", branch]) }
    }

    /// A merge, rebase or fast-forward: on conflicts, says so and offers an agent or a terminal.
    private func integrate(_ title: String, _ args: [String], activity: GitWriter.Activity? = nil) {
        run(title, [args], activity: activity) { result in
            if result.ok, result.failure != .conflicts { return toast(result.failure == .nothingToDo ? "Already up to date" : "\(title): done") }
            guard result.failure == .conflicts || popup.model?.inProgress != nil else { return failed("\(title) failed", result, retry: args) }
            conflicts(title)
        }
    }

    private func conflicts(_ title: String) {
        GitPrompt.ask("\(title) stopped on conflicts", info: "The conflicted files are marked in the sidebar. Resolve them, then choose Continue in the branch popup (⌥⌘B), or Abort to go back.",
                      buttons: ["Ask Agent to Resolve", "Open Terminal", "OK"], over: window) { choice in
            if choice == 0 { askAgent("Resolve the git conflicts in this repository (`git status` lists them), keeping what both sides meant, then stage the resolved files. Don't commit or push.") }
            if choice == 1 { runInTerminal(["status"]) }
        }
    }

    /// Continue, Skip or Abort what is in progress.
    func inProgress(_ option: [String]) {
        guard let progress = model?.inProgress else { return }
        let command: [String]
        switch progress {
        case .rebase: command = ["rebase"] + option
        case .merge: command = ["merge"] + (option == ["--skip"] ? ["--abort"] : option)
        case .cherryPick: command = ["cherry-pick"] + option
        case .revert: command = ["revert"] + option
        case .bisect: command = ["bisect", "reset"]
        }
        let doing = option == ["--abort"] ? "Abort" : option == ["--skip"] ? "Skip" : "Continue"
        let action: AgentGuard.Action = option == ["--abort"] ? .aborting : option == ["--skip"] ? .skipping : .continuing
        confirmAgents(action) {
            run("\(progress.title): \(doing)", [command]) { result in
                if result.ok, popup.model?.inProgress == nil { return toast("\(progress.title.components(separatedBy: " ").first ?? "Done"): done") }
                if result.ok { return toast("Next step: resolve, then Continue") }
                result.failure == .conflicts ? conflicts(progress.title) : failed("\(doing) failed", result, retry: command)
            }
        }
    }

    func push(branch: BranchRef? = nil) {
        // Given back as it asks or ends here, or once the outgoing commits are read and the question is up.
        var settles = true
        defer { if settles { settle() } }
        guard !sheetIsUp else { return }
        guard let ref = branch ?? model?.currentRef, !ref.isRemote else {
            return GitPrompt.ask("Not on a branch", info: "HEAD is detached: New Branch… first.", buttons: ["OK"], over: window) { _ in }
        }
        let remotes = model?.remoteNames ?? []
        guard !remotes.isEmpty else {
            return GitPrompt.ask("This repository has no remote", info: "Add one first, in a terminal: git remote add origin <url>.", buttons: ["OK"], over: window) { _ in }
        }
        // Split for the type checker: the remote of what it tracks, if that remote is here, else origin, else the first.
        let tracked: String? = ref.upstream.flatMap { upstream in upstream.split(separator: "/").first.map(String.init) }
        let fallback = remotes.contains("origin") ? "origin" : remotes[0]
        let remote: String = tracked.flatMap { remotes.contains($0) ? $0 : nil } ?? fallback
        let upstreamName = ref.upstream.map { String($0.dropFirst(remote.count + 1)) }
        let go = { (target: String) in
            let publishing = ref.upstream == nil || ref.upstreamGone || target != upstreamName
            let range = publishing ? [ref.name, "--not", "--remotes"] : ["\(remote)/\(target)..\(ref.name)"]
            run("Outgoing commits", [["log", "--format=%h %s", "--max-count=10"] + range]) { log in
                defer { settle() }
                guard !sheetIsUp else { return } // another command's, under the first's question
                let commits = log.output.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = publishing ? "Publish “\(ref.name)” to \(remote)/\(target)?" : "Push “\(ref.name)” to \(remote)/\(target)?"
                GitPrompt.ask(title, info: commits.isEmpty ? "Nothing new to send; \(publishing ? "it creates the branch there." : "it’s up to date.")" : commits,
                              buttons: [publishing ? "Publish" : "Push", "Cancel"], over: window) { choice in
                    guard choice == 0 else { return }
                    var args = ["push", "--porcelain"]
                    if publishing { args.append("--set-upstream") }
                    args += [remote, target == ref.name ? ref.name : "refs/heads/\(ref.name):refs/heads/\(target)"]
                    run("Push \(ref.name)", [args], activity: .pushing) { result in
                        if result.ok { return toast("Pushed \(ref.name) to \(remote)/\(target)") }
                        guard result.failure == .pushRejected else { return failed("Push failed", result, retry: args) }
                        GitPrompt.ask("\(remote)/\(target) has commits you don’t have", info: "Update first brings them in. Force push replaces them with yours.",
                                      buttons: ["Update First", "Force Push…", "Cancel"], over: window) { next in
                            if next == 0 { updateProject() }
                            if next == 1 { forcePush(ref, remote: remote, target: target) }
                        }
                    }
                }
            }
        }
        if let upstreamName, !ref.upstreamGone, upstreamName != ref.name {
            GitPrompt.ask("“\(ref.name)” tracks \(remote)/\(upstreamName)", info: "Push it to a branch of its own name, or to the one it tracks?",
                          buttons: ["Push to \(remote)/\(ref.name)", "Push to \(remote)/\(upstreamName)", "Cancel"], over: window) { choice in
                if choice == 0 { go(ref.name) }
                if choice == 1 { go(upstreamName) }
            }
        } else {
            settles = false
            go(upstreamName ?? ref.name)
        }
    }

    /// Only after the commits it discards are shown, with the lease set to exactly what was shown, and
    /// never for a shared branch: main, master, release/* and the remote's default branch (as far as its
    /// `<remote>/HEAD` says; without one, the prompt says it can't tell).
    private func forcePush(_ ref: BranchRef, remote: String, target: String) {
        if model?.isShared(target, on: remote) ?? true {
            return GitPrompt.ask("Force push to \(target) is off", info: "\(target) is shared: update first, or push to a branch of your own.", buttons: ["OK"], over: window) { _ in }
        }
        let headKnown = model?.remoteHeads[remote] != nil
        // Two runs: a run hands back only its last command's output, and the lease needs the sha.
        run("Commits force push would discard", [["rev-parse", "--verify", "--quiet", "refs/remotes/\(remote)/\(target)"]]) { tip in
            let sha = tip.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard tip.ok, sha.count >= 40 else { return failed("Could not read \(remote)/\(target)", tip, retry: nil) }
            run("Commits force push would discard", [["log", "--format=%h %s", "--max-count=12", "\(ref.name)..\(sha)"]]) { log in
                guard log.ok else { return failed("Could not read \(remote)/\(target)", log, retry: nil) }
                let discarded = log.output.trimmingCharacters(in: .whitespacesAndNewlines)
                var info = discarded.isEmpty ? "(none known locally)" : discarded
                if !headKnown {
                    info += "\n\n\(remote)/HEAD isn’t set here, so Next Term can’t tell whether \(target) is \(remote)’s default branch."
                }
                GitPrompt.ask("Force push discards these commits on \(remote)/\(target)", info: info,
                              buttons: ["Force Push", "Cancel"], destructive: 0, style: .warning, over: window) { choice in
                    guard choice == 0 else { return }
                    forcePush(ref, remote: remote, target: target, lease: sha)
                }
            }
        }
    }

    /// The push itself, leased on the commit the prompt showed: if the remote moved since, nothing is replaced.
    private func forcePush(_ ref: BranchRef, remote: String, target: String, lease sha: String) {
        let args = ["push", "--porcelain", "--force-with-lease=refs/heads/\(target):\(sha)", remote, "refs/heads/\(ref.name):refs/heads/\(target)"]
        run("Force push \(ref.name)", [args], activity: .pushing) { pushed in
            if pushed.ok { return toast("Force-pushed \(ref.name) to \(remote)/\(target)") }
            if pushed.failure == .leaseFailed {
                return GitPrompt.ask("\(remote)/\(target) changed since you looked", info: "Nothing was overwritten. Fetch, look at the new commits, and try again.",
                                     buttons: ["Fetch", "OK"], over: window) { choice in if choice == 0 { fetch() } }
            }
            failed("Force push failed", pushed, retry: args)
        }
    }

    // MARK: commit

    /// For the self-test: the agent Write with Agent asks, in place of one found installed.
    static var commitAgentForTest: (agent: CommitMessageAgent, path: String)?

    func commit() {
        // Given back as it ends here, or once the commit sheet is up (or was up already).
        var settles = true
        defer { if settles { settle() } }
        guard let controller, let git = GitWriter.git, model != nil else { return }
        let root = self.root
        // Write with Agent asks the agent working here, if the sheet knows it; else the first installed.
        let working = agentsHere().map(\.status.program)
        let forTest = Self.commitAgentForTest
        let settle = self.settle
        settles = false
        DispatchQueue.global(qos: .userInitiated).async {
            let staged = BranchModel.stagedFiles(at: root, git: git)
            let agent = forTest ?? CommitMessageAgent.find(preferring: working, in: LoginShell.path)
            DispatchQueue.main.async {
                defer { settle() }
                let snapshot = controller.sidebar.git.snapshot
                let files: [String: GitChange] = snapshot?.files ?? [:]
                let newFolders: [String] = (snapshot?.wholeFolders ?? [:]).filter { $0.value == .untracked }.map { $0.key + "/" }
                let changed: [String] = files.filter { $0.value != .ignored }.map(\.key) + newFolders
                let untracked = Set<String>(files.filter { $0.value == .untracked }.map(\.key) + newFolders)
                let newFiles: [String]? = staged.isEmpty ? untracked.sorted() : nil
                let writer = agent.map { CommitWriter(agent: $0.agent, path: $0.path, root: root, newFiles: newFiles) }
                CommitSheet.present(over: controller, branch: model?.current, staged: staged, changed: changed.sorted(), untracked: untracked, writer: writer,
                                    onAgent: { askAgent("Commit the current changes with a clear message (look at the diff first). Don't push.") }) { message, files, amend, andPush in
                    commit(message: message, files: files, amend: amend, andPush: andPush)
                }
            }
        }
    }

    /// `files` nil: what is staged; else these paths are staged first.
    private func commit(message: String, files: [String]?, amend: Bool, andPush: Bool) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("next-term-commit-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let messageFile = folder.appendingPathComponent("message")
        let listFile = folder.appendingPathComponent("paths")
        try? message.write(to: messageFile, atomically: true, encoding: .utf8)
        var steps: [[String]] = []
        if let files {
            try? Data(files.joined(separator: "\0").utf8).write(to: listFile)
            steps.append(["add", "--all", "--pathspec-from-file=" + listFile.path, "--pathspec-file-nul"])
        }
        steps.append(amend && message.isEmpty ? ["commit", "--amend", "--no-edit"] : ["commit", "-F", messageFile.path] + (amend ? ["--amend"] : []))
        run(amend ? "Amend commit" : "Commit", steps) { result in
            try? FileManager.default.removeItem(at: folder)
            guard result.ok else {
                if result.failure == .hookFailed {
                    return GitPrompt.ask("A git hook stopped the commit", info: Self.tail(result.output), buttons: ["Open Terminal", "Show Git Commands", "OK"], over: window) { choice in
                        if choice == 0 { runInTerminal(["commit"]) }
                        if choice == 1 { GitCommandsWindowController.shared.present() }
                    }
                }
                return failed("Could not commit", result, retry: nil)
            }
            // "[main abc1234] Subject": the short id before the bracket closes.
            var sha = ""
            if let bracket = result.output.range(of: #"\[[^\]]* ([0-9a-f]{7,})\]"#, options: .regularExpression) {
                let last: String = String(result.output[bracket]).components(separatedBy: " ").last ?? ""
                sha = String(last.dropLast())
            }
            if andPush { return push() }
            let notice = "Committed\(sha.isEmpty ? "" : " " + sha)"
            guard let git = GitWriter.git else { return toast(notice) }
            let root = self.root
            DispatchQueue.global().async {
                // Read now what Undo takes back, and to where: a commit made after this one is never it.
                let point = BranchModel.headAndPrevious(at: root, git: git).flatMap { $0.head.hasPrefix(sha) ? $0 : nil }
                DispatchQueue.main.async {
                    guard let point else { return toast(notice) }
                    GitToast.showUndo(notice, in: window, named: "Commit") { undoCommit(point.head, back: point.previous) }
                }
            }
        }
    }

    /// Back to where HEAD was before `commit` (its parent, or the commit an amend replaced), with its
    /// changes staged: only while HEAD is still `commit` and no remote has it.
    private func undoCommit(_ commit: String, back previous: String) {
        guard let git = GitWriter.git else { return }
        let root = self.root
        DispatchQueue.global().async {
            let head = BranchModel.headAndPrevious(at: root, git: git)?.head
            let published = BranchModel.isPublished(commit, at: root, git: git)
            DispatchQueue.main.async {
                if head != commit {
                    return GitPrompt.ask("HEAD has moved since this commit", info: "A commit or a checkout came after it, so Next Term leaves it.", buttons: ["OK"], over: window) { _ in }
                }
                if published {
                    return GitPrompt.ask("That commit is already on a remote", info: "Undoing it now would rewrite shared history, so Next Term leaves it.", buttons: ["OK"], over: window) { _ in }
                }
                run("Undo commit", [["reset", "--soft", previous]]) { result in
                    result.ok ? toast("Commit undone: its changes are staged") : failed("Could not undo the commit", result, retry: nil)
                }
            }
        }
    }

    // MARK: people and agents

    /// Types a request into an agent's tab in this folder (without pressing Return): the agent does it,
    /// in front of you.
    func askAgent(_ prompt: String) {
        guard let controller else { return }
        let tab = agentsHere().first ?? controller.tabs.first { $0.status.running && $0.status.kind == .agent }
        guard let tab else {
            return GitPrompt.ask("No agent is open here", info: "Start one in a tab (claude, codex…), then ask again.", buttons: ["OK"], over: window) { _ in }
        }
        controller.show(tab)
        tab.view.typeText(prompt)
        toast("Written in “\(tab.title)”: press Return to send")
    }

    /// Another checkout an error is about, and its window: a new worktree's.
    typealias Elsewhere = (window: TerminalWindowController, folder: String)

    /// A new tab in the worktree with the git command typed and waiting for Return; in `there`'s window and
    /// folder when given.
    func runInTerminal(_ args: [String], there: Elsewhere? = nil) {
        guard let controller = there?.window ?? controller else { return }
        let tab = controller.addTab(directory: there?.folder ?? root)
        let command = GitWriter.commandLine(args)
        var tries = 0
        let wait = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { timer in
            tries += 1
            if tab.status.integrated || tries > 25 {
                timer.invalidate()
                tab.view.typeIn(command)
            }
        }
        wait.tolerance = 0.05 // its wakeups may join the system's others
    }

    static func tail(_ output: String, lines: Int = 12) -> String {
        output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    /// Says what went wrong in plain words, with git's own last lines, `note`, and what can be done now; over
    /// `there`'s window when given (a new worktree's), with Open Terminal in its folder, else this window.
    func failed(_ title: String, _ result: GitWriter.Result, retry: [String]?, note: String? = nil, there: Elsewhere? = nil) {
        var info = Self.tail(result.output)
        var person = false
        switch result.failure {
        case .authentication?:
            info = "Git needs your password, passphrase or key, and Next Term doesn’t ask for it yet. In a terminal, git can ask.\n\n" + info
            person = true
        case .hostKey?:
            info = "ssh doesn’t know this server’s key yet, or it changed. Check it in a terminal before accepting it.\n\n" + info
            person = true
        case .signing?:
            info = "Signing needs a passphrase prompt: install pinentry-mac, or commit in a terminal.\n\n" + info
            person = true
        case let .lockHeld(path)?:
            info = "Another git command is running in this repository, or one that stopped left its lock file\(path.map { " (\($0))" } ?? ""). Try again in a moment."
        case .network?:
            info = "The remote couldn’t be reached.\n\n" + info
        case let .pathExists(path)?:
            let folder = path.map { "“\(RecentProjects.abbreviate($0))”" } ?? "That folder"
            info = "\(folder) is already there, and git makes a worktree only in a new or empty folder. Choose another name.\n\n" + info
        case .nothingToDo?:
            return toast(Self.tail(result.output, lines: 1))
        default:
            person = retry != nil
        }
        if let note { info += "\n\n" + note }
        var buttons = ["OK", "Show Git Commands"]
        if person, retry != nil { buttons.append("Open Terminal") }
        GitPrompt.ask(title, info: info, buttons: buttons, style: .warning, over: there?.window.window ?? window) { choice in
            if choice == 1 { GitCommandsWindowController.shared.present() }
            if choice == 2, let retry { runInTerminal(retry, there: there) }
        }
    }
}
