import Testing
@testable import NextTermCore

/// The chat's plain text (plan 050 R31): every call's output whatever the user folded, and every row the view shows.
@Suite struct ChatPlainTextTests {
    func tool(_ id: String, _ title: String, _ kind: String, _ status: ACPSession.ToolCall.Status = .completed,
              output: String = "", expanded: Bool = false) -> ChatBlock {
        ChatBlock(id: "tool:" + id, content: .tool(ChatTool(callID: id, title: title, kind: kind, status: status, output: output,
                                                            expanded: expanded)))
    }

    @Test func foldedToolsStillGiveTheirOutput() {
        let blocks = [ChatBlock(id: "item:0", content: .prompt(text: "Run the tests")),
                      tool("t1", "Bash(swift test)", "execute", output: "Building\n12 tests passed\n"),
                      tool("t2", "Bash(make)", "execute", .failed, output: "error: no rule")]
        let text = ChatTranscript.plainText(blocks, lastLines: 50)
        #expect(text == "\u{203A} Run the tests\n\u{2713} Bash(swift test) \u{00B7} done\n    Building\n    12 tests passed\n"
                + "\u{2717} Bash(make) \u{00B7} failed\n    error: no rule")
        // Unfolding a row in the view changes nothing here.
        let unfolded = [blocks[0], tool("t1", "Bash(swift test)", "execute", output: "Building\n12 tests passed\n", expanded: true), blocks[2]]
        #expect(ChatTranscript.plainText(unfolded, lastLines: 50) == text)
    }

    @Test func outputIsAsTheTerminalLeftIt() {
        let text = ChatTranscript.plainText([tool("t", "Bash(npm i)", "execute", output: "\u{1B}[32mok\u{1B}[0m\n10%\r100%")], lastLines: 10)
        #expect(text == "\u{2713} Bash(npm i) \u{00B7} done\n    ok\n    100%")
    }

    @Test func aFoldedGroupGivesEveryMember() {
        let reads = [tool("a", "Read(/p/A.swift)", "read", output: "one"), tool("b", "Read(/p/B.swift)", "read", output: "two")]
        let shown = ChatPresentation.shown(reads, folder: "/p", home: nil, expanded: [])
        guard case .group(let group)? = shown.first?.content else { return #expect(Bool(false)) }
        #expect(!group.expanded)
        let text = ChatTranscript.plainText(shown, lastLines: 50)
        #expect(text.contains("  \u{2713} Read(A.swift) \u{00B7} done") && text.contains("      one"))
        #expect(text.contains("  \u{2713} Read(B.swift) \u{00B7} done") && text.contains("      two"))
    }

    @Test func aFoldedThoughtGivesItsText() {
        let thought = ChatThought(text: "Check the config\nthen run", folded: true, seconds: 12, thinking: false)
        let text = ChatTranscript.plainText([ChatBlock(id: "item:0", content: .thought(thought))], lastLines: 10)
        #expect(text == "\u{2234} Thought for 12\u{00A0}s\n  Check the config\n  then run")
        let open = ChatThought(text: "Check the config\nthen run", folded: false, seconds: 12, thinking: false)
        #expect(ChatTranscript.plainText([ChatBlock(id: "item:0", content: .thought(open))], lastLines: 10) == text)
    }

    @Test func quietRowsStoppedAndRejectedAreThere() {
        let blocks = [tool("t1", "Bash(rm -rf build)", "execute", .rejected),
                      ChatBlock(id: "item:1", content: .quiet(.rejected)),
                      ChatBlock(id: "item:2", content: .quiet(ChatQuiet(.commandOutput, "Model: default\nMode: plan"))),
                      tool("t2", "Bash(sleep 9)", "execute", .stopped),
                      ChatBlock(id: "item:4", content: .quiet(.stopped)),
                      ChatBlock(id: "marker", content: .marker(ChatMarker(.hidden(3))))]
        let lines = ChatTranscript.plainText(blocks, lastLines: 50).components(separatedBy: "\n")
        #expect(lines == ["\u{2298} Bash(rm -rf build) \u{00B7} rejected", "\u{00B7} Rejected", "\u{00B7} Model: default", "  Mode: plan",
                          "\u{25A0} Bash(sleep 9) \u{00B7} stopped", "\u{00B7} Stopped", "\u{00B7} 3 items not shown"])
    }

    @Test func theLastLinesAreKept() {
        let blocks = [tool("t", "Bash(seq 5)", "execute", output: "1\n2\n3\n4\n5")]
        #expect(ChatTranscript.plainText(blocks, lastLines: 2) == "    4\n    5")
        #expect(ChatTranscript.plainText(blocks, lastLines: 0).isEmpty)
    }

    @Test func toolKindsByName() {
        #expect(LiveChat.toolKind("Read") == "read")
        #expect(LiveChat.toolKind("Edit") == "edit")
        #expect(LiveChat.toolKind("Bash") == "execute")
        #expect(LiveChat.toolKind("Grep") == "search")
        // A Task is no look-up: it never joins a group.
        #expect(LiveChat.toolKind("Task") == "other")
        #expect(LiveChat.toolKind("SomethingNew") == "other")
    }

    @Test func turnWords() {
        #expect(LiveChat.turnWords(4_000) == "Done in 4\u{00A0}s")
        #expect(LiveChat.turnWords(nil) == "Done")
        #expect(LiveChat.turnWords(125_000) == "Done in 2\u{00A0}min 5\u{00A0}s")
        let one = [ChatChange(toolID: "t", path: "A.swift", added: 2, removed: 0, created: false)]
        #expect(ChatPresentation.changesLine(one) == "1 file changed +2 \u{2212}0")
        let three = [ChatChange(toolID: "t", path: "A.swift", added: 30, removed: 10, created: false),
                     ChatChange(toolID: "u", path: "B.swift", added: 5, removed: 2, created: false),
                     ChatChange(toolID: "v", path: "C.swift", added: 5, removed: 0, created: true)]
        #expect(ChatPresentation.changesLine(three) == "3 files changed +40 \u{2212}12")
        #expect(ChatPresentation.changesLine([]) == nil)
    }
}
