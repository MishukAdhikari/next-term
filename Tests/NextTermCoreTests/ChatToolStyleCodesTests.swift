import Testing
@testable import NextTermCore

@Suite struct ChatToolStyleCodesTests {
    @Test func dropsWholeEscapeSequences() {
        #expect(ChatTool.withoutStyleCodes("\u{1B}[2mDuration\u{1B}[0m 7.35s") == "Duration 7.35s")
        #expect(ChatTool.withoutStyleCodes("\u{1B}[2K\u{1B}[1Gdone") == "done")
    }

    @Test func dropsCodesWhoseEscapeWasLost() {
        let shown = ChatTool.withoutStyleCodes("[90mTests:[39m    [32;1m52 passed[39;22m[90m (493 assertions)[39m")
        #expect(shown == "Tests:    52 passed (493 assertions)")
    }

    @Test func keepsOrdinaryBrackets() {
        for text in ["array[0]", "grep -E '[0-9]+m'", "[x] done", "a [1] b", "plain"] {
            #expect(ChatTool.withoutStyleCodes(text) == text)
        }
    }

    @Test func unfoldedOutputIsShownWithoutCodes() {
        let tool = ChatTool(callID: "c", title: "Bash(npm test)", kind: "execute", status: .completed,
                            output: "[32mok[39m\nnext", expanded: true)
        #expect(tool.shownOutput(all: false).lines == ["ok", "next"])
        #expect(tool.output.contains("[32m"), "MCP still reads the output as the agent wrote it")
    }

    /// OSC sequences (a link, a title) leave only their text (plan 050 R9).
    @Test func dropsOSCSequences() {
        #expect(ChatTool.cleaned("\u{1B}]8;;https://x\u{1B}\\link\u{1B}]8;;\u{1B}\\") == "link")
        #expect(ChatTool.cleaned("\u{1B}]0;title\u{07}done") == "done")
    }

    /// A line rewritten after a carriage return shows only as last written; a CRLF ending is only an ending.
    @Test func keepsTheLastRewriteOfALine() {
        #expect(ChatTool.cleaned("10%\r50%\r100%") == "100%")
        #expect(ChatTool.cleaned("one\r\ntwo\r\n") == "one\ntwo\n")
        let tool = ChatTool(callID: "c", title: "Bash(npm i)", kind: "execute", status: .completed,
                            output: "fetch 10%\rfetch 100%\n\u{1B}[32mdone\u{1B}[0m", expanded: true)
        #expect(tool.shownOutput(all: false).lines == ["fetch 100%", "done"])
    }
}
