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

    // MARK: Pictures (plan 050 U26, R14)

    /// A 1 by 1 PNG, whole.
    static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

    func claudeBlocks(_ records: [[String: Any]]) -> [ChatBlock] {
        let items = records.enumerated().flatMap { (index: Int, record: [String: Any]) -> [LiveChat.Item] in
            let data = (try? JSONSerialization.data(withJSONObject: record)) ?? Data()
            return LiveChat.items(AgentRecordDecoder.records(line: data, format: .claude), at: index * 100, format: .claude, masks: false)
        }
        return LiveChat.blocks(items)
    }

    func image(_ base64: String) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": base64]]
    }

    @Test func aClaudePromptWithAnImageHasItsPictureNotTheWordImage() throws {
        let blocks = claudeBlocks([
            ["type": "user", "message": ["role": "user", "content": [image(Self.png), ["type": "text", "text": "What is this?"]]]],
            ["type": "user", "message": ["role": "user", "content": [image(Self.png)]]],
        ])
        let prompts = blocks.filter { if case .prompt = $0.content { return true } else { return false } }
        #expect(prompts.map(\.content) == [.prompt(text: "What is this?"), .prompt(text: "")])
        #expect(prompts.allSatisfy { $0.images.count == 1 })
        // Written once, by its bytes, to a private file: the same picture is the same file.
        let picture = try #require(prompts.first?.images.first)
        #expect(prompts.last?.images.first == picture)
        #expect(PrivateFolder.isOwnFile(picture.path) && picture.path.hasSuffix(".png"))
        let mode = try #require((try FileManager.default.attributesOfItem(atPath: picture.path))[.posixPermissions] as? Int)
        #expect(mode == 0o600)
        #expect(try Data(contentsOf: URL(fileURLWithPath: picture.path)) == Data(base64Encoded: Self.png))
        #expect(ChatTranscript.plainText(Array(prompts.prefix(1)), lastLines: 10) == "\u{203A} What is this?\n[Image]")
    }

    @Test func aToolResultWithAnImageGivesItsToolOnePicture() {
        let blocks = claudeBlocks([
            ["type": "assistant", "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": "r1", "name": "Read", "input": ["file_path": "/work/shot.png"]]]]],
            ["type": "user", "message": ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "r1", "content": [image(Self.png)]]]]],
        ])
        let tool = blocks.first { if case .tool = $0.content { return true } else { return false } }
        #expect(tool?.images.count == 1)
        // A row with a picture shows it: it does not fold into a group of reads.
        let read = ChatBlock(id: "b", content: .tool(ChatTool(callID: "b", title: "Read(a.swift)", kind: "read", status: .completed,
                                                             output: "", expanded: false)))
        let pictured = ChatBlock(id: "a", content: .tool(ChatTool(callID: "a", title: "Read(shot.png)", kind: "read", status: .completed,
                                                                 output: "", expanded: false)), images: tool?.images ?? [])
        let shown = ChatPresentation.shown([pictured, read, read.with(content: read.content)], folder: nil, home: nil, expanded: [])
        #expect(shown.first == pictured)
    }

    @Test func aCorruptImageIsTheWordImage() {
        let blocks = claudeBlocks([
            ["type": "user", "message": ["role": "user", "content": [image("not base64!")]]],
            ["type": "user", "message": ["role": "user", "content": [image("AAAA"), ["type": "text", "text": "and this?"]]]],
            ["type": "assistant", "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": "r1", "name": "Read", "input": ["file_path": "/work/shot.png"]]]]],
            ["type": "user", "message": ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "r1", "content": [image("@@@@")]]]]],
        ])
        let prompts = blocks.filter { if case .prompt = $0.content { return true } else { return false } }
        #expect(prompts.map(\.content) == [.prompt(text: "[Image]"), .prompt(text: "and this?\n[Image]")])
        #expect(prompts.allSatisfy { $0.images.isEmpty })
        let tool = blocks.compactMap { (block: ChatBlock) -> ChatTool? in
            if case .tool(let tool) = block.content { return tool }
            return nil
        }.first
        #expect(tool?.output == "[Image]")
    }

    @Test func imageSourcesAreBytesOrAFile() {
        #expect(AgentRecord.Image(mediaType: "image/png", base64: "AAAA").source == .bytes(Data([0, 0, 0])))
        #expect(AgentRecord.Image(mediaType: nil, url: "data:image/png;base64,AAAA").source == .bytes(Data([0, 0, 0])))
        #expect(AgentRecord.Image(mediaType: nil, url: "file:///tmp/a%20b.png").source == .file("/tmp/a b.png"))
        #expect(AgentRecord.Image(mediaType: nil, url: "/tmp/shot.png").source == .file("/tmp/shot.png"))
        #expect(AgentRecord.Image(mediaType: nil, url: "https://example.com/a.png").source == nil)
        #expect(AgentRecord.Image(mediaType: nil, base64: "abc").source == nil)
        #expect(AgentRecordDecoder.image(["type": "localImage", "path": "/tmp/shot.png"])?.source == .file("/tmp/shot.png"))
        #expect(ChatPictureStore.fileExtension(Data(base64Encoded: Self.png) ?? Data()) == "png")
        #expect(ChatPictureStore.fileExtension(Data([0xFF, 0xD8, 0xFF, 0xE0])) == "jpg")
        #expect(ChatPictureStore.fileExtension(Data("GIF89a".utf8)) == "gif")
        #expect(ChatPictureStore.fileExtension(Data("<svg>".utf8)) == nil)
    }

    @Test func acpImagesArePicturesOnTheirRows() {
        func update(_ json: String) -> ACPWire.Value {
            .object(["update": (try? JSONDecoder().decode(ACPWire.Value.self, from: Data(json.utf8))) ?? .null])
        }
        var session = ACPSession()
        session.prompted("look")
        session.apply(update: update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Here:"}}"#))
        session.apply(update: update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"image","mimeType":"image/png","data":"\#(Self.png)"}}"#))
        session.apply(update: update(#"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Screenshot","kind":"read","status":"completed","content":[{"type":"content","content":{"type":"image","mimeType":"image/png","data":"\#(Self.png)"}},{"type":"content","content":{"type":"text","text":"taken"}}]}"#))
        #expect(session.items[1] == .message("Here:") && session.images[1]?.count == 1)
        #expect(session.tools["t1"]?.images.count == 1 && session.tools["t1"]?.output == "taken")
        let blocks = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        #expect(blocks.first { $0.id == "item:1" }?.images.count == 1)
        #expect(blocks.first { $0.id == "tool:t1" }?.images.count == 1)
    }
}
