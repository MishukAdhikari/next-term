import Foundation
import Testing
@testable import NextTermCore

/// One approval waits on the Mac at a time. A request whose agent stopped waiting (its call answered pending and never
/// called again, or cancelled with Esc) is given up so its window closes and the slot is free; a request asked meanwhile
/// is refused at once, naming the one waiting. Owner report 2026-12-02: an apply_setup panel whose agent was interrupted
/// stayed ten minutes and held every later approval.
@Suite struct ApprovalSlotTests {
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func aRequestThatTimedOutForItsAgentFreesTheSlotAfterTheGrace() {
        var watch = ApprovalWatch()
        let call = UUID()
        watch.attach(call)
        #expect(!watch.abandoned(now: start.addingTimeInterval(3600)), "a call still waiting holds it, however long")
        // The call's 50 seconds ran out: it was answered pending, and the agent never called again.
        watch.leave(call, .answeredPending, now: start)
        #expect(!watch.abandoned(now: start.addingTimeInterval(ApprovalSlot.unwatchedGrace - 1)))
        #expect(watch.abandoned(now: start.addingTimeInterval(ApprovalSlot.unwatchedGrace)))
        #expect(watch.checkAt == start.addingTimeInterval(ApprovalSlot.unwatchedGrace))
        #expect(ApprovalSlot.unwatchedGrace >= 90, "longer than an agent's slow next turn between polls")
        #expect(ApprovalSlot.unwatchedGrace <= 180, "well under the ten minutes a panel stayed")
    }

    @Test func anAgentThatKeepsPollingKeepsItsRequest() {
        var watch = ApprovalWatch()
        let first = UUID(), second = UUID()
        watch.attach(first)
        watch.leave(first, .answeredPending, now: start)
        watch.attach(second) // called again with the request id a second later
        #expect(watch.isWatched && watch.checkAt == nil)
        #expect(!watch.abandoned(now: start.addingTimeInterval(3600)))
    }

    @Test func aCancelledRequestFreesTheSlotQuickly() {
        var watch = ApprovalWatch()
        let call = UUID()
        watch.attach(call)
        watch.leave(call, .cancelled, now: start) // Esc in the agent: the bridge closed the call's socket
        #expect(!watch.abandoned(now: start.addingTimeInterval(ApprovalSlot.cancelledGrace - 1)))
        #expect(watch.abandoned(now: start.addingTimeInterval(ApprovalSlot.cancelledGrace)))
        #expect(ApprovalSlot.cancelledGrace < ApprovalSlot.unwatchedGrace)
    }

    @Test func anotherCallStillWaitingKeepsIt() {
        var watch = ApprovalWatch()
        let gone = UUID(), staying = UUID()
        watch.attach(gone)
        watch.attach(staying)
        watch.leave(gone, .cancelled, now: start)
        #expect(watch.isWatched && !watch.abandoned(now: start.addingTimeInterval(3600)))
        // A call that never attached, or left already, changes nothing.
        watch.leave(gone, .cancelled, now: start)
        watch.leave(UUID(), .cancelled, now: start)
        #expect(watch.checkAt == nil)
    }

    @Test func theSecondRequestIsToldWhatWaitsOnTheMac() {
        let holder = ApprovalSlot.Holder(title: "An agent asks to set up Next Term", requester: "the tab “claude” in acme-rag",
                                         since: start)
        let text = ApprovalSlot.busyText(holder, now: start.addingTimeInterval(130))
        #expect(text.contains("“An agent asks to set up Next Term”"))
        #expect(text.contains("the tab “claude” in acme-rag"))
        #expect(text.contains("2 minutes ago"))
        #expect(text.contains("Nothing was asked or changed"))
        #expect(text.contains("closes by itself"))
    }

