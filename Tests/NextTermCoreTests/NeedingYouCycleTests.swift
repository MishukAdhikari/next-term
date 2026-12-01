import Foundation
import Testing
@testable import NextTermCore

/// Go to Next Agent Needing You visits waiting approval panels, oldest first, before the terminals (plan R11).
@Suite struct NeedingYouCycleTests {
    @Test func panelsComeFirstOldestFirst() {
        #expect(NeedingYouCycle.step(panels: 2, keyPanel: nil, frontTerminal: nil, terminals: 3) == .panel(0))
        #expect(NeedingYouCycle.step(panels: 2, keyPanel: 0, frontTerminal: nil, terminals: 3) == .panel(1))
    }

    @Test func afterTheLastPanelTheTerminalsFromTheFirst() {
        #expect(NeedingYouCycle.step(panels: 2, keyPanel: 1, frontTerminal: nil, terminals: 3) == .firstTerminal)
        #expect(NeedingYouCycle.step(panels: 2, keyPanel: 1, frontTerminal: nil, terminals: 0) == .panel(0))
    }

    @Test func terminalsInTurnThenRoundToThePanels() {
        #expect(NeedingYouCycle.step(panels: 1, keyPanel: nil, frontTerminal: 0, terminals: 2) == .terminals)
        #expect(NeedingYouCycle.step(panels: 1, keyPanel: nil, frontTerminal: 1, terminals: 2) == .panel(0))
    }

    @Test func withoutPanelsAsBefore() {
        #expect(NeedingYouCycle.step(panels: 0, keyPanel: nil, frontTerminal: nil, terminals: 2) == .terminals)
        #expect(NeedingYouCycle.step(panels: 0, keyPanel: nil, frontTerminal: 1, terminals: 2) == .terminals)
        #expect(NeedingYouCycle.step(panels: 0, keyPanel: nil, frontTerminal: nil, terminals: 0) == .nothing)
    }

    @Test func showHiddenFilesHidesNothing() {
        let hiding = FileHiding(revealingAllBelow: "/p")
        #expect(hiding.revealsAll)
        #expect(!hiding.hides("/p/.git", isDirectory: true))
        #expect(!FileHiding(patterns: ["*.log"], root: "/p").revealsAll)
    }
}
