import Foundation
import Testing
@testable import NextTermCore

/// The triage inbox (plan 050 R22, KTD12): acknowledge, snooze, read, and what counts as new activity.
@Suite struct TriageBookTests {
    func item(_ key: String, _ state: TabState, since: TimeInterval?, question: String? = nil) -> AgentQueue.Item {
        AgentQueue.Item(target: .tab(key), key: key, name: key, group: AgentQueue.thisMac, state: state, words: "\(state)",
                        needsSince: since, question: question)
    }

    @Test func aQuestionBeatsAFailureWhichBeatsAnUnreadFinishAndTheOldestWaitComesFirst() {
        let queue = AgentQueue([item("done", .done, since: 1), item("failed", .failed, since: 5), item("asked-late", .attention, since: 30),
                                item("asked", .attention, since: 20), item("failed-early", .failed, since: 2)], book: TriageBook())
        #expect(queue.needsYou.map(\.name) == ["asked", "asked-late", "failed-early", "failed", "done"])
    }

    /// AE6: A has asked for 4 min and B for 1 min; the user acknowledges A. A stays without urgency and B is first; when A
    /// asks again, it is new again, its wait from the new question.
    @Test func acknowledgingKeepsTheItemWithoutUrgencyAndANewQuestionUndoesIt() {
        var book = TriageBook()
        let a = item("A", .attention, since: 0, question: "Allow rm?"), b = item("B", .attention, since: 180, question: "Allow ls?")
        book.observe([a, b], now: 240)
        book.acknowledge("A", now: 240)
        var queue = AgentQueue([a, b], book: book)
        #expect(queue.needsYou.map(\.name) == ["B", "A"])
        #expect(queue.needsYou[1].acknowledged && !queue.needsYou[1].urgent && queue.needsYou[0].urgent)
        #expect(queue.needsYou[1].menuTitle(now: 240).hasSuffix("acknowledged"))
        #expect(book.shownState("A", .attention) == .idle && book.shownState("B", .attention) == .attention)
        // A asks again, at 300.
        let again = item("A", .attention, since: 0, question: "Allow rm -rf build?")
        let fresh1 = book.observe(key: "A", state: again.state, needsSince: again.needsSince, question: again.question, now: 300)
        #expect(fresh1)
        queue = AgentQueue([again, b], book: book)
        #expect(!book.isAcknowledged("A") && queue.needsYou.map(\.name) == ["B", "A"])
        #expect(queue.needsYou[1].needsSince == 300 && queue.needsYou[1].urgent)
    }

    @Test func snoozeHidesUntilNewActivityAndStreamedTextDoesNotWakeItButATurnEndDoes() {
        var book = TriageBook()
        let asked = item("A", .attention, since: 10, question: "Allow?")
        book.observe([asked], now: 10)
        book.snooze("A")
        var queue = AgentQueue([asked], book: book)
        #expect(queue.needsYou.isEmpty && queue.groups.first?.items.first?.snoozed == true)
        #expect(book.shownState("A", .attention) == .idle)
        // Streamed text changes none of state, question or wait: still snoozed.
        let fresh2 = book.observe(key: "A", state: .attention, needsSince: 10, question: "Allow?", now: 20)
        #expect(!fresh2)
        #expect(book.isSnoozed("A"))
        // A done that is snoozed, then a new finish (the turn ended again): awake.
        var done = TriageBook()
        done.observe(key: "D", state: .done, needsSince: 30, question: nil, now: 30)
        done.snooze("D")
        let fresh3 = done.observe(key: "D", state: .done, needsSince: 30, question: nil, now: 40)
        #expect(!fresh3 && done.isSnoozed("D"))
        let fresh4 = done.observe(key: "D", state: .done, needsSince: 50, question: nil, now: 50)
        #expect(fresh4 && !done.isSnoozed("D"))
        #expect(done.since("D") == 50)
        // The turn ends: the question becomes a finish, new activity.
        let fresh5 = book.observe(key: "A", state: .done, needsSince: 60, question: nil, now: 60)
        #expect(fresh5)
        queue = AgentQueue([item("A", .done, since: 60)], book: book)
        #expect(queue.needsYou.map(\.name) == ["A"] && queue.needsYou[0].urgent)
        // A failure after a finish is new activity too.
        book.snooze("A")
        let fresh6 = book.observe(key: "A", state: .failed, needsSince: 60, question: nil, now: 70)
        #expect(fresh6 && !book.isSnoozed("A"))
    }

    @Test func answeringRemovesTheItemAndReadingKeepsTheUrgency() {
        var book = TriageBook()
        book.observe([item("A", .attention, since: 0, question: "Allow?"), item("B", .attention, since: 5)], now: 5)
        book.read("A", now: 6)
        #expect(book.isRead("A") && book.isUrgent("A"))
        #expect(AgentQueue([item("A", .attention, since: 0, question: "Allow?")], book: book).needsYou.first?.urgent == true)
        // Answered: it works again, and leaves the book; its next question starts fresh.
        book.acknowledge("A", now: 7)
        book.observe(key: "A", state: .working, needsSince: nil, question: nil, now: 8)
        #expect(book.entries["A"] == nil && !book.isAcknowledged("A"))
        #expect(AgentQueue([item("A", .working, since: nil)], book: book).needsYou.isEmpty)
        // An agent no longer given (its tab closed) is forgotten.
        book.observe([item("A", .idle, since: nil)], now: 9)
        #expect(book.entries.isEmpty)
        // Acknowledging an agent that needs nothing does nothing.
        book.acknowledge("Z", now: 9)
        #expect(book.entries.isEmpty && book.shownState("Z", .attention) == .attention)
    }

    @Test func theSameWordsAskedAgainBetweenTwoLooksWakeASnoozedAgent() {
        var book = TriageBook()
        book.observe(key: "A", state: .attention, needsSince: 10, question: "Allow?", questionID: "q1", now: 10)
        book.snooze("A")
        // The same question, the same id: still snoozed.
        let same = book.observe(key: "A", state: .attention, needsSince: 10, question: "Allow?", questionID: "q1", now: 11)
        #expect(!same)
        #expect(book.isSnoozed("A"))
        // Answered and asked again in the same words before the next look: another id, new activity.
        let again = book.observe(key: "A", state: .attention, needsSince: 10, question: "Allow?", questionID: "q2", now: 12)
        #expect(again)
        #expect(!book.isSnoozed("A") && book.since("A") == 12)
        // A look that does not know the id changes nothing.
        book.acknowledge("A", now: 13)
        let unknown = book.observe(key: "A", state: .attention, needsSince: 10, question: "Allow?", now: 14)
        #expect(!unknown)
        #expect(book.isAcknowledged("A"))
    }

    @Test func withoutABookTheQueueIsAsBefore() {
        let queue = AgentQueue([item("A", .done, since: 1), item("B", .attention, since: 9)])
        #expect(queue.needsYou.map(\.name) == ["B", "A"] && queue.needsYou.allSatisfy(\.urgent))
    }
}
