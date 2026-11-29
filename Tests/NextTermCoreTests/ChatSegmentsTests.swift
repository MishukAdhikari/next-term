import Foundation
import Testing
@testable import NextTermCore

/// The chat's VoiceOver rotors (plan 050 R34) and its turn-end announcement (R18).
@Suite struct ChatSegmentsTests {
    private func tool(_ id: String, _ status: ACPSession.ToolCall.Status) -> ChatBlock {
        ChatBlock(id: "tool:" + id, content: .tool(ChatTool(callID: id, title: "Bash(make)", kind: "execute", status: status,
                                                           output: "", expanded: false)))
    }

    private var blocks: [ChatBlock] {
        [
            ChatBlock(id: "item:0", content: .prompt(text: "Build it")),
            tool("a", .completed),
            ChatBlock(id: "change:a:0", content: .change(ChatChange(toolID: "a", path: "a.swift", added: 1, removed: 0, created: false))),
            ChatBlock(id: "item:1", content: .message(markdown: "Built.", streaming: false)),
            tool("b", .failed),
            ChatBlock(id: "item:2", content: .note(text: "Could not connect", tone: .error)),
            ChatBlock(id: "item:3", content: .message(markdown: "It failed.", streaming: false)),
            ChatBlock(id: "item:4", content: .turnEnded(words: "Done", usage: nil, reason: .endTurn)),
        ]
    }

    @Test func eachKindHasItsBlocks() {
        let segments = ChatSegments(blocks)
        #expect(segments.places[.messages] == [0, 3, 6])
        #expect(segments.places[.tools] == [1, 4])
        #expect(segments.places[.errors] == [4, 5])
        #expect(segments.places[.changes] == [2])
    }

    @Test func stepsGoToTheNextAndThePrevious() {
        let segments = ChatSegments(blocks)
        #expect(segments.step(.messages, from: nil, forward: true) == 0)
        #expect(segments.step(.messages, from: nil, forward: false) == 6)
        #expect(segments.step(.messages, from: 0, forward: true) == 3)
        #expect(segments.step(.messages, from: 3, forward: false) == 0)
        // From a block of another kind: the nearest one either way.
        #expect(segments.step(.messages, from: 4, forward: true) == 6)
        #expect(segments.step(.messages, from: 4, forward: false) == 3)
        #expect(segments.step(.messages, from: 6, forward: true) == nil)
        #expect(segments.step(.messages, from: 0, forward: false) == nil)
        #expect(segments.step(.changes, from: 2, forward: true) == nil)
        #expect(ChatSegments().step(.errors, from: nil, forward: true) == nil)
    }

    @Test func aSubagentsFailureIsAnError() {
        let child = tool("c", .failed)
        let parent = ChatBlock(id: "tool:t", content: .tool(ChatTool(callID: "t", title: "Task", kind: "other", status: .completed,
                                                                     output: "", expanded: false, children: [child])))
        #expect(ChatSegments.kinds(of: parent) == [.tools, .errors])
        #expect(ChatSegments.kinds(of: tool("d", .completed)) == [.tools])
    }

    @Test func theLabelIsTheRowsFirstWords() {
        #expect(ChatSegments.label("\u{FFFC}\tBash(make)\n  output\n") == "Bash(make)")
        #expect(ChatSegments.label("\n\nBuilt.\nMore") == "Built.")
        #expect(ChatSegments.label("") == "")
    }

    @Test func aTurnEndIsSaidOnce() {
        let all = blocks
        // The first look says nothing for a turn that had ended already.
        let first = ChatTurnAnnouncement.next(in: all, said: nil, firstLook: true, agent: "Claude Code")
        #expect(first?.id == "item:4" && first?.words == nil)
        #expect(ChatTurnAnnouncement.next(in: all, said: "item:4", firstLook: false, agent: "Claude Code") == nil)
        let later = all + [ChatBlock(id: "item:5", content: .prompt(text: "Again")),
                           ChatBlock(id: "item:6", content: .turnEnded(words: "Done \u{00B7} 12\u{00A0}s", usage: nil, reason: .endTurn))]
        let next = ChatTurnAnnouncement.next(in: later, said: "item:4", firstLook: false, agent: "Claude Code")
        #expect(next?.id == "item:6" && next?.words == "Claude Code: Done \u{00B7} 12\u{00A0}s")
        // A chat that first looked before any turn ended says its first one.
        let none = Array(all.prefix(3))
        #expect(ChatTurnAnnouncement.next(in: none, said: nil, firstLook: true, agent: "Codex") == nil)
        #expect(ChatTurnAnnouncement.next(in: all, said: nil, firstLook: false, agent: "Codex")?.words == "Codex: Done")
    }

    @Test func thePickersSizesFollowTheChats() {
        let standard = ChatTextSizes(base: 13)
        #expect(standard.field == 16 && standard.body == 13 && standard.secondary == 11 && standard.scaled(46) == 46)
        let bigger = ChatTextSizes(base: 16)
        #expect(bigger.field == 19 && bigger.secondary == 14 && bigger.scaled(46) == 57)
    }
}
