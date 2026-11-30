import Foundation
import Testing
@testable import NextTermCore

/// The needs-you check (plan 050 R21): a state must clear within 2 s of what should clear it, and a subagent's question
/// must show one. Only kinds and numbers are kept.
@Suite struct StatusAccuracyTests {
    @Test func aClearWithinTwoSecondsOfAnAnswerCountsAsCleared() {
        var check = StatusAccuracy()
        check.set("T", kind: .liveChat, at: 10)
        check.shouldClear("T", at: 20)
        check.tick(at: 21)
        check.clear("T", at: 21.5)
        check.tick(at: 30)
        #expect(check.cleared == 1 && check.missCount == 0 && check.misses.isEmpty)
    }

    @Test func aClearAfterTwoSecondsIsOneMiss() {
        var check = StatusAccuracy()
        check.set("T", kind: .session, at: 10)
        check.shouldClear("T", at: 20)
        check.clear("T", at: 22.5)
        #expect(check.cleared == 0 && check.notCleared == 1)
        #expect(check.misses == [StatusAccuracy.Miss(kind: .session, missed: .notCleared, age: 12.5)])
    }

    @Test func anAnswerNeverClearedIsOneMissAtTwoSeconds() {
        var check = StatusAccuracy()
        check.set("T", kind: .liveChat, at: 0)
        check.shouldClear("T", at: 5)
        check.tick(at: 6.9)
        #expect(check.missCount == 0)
        check.tick(at: 7.1)
        #expect(check.notCleared == 1 && check.misses.first?.kind == .liveChat)
        // Counted once: more beats, a second answer, then the clear count nothing more.
        check.tick(at: 20)
        check.shouldClear("T", at: 21)
        check.clear("T", at: 30)
        check.tick(at: 40)
        #expect(check.notCleared == 1 && check.cleared == 0 && check.misses.count == 1)
    }

    @Test func aStateWithNothingToClearItIsNoMiss() {
        var check = StatusAccuracy()
        check.set("T", kind: .terminal, at: 0)
        check.tick(at: 100)
        check.clear("T", at: 101)
        // An answer with no state shown says nothing.
        check.shouldClear("U", at: 102)
        check.tick(at: 200)
        #expect(check.missCount == 0 && check.cleared == 0)
    }

    @Test func aSubagentQuestionWithNoStateIsOneMissedState() {
        var check = StatusAccuracy()
        check.subagentAsked("T#q1", owner: "T", kind: .liveChat, at: 10)
        check.tick(at: 11)
        #expect(check.noState == 0)
        check.tick(at: 12.5)
        #expect(check.noState == 1 && check.misses == [StatusAccuracy.Miss(kind: .liveChat, missed: .noState, age: 2.5)])
        // Told again while it is still open, it counts nothing more.
        check.subagentAsked("T#q1", owner: "T", kind: .liveChat, at: 13)
        check.tick(at: 20)
        #expect(check.noState == 1)
    }

    @Test func aSubagentQuestionThatShowsAStateIsNoMiss() {
        var check = StatusAccuracy()
        check.subagentAsked("T#q1", owner: "T", kind: .liveChat, at: 10)
        check.set("T", kind: .liveChat, at: 11)
        check.tick(at: 20)
        // Asked while the state shows already, or answered before its time: no miss either.
        check.subagentAsked("T#q2", owner: "T", kind: .liveChat, at: 21)
        check.subagentAsked("U#q1", owner: "U", kind: .liveChat, at: 21)
        check.subagentDone("U#q1")
        check.tick(at: 30)
        #expect(check.missCount == 0)
    }

    @Test func keepsTheLastTwentyMisses() {
        var check = StatusAccuracy()
        for n in 0..<25 {
            let key = "T\(n)"
            check.set(key, kind: .terminal, at: Double(n))
            check.shouldClear(key, at: Double(n))
            check.clear(key, at: Double(n) + 3 + Double(n) / 100)
        }
        #expect(check.notCleared == 25 && check.misses.count == StatusAccuracy.kept)
        #expect(abs((check.misses.first?.age ?? 0) - 3.05) < 1e-9)
    }

