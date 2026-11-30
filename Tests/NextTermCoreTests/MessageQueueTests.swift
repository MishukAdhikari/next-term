import Foundation
import Testing
@testable import NextTermCore

/// The composer's queue (plan 050, multi-message queue): held while the agent is busy, sent one at a time on evidence,
/// in order; paused on Stop and on a failure; never past an open card.
@Suite struct MessageQueueTests {
    let start = Date(timeIntervalSince1970: 2_000_000)

    func at(_ seconds: TimeInterval, working: Bool = false, asks: Bool = false, turn: TurnStatus? = nil, accepted: Bool? = nil,
            canType: Bool = true, midTurn: Bool = false) -> MessageQueue.Evidence {
        MessageQueue.Evidence(working: working, asks: asks, turn: turn, accepted: accepted, canType: canType, midTurn: midTurn,
                              now: start.addingTimeInterval(seconds))
    }

    func queued(_ words: [String], paused: Bool = false) -> MessageQueue {
        var queue = MessageQueue()
        for word in words { queue.enqueue(.init(text: word)) }
        if paused { queue.pause() }
        return queue
    }

    /// Runs the queue through `ticks`, typing each message it lets go; returns the words that went, in order.
    func run(_ queue: inout MessageQueue, _ ticks: [MessageQueue.Evidence]) -> [String] {
        var went: [String] = []
        for tick in ticks {
            if let message = queue.next(tick) {
                went.append(message.text)
                queue.typed(message.id, evidence: tick)
            }
        }
        return went
    }

    @Test func aMessageSentWhileTheAgentWorksIsHeld() {
        let queue = MessageQueue()
        #expect(queue.holds(at(0, working: true)))
        #expect(queue.holds(at(0, asks: true)))
        #expect(queue.holds(at(0, turn: .working(nil, silentMinutes: nil))))
        #expect(queue.holds(at(0, turn: .needsYou(action: "Bash", question: nil))))
        #expect(queue.holds(at(0, turn: .sent)))
        #expect(!queue.holds(at(0)))
        #expect(!queue.holds(at(0, turn: .done(.init()))))
        #expect(!queue.holds(at(0, turn: .stopped)))
        #expect(!queue.holds(at(0, turn: .failed(reason: "x"))))
        // Others waiting keep the order: the next one waits behind them even when the agent is idle.
        #expect(queued(["a"]).holds(at(0)))
    }

    @Test func theQueueGoesInOrderOneTurnAtATime() {
        var queue = queued(["one", "two", "three"])
        // Working: nothing goes.
        #expect(queue.next(at(0, working: true, turn: .working(nil, silentMinutes: nil))) == nil)
        // The turn ends: the first goes, and only it.
        let first = queue.next(at(1, turn: .done(.init())))
        #expect(first?.text == "one")
        #expect(queue.next(at(1, turn: .done(.init()))) == nil) // being typed
        queue.typed(first!.id, evidence: at(1))
        #expect(queue.count == 2 && queue.flight?.message.text == "one")
        // Not accepted yet: the old turn's Done lets nothing go.
        #expect(queue.next(at(1.5, turn: .done(.init()), accepted: false)) == nil)
        #expect(queue.next(at(1.6, turn: .sent, accepted: false)) == nil)
        // Accepted, then it works: still nothing.
        #expect(queue.next(at(2, working: true, turn: .working(nil, silentMinutes: nil), accepted: true)) == nil)
        #expect(queue.flight?.acceptedAt != nil)
        // Its turn ended: the second goes.
        let second = queue.next(at(10, turn: .done(.init()), accepted: true))
        #expect(second?.text == "two")
        queue.typed(second!.id, evidence: at(10))
        let rest = run(&queue, [at(11, working: true, accepted: true), at(20, turn: .done(.init()), accepted: true)])
        #expect(rest == ["three"])
        #expect(queue.isEmpty)
    }

