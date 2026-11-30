import Foundation
import Testing
@testable import NextTermCore

/// The turn's one state (plan 050, Turn status), from evidence only, and its words.
@Suite struct TurnStatusTests {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let build = ChatProgress(name: "Bash", subject: "swift build", seconds: 12, tail: [])

    func evidence(_ change: (inout TurnStatus.Evidence) -> Void) -> TurnStatus? {
        var e = TurnStatus.Evidence(now: start)
        change(&e)
        return TurnStatus.of(e)
    }

    @Test func aLatePromptRecordIsSentThenAccepted() {
        #expect(evidence { _ in } == nil)
        #expect(evidence { $0.sent = true } == .sent)
        #expect(evidence { $0.sent = true; $0.promptRecorded = true } == .accepted)
        #expect(TurnStatus.sent.words(agent: "claude") == "Sent" && TurnStatus.accepted.words(agent: "claude") == "Accepted")
    }

    @Test func workingNamesTheStepAndSaysSilenceAfterAMinute() {
        let working = evidence { $0.sent = true; $0.working = true; $0.running = build; $0.lastRecord = start.addingTimeInterval(-59) }
        #expect(working == .working(build, silentMinutes: nil))
        #expect(working?.words(agent: "claude") == build.words)
        let quiet = evidence { $0.working = true; $0.lastRecord = start.addingTimeInterval(-61) }
        #expect(quiet == .working(nil, silentMinutes: 1))
        #expect(quiet?.words(agent: "claude") == "Still working \u{00B7} no output for 1\(ChatUsageLine.unitSpace)min")
        #expect(evidence { $0.working = true }?.words(agent: "claude") == "claude is working\u{2026}")
        let quietCall = evidence { $0.working = true; $0.running = build; $0.lastRecord = start.addingTimeInterval(-130) }
        #expect(quietCall?.words(agent: "claude") == build.words + " \u{00B7} no output for 2\(ChatUsageLine.unitSpace)min")
        #expect(quietCall?.words(agent: "claude").contains("stuck") == false)
    }

    @Test func aDecisionIsTheOnlyLoudStateAndComesFirst() {
        let asked = evidence { $0.working = true; $0.running = build; $0.asks = true; $0.action = "Bash: swift build" }
        #expect(asked == .needsYou(action: "Bash: swift build", question: nil) && asked?.isLoud == true)
        #expect(asked?.words(agent: "claude") == "Approve Bash: swift build")
        #expect(evidence { $0.asks = true; $0.question = "Which file?" }?.words(agent: "x") == "Which file?")
        #expect(evidence { $0.working = true }?.isLoud == false)
    }

    @Test func aRejectedPermissionThenARetry() {
        var e = TurnStatus.Evidence(promptRecorded: true, working: false, asks: true, action: "Bash: rm -rf build", now: start)
        #expect(TurnStatus.of(e) == .needsYou(action: "Bash: rm -rf build", question: nil))
        // Rejected: the agent works on.
        e.asks = false
        e.action = nil
        e.working = true
        #expect(TurnStatus.of(e) == .working(nil, silentMinutes: nil))
        // It asks again.
        e.asks = true
        e.action = "Bash: rm -rf build"
        #expect(TurnStatus.of(e)?.isLoud == true)
    }

    @Test func aCardAnsweredFromTheTerminalGoesBackToWorking() {
        #expect(evidence { $0.promptRecorded = true; $0.working = true; $0.running = build } == .working(build, silentMinutes: nil))
    }

    @Test func anInterruptMidCallIsStopped() {
        let prompt = ChatBlock(id: "p", content: .prompt(text: "build"))
        let tool = ChatBlock(id: "t", content: .tool(ChatTool(callID: "c", title: "Bash(make)", kind: "execute", status: .stopped,
                                                              output: "", expanded: false)))
        let stopped = ChatBlock(id: "s", content: .quiet(ChatQuiet(.stopped, "Interrupted")))
        let end = TurnStatus.ended(in: [prompt, tool, stopped])
        #expect(end == .stopped)
        #expect(evidence { $0.promptRecorded = true; $0.ended = end } == .stopped)
        #expect(TurnStatus.stopped.words(agent: "claude") == "Stopped")
        // A session's turn the user cancelled is stopped too.
        let cancelled = ChatBlock(id: "e", content: .turnEnded(words: "Stopped", usage: nil, reason: .cancelled))
        #expect(TurnStatus.ended(in: [prompt, cancelled]) == .stopped)
    }

    @Test func aSubagentStillRunningAtTheTurnsEnd() {
        let prompt = ChatBlock(id: "p", content: .prompt(text: "review"))
        func tool(_ id: String, _ status: ACPSession.ToolCall.Status) -> ChatBlock {
            ChatBlock(id: id, content: .tool(ChatTool(callID: id, title: "Task(review)", kind: "think", status: status, output: "", expanded: false)))
        }
        let change = ChatBlock(id: "c", content: .change(ChatChange(toolID: "e", path: "a.swift", added: 1, removed: 0, created: false)))
        let end = ChatBlock(id: "end", content: .turnEnded(words: "Done", usage: nil, reason: .endTurn))
        let ended = TurnStatus.ended(in: [prompt, tool("a", .inProgress), tool("b", .inProgress), tool("f", .failed), change, end])
        #expect(ended == .done(TurnStatus.Summary(files: 1, failures: 1, background: 2)))
        let done = evidence { $0.promptRecorded = true; $0.ended = ended }
        #expect(done?.words(agent: "claude") == "Done \u{00B7} 1 file changed \u{00B7} 1 failed \u{00B7} 2 background tasks running")
        #expect(TurnStatus.done(TurnStatus.Summary(background: 2)).words(agent: "x") == "Done \u{00B7} 2 background tasks running")
        // Only the newest turn counts: an earlier end is not this turn's.
        #expect(TurnStatus.ended(in: [end, prompt, tool("a", .inProgress)]) == nil)
    }

    @Test func failedSaysFailedInWords() {
        let prompt = ChatBlock(id: "p", content: .prompt(text: "go"))
        let error = ChatBlock(id: "e", content: .note(text: "The agent answered with an error: overloaded", tone: .error))
        let ended = TurnStatus.ended(in: [prompt, error])
        #expect(ended == .failed("The agent answered with an error: overloaded"))
        #expect(evidence { $0.promptRecorded = true; $0.ended = ended }?.words(agent: "x")
                == "Failed \u{00B7} The agent answered with an error: overloaded")
        // Working again after it: work wins.
        #expect(evidence { $0.ended = ended; $0.working = true } == .working(nil, silentMinutes: nil))
    }
}
