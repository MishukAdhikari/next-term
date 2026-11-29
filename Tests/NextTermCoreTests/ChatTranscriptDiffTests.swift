import Testing
@testable import NextTermCore

/// What the chat view redraws between two block lists (plan 050 R33): only blocks new, changed or gone, by id.
@Suite struct ChatTranscriptDiffTests {
    func message(_ id: String, _ text: String) -> ChatBlock {
        ChatBlock(id: id, content: .message(markdown: text, streaming: false))
    }

    func read(_ id: String, _ path: String) -> ChatBlock {
        ChatBlock(id: id, content: .tool(ChatTool(callID: id, title: "Read(" + path + ")", kind: "read", status: .completed,
                                                  output: "x", expanded: false)))
    }

    @Test func anAddedBlockIsAnInsertAtTheEnd() {
        let old = [message("item:0", "a"), message("item:1", "b")]
        let change = ChatTranscript.diff(old: old, new: old + [message("item:2", "c")])
        #expect(change == ChatTranscript.Change(inserted: ["item:2"], updated: [], removed: []))
    }

    @Test func aChangedLastBlockIsOneUpdate() {
        let old = [message("item:0", "a"), message("item:1", "Writing")]
        let new = [message("item:0", "a"), message("item:1", "Writing more")]
        #expect(ChatTranscript.diff(old: old, new: new) == ChatTranscript.Change(inserted: [], updated: ["item:1"], removed: []))
    }

    @Test func aGroupThatLostAMemberIsAnUpdateOfTheGroup() {
        func shown(_ blocks: [ChatBlock]) -> [ChatBlock] {
            ChatPresentation.shown(blocks, folder: "/p", home: nil, expanded: [])
        }
        let three = shown([read("a", "/p/A.swift"), read("b", "/p/B.swift"), read("c", "/p/C.swift")])
        let two = shown([read("a", "/p/A.swift"), read("b", "/p/B.swift")])
        #expect(three.map(\.id) == ["group:a"] && two.map(\.id) == ["group:a"])
        #expect(ChatTranscript.diff(old: three, new: two) == ChatTranscript.Change(inserted: [], updated: ["group:a"], removed: []))
    }

    @Test func aMovedBlockIsRemovedAndInsertedAgain() {
        let plan = ChatBlock(id: "plan", content: .plan([ACPSession.PlanEntry(content: "Test", status: .pending)]))
        let old = [message("item:0", "a"), plan, message("item:2", "b")]
        let new = [message("item:0", "a"), message("item:2", "b"), plan]
        let change = ChatTranscript.diff(old: old, new: new)
        #expect(change.updated.isEmpty)
        #expect(!change.inserted.isEmpty && Set(change.inserted) == Set(change.removed))
        #expect(change.inserted.contains("plan") || change.inserted.contains("item:2"))
    }

    @Test func theSameBlocksAreNoChange() {
        let blocks = [message("item:0", "a"), read("t", "/p/A.swift"), ChatBlock(id: "item:2", content: .quiet(.stopped))]
        #expect(ChatTranscript.diff(old: blocks, new: blocks).isEmpty)
        #expect(ChatTranscript.diff(old: [], new: []).isEmpty)
    }

    @Test func aRemovedBlockIsARemove() {
        let old = [message("item:0", "a"), message("item:1", "b")]
        #expect(ChatTranscript.diff(old: old, new: [message("item:0", "a")])
                == ChatTranscript.Change(inserted: [], updated: [], removed: ["item:1"]))
    }
}
