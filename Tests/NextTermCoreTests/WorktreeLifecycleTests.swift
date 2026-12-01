import Foundation
import Testing
@testable import NextTermCore

/// The record of where each agent tab's agent works: writes count at once, folder moves after their hold and only
/// when the folder changes, a worktree it made once git lists it, and what came before this version is the baseline.
@Suite struct WorktreeLifecycleTests {
    static let repo = "/Code/xCloud/.git"
    let main = "/Code/xCloud"
    let sibling = "/Code/xcloud-wt-11650"
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    func checkouts(_ extra: [String] = []) -> [Checkout] {
        [Checkout(path: main, head: .branch("main"), commit: "a1", isMain: true),
         Checkout(path: sibling, head: .branch("fix/11650"), commit: "b2")]
            + extra.map { Checkout(path: $0, head: .branch("new/" + ($0 as NSString).lastPathComponent), commit: "c3") }
    }

    func sighting(_ folder: String?, writes: [DatedWrite] = [], extra: [String] = [], startedAt: Date = .distantPast) -> PlaceSighting {
        var seen = PlaceSighting()
        seen.repositories[Self.repo] = checkouts(extra)
        seen.agents = [PlaceSighting.Agent(key: "7", title: "tab 7", repository: Self.repo, folder: folder, working: false,
                                           startedAt: startedAt, writes: writes)]
        return seen
    }

    func write(_ path: String, _ kind: WriteSignal.Kind = .file, at seconds: Double) -> DatedWrite {
        DatedWrite(signal: WriteSignal(path: path, kind: kind), at: at(seconds))
    }

    /// One look a second from `from` to `to` (inclusive), each seeing `seen`.
    func run(_ lifecycle: inout WorktreeLifecycle, _ seen: PlaceSighting, from: Double, to: Double) {
        var second = from
        while second <= to {
            lifecycle.update(seen, at: at(second)) { _, _, _ in .switched }
            second += 1
        }
    }

    func place(_ lifecycle: WorktreeLifecycle) -> String? { lifecycle.places["7"]?.checkout.path }

    /// Every line of Claude Code's transcript names the project folder, while the agent writes in a sibling
    /// worktree. The write places it there at once, and the project folder repeated on later lines doesn't pull it back.
    @Test func aWriteInASiblingWorktreeCountsAtOnceAndHolds() {
        var lifecycle = WorktreeLifecycle(since: at(-3600))
        run(&lifecycle, sighting(main), from: 0, to: 0)
        #expect(place(lifecycle) == main)
        run(&lifecycle, sighting(main, writes: [write(sibling + "/tests/Feature/A.php", at: 1)]), from: 1, to: 1)
        #expect(place(lifecycle) == sibling)
        #expect(lifecycle.places["7"]?.checkout.head == .branch("fix/11650"))
        #expect(lifecycle.placements["7"] == .init(checkout: sibling, how: .wrote, at: at(1), baseline: false))
        run(&lifecycle, sighting(main), from: 2, to: 20)
        #expect(place(lifecycle) == sibling)
        #expect(lifecycle.history["7"] == [sibling])
    }

    @Test func aFolderMoveHoldsAndAnUnchangedFolderDoesNotUndoAWrite() {
        var lifecycle = WorktreeLifecycle(since: at(-3600))
        run(&lifecycle, sighting(main), from: 0, to: 2)
        run(&lifecycle, sighting(sibling + "/app"), from: 3, to: 5)
        #expect(place(lifecycle) == main) // held 2 s so far
        run(&lifecycle, sighting(sibling + "/app"), from: 6, to: 6)
        #expect(place(lifecycle) == sibling && lifecycle.placements["7"]?.how == .moved)
        #expect(lifecycle.history["7"] == [sibling])
        // A write back in the main checkout counts at once; the folder, still in the sibling, doesn't pull it back.
        run(&lifecycle, sighting(sibling + "/app", writes: [write(main + "/a.txt", at: 7)]), from: 7, to: 7)
        #expect(place(lifecycle) == main)
        run(&lifecycle, sighting(sibling + "/app"), from: 8, to: 20)
        #expect(place(lifecycle) == main)
        // The same write read again (a record read anew) is no new signal: a later move stays.
        run(&lifecycle, sighting(sibling), from: 21, to: 21)
        run(&lifecycle, sighting(main), from: 22, to: 25)
        #expect(place(lifecycle) == main)
        run(&lifecycle, sighting(sibling + "/app", writes: [write(sibling + "/b.txt", at: 26)]), from: 26, to: 26)
        run(&lifecycle, sighting(sibling + "/app", writes: [write(main + "/a.txt", at: 7)]), from: 27, to: 27)
        #expect(place(lifecycle) == sibling)
    }

