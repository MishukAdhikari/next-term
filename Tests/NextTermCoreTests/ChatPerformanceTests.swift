import Foundation
import Testing
@testable import NextTermCore

/// The chat's update path costs what changed (plan 050 R26, KTD8): the kept builders and the presentation pass give
/// what a build from nothing gives, build only the items that changed, and a reply streaming at the end does not get
/// slower as it grows.
@Suite struct ChatPerformanceTests {
    /// A seeded generator, so every run makes the same sequences.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// One random item, numbered `n`: anything a live chat holds, with calls answered, ended or launched by id.
    static func item(_ n: Int, calls: [String], random: inout Seeded) -> LiveChat.Item {
        let call = calls.isEmpty ? "c0" : calls[Int.random(in: 0..<calls.count, using: &random)]
        let kind: LiveChat.Kind
        switch Int.random(in: 0..<16, using: &random) {
        case 0: kind = .user("Prompt \(n)")
        case 1, 2: kind = .text("Words \(n)\n\nMore words.")
        case 3: kind = .thinking("Thought \(n)", seconds: n % 3 == 0 ? n % 7 + 1 : nil)
        case 4, 5:
            let names = ["Bash", "Read", "Grep", "Edit", "Task", "TodoWrite"]
            let name = names[Int.random(in: 0..<names.count, using: &random)]
            kind = .tool(.init(id: "c\(n)", name: name, summary: "/p/f\(n).swift",
                               diff: name == "Edit" ? .init(path: "/p/f\(n).swift", lines: ["-a", "+b"]) : nil,
                               plan: name == "TodoWrite" ? [.init(text: "Step", status: .active)] : nil,
                               background: n % 11 == 0))
        case 6, 7: kind = .result(callID: call, output: "out \(n)", isError: n % 5 == 0)
        case 8: kind = .ended(callID: call, n % 3 == 0 ? .rejected : (n % 3 == 1 ? .stopped : .exit(n % 2)))
        case 9: kind = .turnEnd(durationMs: n * 100)
        case 10: kind = .interrupted
        case 11: kind = .hidden
        case 12: kind = .quiet(ChatQuiet(.info, "Notice \(n)\nsecond line"))
        case 13: kind = .launched(callID: call, taskID: "t\(n)", background: true)
        case 14: kind = .taskEnded(.init(taskID: "t\(n - 1)", toolUseID: call, status: "completed", summary: "Task \(n) ended"))
        default: kind = .change(callID: call, diff: .init(path: "/p/g\(n).swift", lines: ["+x"]))
        }
        // Some of a subagent's items name their Task.
        let owner = n % 13 == 0 ? call : nil
        return LiveChat.Item(id: "i\(n)", kind: kind, ownerCall: owner)
    }

    @Test func keptBuildersGiveWhatAFreshBuildGives() {
        var random = Seeded(state: 42)
        var appends = 0
        for sequence in 0..<200 {
            let builder = LiveChat.BlockBuilder()
            let pass = ChatPresentation.Pass()
            let tally = ChatChanges.Tally()
            defer { appends += builder.appends }
            var items: [LiveChat.Item] = []
            var calls: [String] = []
            var expanded: Set<String> = []
            var next = 0
            for _ in 0..<Int.random(in: 5..<40, using: &random) {
                switch Int.random(in: 0..<10, using: &random) {
                case 0 where !items.isEmpty:
                    // A truncation: the file started again, or a subagent's file was read again.
                    items.removeLast(Int.random(in: 1...items.count, using: &random))
                case 1 where !items.isEmpty:
                    // An update in place: a stopped call's late answer, an item read again.
                    let at = Int.random(in: 0..<items.count, using: &random)
                    items[at] = LiveChat.Item(id: items[at].id, kind: Self.item(next, calls: calls, random: &random).kind)
                    next += 1
                case 2 where !items.isEmpty:
                    expanded.formSymmetricDifference([items[Int.random(in: 0..<items.count, using: &random)].id])
                default:
                    for _ in 0..<Int.random(in: 1...4, using: &random) {
                        let item = Self.item(next, calls: calls, random: &random)
                        if case .tool(let call) = item.kind, let id = call.id { calls.append(id) }
                        items.append(item)
                        next += 1
                    }
                }
                let exited = sequence % 7 == 0
                let kept = builder.blocks(items, expanded: expanded, exited: exited)
                let fresh = LiveChat.blocks(items, expanded: expanded, exited: exited)
                #expect(kept == fresh, "sequence \(sequence)")
                let shown = pass.shown(kept, folder: "/p", home: "/h", expanded: expanded)
                #expect(shown == ChatPresentation.shown(fresh, folder: "/p", home: "/h", expanded: expanded), "sequence \(sequence)")
                // The Changes pill's tally, read again from the pass's first changed block: what a whole read gives.
                #expect(tally.of(kept, unchanged: pass.unchanged, folder: "/p") == ChatChanges.of(fresh, folder: "/p"), "sequence \(sequence)")
                if kept != fresh { return }
            }
        }
        // Words, thoughts and notes appended after the last build took the short way, some of the time.
        #expect(appends > 50)
    }