    @Test func eachWaitsForItsOwnAcceptance() {
        var queue = queued(["one", "two"])
        let first = queue.next(at(0))!
        queue.typed(first.id, evidence: at(0))
        // The transcript says it is not there yet: idle ticks before the settle let nothing go, and neither do they after.
        #expect(queue.next(at(1, accepted: false)) == nil)
        #expect(queue.next(at(5, accepted: false)) == nil)
        #expect(queue.flight?.acceptedAt == nil)
        // Its record came, and the turn it started ended without the screen saying it worked: over after the settle.
        #expect(queue.next(at(6, accepted: true)) == nil)
        #expect(queue.next(at(6 + MessageQueue.settle, accepted: true))?.text == "two")
    }

    @Test func withNoTranscriptTheAgentWorkingIsTheReceipt() {
        var queue = queued(["one", "two"])
        let first = queue.next(at(0))!
        queue.typed(first.id, evidence: at(0))
        #expect(queue.next(at(0.5, working: true)) == nil)
        #expect(queue.flight?.sawWorking == true && queue.flight?.acceptedAt != nil)
        #expect(queue.next(at(5, working: true)) == nil)
        #expect(queue.next(at(6))?.text == "two")
    }

    @Test func aRecordThatNeverComesKeepsTheMessageAndPauses() {
        var queue = queued(["one", "two"])
        let first = queue.next(at(0))!
        queue.typed(first.id, evidence: at(0))
        #expect(queue.next(at(DeliveryLog.noResultAfter, accepted: false)) == nil)
        #expect(queue.paused && queue.flight == nil)
        #expect(queue.messages.map(\.text) == ["one", "two"])
        #expect(queue.messages[0].failure == MessageQueue.noResult)
        #expect(queue.rowWords(queue.messages[0].id) == "Not sent")
        // Resume tries it again.
        queue.resume()
        #expect(queue.next(at(40))?.text == "one")
    }

    @Test func stopPausesAndResumeGoesOn() {
        var queue = queued(["one", "two"])
        queue.pause()
        #expect(queue.paused && queue.count == 2)
        #expect(queue.next(at(0, turn: .stopped)) == nil)
        #expect(queue.countWords == "2 queued, paused")
        queue.resume()
        #expect(!queue.paused)
        #expect(queue.next(at(1, turn: .stopped))?.text == "one")
        // Pausing an empty queue is nothing.
        var empty = MessageQueue()
        empty.pause()
        #expect(!empty.paused)
    }

    @Test func anOpenCardBlocksSendingAndAnsweringItTakesNone() {
        var queue = queued(["one"])
        #expect(queue.next(at(0, asks: true)) == nil)
        #expect(queue.next(at(0, turn: .needsYou(action: "Bash", question: "Run?"))) == nil)
        // Even Send now, for an agent that takes prompts while it works, waits for the card.
        queue.sendNow(queue.messages[0].id)
        #expect(queue.next(at(1, asks: true, midTurn: true)) == nil)
        // Answered: the agent works on, and the message waits for the turn's end.
        #expect(queue.next(at(2, working: true)) == nil)
        #expect(queue.count == 1)
    }

    @Test func aTabThatTakesNoTypingSendsNothing() {
        var queue = queued(["one"])
        #expect(queue.next(at(0, canType: false)) == nil)
        #expect(queue.sending == nil)
        #expect(queue.next(at(1))?.text == "one")
    }

    @Test func editKeepsThePlaceAndDeleteRemoves() {
        var queue = queued(["one", "two", "three"])
        let two = queue.messages[1].id
        queue.replace(two, text: "TWO", images: [.init(id: UUID(), name: "shot.png")])
        #expect(queue.messages.map(\.text) == ["one", "TWO", "three"])
        #expect(queue.messages[1].images.count == 1)
        #expect(queue.remove(queue.messages[0].id)?.text == "one")
        #expect(queue.messages.map(\.text) == ["TWO", "three"])
        #expect(queue.place(of: two)! == (1, 2))
        #expect(queue.last?.text == "three")
        // The message being typed can't be deleted from under the send.
        let going = queue.next(at(0))!
        #expect(queue.remove(going.id) == nil)
    }