    @Test func aWorktreeItMadeCountsOnceGitListsIt() {
        var lifecycle = WorktreeLifecycle(since: at(-3600))
        let made = "/Code/xcloud-wt-11700", never = "/Code/xcloud-wt-never"
        run(&lifecycle, sighting(main), from: 0, to: 0)
        run(&lifecycle, sighting(main, writes: [write(made, .created, at: 1)]), from: 1, to: 1)
        run(&lifecycle, sighting(main), from: 2, to: 3)
        #expect(place(lifecycle) == main)
        run(&lifecycle, sighting(main, extra: [made]), from: 4, to: 4)
        #expect(place(lifecycle) == made && lifecycle.placements["7"]?.how == .created)
        // One git never lists within the wait is dropped.
        run(&lifecycle, sighting(main, writes: [write(never, .created, at: 5)], extra: [made]), from: 5, to: 5)
        run(&lifecycle, sighting(main, extra: [made]), from: 6, to: 16)
        run(&lifecycle, sighting(main, extra: [made, never]), from: 17, to: 17)
        #expect(place(lifecycle) == made)
        #expect(lifecycle.history["7"] == [made])
    }

    @Test func aWriteOutsideTheRepositoryItStartedInIsIgnored() {
        var lifecycle = WorktreeLifecycle(since: at(-3600))
        run(&lifecycle, sighting(main), from: 0, to: 0)
        run(&lifecycle, sighting(main, writes: [write("/Code/other/x.txt", at: 1), write("/tmp/notes.md", at: 1)]), from: 1, to: 5)
        #expect(place(lifecycle) == main && lifecycle.placements["7"]?.how == .moved)
        #expect(lifecycle.history["7"] == nil)
    }

    /// A transcript read for the first time 10 s after its session made a worktree and wrote there: its lines are
    /// dated after this version first ran, so they are not the baseline.
    @Test func aFirstReadOfLinesAfterTheFirstRunIsNotTheBaseline() {
        var lifecycle = WorktreeLifecycle(since: at(0))
        let made = "/Code/xcloud-wt-11700"
        let writes = [write(made, .created, at: 1), write(made + "/a.txt", at: 2)]
        run(&lifecycle, sighting(main, writes: writes, extra: [made], startedAt: at(0.5)), from: 10, to: 10)
        #expect(place(lifecycle) == made)
        #expect(lifecycle.placements["7"]?.baseline == false)
        #expect(lifecycle.history["7"] == [made])
    }

    /// Lines dated before this version first ran set the record but are the baseline: no history.
    @Test func linesFromBeforeTheFirstRunAreTheBaseline() {
        var lifecycle = WorktreeLifecycle(since: at(100))
        run(&lifecycle, sighting(main, writes: [write(sibling + "/a.txt", at: 1)], startedAt: at(0)), from: 200, to: 200)
        #expect(place(lifecycle) == sibling && lifecycle.placements["7"]?.baseline == true)
        #expect(lifecycle.history["7"] == nil)
        // A worktree it makes later is not.
        let made = "/Code/xcloud-wt-11700"
        run(&lifecycle, sighting(main, writes: [write(made + "/b.txt", at: 201)], extra: [made], startedAt: at(0)), from: 201, to: 201)
        #expect(place(lifecycle) == made && lifecycle.placements["7"]?.baseline == false)
        #expect(lifecycle.history["7"] == [made])
        // An agent already in a worktree when it is first seen, started before the first run: baseline too.
        var later = WorktreeLifecycle(since: at(100))
        run(&later, sighting(sibling, startedAt: at(0)), from: 200, to: 200)
        #expect(later.placements["7"]?.baseline == true && later.history["7"] == nil)
    }

