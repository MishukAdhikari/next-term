import Foundation
import Testing
@testable import NextTermCore

/// A Codex command that exits with a code that is not 0 is failed, by the same rule as Claude's (plan 050 R5, U8): the
/// exit code comes from the output's metadata, else from an "exited with code N" line, else the call succeeded.
@Suite struct CodexExitCodeTests {
    static func call(_ id: String, _ command: String) -> String {
        let arguments = #"{\"command\": [\"bash\", \"-lc\", \"\#(command)\"]}"#
        return #"{"type":"response_item","payload":{"type":"function_call","name":"shell","call_id":"\#(id)","arguments":"\#(arguments)"}}"#
    }

    static func output(_ id: String, _ escaped: String) -> String {
        #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"\#(id)","output":"\#(escaped)"}}"#
    }

    func status(_ lines: [String], _ id: String) -> ACPSession.ToolCall.Status? {
        var reader = LiveChat.Reader(agent: .codex, masks: false)
        let blocks = LiveChat.blocks(reader.feed(Data((lines.joined(separator: "\n") + "\n").utf8)))
        for block in blocks { if case .tool(let tool) = block.content, tool.callID == id { return tool.status } }
        return nil
    }

    @Test func exitOneInTheMetadataIsFailed() {
        // Covers AE2.
        let lines = [Self.call("c1", "npm run build"),
                     Self.output("c1", #"{\"output\": \"error TS2322\\n\", \"metadata\": {\"exit_code\": 1}}"#)]
        #expect(status(lines, "c1") == .failed)
        #expect(ChatTool(callID: "c1", title: "", kind: "execute", status: .failed, output: "", expanded: false).statusWord == "failed")
    }

    @Test func exitZeroIsCompleted() {
        let lines = [Self.call("c1", "npm test"), Self.output("c1", #"{\"output\": \"ok\\n\", \"metadata\": {\"exit_code\": 0}}"#)]
        #expect(status(lines, "c1") == .completed)
    }

    @Test func anExitedWithCodeLineIsFailedWhenNoCodeIsGiven() {
        let lines = [Self.call("c1", "make"), Self.output("c1", #"make: *** [all] Error 2\nProcess exited with code 2"#)]
        #expect(status(lines, "c1") == .failed)
        #expect(AgentRecordDecoder.codexExitCode("Process exited with code 2") == 2)
        #expect(AgentRecordDecoder.codexExitCode("Exit code: 0\nok") == 0)
    }

    @Test func neitherIsCompletedAsBefore() {
        let lines = [Self.call("c1", "ls"), Self.output("c1", #"README.md\nsrc"#)]
        #expect(status(lines, "c1") == .completed)
        #expect(AgentRecordDecoder.codexExitCode("README.md\nsrc") == nil)
    }

    @Test func anExitCodeReportedApartDecidesToo() {
        let completed = #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","id":"c1","exit_code":3}}}"#
        #expect(status([Self.call("c1", "npm test"), Self.output("c1", "Script failed"), completed], "c1") == .failed)
        // Reported before any output, and alone.
        #expect(status([Self.call("c2", "true"), completed.replacingOccurrences(of: "\"c1\",\"exit_code\":3", with: "\"c2\",\"exit_code\":0")], "c2") == .completed)
    }
}