    @Test func aClosedTabIsForgotten() {
        var check = StatusAccuracy()
        check.set("T", kind: .liveChat, at: 0)
        check.shouldClear("T", at: 1)
        check.subagentAsked("T#q", owner: "T", kind: .liveChat, at: 1)
        check.forget("T")
        check.tick(at: 10)
        #expect(check.missCount == 0 && !check.isSet("T"))
    }

    // MARK: what the chat's records say

    func call(_ id: String, _ name: String, _ summary: String) -> LiveChat.Kind {
        .tool(LiveChat.ToolCall(id: id, name: name, summary: summary))
    }

    @Test func theLiveChatsNewestOpenCallIsTheAction() {
        let items: [LiveChat.Item] = [
            LiveChat.Item(id: "1", kind: .user("build it")),
            LiveChat.Item(id: "2", kind: call("a", "Read", "Package.swift")),
            LiveChat.Item(id: "3", kind: .result(callID: "a", output: "", isError: false)),
            LiveChat.Item(id: "4", kind: call("b", "Bash", "swift build -c release")),
        ]
        let open = BlockedAction.live(items)
        #expect(open?.callID == "b" && open?.action == "Bash: swift build -c release")
        // Answered, or a new turn since: nothing is open.
        #expect(BlockedAction.live(items + [LiveChat.Item(id: "5", kind: .result(callID: "b", output: "", isError: false))]) == nil)
        #expect(BlockedAction.live([LiveChat.Item(id: "0", kind: call("z", "Bash", "ls")), LiveChat.Item(id: "1", kind: .user("hi"))]) == nil)
        // A subagent's call is not the main conversation's.
        #expect(BlockedAction.live([LiveChat.Item(id: "9", kind: call("s", "Bash", "ls"), ownerCall: "task")]) == nil)
    }

    @Test func recordsThatEndTheDecision() {
        let items: [LiveChat.Item] = [
            LiveChat.Item(id: "1", kind: call("b", "Bash", "make")),
            LiveChat.Item(id: "2", kind: .result(callID: "other", output: "", isError: false)),
        ]
        #expect(!BlockedAction.liveMovedOn(items, from: 1, callID: "b"))
        #expect(BlockedAction.liveMovedOn(items + [LiveChat.Item(id: "3", kind: .ended(callID: "b", .rejected))], from: 1, callID: "b"))
        #expect(BlockedAction.liveMovedOn(items + [LiveChat.Item(id: "3", kind: .interrupted)], from: 1, callID: "b"))
        #expect(BlockedAction.liveMovedOn(items + [LiveChat.Item(id: "3", kind: .turnEnd(durationMs: nil))], from: 1, callID: nil))
        #expect(!BlockedAction.liveMovedOn(items, from: 5, callID: "b"))
    }

    @Test func subagentQuestionsStillOpen() {
        let items: [LiveChat.Item] = [
            LiveChat.Item(id: "1", kind: call("q1", "AskUserQuestion", "Which file?"), ownerCall: "task"),
            LiveChat.Item(id: "2", kind: call("q2", "AskUserQuestion", "Which name?"), ownerCall: "task"),
            LiveChat.Item(id: "3", kind: .result(callID: "q1", output: "a", isError: false), ownerCall: "task"),
            LiveChat.Item(id: "4", kind: call("m", "AskUserQuestion", "Main's own"), ownerCall: nil),
        ]
        #expect(BlockedAction.subagentQuestions(items) == ["q2"])
        #expect(BlockedAction.answeredCalls(items) == ["q1"])
    }

    @Test func actionWords() {
        #expect(ChatProgress.action(title: "Bash(swift build -c release)", kind: "execute") == "Bash: swift build -c release")
        #expect(ChatProgress.action(title: "Run `ls -la`?", kind: "execute") == "Command: ls -la")
        #expect(ChatProgress.action(title: "TodoWrite", kind: "other") == "TodoWrite")
        #expect(ChatProgress.action(title: "  ", kind: "execute") == nil)
    }
}
