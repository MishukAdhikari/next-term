import Foundation
import Testing
@testable import NextTermCore

/// The shared decoder (plan 050 U2): each fixture of U1 decodes to records that carry what today's readers show, and
/// the records today's readers drop are there too.
@Suite struct AgentRecordDecoderTests {
    static let fixtures = AgentRecordGoldenTests.fixtures

    func data(_ name: String) throws -> Data { try Data(contentsOf: Self.fixtures.appendingPathComponent(name)) }

    /// Every line's records, with where the line starts.
    func decode(_ name: String, _ format: AgentFormat) throws -> [(offset: Int, records: [AgentRecord])] {
        Self.decode(try data(name), format)
    }

    static func decode(_ data: Data, _ format: AgentFormat) -> [(offset: Int, records: [AgentRecord])] {
        var lines: [(offset: Int, records: [AgentRecord])] = []
        var start = data.startIndex
        while let newline = data[start...].firstIndex(of: 0x0A) {
            lines.append((start - data.startIndex, AgentRecordDecoder.records(line: Data(data[start..<newline]), format: format)))
            start = data.index(after: newline)
        }
        return lines
    }

    func kinds(_ name: String, _ format: AgentFormat) throws -> [AgentRecord.Kind] {
        try decode(name, format).flatMap { $0.records.map(\.kind) }
    }

    /// Today's chat items from the records, by today's rules: what it dropped dropped, outputs cut, sidechains left out.
    /// U5 turns this into LiveChat's own projection.
    static func chatKinds(_ records: [AgentRecord]) -> [LiveChat.Kind] {
        records.compactMap { (record: AgentRecord) -> LiveChat.Kind? in
            if record.isSidechain { return nil }
            switch record.kind {
            case .prompt(let prompt):
                if !prompt.text.isEmpty { return .user(prompt.text) }
                return prompt.images.isEmpty ? nil : .user("[Image]")
            case .text(let text): return .text(text)
            case .thought(let text): return .thinking(text)
            case .toolCall(let call):
                var diff: LiveChat.Diff?
                if let first = call.edits.first {
                    diff = LiveChat.Diff(path: first.path, lines: call.edits.flatMap(\.lines))
                }
                return .tool(LiveChat.ToolCall(id: call.id, name: call.name, summary: call.summary, diff: diff, plan: call.plan))
            case .toolResult(let result):
                return .result(callID: result.callID, output: LiveChat.cut(result.output), isError: result.isError)
            case .compacted: return .compacted
            case .turnEnd(let ms): return .turnEnd(durationMs: ms)
            case .error(let text, _): return .error(text)
            case .queue(.enqueued(let text, let shown)): return .queued(text, shown: shown)
            case .queue(.dequeued(let text)): return .unqueued(text)
            case .queue(.cleared): return .unqueuedAll
            case .unknown(let type?) where !type.hasPrefix("system:"): return .unknown(type)
            case .unknown, .usage, .quiet, .interrupt, .toolExit: return nil
            }
        }
    }

    /// The chat items the records give, with ids as LiveChat makes them.
    static func chatItems(_ lines: [(offset: Int, records: [AgentRecord])]) -> [LiveChat.Item] {
        lines.flatMap { line in
            chatKinds(line.records).enumerated().map { LiveChat.Item(id: "\(line.offset)#\($0.offset)", kind: $0.element) }
        }
    }

    // MARK: Same content as today

    @Test(arguments: [
        ("claude-full.jsonl", AgentFormat.claude),
        (AgentRecordGoldenTests.subagentSession + ".jsonl", .claude),
        (AgentRecordGoldenTests.subagentSession + "/subagents/agent-a1.jsonl", .claude),
        ("codex-full.jsonl", .codex),
        ("commandcode-full.jsonl", .commandCode),
    ])
    func recordsCarryTodaysChatItems(name: String, format: AgentFormat) throws {
        var reader = LiveChat.Reader(agent: format, masks: false)
        let today = reader.feed(try data(name))
        #expect(Self.chatItems(try decode(name, format)) == today)
    }