    /// Words appended while a message waits in the queue: the queue stays at the foot, under them, as a whole build
    /// puts it; words appended after that, with nothing queued, take the short way.
    @Test func wordsAfterTheQueueKeepItAtTheFoot() {
        let builder = LiveChat.BlockBuilder()
        var items: [LiveChat.Item] = [
            .init(id: "u1", kind: .user("Fix it")),
            .init(id: "m1", kind: .text("Looking.")),
            .init(id: "q1", kind: .queued("And the tests", shown: true)),
        ]
        _ = builder.blocks(items)
        items.append(.init(id: "m2", kind: .text("Still looking.")))
        let queued = builder.blocks(items)
        #expect(queued == LiveChat.blocks(items) && builder.appends == 0)
        #expect(queued.last?.id.hasPrefix("queued:") == true)
        items.append(.init(id: "x1", kind: .unqueued("And the tests")))
        _ = builder.blocks(items)
        items.append(.init(id: "m3", kind: .text("Found it.")))
        items.append(.init(id: "h1", kind: .thinking("Why", seconds: 2)))
        let appended = builder.blocks(items)
        #expect(appended == LiveChat.blocks(items) && builder.appends == 1)
        // The same items again: the last build's blocks, short way too.
        #expect(builder.blocks(items) == appended && builder.appends == 2)
        // A call after them reads the whole chat again.
        items.append(.init(id: "t1", kind: .tool(.init(id: "c1", name: "Bash", summary: "make"))))
        #expect(builder.blocks(items) == LiveChat.blocks(items) && builder.appends == 2)
    }

    /// A session's kept builder, as a reply streams and tools change: what a fresh build gives.
    @Test func aKeptSessionBuilderGivesWhatAFreshBuildGives() {
        func update(_ json: String) -> ACPWire.Value {
            (try? JSONDecoder().decode(ACPWire.Value.self, from: Data(("{\"update\":" + json + "}").utf8))) ?? .null
        }
        var random = Seeded(state: 7)
        var session = ACPSession()
        let builder = ChatTranscript.SessionBuilder()
        var expanded: Set<String> = []
        for step in 0..<600 {
            switch Int.random(in: 0..<8, using: &random) {
            case 0: session.prompted("Prompt \(step)")
            case 1, 2: session.apply(update: update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"word \#(step) "}}"#))
            case 3: session.apply(update: update(#"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"hmm \#(step) "}}"#))
            case 4: session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t\#(step)","title":"Read a.swift","kind":"read","status":"in_progress"}"#))
            case 5: session.apply(update: update(#"{"sessionUpdate":"tool_call_update","toolCallId":"t\#(step - 1)","status":"completed"}"#))
            case 6: session.turnEnded("end_turn")
            default: expanded.formSymmetricDifference(["item:\(Int.random(in: 0..<max(1, session.items.count), using: &random))"])
            }
            let times: [Int: TimeInterval] = [0: 3.5]
            #expect(builder.blocks(from: session, expanded: expanded, thoughtTimes: times)
                    == ChatTranscript.blocks(from: session, expanded: expanded, thoughtTimes: times), "step \(step)")
        }
    }

    /// 5,000 items, then one more: only the new item's blocks are built, and a turn's end builds its own line and the
    /// calls of its turn that it closes, never the turns before.
    @Test func anAppendBuildsTheEndOnly() {
        var items: [LiveChat.Item] = []
        for turn in 0..<500 {
            items.append(.init(id: "u\(turn)", kind: .user("Prompt \(turn)")))
            for call in 0..<3 {
                items.append(.init(id: "t\(turn)-\(call)", kind: .tool(.init(id: "c\(turn)-\(call)", name: "Read", summary: "/p/f.swift"))))
                items.append(.init(id: "r\(turn)-\(call)", kind: .result(callID: "c\(turn)-\(call)", output: "ok", isError: false)))
            }
            items.append(.init(id: "m\(turn)", kind: .text("Done \(turn).")))
            items.append(.init(id: "e\(turn)", kind: .turnEnd(durationMs: 1000)))
        }
        items.append(.init(id: "u-last", kind: .user("One more")))
        items.append(.init(id: "t-last", kind: .tool(.init(id: "c-last", name: "Bash", summary: "make"))))
        #expect(items.count >= 4_500)
        let builder = LiveChat.BlockBuilder()
        _ = builder.blocks(items)
        let first = builder.builds
        items.append(.init(id: "m-last", kind: .text("Building.")))
        let afterText = builder.blocks(items)
        #expect(builder.builds - first == 1)
        items.append(.init(id: "e-last", kind: .turnEnd(durationMs: 500)))
        let afterEnd = builder.blocks(items)
        // The end line, and the Bash call it closes.
        #expect(builder.builds - first == 3)
        #expect(afterEnd == LiveChat.blocks(items) && afterText.count + 1 == afterEnd.count)

        // The presentation pass runs from the last turn's prompt: what it kept is everything before it.
        let pass = ChatPresentation.Pass()
        _ = pass.shown(afterText, folder: "/p", home: nil, expanded: [])
        let shown = pass.shown(afterEnd, folder: "/p", home: nil, expanded: [])
        #expect(pass.kept >= shown.count - 4)
        #expect(shown == ChatPresentation.shown(afterEnd, folder: "/p", home: nil, expanded: []))
    }

    /// A reply of 2,000 chunks after 300 items: each chunk's update (build, pass, diff) takes about as long at the
    /// 2,000th as at the 100th, not longer as the reply grows.
    @Test func aStreamingReplyCostsTheSamePerChunk() {
        func update(_ json: String) -> ACPWire.Value {
            (try? JSONDecoder().decode(ACPWire.Value.self, from: Data(("{\"update\":" + json + "}").utf8))) ?? .null
        }
        var session = ACPSession()
        for turn in 0..<100 {
            session.prompted("Prompt \(turn)")
            session.apply(update: update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Answer \#(turn)."}}"#))
            session.turnEnded("end_turn")
        }
        session.prompted("Write a long one")
        let builder = ChatTranscript.SessionBuilder()
        let pass = ChatPresentation.Pass()
        var shown: [ChatBlock] = []
        var times: [Double] = []
        let chunk = update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"more words, "}}"#)
        for _ in 0..<2_000 {
            session.apply(update: chunk)
            let started = DispatchTime.now().uptimeNanoseconds
            let blocks = builder.blocks(from: session, expanded: [], thoughtTimes: [:])
            let next = pass.shown(blocks, folder: "/p", home: nil, expanded: [])
            _ = ChatTranscript.diff(old: shown, new: next)
            shown = next
            times.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6)
        }
        func median(_ part: ArraySlice<Double>) -> Double { part.sorted()[part.count / 2] }
        let early = median(times[100..<300]), late = median(times[1_800..<2_000])
        #expect(late <= max(2 * early, early + 0.05), "early \(early) ms, late \(late) ms")
        // The reply streams alone: one block built a chunk, plus the first build.
        #expect(builder.builds <= 2_000 + session.items.count)
    }