    @Test func theLastAgentEndingKeepsTheHistoryAndReportsItsTab() {
        var lifecycle = WorktreeLifecycle(since: at(-3600))
        run(&lifecycle, sighting(main, writes: [write(sibling + "/a.txt", at: 0)]), from: 0, to: 1)
        #expect(lifecycle.ended.isEmpty)
        lifecycle.update(PlaceSighting(), at: at(2)) { _, _, _ in .switched }
        #expect(lifecycle.ended == ["7"])
        #expect(lifecycle.places.isEmpty && lifecycle.placements.isEmpty)
        #expect(lifecycle.history["7"] == [sibling])
        lifecycle.update(PlaceSighting(), at: at(3)) { _, _, _ in .switched }
        #expect(lifecycle.ended.isEmpty && lifecycle.history["7"] == [sibling])
    }
}

/// The strip's offer to open a worktree as its own project: once per worktree per tab, never while the person types in
/// that tab, never for a worktree its agent was in before this version first ran, and brought back after Not Now.
@Suite struct WorktreeOfferTests {
    typealias Offers = WorktreeLifecycle.Offers
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let sibling = "/Code/xcloud-wt-11650", other = "/Code/xcloud-wt-11700", main = "/Code/xCloud"

    func placed(_ checkout: String, baseline: Bool = false) -> WorktreeLifecycle.Placement {
        .init(checkout: checkout, how: .wrote, at: t0, baseline: baseline)
    }

    /// The offers, held where #expect may change them.
    final class Box { var offers = Offers() }

    /// Asks for tab 7's strip, the window showing the main checkout.
    func strip(_ box: Box, _ checkout: String?, baseline: Bool = false, sinceKey: TimeInterval = 60,
               shown: String? = "/Code/xCloud") -> String? {
        box.offers.strip(for: "7", placement: checkout.map { placed($0, baseline: baseline) }, isMain: checkout == main,
                     shown: shown, sinceUserKey: sinceKey)
    }

    @Test func aWorktreeFromBeforeThisVersionIsNeverOfferedButANewOneIs() {
        let box = Box()
        #expect(strip(box, sibling, baseline: true) == nil)
        #expect(box.offers.state(of: "7", in: sibling) == .baseline)
        // Later writes there, dated after the first run, still offer nothing.
        #expect(strip(box, sibling) == nil)
        #expect(!box.offers.offerable("7", sibling))
        #expect(strip(box, other) == other)
        #expect(box.offers.state(of: "7", in: other) == .offered)
    }

    @Test func aBackgroundTabsWorktreeFromBeforeThisVersionStaysTheBaseline() {
        let box = Box()
        // Seen while the tab is not in front: kept as the baseline, though the strip never looked.
        box.offers.note("7", placement: placed(sibling, baseline: true), isMain: false)
        #expect(box.offers.state(of: "7", in: sibling) == .baseline)
        // Brought to front later with a newer write there: still nothing to offer.
        #expect(strip(box, sibling) == nil)
        // The main checkout, a placement after the first run, or one already answered are left as they are.
        box.offers.note("7", placement: placed(main, baseline: true), isMain: true)
        #expect(box.offers.state(of: "7", in: main) == nil)
        box.offers.note("7", placement: placed(other), isMain: false)
        #expect(box.offers.state(of: "7", in: other) == nil)
        #expect(strip(box, other) == other)
        box.offers.dismiss("7", other)
        box.offers.note("7", placement: placed(other, baseline: true), isMain: false)
        #expect(box.offers.state(of: "7", in: other) == .dismissed)
    }

    @Test func theStripWaitsUntilTheTabHasBeenQuietForTwoSeconds() {
        let box = Box()
        #expect(strip(box, sibling, sinceKey: 0.4) == nil)
        #expect(strip(box, sibling, sinceKey: 1.9) == nil)
        #expect(box.offers.state(of: "7", in: sibling) == nil)
        #expect(strip(box, sibling, sinceKey: 2.1) == sibling)
        // Shown, it stays while the person types again.
        #expect(strip(box, sibling, sinceKey: 0.1) == sibling)
    }