    @Test func theOldNamesAreTheFormat() {
        let chat: LiveChat.Agent = .commandCode
        let peek: AgentTranscript.Kind = .codex
        #expect(chat == AgentFormat.commandCode && peek == AgentFormat.codex)
        #expect(LiveChat.Agent(AgentKind.claude) == .claude && LiveChat.Agent(AgentKind.codex) == .codex)
        #expect(AgentTranscript.Kind(agent: "Claude Code") == .claude && AgentTranscript.Kind(agent: "commandCode") == nil)
    }

    // MARK: What today's readers drop

    @Test func claudeStructuredPatchAndFileAction() throws {
        let results = try kinds("claude-full.jsonl", .claude).compactMap { (kind: AgentRecord.Kind) -> AgentRecord.ToolResult? in
            if case .toolResult(let result) = kind { return result }
            return nil
        }
        let edit = try #require(results.first { $0.callID == "toolu_02" })
        #expect(edit.filePath == "/work/demo/login.test.ts" && edit.fileAction == nil)
        #expect(edit.patch == [AgentRecord.Hunk(oldStart: 10, oldLines: 3, newStart: 10, newLines: 3, lines: [
            "-  expect(page).toBe('/home')", "+  expect(page).toBe('/dashboard')", "   expect(status).toBe(200)", "   done()",
        ])])
        #expect(edit.patch?.first.map { [$0.added, $0.removed] } == [1, 1])
        let write = try #require(results.first { $0.callID == "toolu_03" })
        #expect(write.fileAction == .update && write.patch?.first.map { [$0.added, $0.removed] } == [1, 1])
        // The whole output, not cut.
        let long = try #require(results.first { $0.callID == "toolu_04" })
        #expect(long.isError && long.output.count > LiveChat.outputLimit && long.output.hasSuffix("FAIL: 1 of 3001 tests failed"))
        #expect(!long.rejected && !long.interrupted)
        let rejected = try #require(results.first { $0.callID == "toolu_05" })
        #expect(rejected.rejected && rejected.isError)
        let task = try #require(results.first { $0.callID == "toolu_06" })
        #expect(task.agentID == "a1" && !task.background)
        let background = try #require(results.first { $0.callID == "toolu_07" })
        #expect(background.agentID == "a2" && background.background)
    }

    @Test func claudeQuietRecordsInterruptAndImages() throws {
        let kinds = try kinds("claude-full.jsonl", .claude)
        let quiet = kinds.compactMap { (kind: AgentRecord.Kind) -> AgentRecord.Quiet? in
            if case .quiet(let quiet) = kind { return quiet }
            return nil
        }
        #expect(quiet == [
            AgentRecord.Quiet(.commandOutput, "Total cost: $0.12\nTotal duration: 2m 3s"),
            AgentRecord.Quiet(.commandOutput, "README.md\nsrc"),
            AgentRecord.Quiet(.notification, "Agent \"Watch the build\" completed"),
            AgentRecord.Quiet(.recap, "While you were away the flaky test was found."),
            AgentRecord.Quiet(.info, "Auto-update installed version 2.1.91."),
            AgentRecord.Quiet(.hookError, "make lint exited with code 1"),
        ])
        #expect(kinds.filter { $0 == .interrupt }.count == 1)
        #expect(kinds.contains(.error("API Error: Rate limit reached. Resets at 3pm.", rateLimit: true)))
        let png = AgentRecord.Image(mediaType: "image/png", base64: "iVBORw0KGgo=")
        #expect(kinds.contains(.prompt(.init(text: "What is wrong in this screenshot?", images: [png]))))
        #expect(kinds.contains(.prompt(.init(text: "", images: [png]))))
        let call = kinds.compactMap { (kind: AgentRecord.Kind) -> AgentRecord.ToolCall? in
            if case .toolCall(let call) = kind, call.id == "toolu_07" { return call }
            return nil
        }.first
        #expect(call?.background == true)
    }

    @Test func claudeSidechainRecordsAreKeptWithTheirOwner() throws {
        let full = try decode("claude-full.jsonl", .claude).flatMap(\.records)
        let side = full.filter(\.isSidechain)
        #expect(side.map(\.kind).first == .text("Searching the login tests."))
        #expect(side.allSatisfy { $0.agentID == "a1" })
        let sub = try decode(AgentRecordGoldenTests.subagentSession + "/subagents/agent-a1.jsonl", .claude).flatMap(\.records)
        #expect(!sub.isEmpty && sub.allSatisfy { $0.isSidechain && $0.agentID == "a1" })
        #expect(sub.map(\.kind).contains(.text("config.json is read in src/config.ts.")))
    }

    @Test func claudeUsageOnEveryAssistantRecord() throws {
        let usages = try decode("claude-full.jsonl", .claude).flatMap(\.records).compactMap { (record: AgentRecord) -> AgentRecord.Usage? in
            if case .usage(let usage) = record.kind, !record.isSidechain { return usage }
            return nil
        }
        let last = try #require(usages.last)
        #expect(last.messageID == "msg_08" && last.model == "claude-opus-4-5")
        #expect(last.last == AgentRecord.Tokens(input: 6, cacheRead: 1800, cacheWritten: 60, output: 50))
        // Usage comes after the record's conversation, so the conversation's records keep their indexes.
        for line in try decode("claude-full.jsonl", .claude) {
            if let index = line.records.firstIndex(where: { if case .usage = $0.kind { return true } else { return false } }) {
                #expect(index == line.records.count - 1)
            }
        }
    }

    @Test func codexExitCodesPatchesAndInterrupt() throws {
        let kinds = try kinds("codex-full.jsonl", .codex)
        let exits = kinds.compactMap { (kind: AgentRecord.Kind) -> String? in
            if case .toolResult(let result) = kind { return "\(result.callID ?? "-")=\(result.exitCode.map(String.init) ?? "nil")" }
            if case .toolExit(let id, let code) = kind { return "\(id) exit \(code)" }
            return nil
        }
        #expect(exits == ["call_1=1", "call_2=0", "call_3=nil", "call_3 exit 1"])
        let patch = kinds.compactMap { (kind: AgentRecord.Kind) -> AgentRecord.ToolCall? in
            if case .toolCall(let call) = kind, call.name == "apply_patch" { return call }
            return nil
        }.first
        #expect(patch?.edits == [
            AgentRecord.Edit(path: "src/a.ts", lines: ["-export const a = 1", "+export const a = 2"], action: .update),
            AgentRecord.Edit(path: "src/b.ts", lines: ["-export const b = 1", "+export const b = 2"], action: .update),
            AgentRecord.Edit(path: "src/c.ts", lines: ["+export const c = 3"], action: .add),
        ])
        #expect(kinds.contains(.interrupt))
        let usage = kinds.compactMap { (kind: AgentRecord.Kind) -> AgentRecord.Usage? in
            if case .usage(let usage) = kind { return usage }
            return nil
        }
        #expect(usage.count == 2)
        #expect(usage.last?.total == AgentRecord.Tokens(input: 3000, cacheRead: 6000, cacheWritten: 0, output: 700))
        #expect(usage.last?.last == AgentRecord.Tokens(input: 1000, cacheRead: 3000, cacheWritten: 0, output: 300))
        #expect(usage.last?.window == 258_400 && usage.last?.lastTotal == 4300 && usage.last?.limits.count == 2)
    }

    @Test func codexPlainTextExitCodes() {
        #expect(AgentRecordDecoder.codexExitCode("Exit code: 2\nWall time: 1s\nOutput:\nboom") == 2)
        #expect(AgentRecordDecoder.codexExitCode("the process exited with code 127") == 127)
        #expect(AgentRecordDecoder.codexExitCode("all good") == nil)
        #expect(AgentRecordDecoder.codexExitCode(#"{"output":"x","metadata":{"exit_code":0}}"#) == 0)
    }

    @Test func commandCodeUsage() throws {
        let usage = try kinds("commandcode-full.jsonl", .commandCode).compactMap { (kind: AgentRecord.Kind) -> AgentRecord.Usage? in
            if case .usage(let usage) = kind { return usage }
            return nil
        }
        #expect(usage.map(\.messageID) == ["m2", "m4", "m6"])
        #expect(usage.last?.model == "cc-model" && usage.last?.last == AgentRecord.Tokens(input: 14, cacheRead: 0, cacheWritten: 0, output: 7))
    }

    // MARK: Lines that do not read

    @Test func aMalformedLineIsOneUnknownRecord() {
        for format in AgentFormat.allCases {
            #expect(AgentRecordDecoder.records(line: Data("{\"type\":\"user\",\"mess".utf8), format: format) == [AgentRecord(.unknown(nil))])
            #expect(AgentRecordDecoder.records(line: Data("[1,2]".utf8), format: format) == [AgentRecord(.unknown(nil))])
            #expect(AgentRecordDecoder.records(line: Data(), format: format).isEmpty)
        }
        // Fields of the wrong type give what they can, never a crash.
        let odd = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":7,"input":"x"}],"usage":{"input_tokens":true}}}"#
        let records = AgentRecordDecoder.records(line: Data(odd.utf8), format: .claude)
        #expect(records.map(\.kind) == [
            .toolCall(AgentRecord.ToolCall(id: nil, name: "tool", summary: "")),
            .usage(AgentRecord.Usage(last: AgentRecord.Tokens(input: 0, cacheRead: 0, cacheWritten: 0, output: 0))),
        ])
    }

    // MARK: Where Peek's Codex reading and the chat's differed

    @Test func codexBareItemsOfOlderRolloutsAreRead() {
        // Peek read these; the chat called them unknown. Peek is right: they are the conversation.
        let user = #"{"type":"message","role":"user","content":[{"type":"input_text","text":"Old prompt"}]}"#
        let call = #"{"type":"function_call","name":"shell","call_id":"c9","arguments":"{\"command\":[\"ls\"]}"}"#
        #expect(AgentRecordDecoder.records(line: Data(user.utf8), format: .codex).map(\.kind) == [.prompt(.init(text: "Old prompt"))])
        #expect(AgentRecordDecoder.records(line: Data(call.utf8), format: .codex).map(\.kind)
            == [.toolCall(AgentRecord.ToolCall(id: "c9", name: "shell", summary: "ls"))])
        let roleOnly = #"{"role":"assistant","content":[{"type":"output_text","text":"Old answer"}]}"#
        #expect(AgentRecordDecoder.records(line: Data(roleOnly.utf8), format: .codex).map(\.kind) == [.text("Old answer")])
        // A wrapped record of a type not known stays unknown.
        #expect(AgentRecordDecoder.records(line: Data(#"{"type":"message","payload":{}}"#.utf8), format: .codex).map(\.kind) == [.unknown("message")])
    }

    @Test func codexTextPartsAreJoinedByNewlinesAsTheChatDoes() throws {
        // Peek joined a message's parts with nothing between; the chat with a newline, which keeps their words apart.
        let line = #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"First."},{"type":"output_text","text":"Second."}]}}"#
        #expect(AgentRecordDecoder.records(line: Data(line.utf8), format: .codex).map(\.kind) == [.text("First.\nSecond.")])
        // Peek reads the decoder's records now, so it keeps them apart too.
        #expect(AgentTranscript.turns(tail: Data(("cut\n" + line + "\n").utf8), kind: .codex)
            == [AgentTranscript.Turn(role: .agent, text: "First.\nSecond.")])
    }

    // MARK: Speed

    @Test func tenThousandLinesDecode() {
        let (data, _) = AgentRecordGoldenTests.longSession(pairs: 5000)
        let clock = ContinuousClock()
        var count = 0
        let elapsed = clock.measure {
            count = Self.decode(data, .claude).reduce(0) { $0 + $1.records.count }
        }
        // Each prompt one record, each answer its text and its usage. U13 asserts the time budget.
        #expect(count == 15_000)
        print("AgentRecordDecoder: 10,000 lines in \(elapsed)")
    }
}
