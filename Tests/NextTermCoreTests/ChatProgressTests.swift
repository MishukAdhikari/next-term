import Foundation
import Testing
@testable import NextTermCore

/// The chat's working row while a call runs (plan 050 R25): what it names, its time, and its last lines of output.
@Suite struct ChatProgressTests {
    private func tool(_ title: String, kind: String = "execute", output: String = "") -> ChatTool {
        ChatTool(callID: "c", title: title, kind: kind, status: .inProgress, output: output, expanded: false)
    }

    @Test func aRunningCallIsNamedWithWhatItRunsAndItsTime() {
        let bash = ChatProgress.of(tool("Bash(swift build -c release)"), seconds: 134)
        #expect(bash.name == "Bash" && bash.subject == "swift build -c release")
        #expect(bash.words == "Bash \u{00B7} swift build -c release \u{00B7} 2\u{00A0}min 14\u{00A0}s")
        // An ACP agent's or Codex's title names no tool: the kind does.
        #expect(ChatProgress.of(tool("Run `make all`"), seconds: nil).words == "Command \u{00B7} make all")
        #expect(ChatProgress.of(tool("git status && make", kind: "execute"), seconds: 8).words == "Command \u{00B7} git status && make \u{00B7} 8\u{00A0}s")
        #expect(ChatProgress.of(tool("", kind: "read"), seconds: nil).words == "Read")
        #expect(ChatProgress.of(tool("Task(Find the config)", kind: "think"), seconds: 3).name == "Task")
    }

    @Test func durationsReadAsTheRowSaysThem() {
        #expect(ChatProgress.duration(0) == "0\u{00A0}s")
        #expect(ChatProgress.duration(59) == "59\u{00A0}s")
        #expect(ChatProgress.duration(60) == "1\u{00A0}min 0\u{00A0}s")
        #expect(ChatProgress.duration(3_779) == "1\u{00A0}h 2\u{00A0}min")
        #expect(ChatProgress.duration(-4) == "0\u{00A0}s")
    }

    @Test func theTailIsTheLastLinesAsTheTerminalDrewThem() {
        #expect(ChatProgress.tail(of: "") == [])
        #expect(ChatProgress.tail(of: "a\nb\n\n\nc\nd\n") == ["b", "c", "d"])
        // A progress bar's carriage returns: only what it last drew.
        #expect(ChatProgress.tail(of: "Fetching 10%\rFetching 55%\rFetching 100%\n") == ["Fetching 100%"])
        #expect(ChatProgress.tail(of: "one\ttab\u{1B}x") == ["one tab x"])
        let long = String(repeating: "x", count: 5_000)
        #expect(ChatProgress.tail(of: long).first?.count == ChatProgress.tailCharacters)
        // However long the output, only its end is read.
        let huge = (0..<100_000).map { "line \($0)" }.joined(separator: "\n")
        #expect(ChatProgress.tail(of: huge) == ["line 99997", "line 99998", "line 99999"])
    }

    @Test func theTimeIsTheLongestKnownAndNeverBelowZero() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(ChatProgress.seconds(started: nil, reported: nil, firstSeen: nil, now: now) == nil)
        #expect(ChatProgress.seconds(started: now.addingTimeInterval(-90.6), reported: nil, firstSeen: now, now: now) == 90)
        // The agent's own report wins over when the chat first saw the call, opened late.
        #expect(ChatProgress.seconds(started: nil, reported: 40.2, firstSeen: now.addingTimeInterval(-3), now: now) == 40)
        // A report a moment old never sets the time back.
        #expect(ChatProgress.seconds(started: nil, reported: 4, firstSeen: now.addingTimeInterval(-5), now: now) == 5)
        #expect(ChatProgress.seconds(started: now.addingTimeInterval(30), reported: nil, firstSeen: nil, now: now) == 0)
    }

    @Test func aStreamedDeltaPastTheMemoryGuardKeepsItsEnd() {
        var session = ACPSession()
        session.prompted("go")
        session.apply(update: .object(["update": .object([
            "sessionUpdate": .string("tool_call"), "toolCallId": .string("t"), "title": .string("Run make"),
            "kind": .string("execute"), "status": .string("in_progress"),
        ])]))
        let line = String(repeating: "y", count: 1_023) + "\n"
        for _ in 0..<700 { session.apply(update: ACPSession.outputDelta(callID: "t", text: line)) }
        session.apply(update: ACPSession.outputDelta(callID: "t", text: "last line\n"))
        let output = session.tools["t"]?.output ?? ""
        #expect(output.utf8.count <= AgentRecordDecoder.outputKeptBytes + 64 * 1024)
        #expect(output.contains("not kept"))
        #expect(ChatProgress.tail(of: output).last == "last line")
    }

    @Test func aLiveCallsStartIsItsRecordsTimeAndLeavesEqualityAlone() {
        let line = #"{"type":"assistant","timestamp":"2026-01-02T03:04:05.000Z","message":{"id":"m","role":"assistant","content":[{"type":"tool_use","id":"tu","name":"Bash","input":{"command":"make"}}]}}"#
        let items = LiveChat.items(line: Data(line.utf8), at: 0, agent: .claude)
        guard case .tool(let call)? = items.first?.kind else { Issue.record("no call"); return }
        #expect(call.started == AgentSessions.parseDate("2026-01-02T03:04:05.000Z"))
        #expect(call == LiveChat.ToolCall(id: "tu", name: "Bash", summary: "make"))
        let blocks = LiveChat.blocks(items, expanded: [])
        let tools = ChatTool.tools(in: blocks)
        #expect(tools.first?.started == call.started)
    }
}