    @Test func notNowHidesItForThatTabAndThePlaceMarkBringsItBack() {
        let box = Box()
        #expect(strip(box, sibling) == sibling)
        box.offers.dismiss("7", sibling)
        #expect(strip(box, sibling) == nil)
        #expect(box.offers.state(of: "7", in: sibling) == .dismissed && box.offers.offerable("7", sibling))
        // Another tab's agent in the same worktree gets its own offer.
        let eight = box.offers.strip(for: "8", placement: placed(sibling), isMain: false, shown: main, sinceUserKey: 60)
        #expect(eight == sibling)
        let back = box.offers.reoffer("7", sibling)
        #expect(back)
        #expect(strip(box, sibling, sinceKey: 0) == sibling)
        let notHeld = box.offers.reoffer("7", other)
        #expect(!notHeld)
    }

    @Test func aWorktreeInAnAgentsTemporaryFolderIsNeverOffered() {
        let box = Box()
        let scratch = "/private/tmp/claude-501/-Users-me-Code/0f3c/scratchpad/repo-wt-1"
        for folder in [scratch, "/tmp/agent-run/repo-wt-2", "/private/var/folders/xy/T/repo-wt-3", NSTemporaryDirectory() + "repo-wt-4"] {
            #expect(strip(box, folder) == nil, "\(folder)")
            #expect(box.offers.state(of: "7", in: folder) == nil && !box.offers.offerable("7", folder), "\(folder)")
        }
        // A worktree next to the repository is still offered.
        #expect(strip(box, sibling) == sibling)
    }

    @Test func theScratchRuleIsOneForTheStripTheMenuAndAUsersOwnTemporaryRepository() {
        let tmp = "/private/tmp/clone-wt-2", project = "/private/tmp/clone"
        // An agent's scratchpad beside the user's project: never offered.
        #expect(AgentScratch.isScratchWorktree(tmp, shown: "/Code/xcloud"))
        #expect(AgentScratch.isScratchWorktree(tmp, shown: nil))
        // The user's own throwaway clone in /tmp: its worktrees beside it are offered.
        #expect(!AgentScratch.isScratchWorktree(tmp, shown: project))
        // A window an agent opened there is the agent's scratch.
        #expect(AgentScratch.isScratchWorktree(tmp, shown: project, shownByAgent: true))
        #expect(!AgentScratch.isScratchWorktree("/Code/xcloud-wt-1", shown: "/Code/xcloud"))
        var offers = WorktreeLifecycle.Offers()
        let placement = WorktreeLifecycle.Placement(checkout: tmp, how: .moved, at: Date(), baseline: false)
        #expect(offers.strip(for: "7", placement: placement, isMain: false, shown: project, sinceUserKey: 60) == tmp)
        #expect(offers.strip(for: "8", placement: placement, isMain: false, shown: "/Code/x", sinceUserKey: 60) == nil)
    }

    @Test func aNewerWorktreeTakesTheStripAndTheEarlierStaysOffered() {
        let box = Box()
        #expect(strip(box, sibling) == sibling)
        #expect(strip(box, other, sinceKey: 0.5) == nil)
        #expect(strip(box, other) == other)
        #expect(box.offers.state(of: "7", in: sibling) == .offered)
        #expect(strip(box, sibling) == sibling)
    }

    @Test func theStripHidesInTheWindowsOwnCheckoutTheMainOneAndOnceOpened() {
        let box = Box()
        #expect(strip(box, sibling) == sibling)
        #expect(strip(box, main) == nil)
        #expect(strip(box, nil) == nil)
        #expect(strip(box, sibling, shown: sibling) == nil)
        #expect(box.offers.state(of: "7", in: main) == nil)
        #expect(strip(box, sibling) == sibling)
        box.offers.opened("7", sibling)
        #expect(strip(box, sibling) == nil && !box.offers.offerable("7", sibling))
        #expect(box.offers.state(of: "7", in: sibling) == .opened)
    }

    @Test func itIsKeptAsUserDefaultsStoresItAndForgetsClosedTabs() {
        let box = Box()
        _ = strip(box, sibling, baseline: true)
        _ = strip(box, other)
        _ = box.offers.strip(for: "8", placement: placed(other), isMain: false, shown: main, sinceUserKey: 60)
        box.offers.dismiss("8", other)
        let back = Offers(stored: box.offers.stored as Any)
        #expect(back == box.offers)
        #expect(Offers(stored: nil) == Offers() && Offers(stored: ["7": [sibling: "nonsense"]]) == Offers())
        var kept = back
        kept.keep(only: ["8"])
        #expect(kept.state(of: "7", in: other) == nil && kept.state(of: "8", in: other) == .dismissed)
    }
}

