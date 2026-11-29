import Foundation
import Testing
@testable import NextTermCore

/// Quiet rows (plan 050 U9, R8 and R12): what an agent's own screen shows outside the conversation reaches the chat as
/// one dim row each, in the live chat and in agent sessions, folds when it has more than a line, and splits a group.
@Suite struct ChatQuietTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/transcripts")

    func quietRows(_ blocks: [ChatBlock]) -> [ChatQuiet] {
        blocks.compactMap { (block: ChatBlock) -> ChatQuiet? in
            if case .quiet(let quiet) = block.content { return quiet }
            return nil
        }
    }

    func fixtureBlocks() throws -> [ChatBlock] {
        var reader = LiveChat.Reader(agent: .claude, masks: false)
        let items = reader.feed(try Data(contentsOf: Self.fixtures.appendingPathComponent("claude-full.jsonl")))
        return LiveChat.blocks(items)
    }

    @Test func eachDroppedClaudeRecordIsOneQuietRow() throws {
        let rows = quietRows(try fixtureBlocks())
        let expected: [(ChatQuiet.Kind, String)] = [
            (.commandOutput, "Total cost: $0.12"),
            (.commandOutput, "README.md"),
            (.backgroundSummary, "1 background task ended\nWatch the build"),
            (.recap, "While you were away the flaky test was found."),
            (.info, "Auto-update installed version 2.1.91."),
            (.hookError, "make lint exited with code 1"),
            (.rateLimit, "Rate limit reached. Resets at 3pm."),
            (.compacted, "Compacted"),
        ]
        for (kind, words) in expected {
            let matching = rows.filter { $0.kind == kind && $0.text.contains(words) }
            #expect(matching.count == 1, "one \(kind.rawValue) row with \(words)")
        }
        // The slash command's whole output, both its lines.
        #expect(rows.contains { $0.text == "Total cost: $0.12\nTotal duration: 2m 3s" })
        #expect(rows.contains { $0.text == "Hook error: make lint exited with code 1" })
    }

    @Test func aQuietRowWithMoreThanALineFoldsAndUnfolds() {
        let id = "10#0"
        let items = [LiveChat.Item(id: id, kind: .quiet(ChatQuiet(.commandOutput, "one\ntwo")))]
        let folded = quietRows(LiveChat.blocks(items))
        #expect(folded.first?.folds == true && folded.first?.expanded == false)
        #expect(quietRows(LiveChat.blocks(items, expanded: [id])).first?.expanded == true)
        #expect(!ChatQuiet(.info, "short").folds)
        #expect(ChatQuiet(.info, String(repeating: "x", count: ChatQuiet.foldsPast + 1)).folds)
    }

    @Test func aQuietRowAlwaysSplitsAGroup() {
        func read(_ id: String) -> ChatBlock {
            ChatBlock(id: id, content: .tool(ChatTool(callID: id, title: "Read(a.swift)", kind: "read", status: .completed,
                                                      output: "", expanded: false)))
        }
        let blocks = [read("a"), read("b"), ChatBlock(id: "q", content: .quiet(ChatQuiet(.info, "note"))), read("c"), read("d")]
        let shown = ChatPresentation.shown(blocks, folder: nil, home: nil, expanded: [])
        #expect(shown.map(\.id) == ["group:a", "q", "group:c"])
    }

    @Test func nativeClaudeCompactionIsACompactedRow() {
        var stream = ClaudeStream()
        var session = ACPSession()
        session.prompted("go")
        guard case .updates(let updates) = stream.decode(Data(#"{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"auto","pre_tokens":150000}}"#.utf8)) else {
            Issue.record("no update")
            return
        }
        updates.forEach { session.apply(update: $0) }
        let rows = quietRows(ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:]))
        #expect(rows == [.compacted])
    }

    @Test func aRateLimitShowsWhenItResetsInLocalTime() throws {
        let zone = try #require(TimeZone(identifier: "Asia/Dhaka"))
        // 2026-01-01 08:30 UTC is 14:30 in UTC+6.
        let reset = Date(timeIntervalSince1970: 1_767_256_200)
        let event = ACPWire.Value.object(["type": .string("rate_limit_event"), "rate_limit_info": .object([
            "status": .string("rejected"), "resetsAt": .number(1_767_256_200), "rateLimitType": .string("five_hour"),
        ])])
        let quiet = try #require(ClaudeStream.rateLimit(event, now: reset.addingTimeInterval(-3600), timeZone: zone))
        #expect(quiet.kind == .rateLimit)
        #expect(quiet.text == "Rate limit reached \u{00B7} resets at 14:30")
        // Another day names its day; a warning says so; all well says nothing.
        #expect(ChatQuiet.rateLimitWords(reached: false, resetsAt: reset, now: reset.addingTimeInterval(-2 * 86_400), timeZone: zone)
                == "Close to the rate limit \u{00B7} resets Jan 1 at 14:30")
        let allowed = ACPWire.Value.object(["type": .string("rate_limit_event"), "rate_limit_info": .object(["status": .string("allowed")])])
        #expect(ClaudeStream.rateLimit(allowed) == nil)
        // Through the stream, a warning is a row.
        var stream = ClaudeStream()
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":1767256200}}"#
        guard case .updates(let updates) = stream.decode(Data(line.utf8)) else {
            Issue.record("no update")
            return
        }
        var session = ACPSession()
        updates.forEach { session.apply(update: $0) }
        #expect(session.items.count == 1)
        if case .quiet(let row)? = session.items.first { #expect(row.kind == .rateLimit && row.text.hasPrefix("Close to the rate limit")) }
    }

    @Test func aQuietRowReadsInPlainText() {
        let text = ChatTranscript.plainText([ChatBlock(id: "q", content: .quiet(ChatQuiet(.commandOutput, "a\nb")))], lastLines: 10)
        #expect(text == "\u{00B7} a\n  b")
    }
}