    @Test func sendNowGoesFirstAndInTheTurnForAnAgentThatTakesIt() {
        var queue = queued(["one", "two", "three"], paused: true)
        let three = queue.messages[2].id
        queue.sendNow(three)
        #expect(!queue.paused && queue.messages.map(\.text) == ["three", "one", "two"])
        #expect(queue.rowWords(three) == "Sends next")
        // An agent that does not take a prompt while it works: it waits for the turn's end.
        #expect(queue.next(at(0, working: true)) == nil)
        // One that does: it goes now.
        let now = queue.next(at(1, working: true, midTurn: true))
        #expect(now?.id == three)
        queue.typed(three, evidence: at(1, working: true, midTurn: true))
        // The old turn's working is not its receipt; it waits for the turn it starts to end.
        #expect(queue.flight?.sawWorking == false)
        #expect(queue.next(at(2, working: true, accepted: true)) == nil)
        #expect(queue.next(at(3, accepted: true)) == nil) // idle a moment between turns, inside the settle
        #expect(queue.next(at(4, working: true, accepted: true)) == nil)
        #expect(queue.flight?.sawWorking == true)
        #expect(queue.next(at(9, accepted: true))?.text == "one")
    }

    @Test func aFailedSendKeepsTheMessageAndSaysWhy() {
        var queue = queued(["one", "two"])
        let first = queue.next(at(0))!
        queue.failed(first.id, reason: "The tab takes no input now.")
        #expect(queue.messages.map(\.text) == ["one", "two"])
        #expect(queue.messages[0].failure == "The tab takes no input now.")
        #expect(queue.paused && queue.sending == nil)
        #expect(queue.next(at(1)) == nil)
        #expect(queue.spoken(first.id) == "Queued message 1 of 2: one. Not sent: The tab takes no input now.")
        // Edit clears it; Resume lets it go.
        queue.replace(first.id, text: "one again", images: [])
        queue.resume()
        #expect(queue.next(at(2))?.text == "one again")
    }

    @Test func imagesThatWentBeforeAFailureGoFromTheMessage() {
        var queue = MessageQueue()
        let images: [MessageQueue.Image] = [.init(id: UUID(), name: "a.png"), .init(id: UUID(), name: "b.png")]
        queue.enqueue(.init(text: "look", images: images))
        let message = queue.next(at(0))!
        queue.partlySent(message.id, images: 1)
        queue.failed(message.id, reason: "stopped")
        #expect(queue.messages[0].images.map(\.name) == ["b.png"])
    }

    @Test func textTypedBeforeAStopIsNotTypedAgain() {
        var queue = MessageQueue()
        queue.enqueue(.init(text: "look at this", preamble: "Review", comments: 1, images: [.init(id: UUID(), name: "a.png")]))
        let message = queue.next(at(0))!
        #expect(message.rest == "Review\n\nlook at this")
        // The image and the text went; Return did not.
        queue.partlySent(message.id, images: 1, text: message.rest)
        queue.failed(message.id, reason: "stopped")
        #expect(queue.messages[0].images.isEmpty && queue.messages[0].rest.isEmpty)
        // A text typed only in part over two tries joins up.
        var twice = MessageQueue()
        twice.enqueue(.init(text: "abcdef"))
        let id = twice.messages[0].id
        twice.partlySent(id, images: 0, text: "abc")
        #expect(twice.messages[0].rest == "def")
        twice.partlySent(id, images: 0, text: "def")
        #expect(twice.messages[0].rest.isEmpty)
        // Edit that changes the start: it goes whole, as now written.
        twice.replace(id, text: "xyz", images: [])
        #expect(twice.messages[0].rest == "xyz")
    }