    /// Decoding and building 10,000 lines stays inside a budget CI meets: measured at about 0.6 s on an M-series Mac in
    /// a debug build with the other suites running beside it, and about five times that as headroom.
    @Test func tenThousandLinesDecodeAndBuildInBudget() {
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        var text = ""
        for n in 0..<2_500 {
            text += line(["type": "user", "timestamp": "2026-01-01T00:00:00.000Z",
                          "message": ["role": "user", "content": "Prompt \(n)"]])
            text += line(["type": "assistant", "timestamp": "2026-01-01T00:00:02.000Z",
                          "message": ["role": "assistant", "content": [["type": "tool_use", "id": "t\(n)", "name": "Bash", "input": ["command": "ls \(n)"]]]]])
            text += line(["type": "user", "timestamp": "2026-01-01T00:00:03.000Z",
                          "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(n)", "content": "a\nb\nc"]]]])
            text += line(["type": "assistant", "timestamp": "2026-01-01T00:00:04.000Z",
                          "message": ["role": "assistant", "content": [["type": "text", "text": "Done \(n), **fine**."]]]])
        }
        let data = Data(text.utf8)
        let started = DispatchTime.now().uptimeNanoseconds
        var tail = AgentFileTail(format: .claude, offset: 0, projections: [LiveChat.Projection(format: .claude)])
        tail.feed(data)
        let items = tail.update(LiveChat.Projection.self) { $0.drain() } ?? []
        let blocks = LiveChat.BlockBuilder().blocks(items)
        let shown = ChatPresentation.shown(blocks, folder: "/p", home: nil, expanded: [])
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        #expect(items.count == 10_000 && shown.count >= 7_500)
        #expect(seconds < 3, "took \(seconds) s")
    }

    /// A thought's seconds come from its record's time and the record's before it (plan 050 R28).
    @Test func aThoughtIsTimedFromTheRecordBeforeIt() {
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        let text = line(["type": "user", "timestamp": "2026-01-01T10:00:00.000Z", "message": ["role": "user", "content": "Why?"]])
            + line(["type": "assistant", "timestamp": "2026-01-01T10:00:12.400Z",
                    "message": ["role": "assistant", "content": [["type": "thinking", "thinking": "Let me see."]]]])
            + line(["type": "assistant", "timestamp": "2026-01-01T10:00:12.900Z",
                    "message": ["role": "assistant", "content": [["type": "thinking", "thinking": "Quick."]]]])
        var tail = AgentFileTail(format: .claude, offset: 0, projections: [LiveChat.Projection(format: .claude)])
        tail.feed(Data(text.utf8))
        let items = tail.update(LiveChat.Projection.self) { $0.drain() } ?? []
        #expect(items.map(\.kind) == [.user("Why?"), .thinking("Let me see.", seconds: 12), .thinking("Quick.")])
        let blocks = LiveChat.blocks(items)
        guard case .thought(let thought) = blocks[1].content else {
            Issue.record("\(blocks)")
            return
        }
        #expect(thought.title == "Thought for 12\u{00A0}s")
    }
}
