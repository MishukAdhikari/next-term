import Foundation
import Testing
@testable import NextTermCore

/// Delivery receipts (plan 050 R41, KTD17): each message sent from the chat says, on evidence, what became of it.
@Suite struct DeliveryReceiptTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    func prompt(_ id: String, _ text: String) -> ChatBlock { ChatBlock(id: id, content: .prompt(text: text)) }
    func reply(_ id: String) -> ChatBlock { ChatBlock(id: id, content: .message(markdown: "On it.", streaming: false)) }
    func ended(_ id: String, _ reason: ACPSession.StopReason = .endTurn) -> ChatBlock {
        ChatBlock(id: id, content: .turnEnded(words: "Worked for 3 s", usage: nil, reason: reason))
    }

    /// The receipts the blocks show, by prompt id.
    func receipts(_ log: inout DeliveryLog, _ blocks: [ChatBlock], card: Bool = false) -> [String: ChatReceipt] {
        var out: [String: ChatReceipt] = [:]
        for block in log.mark(blocks, cardOpen: card) { if let receipt = block.receipt { out[block.id] = receipt } }
        return out
    }

    @Test func aPromptRecordWithTheSentWordsIsAccepted() {
        var log = DeliveryLog()
        let before = [prompt("p0", "Earlier words"), ended("e0")]
        log.sent("Fix the  title\n", at: start, blocks: before)
        #expect(log.awaitsRecord && log.pending(bound: true, now: start) == nil)
        #expect(receipts(&log, before).isEmpty)
        let after = before + [prompt("p1", "Fix the title")]
        #expect(receipts(&log, after) == ["p1": ChatReceipt(.accepted, current: true)])
        #expect(!log.awaitsRecord && log.pending(bound: true, now: start.addingTimeInterval(60)) == nil)
    }

    @Test func wordsBeforeTheSentOnesStillMatchAndOtherWordsDoNot() {
        var log = DeliveryLog()
        log.sent("Fix the title", at: start, blocks: [])
        // Review comments or an image's marker go first.
        #expect(receipts(&log, [prompt("p1", "> README.md:3\nToo long\n\nFix the title")])["p1"]?.receipt == .accepted)
        var other = DeliveryLog()
        other.sent("Fix the title", at: start, blocks: [])
        #expect(receipts(&other, [prompt("p1", "Fix the readme")]).isEmpty)
    }

    @Test func aPromptFromBeforeTheSendIsNeverItsRecord() {
        var log = DeliveryLog()
        let before = [prompt("p0", "Run the tests")]
        log.sent("Run the tests", at: start, blocks: before)
        #expect(receipts(&log, before).isEmpty)
        #expect(receipts(&log, before + [prompt("p1", "Run the tests")]).keys.sorted() == ["p1"])
    }

    @Test func anOpenCardIsWaitingForYourAnswer() {
        var log = DeliveryLog()
        log.sent("Build it", at: start, blocks: [])
        let blocks = [prompt("p1", "Build it"), reply("r1")]
        #expect(receipts(&log, blocks, card: true)["p1"] == ChatReceipt(.waitingForAnswer, current: true))
        #expect(receipts(&log, blocks, card: false)["p1"]?.receipt == .accepted)
    }

    @Test func theTurnEndingIsDone() {
        var log = DeliveryLog()
        log.sent("Build it", at: start, blocks: [])
        #expect(receipts(&log, [prompt("p1", "Build it"), reply("r1"), ended("e1")])["p1"] == ChatReceipt(.done, current: true))
        // A stopped turn says so in its own line; the message was still taken.
        var stopped = DeliveryLog()
        stopped.sent("Build it", at: start, blocks: [])
        #expect(receipts(&stopped, [prompt("p1", "Build it"), ended("e1", .cancelled)])["p1"]?.receipt == .accepted)
    }

    @Test func noRecordAfterThirtySecondsIsNoResultSeenUntilOneComes() {
        var log = DeliveryLog()
        log.sent("Build it", at: start, blocks: [])
        #expect(log.mark([], cardOpen: false).isEmpty)
        #expect(log.pending(bound: true, now: start.addingTimeInterval(29)) == nil)
        #expect(log.pending(bound: true, now: start.addingTimeInterval(30)) == .noResultSeen)
        #expect(DeliveryReceipt.noResultSeen.words == "No result seen")
        #expect(receipts(&log, [prompt("p1", "Build it")])["p1"]?.receipt == .accepted)
        #expect(log.pending(bound: true, now: start.addingTimeInterval(90)) == nil)
    }

    @Test func noTranscriptBoundRunsInTheTerminal() {
        var log = DeliveryLog()
        log.sent("Build it", at: start, blocks: [])
        #expect(log.pending(bound: false, now: start) == .runsInTerminal)
        #expect(DeliveryReceipt.runsInTerminal.words == "Runs in the terminal")
    }

    @Test func onlyTheNewestShowsItsWordAndTheOlderKeepsItsFinalOneDim() {
        var log = DeliveryLog()
        log.sent("First", at: start, blocks: [])
        var blocks = [prompt("p1", "First"), reply("r1"), ended("e1")]
        #expect(receipts(&log, blocks)["p1"] == ChatReceipt(.done, current: true))
        log.sent("Second", at: start.addingTimeInterval(10), blocks: blocks)
        blocks += [prompt("p2", "Second"), reply("r2")]
        let shown = receipts(&log, blocks, card: true)
        #expect(shown["p1"] == ChatReceipt(.done, current: false))
        #expect(shown["p2"] == ChatReceipt(.waitingForAnswer, current: true))
    }

    @Test func aQueuedPromptIsMatchedAgainWhenItBecomesTheAgentsRecord() {
        var log = DeliveryLog()
        log.sent("Also this", at: start, blocks: [prompt("p0", "Work")])
        #expect(receipts(&log, [prompt("p0", "Work"), prompt("queued:q1", "Also this")])["queued:q1"]?.receipt == .accepted)
        let taken = receipts(&log, [prompt("p0", "Work"), ended("e0"), prompt("p1", "Also this")])
        #expect(taken.keys.sorted() == ["p1"])
    }

    @Test func commandsGetNoReceipt() {
        var log = DeliveryLog()
        log.sent("/clear", at: start, blocks: [])
        log.sent("  !ls", at: start, blocks: [])
        log.sent("   ", at: start, blocks: [])
        #expect(log.sends.isEmpty && !log.awaitsRecord)
    }

    @Test func theSendKeepsADigestNotTheWords() {
        var log = DeliveryLog()
        log.sent("A secret plan", at: start, blocks: [])
        #expect(!"\(log)".contains("secret"))
    }

    @Test func onlyTheNewestSendsAreKept() {
        var log = DeliveryLog()
        for index in 0..<(DeliveryLog.kept + 5) { log.sent("Message \(index)", at: start, blocks: []) }
        #expect(log.sends.count == DeliveryLog.kept)
    }

    @Test func aReceiptChangingRedrawsItsPrompt() {
        let accepted = prompt("p1", "Build it").with(receipt: ChatReceipt(.accepted, current: true))
        let done = prompt("p1", "Build it").with(receipt: ChatReceipt(.done, current: true))
        #expect(ChatTranscript.diff(old: [accepted, reply("r1")], new: [done, reply("r1")]).updated == ["p1"])
    }
}