    @Test func resumeReadsEveryNoteAndAFailedFirstShowsThePause() {
        let saved: [MessageQueue.Saved] = [.init(text: "one", images: 1), .init(text: "two", images: 2), .init(text: "three")]
        var queue = MessageQueue.restored(saved)
        #expect(queue.paused && queue.messages[1].failure != nil)
        // Resume: every restart note is read, and they go in order, none stalling behind a note.
        queue.resume()
        #expect(queue.messages.allSatisfy { $0.failure == nil })
        let went = run(&queue, [at(0), at(3), at(6), at(9), at(12)])
        #expect(went == ["one", "two", "three"])
        // A first message that says why it did not go (Send now moved another before it) pauses the queue, so Resume
        // shows, rather than waiting unseen.
        var stalled = MessageQueue.restored([.init(text: "a", images: 1), .init(text: "b")])
        stalled.sendNow(stalled.messages[1].id)
        #expect(!stalled.paused)
        let b = stalled.next(at(0))!
        stalled.typed(b.id, evidence: at(0))
        #expect(stalled.next(at(6)) == nil && stalled.paused)
    }

    @Test func sendNowGoesInTheTurnOfTheOneBeforeOnceThatWasAccepted() {
        var queue = queued(["one", "two", "three"])
        let one = queue.next(at(0))!
        queue.typed(one.id, evidence: at(0))
        let three = queue.messages[1].id
        queue.sendNow(three)
        // Not accepted yet: it waits.
        #expect(queue.next(at(0.5, working: true, accepted: false, midTurn: true)) == nil)
        // Accepted, its turn running: an agent that takes a prompt while it works takes the one sent now.
        #expect(queue.next(at(1, working: true, accepted: true, midTurn: true))?.id == three)
        // Another agent waits for the turn's end.
        var other = queued(["one", "two"])
        let first = other.next(at(0))!
        other.typed(first.id, evidence: at(0))
        other.sendNow(other.messages[0].id)
        #expect(other.next(at(1, working: true, accepted: true)) == nil)
    }

    @Test func theAgentEndingFinishesTheFlightAndPausesWhatWaits() {
        var queue = MessageQueue()
        queue.wentDirectly(.init(text: "bye"), evidence: at(0))
        queue.agentEnded()
        #expect(queue.flight == nil && !queue.paused && !queue.holds(at(0.1)))
        var waiting = queued(["one", "two"])
        let one = waiting.next(at(0))!
        waiting.typed(one.id, evidence: at(0))
        waiting.agentEnded()
        #expect(waiting.flight == nil && waiting.paused && waiting.next(at(1)) == nil)
    }

    @Test func aDirectSendIsInFlightSoTheNextWaits() {
        var queue = MessageQueue()
        #expect(!queue.holds(at(0)))
        queue.wentDirectly(.init(text: "now"), evidence: at(0))
        #expect(queue.holds(at(0.1)))
        queue.enqueue(.init(text: "after"))
        #expect(queue.next(at(0.5, accepted: false)) == nil)
        #expect(queue.next(at(1, working: true, accepted: true)) == nil)
        #expect(queue.next(at(3, turn: .done(.init()), accepted: true))?.text == "after")
    }

    @Test func aCommandNeedsNoRecord() {
        var queue = queued(["/compact", "next"])
        let command = queue.next(at(0))!
        #expect(!command.expectsRecord)
        queue.typed(command.id, evidence: at(0))
        // The transcript never shows a command: the settle is its receipt even with a transcript bound.
        #expect(queue.next(at(1, accepted: false)) == nil)
        #expect(queue.next(at(MessageQueue.settle, accepted: false)) == nil) // accepted now
        #expect(queue.next(at(2 * MessageQueue.settle + 0.1, accepted: false))?.text == "next")
    }