    @Test func agesReadPlainly() {
        #expect(ApprovalSlot.ago(start, now: start.addingTimeInterval(2)) == "just now")
        #expect(ApprovalSlot.ago(start, now: start.addingTimeInterval(40)) == "40 seconds ago")
        #expect(ApprovalSlot.ago(start, now: start.addingTimeInterval(70)) == "a minute ago")
        #expect(ApprovalSlot.ago(start, now: start.addingTimeInterval(600)) == "10 minutes ago")
        #expect(ApprovalSlot.ago(start, now: start.addingTimeInterval(-5)) == "just now")
    }
}

/// The bridge's side of an agent's cancel: the cancelled call's socket to the app is shut down, so the app sees its
/// caller hang up and a request waiting on the Mac for it stops waiting.
@Suite struct MCPCallCancelsTests {
    func call(id: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": "apply_setup"]] }

    func cancelled(_ id: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": id, "reason": "user interrupted"]]
    }

    @Test func aCancelShutsTheCallsSocketSoTheAppSeesItGo() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        let cancels = MCPCallCancels()
        let handle = cancels.begin(call(id: 12))
        #expect(handle.use(pair[0]))
        #expect(!cancels.cancel(cancelled(13)), "another call's cancel leaves it")
        #expect(!handle.isCancelled)
        #expect(cancels.cancel(cancelled(12)))
        #expect(handle.isCancelled)
        var byte: UInt8 = 0
        #expect(recv(pair[1], &byte, 1, MSG_DONTWAIT) == 0, "the app's end reads the end of the stream")
    }

    @Test func aCallCancelledBeforeItsSocketOpensNeverOpensOne() {
        let cancels = MCPCallCancels()
        let handle = cancels.begin(call(id: "abc"))
        #expect(cancels.cancel(cancelled("abc")))
        #expect(!handle.use(3))
    }

    @Test func anEndedCallIsNoLongerCancelled() {
        let cancels = MCPCallCancels()
        let handle = cancels.begin(call(id: 5))
        cancels.end(handle)
        #expect(!cancels.cancel(cancelled(5)))
        #expect(!handle.isCancelled)
        #expect(!cancels.cancel(call(id: 5)), "only notifications/cancelled cancels")
    }
}

extension ApprovalSlotTests {
    @Test func theGracesCanBeShortened() {
        var watch = ApprovalWatch(unwatchedGrace: 2, cancelledGrace: 1)
        let call = UUID()
        watch.attach(call)
        watch.leave(call, .answeredPending, now: start)
        #expect(watch.abandoned(now: start.addingTimeInterval(2)))
        var cancelled = ApprovalWatch(unwatchedGrace: 2, cancelledGrace: 1)
        cancelled.attach(call)
        cancelled.leave(call, .cancelled, now: start)
        #expect(cancelled.abandoned(now: start.addingTimeInterval(1)))
    }
}

extension ApprovalSlotTests {
    /// A window the user is working in (unticking rows) is not closed under them: the grace starts again.
    @Test func aWindowInUseIsPostponed() {
        var watch = ApprovalWatch(unwatchedGrace: 120, cancelledGrace: 5)
        let call = UUID()
        watch.attach(call)
        watch.leave(call, .answeredPending, now: start)
        let later = start.addingTimeInterval(120)
        #expect(watch.abandoned(now: later))
        watch.postpone(now: later)
        #expect(!watch.abandoned(now: later.addingTimeInterval(119)))
        #expect(watch.abandoned(now: later.addingTimeInterval(120)))
        // While a call waits there is nothing to postpone.
        var waiting = ApprovalWatch()
        waiting.attach(call)
        waiting.postpone(now: start)
        #expect(waiting.checkAt == nil)
    }

    /// A skill request waits for the user (no time limit), so a refusal naming it does not promise it closes by itself.
    @Test func aHolderThatDoesNotCloseByItselfIsNotSaidTo() {
        let skill = ApprovalSlot.Holder(title: "An agent asks to install a skill", requester: "the agent in the tab “claude”",
                                        since: start, closesByItself: false)
        let text = ApprovalSlot.busyText(skill, now: start.addingTimeInterval(10))
        #expect(text.contains("“An agent asks to install a skill”"))
        #expect(!text.contains("closes by itself"))
        #expect(text.hasSuffix("then ask again."))
    }
}