/// Once an agent tab's agent ends, the worktrees it worked in that no window has open are offered for removal, each
/// once ever.
@Suite struct WorktreeLifecycleRemovalOfferTests {
    let main = "/Code/xCloud"
    let sibling = "/Code/xcloud-wt-11650"
    let other = "/Code/xcloud-wt-11700"

    @Test func anEndedAgentsWorktreesNoWindowHasOpen() {
        let history = ["7": [sibling, other], "8": [other]]
        #expect(WorktreeLifecycle.removalOffers(ended: ["7"], history: history, open: [main], offered: []) == [sibling, other])
        // A window on it, or on a folder inside it: not offered.
        #expect(WorktreeLifecycle.removalOffers(ended: ["7"], history: history, open: [sibling + "/app"], offered: []) == [other])
        #expect(WorktreeLifecycle.removalOffers(ended: ["7"], history: history, open: [sibling], offered: []) == [other])
        // A folder that only starts with its name is another folder.
        #expect(WorktreeLifecycle.removalOffers(ended: ["7"], history: history, open: [sibling + "-2"], offered: []) == [sibling, other])
        // Offered once ever: answered or put away, never again.
        #expect(WorktreeLifecycle.removalOffers(ended: ["7"], history: history, open: [], offered: [sibling]) == [other])
        // Two tabs ending at once that both worked in one: offered once.
        #expect(WorktreeLifecycle.removalOffers(ended: ["7", "8"], history: history, open: [], offered: []) == [sibling, other])
        // A tab whose agent still runs: nothing.
        #expect(WorktreeLifecycle.removalOffers(ended: ["9"], history: history, open: [], offered: []).isEmpty)
    }

    /// The last agent ending still offers; one whose only signals were from before this version first ran never does.
    @Test func theLastAgentEndingOffersAndTheBaselineNever() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let repo = "/Code/xCloud/.git"
        func sighting(writes: [DatedWrite], startedAt: Date) -> PlaceSighting {
            var seen = PlaceSighting()
            seen.repositories[repo] = [Checkout(path: main, head: .branch("main"), commit: "a1", isMain: true),
                                       Checkout(path: sibling, head: .branch("fix/11650"), commit: "b2")]
            seen.agents = [PlaceSighting.Agent(key: "7", title: "tab 7", repository: repo, folder: main, working: false, startedAt: startedAt,
                                               writes: writes)]
            return seen
        }
        let wrote = [DatedWrite(signal: WriteSignal(path: sibling + "/a.txt", kind: .file), at: t0.addingTimeInterval(1))]

        var fresh = WorktreeLifecycle(since: t0)
        fresh.update(sighting(writes: wrote, startedAt: t0), at: t0.addingTimeInterval(2)) { _, _, _ in .switched }
        fresh.update(PlaceSighting(), at: t0.addingTimeInterval(3)) { _, _, _ in .switched }
        #expect(WorktreeLifecycle.removalOffers(ended: fresh.ended, history: fresh.history, open: [main], offered: []) == [sibling])

        var baseline = WorktreeLifecycle(since: t0.addingTimeInterval(100))
        baseline.update(sighting(writes: wrote, startedAt: t0), at: t0.addingTimeInterval(200)) { _, _, _ in .switched }
        baseline.update(PlaceSighting(), at: t0.addingTimeInterval(201)) { _, _, _ in .switched }
        #expect(baseline.ended == ["7"])
        #expect(WorktreeLifecycle.removalOffers(ended: baseline.ended, history: baseline.history, open: [main], offered: []).isEmpty)
    }
}

/// The worktrees of agents whose offers aren't settled, kept across a quit: the next launch takes the tabs that didn't
/// come back (or came back and closed with their agent never run) as ended, and an ended tab's worktrees stay kept until
/// each offer is answered.
@Suite struct WorktreeLifecycleSavedTests {
    let sibling = "/Code/xcloud-wt-11650"
    let other = "/Code/xcloud-wt-11700"
    let third = "/Code/xcloud-wt-11800"

