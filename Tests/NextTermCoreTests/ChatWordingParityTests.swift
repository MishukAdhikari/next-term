import Foundation
import Testing
@testable import NextTermCore

/// One wording (plan 050 R31): the session tab's terminal transcript (`ACPTranscript`) and the chat's plain text
/// (`ChatTranscript.plainLines`) write every kind of row in the same words, from the same session.
@Suite struct ChatWordingParityTests {
    private func update(_ json: String) -> ACPWire.Value {
        let line = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":"# + json + "}}"
        guard case .notification(_, let params)? = ACPWire.decode(Data(line.utf8)) else { fatalError("not decoded") }
        return params
    }

    private func value(_ json: String) -> ACPWire.Value {
        guard case .notification(_, let params)? = ACPWire.decode(Data((#"{"jsonrpc":"2.0","method":"x","params":"# + json + "}").utf8)) else {
            fatalError("not decoded")
        }
        return params
    }

    /// A session with every kind of item: a note, a prompt, a thought, a message, tools (one with a change, one failed),
    /// the plan, an answered request, a quiet row and a closing line.
    private func session() -> ACPSession {
        var session = ACPSession()
        session.note("Agent is ready.\nVersion 1.2")
        session.prompted("Fix the login test\nand rerun it")
        session.apply(update: update(#"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Look at the test first\nthen the code"}}"#))
        session.apply(update: update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"I'll read the test."}}"#))
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Read Tests/LoginTests.swift","kind":"read","status":"completed","content":[{"type":"content","content":{"type":"text","text":"import Testing"}}]}"#))
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t2","title":"Edit Sources/Login.swift","kind":"edit","status":"completed","content":[{"type":"diff","path":"/work/demo/Sources/Login.swift","oldText":"a\nb\n","newText":"a\nc\nd\n"}]}"#))
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t3","title":"swift test","kind":"execute","status":"failed","content":[{"type":"content","content":{"type":"text","text":"error: one failure\nmore"}}]}"#))
        session.apply(update: update(#"{"sessionUpdate":"plan","entries":[{"content":"Read the test","status":"completed"},{"content":"Fix it","status":"in_progress"},{"content":"Rerun","status":"pending"}]}"#))
        let permission = #"{"sessionId":"s1","toolCall":{"toolCallId":"t9","title":"Run `rm -rf build`","kind":"execute","status":"pending"},"options":[{"optionId":"a1","name":"Allow once","kind":"allow_once"},{"optionId":"r1","name":"Reject","kind":"reject_once"}]}"#
        session.requested(permission: .string("p1"), params: value(permission))
        _ = session.choose(1)
        session.apply(update: update(#"{"sessionUpdate":"nextterm_quiet","kind":"info","text":"Mode: plan\nfrom the agent"}"#))
        session.turnEnded("end_turn")
        return session
    }

    /// The chat's blocks for item `index`: its own, or a tool's row and its change rows.
    private func blocks(for index: Int, in session: ACPSession, all: [ChatBlock]) -> [ChatBlock] {
        if case .tool(let id) = session.items[index] {
            return all.filter { $0.id == "tool:" + id || $0.id.hasPrefix("change:" + id + ":") }
        }
        if case .plan = session.items[index] { return all.filter { $0.id == "plan" } }
        return all.filter { $0.id == "item:\(index)" }
    }

    @Test func everyKindIsWordedAlike() {
        let session = session()
        let all = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        var kinds: Set<String> = []
        for (index, item) in session.items.enumerated() {
            let drawn = ACPTranscript.draw(item, in: session, width: 10_000).map(\.text)
            let plain = blocks(for: index, in: session, all: all).flatMap(ChatTranscript.plainLines)
            switch item {
            case .thought:
                // The terminal shows the head and the first line; the plain text all of it.
                kinds.insert("thought")
                #expect(Array(plain.prefix(drawn.count)) == drawn)
                #expect(plain == ["\u{2234} Thought", "  Look at the test first", "  then the code"])
            case .tool(let id):
                kinds.insert("tool")
                // Every terminal line is a plain line: the head, its changes, a failure's first line.
                #expect(drawn.first == plain.first, "\(id)")
                for line in drawn { #expect(plain.contains(line), "\(id): \(line)") }
            default:
                kinds.insert("\(item)".components(separatedBy: "(").first ?? "")
                #expect(drawn == plain, "\(item)")
            }
        }
        #expect(kinds.isSuperset(of: ["note", "prompt", "thought", "message", "tool", "plan", "permission", "quiet", "turnEnded"]))
    }

    @Test func theSharedRowsReadAsBefore() {
        let session = session()
        let drawn = ACPTranscript.lines(session, from: 0, width: 200).map(\.text)
        #expect(drawn.contains("\u{2713} Edit Sources/Login.swift \u{00B7} done"))
        #expect(drawn.contains("    Edited /work/demo/Sources/Login.swift (+2 \u{2212}1)"))
        #expect(drawn.contains("\u{2717} swift test \u{00B7} failed"))
        #expect(drawn.contains("    error: one failure"))
        #expect(drawn.contains("  \u{2611} Read the test") && drawn.contains("  \u{25D0} Fix it") && drawn.contains("  \u{2610} Rerun"))
        #expect(drawn.contains("  \u{21B3} Run `rm -rf build`: Reject"))
        #expect(drawn.contains("\u{00B7} Mode: plan") && drawn.contains("  from the agent"))
        #expect(drawn.last == "Done")
    }

    @Test func aThoughtStillStreamingSaysThinking() {
        var session = ACPSession()
        session.prompted("go")
        session.apply(update: update(#"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Hmm"}}"#))
        let drawn = ACPTranscript.lines(session, from: 0, width: 80).map(\.text)
        #expect(drawn.suffix(2) == ["\u{2234} Thinking\u{2026}", "  Hmm"])
        let blocks = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        #expect(ChatTranscript.plainText(blocks, lastLines: 2) == "\u{2234} Thinking\u{2026}\n  Hmm")
    }
}
