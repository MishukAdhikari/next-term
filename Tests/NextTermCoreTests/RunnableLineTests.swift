import Foundation
import Testing
@testable import NextTermCore

/// The `! command` lines an agent prints for the user to run, which get a Run button.
@Suite struct RunnableLineTests {
    @Test func anIndentedBangLineIsItsCommand() {
        #expect(RunnableLine.command(in: "  ! ssh -t mishuk-personal /srv/bot/scripts/setup-creds")
                == "ssh -t mishuk-personal /srv/bot/scripts/setup-creds")
        #expect(RunnableLine.command(in: "! gh auth login") == "gh auth login")
        #expect(RunnableLine.command(in: "\t! sudo ln -sfn a b   ") == "sudo ln -sfn a b")
    }

    @Test func backticksAroundTheWholeCommandGo() {
        #expect(RunnableLine.command(in: "  ! `gh auth login`") == "gh auth login")
        #expect(RunnableLine.command(in: "! echo `date` now") == "echo `date` now")
    }

    @Test func otherLinesAreNotCommands() {
        #expect(RunnableLine.command(in: "!important") == nil)
        #expect(RunnableLine.command(in: "!! ls") == nil)
        #expect(RunnableLine.command(in: "! ! ls") == nil)
        #expect(RunnableLine.command(in: "  !  ") == nil)
        #expect(RunnableLine.command(in: "! 123") == nil)
        #expect(RunnableLine.command(in: "Run ! ls here") == nil)
        #expect(RunnableLine.command(in: "> ! ls") == nil)
        #expect(RunnableLine.command(in: "$ ls") == nil)
        #expect(RunnableLine.command(in: "") == nil)
    }

    @Test func controlCharactersAndLongLinesAreRefused() {
        #expect(RunnableLine.command(in: "! echo a\u{1b}[2J") == nil)
        #expect(RunnableLine.command(in: "! echo " + String(repeating: "a", count: RunnableLine.maxLength)) == nil)
        #expect(RunnableLine.command(in: "! echo " + String(repeating: "a", count: 100)) != nil)
    }
}