    /// What the next launch reads.
    func relaunched(_ saved: WorktreeLifecycle.Saved) -> WorktreeLifecycle.Saved { WorktreeLifecycle.Saved(stored: saved.stored) }

    @Test func itKeepsAnEndedAgentsWorktreesUntilTheirOffersSettle() {
        var saved = WorktreeLifecycle.Saved()
        let changed1 = saved.record(["7": [sibling], "8": [other]], ended: [], live: ["7", "8"])
        #expect(changed1)
        #expect(saved.history == ["7": [sibling], "8": [other]])
        // Nothing new: nothing to write.
        let changed2 = saved.record(["7": [sibling], "8": [other]], ended: [], live: ["7", "8"])
        #expect(!changed2)
        // 8's agent ended while the app ran: its notice may still be up, so a quit now keeps it to offer again.
        let changed3 = saved.record(["7": [sibling], "8": [other, third]], ended: ["8"], live: ["7"])
        #expect(!changed3)
        #expect(saved.history == ["7": [sibling], "8": [other]])
        // Answered (or found not to be offered): it goes, and only for the tab that ended.
        let settledOther = saved.settle(other)
        #expect(settledOther)
        #expect(saved.history == ["7": [sibling]])
        let settledSibling = saved.settle(sibling)
        #expect(!settledSibling)
        #expect(saved.history == ["7": [sibling]])
        let changed4 = saved.record(["7": [sibling], "8": [other]], ended: [], live: ["7"])
        #expect(!changed4)
        // A new agent in that tab: kept again.
        let changed5 = saved.record(["7": [sibling], "8": [other, third]], ended: [], live: ["7", "8"])
        #expect(changed5)
        #expect(saved.history == ["7": [sibling], "8": [other, third]])
    }

    @Test func aQuitWithTheNoticeUnansweredOffersItAgain() {
        var saved = WorktreeLifecycle.Saved()
        saved.record(["8": [other]], ended: [], live: ["8"])
        saved.record(["8": [other]], ended: ["8"], live: [])
        var launch = relaunched(saved)
        let gone = launch.gone(tabs: [])
        #expect(gone.ended == ["8"] && gone.history == ["8": [other]])
        // Quit again before answering: still there for the launch after.
        var next = relaunched(launch)
        let judged1 = next.gone(tabs: [])
        #expect(judged1.history == ["8": [other]])
        next.settle(other)
        #expect(relaunched(next).entries.isEmpty)
    }

    @Test func itIsKeptAsUserDefaultsStoresItTheNewestOnly() {
        var saved = WorktreeLifecycle.Saved()
        saved.record(["7": [sibling, other]], ended: [], live: ["7"])
        let back = relaunched(saved)
        #expect(back.history == ["7": [sibling, other]])
        #expect(WorktreeLifecycle.Saved(stored: "nonsense").entries.isEmpty)
        #expect(WorktreeLifecycle.Saved(stored: [["7"], ["7", sibling]]).history == ["7": [sibling]])

        var many = WorktreeLifecycle.Saved()
        let paths = (0..<(WorktreeLifecycle.Saved.limit + 5)).map { "/Code/wt-\($0)" }
        many.record(["7": paths], ended: [], live: ["7"])
        #expect(many.entries.count == WorktreeLifecycle.Saved.limit)
        #expect(many.history["7"]?.first == "/Code/wt-5")
        // The ones let go stay gone: the same record again writes nothing.
        let changed6 = many.record(["7": paths], ended: [], live: ["7"])
        #expect(!changed6)
    }

    @Test func overTheLimitATabWithNoAgentRunningGivesWayFirst() {
        var saved = WorktreeLifecycle.Saved()
        // The running agent's worktrees are the oldest; a tab with no agent now came later.
        let running = (0..<150).map { "/Code/run-\($0)" }, idle = (0..<100).map { "/Code/idle-\($0)" }
        saved.record(["1": running], ended: [], live: ["1"])
        saved.record(["1": running, "2": idle], ended: [], live: ["1"])
        #expect(saved.entries.count == WorktreeLifecycle.Saved.limit)
        #expect(saved.history["1"] == running)
        #expect(saved.history["2"]?.count == 50)
        // A tab that ended has its let-go pairs forgotten: a new agent there keeps them again.
        saved.record(["1": running, "2": idle], ended: ["2"], live: ["1"])
        for path in idle { saved.settle(path) }
        #expect(saved.history["2"] == nil)
        saved.record(["1": Array(running.prefix(10)), "2": Array(idle.prefix(3))], ended: [], live: ["1", "2"])
        #expect(saved.history["2"] == Array(idle.prefix(3)))
    }

