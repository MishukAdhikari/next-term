import Foundation
import Testing
@testable import NextTermCore

/// Each tool row ends in the state the transcript records (plan 050 R6, R7, U8): the user's No is one quiet Rejected
/// row, never a red one; a stop ends the open rows as Stopped and the turn in one Stopped line, not "Done in …"; a late
/// answer updates the output and keeps Stopped. Live chat and agent sessions alike.
@Suite struct ChatOutcomeTests {
    static func prompt(_ text: String) -> String {
        #"{"type":"user","message":{"role":"user","content":"\#(text)"},"uuid":"u-\#(text.count)"}"#
    }

    static func bash(_ id: String, _ command: String) -> String {
        #"{"type":"assistant","message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}]}}"#
    }

    static func edit(_ id: String) -> String {
        #"{"type":"assistant","message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Edit","input":{"file_path":"/work/demo/a.ts","old_string":"a","new_string":"b"}}]}}"#
    }

    static func result(_ id: String, _ text: String, error: Bool = false, details: String = "{}") -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)","is_error":\#(error)}]},"toolUseResult":\#(details)}"#
    }

    static let rejection = "The user doesn't want to proceed with this tool use. The tool use was rejected."
    static let interrupt = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
    static let turnEnd = #"{"type":"system","subtype":"turn_duration","durationMs":3000}"#

    func blocks(_ lines: [String], agent: LiveChat.Agent = .claude) -> [ChatBlock] {
        var reader = LiveChat.Reader(agent: agent, masks: false)
        return LiveChat.blocks(reader.feed(Data((lines.joined(separator: "\n") + "\n").utf8)))
    }

    func tools(_ blocks: [ChatBlock]) -> [ChatTool] {
        blocks.compactMap { (block: ChatBlock) -> ChatTool? in
            if case .tool(let tool) = block.content { return tool }
            return nil
        }
    }

    func quiet(_ blocks: [ChatBlock], _ kind: ChatQuiet.Kind) -> Int {
        blocks.filter { (block: ChatBlock) -> Bool in
            if case .quiet(let quiet) = block.content { return quiet.kind == kind }
            return false
        }.count
    }

    func dones(_ blocks: [ChatBlock]) -> [String] {
        blocks.compactMap { (block: ChatBlock) -> String? in
            if case .turnEnded(let words, _, _) = block.content { return words }
            return nil
        }
    }

    // MARK: Live chat

    @Test func aClaudeRejectionIsOneQuietRejectedRow() {
        let shown = blocks([Self.prompt("Clean up"), Self.bash("t1", "rm -rf build"),
                            Self.result("t1", Self.rejection, error: true, details: #""User rejected tool use""#), Self.interrupt])
        #expect(tools(shown).map(\.status) == [.rejected])
        #expect(quiet(shown, .rejected) == 1)
        #expect(!tools(shown).contains { $0.status == .failed })
        // The quiet row stays right under its call.
        let at = shown.firstIndex { $0.id.hasSuffix("#rejected") }
        #expect(at.map { shown[$0 - 1].id } == shown.first { if case .tool = $0.content { return true } else { return false } }?.id)
    }

    @Test func aRejectedEditChangedNothing() {
        let shown = blocks([Self.prompt("Fix it"), Self.edit("t1"), Self.result("t1", Self.rejection, error: true)])
        #expect(tools(shown).map(\.status) == [.rejected])
        #expect(!shown.contains { if case .change = $0.content { return true } else { return false } })
    }

    @Test func anInterruptWhileBashRunsStopsItAndTheTurn() {
        // Covers AE4.
        let lines = [Self.prompt("Build it"), Self.bash("t1", "swift build"), Self.interrupt, Self.turnEnd]
        let shown = blocks(lines)
        #expect(tools(shown).map(\.status) == [.stopped])
        #expect(quiet(shown, .stopped) == 1)
        #expect(dones(shown).isEmpty)
        // A result that comes later updates the output and keeps Stopped.
        let late = blocks(lines + [Self.result("t1", "Compiling 3 of 40", error: true)])
        #expect(tools(late).map(\.status) == [.stopped])
        #expect(tools(late).first?.output == "Compiling 3 of 40")
        #expect(quiet(late, .stopped) == 1)
    }

    @Test func anAnswerThatSaysItWasInterruptedIsStopped() {
        let shown = blocks([Self.prompt("Build it"), Self.bash("t1", "swift build"),
                            Self.result("t1", "Compiling", error: true, details: #"{"interrupted":true}"#), Self.interrupt])
        #expect(tools(shown).map(\.status) == [.stopped])
        #expect(quiet(shown, .stopped) == 1)
    }

    @Test func codexTurnAbortedStopsTheOpenRow() {
        let call = #"{"type":"response_item","payload":{"type":"function_call","name":"shell","call_id":"c1","arguments":"{\"command\": [\"npm\", \"test\"]}"}}"#
        let aborted = #"{"type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}"#
        let shown = blocks([call, aborted], agent: .codex)
        #expect(tools(shown).map(\.status) == [.stopped])
        #expect(quiet(shown, .stopped) == 1)
    }

    @Test func aNewPromptWhileARowIsOpenClosesItAsStopped() {
        let shown = blocks([Self.prompt("Build it"), Self.bash("t1", "swift build"), Self.prompt("Never mind, run the tests")])
        #expect(tools(shown).map(\.status) == [.stopped])
        // One Stopped line, before the new prompt.
        #expect(quiet(shown, .stopped) == 1)
        let at = shown.firstIndex { $0.content == .quiet(.stopped) }
        #expect(at.map { shown[$0 + 1].content } == .prompt(text: "Never mind, run the tests"))
    }

    @Test func aTurnThatEndsOnItsOwnIsNotStopped() {
        let shown = blocks([Self.prompt("Test"), Self.bash("t1", "npm test"), Self.result("t1", "ok"), Self.turnEnd,
                            Self.prompt("Again")])
        #expect(tools(shown).map(\.status) == [.completed])
        #expect(quiet(shown, .stopped) == 0)
        #expect(dones(shown) == ["Done in 3\u{00A0}s"])
    }

    // MARK: Agent sessions

    func update(_ json: String) -> ACPWire.Value {
        let line = #"{"jsonrpc":"2.0","method":"x","params":{"sessionId":"s1","update":"# + json + "}}"
        guard case .notification(_, let params)? = ACPWire.decode(Data(line.utf8)) else { return .null }
        return params
    }

    func params(_ json: String) -> ACPWire.Value {
        guard case .notification(_, let params)? = ACPWire.decode(Data((#"{"jsonrpc":"2.0","method":"x","params":"# + json + "}").utf8)) else { return .null }
        return params
    }

    func sessionBlocks(_ session: ACPSession) -> [ChatBlock] {
        ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
    }

    @Test func aNativeClaudeInterruptGivesOneStoppedLine() {
        var session = ACPSession()
        session.prompted("Build it")
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Bash(swift build)","kind":"execute","status":"in_progress"}"#))
        // ClaudeStream's interrupt flag ends the turn as cancelled.
        session.turnEnded("cancelled")
        var shown = sessionBlocks(session)
        #expect(tools(shown).map(\.status) == [.stopped])
        #expect(dones(shown) == ["Stopped"])
        #expect(quiet(shown, .stopped) == 0)
        // The late result: the output, still Stopped.
        session.apply(update: update(#"{"sessionUpdate":"tool_call_update","toolCallId":"t1","status":"failed","content":[{"type":"content","content":{"type":"text","text":"Compiling"}}]}"#))
        shown = sessionBlocks(session)
        #expect(tools(shown).map(\.status) == [.stopped])
        #expect(tools(shown).first?.output == "Compiling")
    }

    @Test func anACPRejectedPermissionIsRejectedNotFailed() {
        var session = ACPSession()
        session.prompted("Clean up")
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t9","title":"Bash(rm -rf build)","kind":"execute","status":"pending"}"#))
        let ask = #"{"sessionId":"s1","toolCall":{"toolCallId":"t9","title":"Bash(rm -rf build)"},"options":[{"optionId":"a1","name":"Allow once","kind":"allow_once"},{"optionId":"r1","name":"Reject","kind":"reject_once"}]}"#
        session.requested(permission: .string("p1"), params: params(ask))
        _ = session.choose(1)
        // The agent then reports the call as failed: it stays rejected.
        session.apply(update: update(#"{"sessionUpdate":"tool_call_update","toolCallId":"t9","status":"failed"}"#))
        session.turnEnded("end_turn")
        let shown = sessionBlocks(session)
        #expect(tools(shown).map(\.status) == [.rejected])
        // The answered row already says Rejected: no second one.
        #expect(quiet(shown, .rejected) == 0)
        #expect(shown.contains { $0.content == .answered(action: "Bash(rm -rf build)", answer: "Reject", outcome: .rejected) })
    }

    @Test func anAllowedPermissionKeepsTheAgentsStatus() {
        var session = ACPSession()
        session.prompted("Test")
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Bash(npm test)","kind":"execute","status":"pending"}"#))
        let ask = #"{"sessionId":"s1","toolCall":{"toolCallId":"t1"},"options":[{"optionId":"a1","name":"Allow once","kind":"allow_once"}]}"#
        session.requested(permission: .string("p1"), params: params(ask))
        _ = session.choose(0)
        session.apply(update: update(#"{"sessionUpdate":"tool_call_update","toolCallId":"t1","status":"failed"}"#))
        session.turnEnded("end_turn")
        #expect(tools(sessionBlocks(session)).map(\.status) == [.failed])
    }

    @Test func aNewPromptStopsAnOpenSessionCall() {
        var session = ACPSession()
        session.prompted("Build it")
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Bash(make)","kind":"execute","status":"in_progress"}"#))
        session.prompted("Never mind")
        #expect(session.tools["t1"]?.status == .stopped)
    }

    @Test func endsHaveWords() {
        func tool(_ status: ACPSession.ToolCall.Status) -> ChatTool {
            ChatTool(callID: "x", title: "Bash(ls)", kind: "execute", status: status, output: "", expanded: false)
        }
        #expect(tool(.rejected).statusWord == "rejected" && tool(.stopped).statusWord == "stopped")
        #expect(ChatTranscript.plainText([ChatBlock(id: "a", content: .tool(tool(.stopped))), ChatBlock(id: "b", content: .quiet(.stopped))],
                                         lastLines: 10) == "\u{25A0} Bash(ls) \u{00B7} stopped\n\u{00B7} Stopped")
    }
}
