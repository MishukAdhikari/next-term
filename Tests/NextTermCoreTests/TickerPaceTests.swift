import Testing
@testable import NextTermCore

@Suite struct TickerPaceTests {
    @Test func watchesOnlyWhatSomeoneCanSeeRunningWhileTheAppIsInUse() {
        #expect(TickerPace.pace(active: true, windows: [(seen: true, runs: true)]) == .watching)
        // Another app in use, or the running window covered: once a second is enough for notices and the badge.
        #expect(TickerPace.pace(active: false, windows: [(seen: true, runs: true)]) == .background)
        #expect(TickerPace.pace(active: true, windows: [(seen: false, runs: true), (seen: true, runs: false)]) == .background)
    }

    @Test func nothingRunningIsIdle() {
        #expect(TickerPace.pace(active: true, windows: [(seen: true, runs: false), (seen: false, runs: false)]) == .idle)
        #expect(TickerPace.pace(active: true, windows: []) == .idle)
    }

    @Test func eachBeatHasAQuarterOfItselfAsTolerance() {
        #expect(TickerPace.watching.tolerance == 0.0625)
        #expect(TickerPace.idle.tolerance == 0.5)
    }

    @Test func outputKeepsAWindowInViewWatchedForAMoment() {
        // A shell at its prompt that just printed (a keystroke's echo, a `cd`): watched as closely as a running command.
        #expect(TickerPace.pace(active: true, windows: [(seen: true, runs: false)], recentOutput: true) == .watching)
        // Not while another app is in use, nor for a window no one can see.
        #expect(TickerPace.pace(active: false, windows: [(seen: true, runs: false)], recentOutput: true) == .idle)
        #expect(TickerPace.pace(active: true, windows: [(seen: false, runs: false)], recentOutput: true) == .idle)
    }

    @Test func anAgentQuietAtItsPromptCountsAsNothingRunning() {
        // Waiting at its prompt, quiet for the moment output keeps the beat: not running, for the pace.
        for state in [TabState.idle, .done, .attention] {
            #expect(!TickerPace.counts(running: true, agent: true, state: state, settling: false, sinceOutput: TickerPace.afterOutput))
        }
        // Printed just now, working, or with its turn's end or a notice still to settle: running.
        #expect(TickerPace.counts(running: true, agent: true, state: .idle, settling: false, sinceOutput: 1))
        #expect(TickerPace.counts(running: true, agent: true, state: .working, settling: false, sinceOutput: 60))
        #expect(TickerPace.counts(running: true, agent: true, state: .done, settling: true, sinceOutput: 60))
        // Any other program runs whether it prints or not, and nothing at the prompt runs.
        #expect(TickerPace.counts(running: true, agent: false, state: .idle, settling: false, sinceOutput: 60))
        #expect(!TickerPace.counts(running: false, agent: false, state: .idle, settling: false, sinceOutput: 0))
    }

    @Test func aTabStatusKeepsThePaceOnlyWhileItsAgentWorksOrHasSomethingToSettle() {
        var s = TabStatus()
        s.commandStarted("claude", at: 0)
        s.output(at: 1)
        #expect(s.keepsPace(at: 1.5)) // printing: busy, by output timing
        for t in stride(from: 1.25, through: 4, by: 0.25) { s.tick(at: t) } // quiet for quietAfter: its turn is done
        #expect(s.state == .done)
        _ = s.takeNotice()
        #expect(!s.keepsPace(at: 4)) // done, quiet, its notice taken: the beat may idle
        s.output(at: 10)
        #expect(s.keepsPace(at: 10)) // printing again
        // The screen says it asks: once its notice has gone and it has been quiet a while, it waits on you, not the beat.
        s.observe(agentScreen: .asking("Do you want to make this edit to a.txt?"), at: 11)
        for t in stride(from: 11.25, through: 20, by: 0.25) { s.tick(at: t); _ = s.takeNotice() }
        #expect(s.state == .attention && !s.keepsPace(at: 20))
        // A plain command keeps it whatever it prints.
        var make = TabStatus()
        make.commandStarted("make", at: 0)
        #expect(make.keepsPace(at: 100))
    }
}