    @Test func afterAQuitTheTabsThatDidNotComeBackEndedOnce() {
        var saved = WorktreeLifecycle.Saved()
        saved.record(["7": [sibling, other], "8": [other], "9": [third]], ended: [], live: ["7", "8", "9"])
        var launch = relaunched(saved)
        // 8 came back with its id: its worktree is left to its agent, and 7's share of it with it.
        let gone = launch.gone(tabs: ["8", "some-shell-tab"])
        #expect(gone.ended == ["7", "9"])
        #expect(gone.history == ["7": [sibling], "9": [third]])
        #expect(WorktreeLifecycle.removalOffers(ended: gone.ended, history: gone.history, open: [], offered: [third]) == [sibling])
        // Once: a later look doesn't offer them again; what is kept waits for each offer to settle.
        #expect(launch.history == ["7": [sibling], "8": [other], "9": [third]])
        let judged2 = launch.gone(tabs: ["8"])
        #expect(judged2.ended.isEmpty)
        launch.settle(sibling)
        launch.settle(third)
        #expect(launch.history == ["8": [other]])
        launch.record(["7": [sibling, other], "8": [other]], ended: [], live: ["8"])
        #expect(launch.history == ["8": [other]])
    }

    @Test func aTabThatCameBackWithItsAgentNotResumedEndsWhenItCloses() {
        var saved = WorktreeLifecycle.Saved()
        saved.record(["7": [sibling]], ended: [], live: ["7"])
        var launch = relaunched(saved)
        // Back, held: its agent never runs. Open, it stays kept.
        let judged3 = launch.gone(tabs: ["7"])
        #expect(judged3.ended.isEmpty)
        launch.record(["7": [sibling]], ended: [], live: [])
        let judged4 = launch.gone(tabs: ["7"])
        #expect(judged4.ended.isEmpty)
        // Closed: it ended.
        let closed = launch.gone(tabs: [])
        #expect(closed.ended == ["7"] && closed.history == ["7": [sibling]])
        // One whose agent ran in this run ends as any agent does, never here.
        var ran = relaunched(saved)
        ran.record(["7": [sibling]], ended: [], live: ["7"])
        let judged5 = ran.gone(tabs: [])
        #expect(judged5.ended.isEmpty)
    }

    @Test func heldTabsWaitAndAWorktreeAnAgentWorksInNowIsLeftToIt() {
        var saved = WorktreeLifecycle.Saved()
        saved.record(["7": [sibling, other], "9": [third]], ended: [], live: ["7", "9"])
        var launch = relaunched(saved)
        // 9's window from before an update didn't reopen yet: not judged.
        let gone = launch.gone(tabs: [], held: ["9"], busy: [other])
        #expect(gone.ended == ["7"])
        #expect(gone.history == ["7": [sibling]])
        // What an agent works in now goes from 7's record at once; the rest waits.
        #expect(launch.history == ["7": [sibling], "9": [third]])
        let judged6 = launch.gone(tabs: [], held: [])
        #expect(judged6.history == ["9": [third]])
    }

    @Test func aSecondCopyThatReadsButNeverWritesSeesTheSameRecord() {
        // The app writes `stored` only from the copy holding the sessions folder; reading it twice changes nothing.
        var saved = WorktreeLifecycle.Saved()
        saved.record(["7": [sibling]], ended: [], live: ["7"])
        #expect(relaunched(saved) == relaunched(saved))
    }

    @Test func aTabThatCameBackOffersItsKeptWorktreesWhenItsAgentEnds() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var lifecycle = WorktreeLifecycle(since: t0)
        lifecycle.restore(["7": [sibling]])
        #expect(lifecycle.history == ["7": [sibling]])
        lifecycle.restore(["7": [sibling, other]])
        #expect(lifecycle.history == ["7": [other, sibling]])
        #expect(WorktreeLifecycle.removalOffers(ended: ["7"], history: lifecycle.history, open: [], offered: []) == [other, sibling])
    }
}