    @Test func wordsSayPlaceAndCount() {
        var queue = queued(["fix the tests\nand more", "two", "three"])
        let first = queue.messages[0].id
        #expect(queue.rowWords(first) == "Queued \u{00B7} 1 of 3")
        #expect(queue.spoken(queue.messages[1].id) == "Queued message 2 of 3: two")
        #expect(queue.messages[0].summary == "fix the tests")
        #expect(queue.withCount("Working") == "Working \u{00B7} 3 queued")
        #expect(MessageQueue().withCount("Working") == "Working")
        // The one being typed in is said as Sent by the row, so only the others count as waiting.
        var going = queued(["one", "two"])
        #expect(going.waitingWords == "2 queued")
        _ = going.next(at(0))
        #expect(going.sending != nil && going.waitingWords == "1 queued" && going.countWords == "2 queued")
        var last = queued(["only"])
        _ = last.next(at(0))
        #expect(last.waitingWords == nil)
        _ = queue.next(at(0))
        #expect(queue.rowWords(first) == "Sending\u{2026}")
        let long = MessageQueue.Message(text: String(repeating: "x", count: 200))
        #expect(long.summary.count == MessageQueue.summaryLength && long.summary.hasSuffix("\u{2026}"))
        #expect(MessageQueue.Message(text: "", comments: 2, images: [.init(id: UUID(), name: "a")]).summary == "1 image \u{00B7} 2 comments")
    }

    @Test func theMessageTypedPutsCommentsFirst() {
        let message = MessageQueue.Message(text: "please fix", preamble: "Review:\n- a.swift:3 typo", comments: 1)
        #expect(message.message == "Review:\n- a.swift:3 typo\n\nplease fix")
        #expect(MessageQueue.Message(text: "  ", preamble: "Review", comments: 1).message == "Review")
    }

    @Test func theQueueIsFullAtTheMost() {
        var queue = MessageQueue()
        for index in 0..<MessageQueue.most { #expect(queue.enqueue(.init(text: "\(index)")) != nil) }
        #expect(queue.enqueue(.init(text: "one more")) == nil)
        #expect(queue.count == MessageQueue.most)
    }

    @Test func eachTabHasItsOwnQueue() {
        var book = MessageQueueBook()
        let a = UUID(), b = UUID()
        book[a].enqueue(.init(text: "for a"))
        book[b].enqueue(.init(text: "for b"))
        book[b].pause()
        #expect(book[a].messages.map(\.text) == ["for a"] && !book[a].paused)
        #expect(book[b].messages.map(\.text) == ["for b"] && book[b].paused)
        book.forget(a)
        #expect(book[a].isEmpty && book[b].count == 1)
    }

    @Test func keptWithTheTabWithoutSecretsOrImagesAndBackPaused() {
        var queue = MessageQueue()
        queue.enqueue(.init(text: "fix it", preamble: "Review", comments: 2, images: [.init(id: UUID(), name: "a.png")]))
        queue.enqueue(.init(text: "export AWS_SECRET_ACCESS_KEY=AKIAABCDEFGHIJKLMNOP1234567890abcdefghij"))
        queue.enqueue(.init(text: "then the docs"))
        let saved = queue.saved
        #expect(saved.map(\.text) == ["fix it", "then the docs"])
        #expect(saved[0] == .init(text: "fix it", preamble: "Review", comments: 2, images: 1))
        let data = try! JSONEncoder().encode(saved)
        let back = MessageQueue.restored(try! JSONDecoder().decode([MessageQueue.Saved].self, from: data))
        #expect(back.paused)
        #expect(back.messages.map(\.text) == ["fix it", "then the docs"])
        #expect(back.messages[0].images.isEmpty && back.messages[0].failure == "Its image was not kept across the restart.")
        #expect(back.messages[0].message == "Review\n\nfix it")
        #expect(!MessageQueue.restored([]).paused)
    }

    @Test func theSessionFileKeepsAPanesQueue() throws {
        var pane = SessionSnapshot.Pane(id: UUID(), folder: "/tmp")
        pane.queued = [.init(text: "after this", comments: 1, images: 2)]
        let back = try JSONDecoder().decode(SessionSnapshot.Pane.self, from: JSONEncoder().encode(pane))
        #expect(back.queued == pane.queued)
        // None waiting writes nothing, and a file without it reads as none.
        pane.queued = []
        let empty = try JSONDecoder().decode(SessionSnapshot.Pane.self, from: JSONEncoder().encode(pane))
        #expect(empty.queued == nil)
    }
}
