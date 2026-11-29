import Foundation
import Testing
@testable import NextTermCore

/// What the four readers of an agent's own files give today (plan 050 U1), pinned before they are merged into one
/// decoder: the live chat's items (LiveChat), Peek's turns (AgentTranscript), the usage line (AgentUsage) and the budget
/// total (TokenSpend). The fixtures in Fixtures/transcripts are synthetic, written in the shapes Claude Code, Codex and
/// Command Code write (key names checked against real files, no content from any). Each value the research report calls
/// wrong is a known issue here, expecting the right value: the unit that fixes it turns it into a plain expectation.
@Suite struct AgentRecordGoldenTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/transcripts")
    static let subagentSession = "claude-subagent/0a1b2c3d-0000-4000-8000-000000000002"

    func data(_ name: String) throws -> Data { try Data(contentsOf: Self.fixtures.appendingPathComponent(name)) }

    func items(_ name: String, _ agent: LiveChat.Agent) throws -> [LiveChat.Item] {
        var reader = LiveChat.Reader(agent: agent, masks: false)
        return reader.feed(try data(name))
    }

    /// One line per item: its kind and the words that matter. A diff shows its path only, a result its first line only:
    /// counts and whole outputs are checked on their own.
    static func render(_ kind: LiveChat.Kind) -> String {
        switch kind {
        case .user(let text, let images): return "user: " + text + (images.isEmpty ? "" : " (\(images.count) image)")
        case .images(let id, let images): return "images \(id ?? "-") \(images.count)"
        case .text(let text): return "text: " + text
        case .thinking(let text, _): return "thinking: " + text
        case .tool(let call):
            var line = "tool \(call.id ?? "-") \(call.name)(\(call.summary))"
            if let diff = call.diff { line += " diff " + diff.path }
            if let plan = call.plan { line += " plan \(plan.count)" }
            return line
        case .result(let id, let output, _):
            return "result \(id ?? "-"): " + (output.components(separatedBy: "\n").first ?? "")
        case .change(let id, let diff): return "change \(id ?? "-") \(diff.action?.rawValue ?? "-") " + diff.path
        case .ended(let id, .rejected): return "ended \(id ?? "-") rejected"
        case .ended(let id, .stopped): return "ended \(id ?? "-") stopped"
        case .ended(let id, .exit(let code)): return "ended \(id ?? "-") exit \(code)"
        case .interrupted: return "interrupted"
        case .compacted: return "compacted"
        case .quiet(let quiet): return "quiet \(quiet.kind.rawValue): " + (quiet.text.components(separatedBy: "\n").first ?? "")
        case .turnEnd(let ms): return "turn end \(ms.map(String.init) ?? "-")"
        case .error(let text): return "error: " + text
        case .queued(_, let shown): return "queued shown=\(shown)"
        case .unqueued(let text): return "unqueued \(text ?? "oldest")"
        case .unqueuedAll: return "unqueued all"
        case .hidden: return "hidden"
        case .launched(let id, let task, let background): return "launched \(id ?? "-") \(task ?? "-") background=\(background)"
        case .taskEnded(let end): return "task ended \(end.taskID ?? "-"): " + end.summary
        }
    }

    /// Every string the blocks hold, whatever their shape: what the chat can show.
    static func strings(_ value: Any) -> [String] {
        if let string = value as? String { return [string] }
        return Mirror(reflecting: value).children.flatMap { strings($0.value) }
    }

    static func shown(_ items: [LiveChat.Item]) -> String {
        strings(LiveChat.blocks(items)).joined(separator: "\n")
    }

    static func tool(_ blocks: [ChatBlock], _ id: String) -> ChatTool? {
        for block in blocks { if case .tool(let tool) = block.content, tool.callID == id { return tool } }
        return nil
    }

    static func changes(_ blocks: [ChatBlock], _ id: String) -> [ChatChange] {
        blocks.compactMap { (block: ChatBlock) -> ChatChange? in
            if case .change(let change) = block.content, change.toolID == id { return change }
            return nil
        }
    }

    // MARK: Claude Code

    @Test func claudeChatItemsInOrder() throws {
        let items = try items("claude-full.jsonl", .claude)
        #expect(items.map { ($0.isMain ? "" : "sub \($0.ownerAgent ?? "-") ") + Self.render($0.kind) } == [
            "user: Fix the failing login test",
            "thinking: Read the test before changing it.",
            "text: I'll read the test first.",
            "tool toolu_01 Read(/work/demo/login.test.ts)",
            "result toolu_01: 1\texpect(page).toBe('/home')",
            "text: The redirect target changed.",
            "tool toolu_02 Edit(/work/demo/login.test.ts) diff /work/demo/login.test.ts",
            "result toolu_02: The file /work/demo/login.test.ts has been updated successfully.",
            "change toolu_02 update /work/demo/login.test.ts",
            "tool toolu_03 Write(/work/demo/config.json) diff /work/demo/config.json",
            "result toolu_03: The file /work/demo/config.json has been updated successfully.",
            "change toolu_03 update /work/demo/config.json",
            "tool toolu_04 Bash(npm test)",
            "result toolu_04: ok 1 - login case 1 passes",
            "tool toolu_05 Bash(rm -rf build)",
            "result toolu_05: The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed.",
            "ended toolu_05 rejected",
            "interrupted",
            "user: Use a subagent to find the flaky test",
            "tool toolu_06 Task(Find the flaky test)",
            "sub a1 text: Searching the login tests.",
            "result toolu_06: Found it: login.test.ts line 12 races the timer.",
            "launched toolu_06 a1 background=false",
            "tool toolu_07 Task(Watch the build)",
            "result toolu_07: Async agent launched successfully. agentId: a2",
            "launched toolu_07 a2 background=true",
            "quiet commandOutput: Total cost: $0.12",
            "user: ! ls",
            "quiet commandOutput: README.md",
            "queued shown=false",
            "unqueued oldest",
            "task ended a2: Agent \"Watch the build\" completed",
            "quiet recap: While you were away the flaky test was found.",
            "quiet info: Auto-update installed version 2.1.91.",
            "quiet hookError: Hook error: make lint exited with code 1",
            "quiet rateLimit: API Error: Rate limit reached. Resets at 3pm.",
            "compacted",
            "user: What is wrong in this screenshot? (1 image)",
            "user:  (1 image)",
            "text: The screenshot shows a 404 page.",
            "turn end 5000",
            "hidden",
        ])
        // Ids are where each line starts, the same on every read.
        #expect(items.first?.id == "277#0")
        var again = LiveChat.Reader(agent: .claude, masks: false)
        #expect(again.feed(try data("claude-full.jsonl")).map(\.id) == items.map(\.id))
    }

    @Test func claudeResultsFailWhenTheAgentSaysSo() throws {
        let items = try items("claude-full.jsonl", .claude)
        var errors: [String: Bool] = [:]
        for item in items { if case .result(let id?, _, let isError) = item.kind { errors[id] = isError } }
        #expect(errors == ["toolu_01": false, "toolu_02": false, "toolu_03": false, "toolu_04": true, "toolu_05": true,
                           "toolu_06": false, "toolu_07": false])
        let blocks = LiveChat.blocks(items)
        #expect(Self.tool(blocks, "toolu_04")?.status == .failed)
        #expect(Self.tool(blocks, "toolu_01")?.status == .completed)
    }

    @Test func claudeLongOutputIsKeptWhole() throws {
        let items = try items("claude-full.jsonl", .claude)
        let output = items.compactMap { (item: LiveChat.Item) -> String? in
            if case .result("toolu_04", let output, _) = item.kind { return output }
            return nil
        }.first ?? ""
        #expect(output.hasPrefix("ok 1 - login case 1 passes"))
        #expect(output.hasSuffix("FAIL: 1 of 3001 tests failed"))
    }

    @Test func claudeChangeCountsComeFromTheStructuredPatch() throws {
        let blocks = LiveChat.blocks(try items("claude-full.jsonl", .claude))
        let edit = Self.changes(blocks, "toolu_02")
        let write = Self.changes(blocks, "toolu_03")
        #expect(edit.map(\.path) == ["/work/demo/login.test.ts"] && write.map(\.path) == ["/work/demo/config.json"])
        #expect(edit.first.map { [$0.added, $0.removed] } == [1, 1])
        #expect(write.first?.created == false)
        #expect(write.first.map { [$0.added, $0.removed] } == [1, 1])
    }

    @Test func claudeRejectionIsNotAFailure() throws {
        let blocks = LiveChat.blocks(try items("claude-full.jsonl", .claude))
        #expect(Self.tool(blocks, "toolu_05")?.status == .rejected)
    }

    @Test func claudeQuietRecordsReachTheChat() throws {
        let shown = Self.shown(try items("claude-full.jsonl", .claude))
        #expect(shown.contains("Compacted"))
        #expect(shown.contains("API Error: Rate limit reached. Resets at 3pm."))
        // Each of these the terminal shows, and the chat shows as a quiet row.
        let quiet: [(what: String, words: String)] = [
            ("a slash command's output", "Total cost: $0.12"),
            ("a ! command's output", "README.md"),
            ("a background task's end", "1 background task ended\nWatch the build"),
            ("a recap", "While you were away the flaky test was found."),
            ("an informational notice", "Auto-update installed version 2.1.91."),
            ("a hook's error", "make lint exited with code 1"),
        ]
        for (what, words) in quiet {
            #expect(shown.contains(words), "the chat shows \(what)")
        }
    }

    @Test func claudeSubagentRunsAreShown() throws {
        // A sidechain record in the session's own file is its Task's.
        let full = Self.shown(try items("claude-full.jsonl", .claude))
        #expect(full.contains("Searching the login tests."))
        let main = try items(Self.subagentSession + ".jsonl", .claude)
        #expect(main.map { Self.render($0.kind) } == [
            "user: Ask a subagent where the config is read",
            "tool toolu_21 Task(Find the config reader)",
            "result toolu_21: config.json is read in src/config.ts.",
            "launched toolu_21 a1 background=false",
            "text: The config is read in src/config.ts.",
            "turn end 4000",
        ])
        // The subagent's own file is read beside the session's, its items the Task's.
        let path = Self.fixtures.appendingPathComponent(Self.subagentSession + ".jsonl").path
        guard let subagent = LiveChat.subagents(ofSession: path).first else { Issue.record("no subagent file"); return }
        var reader = LiveChat.Reader(agent: .claude, masks: false, subagent: subagent)
        let sub = reader.feed(try data(Self.subagentSession + "/subagents/agent-a1.jsonl"))
        #expect(!sub.isEmpty && sub.allSatisfy { !$0.isMain })
        #expect(Self.shown(main + sub).contains("Searching for config.json."))
    }

    @Test func claudeImagesAreKeptNotWords() throws {
        let kinds = try items("claude-full.jsonl", .claude).map(\.kind)
        // Plan 050 U26: the pictures go with the prompt; an image alone is no words, never "[Image]".
        let prompts = kinds.compactMap { (kind: LiveChat.Kind) -> (String, Int)? in
            if case .user(let text, let images) = kind, !images.isEmpty { return (text, images.count) }
            return nil
        }
        #expect(prompts.map(\.0) == ["What is wrong in this screenshot?", ""] && prompts.allSatisfy { $0.1 == 1 })
        #expect(!kinds.contains(.user("[Image]")))
    }

    @Test func claudePeekTurns() throws {
        let turns = try #require(AgentTranscript.turns(tail: Data("cut\n".utf8) + (try data("claude-full.jsonl")), kind: .claude))
        #expect(turns == [
            AgentTranscript.Turn(role: .user, text: "Fix the failing login test"),
            AgentTranscript.Turn(role: .agent, text: "I'll read the test first.", tools: 1),
            AgentTranscript.Turn(role: .agent, text: "The redirect target changed.", tools: 4),
            AgentTranscript.Turn(role: .user, text: "Use a subagent to find the flaky test"),
            AgentTranscript.Turn(role: .agent, text: "", tools: 2),
            AgentTranscript.Turn(role: .user, text: "! ls"),
            AgentTranscript.Turn(role: .agent, text: "API Error: Rate limit reached. Resets at 3pm."),
            AgentTranscript.Turn(role: .user, text: "What is wrong in this screenshot?"),
            AgentTranscript.Turn(role: .agent, text: "The screenshot shows a 404 page."),
        ])
        #expect(AgentTranscript.text(turns, agent: "claude", mask: .empty) == """
            You: Fix the failing login test

            claude: I'll read the test first.  (ran 1 tool)

            claude: The redirect target changed.  (ran 4 tools)

            You: Use a subagent to find the flaky test

            claude ran 2 tools

            You: ! ls

            claude: API Error: Rate limit reached. Resets at 3pm.

            You: What is wrong in this screenshot?

            claude: The screenshot shows a 404 page.
            """)
        // Peek's last answer and last question.
        #expect(turns.last { $0.role == .agent }?.text == "The screenshot shows a 404 page.")
        #expect(turns.last { $0.role == .user }?.text == "What is wrong in this screenshot?")
    }

    @Test func claudeUsageIsTheLastRequest() throws {
        let usage = AgentUsage.read(tail: try data("claude-full.jsonl"), kind: .claude)
        #expect(usage == AgentUsage(used: 1866, window: 200_000, model: "claude-opus-4-5",
                                    breakdown: .init(input: 6, cacheRead: 1800, cacheWritten: 60, output: 50)))
        let main = AgentUsage.read(tail: try data(Self.subagentSession + ".jsonl"), kind: .claude)
        #expect(main?.used == 633 && main?.window == 200_000)
        #expect(AgentUsage.read(tail: try data(Self.subagentSession + "/subagents/agent-a1.jsonl"), kind: .claude) == nil)
    }

    @Test func claudeSpendCountsEachMessageOnceWithoutCacheReads() throws {
        // msg_01..msg_08 (130 + 85 + 69 + 48 + 48 + 62 + 52 + 116), the sidechain's msg_s1 (1,800), the error's 0:
        // input, cache writes and output, each message once though its usage repeats on every record of it.
        var spend = TokenSpend(kind: .claude)
        spend.feed(try data("claude-full.jsonl"))
        #expect(spend.total == 2410)
        var main = TokenSpend(kind: .claude)
        main.feed(try data(Self.subagentSession + ".jsonl"))
        #expect(main.total == 105)
        var sub = TokenSpend(kind: .claude)
        sub.feed(try data(Self.subagentSession + "/subagents/agent-a1.jsonl"))
        #expect(sub.total == 1440)
        // Fed in pieces, the same.
        let bytes = [UInt8](try data("claude-full.jsonl"))
        var pieces = TokenSpend(kind: .claude)
        var at = 0
        while at < bytes.count {
            let end = min(bytes.count, at + 777)
            pieces.feed(Data(Array(bytes[at..<end])))
            at = end
        }
        #expect(pieces.total == 2410)
    }

    // MARK: Codex

    @Test func codexChatItemsInOrder() throws {
        let items = try items("codex-full.jsonl", .codex)
        #expect(items.map { Self.render($0.kind) } == [
            "user: Make the build pass",
            "thinking: Checking the build first.",
            "tool call_1 shell(bash -lc npm run build)",
            "result call_1: {\"output\": \"src/a.ts(1,7): error TS2322: Type 'number' is not assignable.\\n\", \"metadata\": {\"exit_code\": 1, \"duration_seconds\": 1.2}}",
            "tool call_2 apply_patch(src/a.ts) diff src/a.ts",
            "result call_2: {\"output\": \"Success. Updated the following files:\\nM src/a.ts\\nM src/b.ts\\nA src/c.ts\\n\", \"metadata\": {\"exit_code\": 0, \"duration_seconds\": 0.0}}",
            "tool call_3 exec(await shell(\"npm test\"))",
            "result call_3: Script failed",
            "ended call_3 exit 1",
            "text: The build passes now.",
            "turn end 8000",
            "user: Run the tests again",
            "tool call_4 shell(bash -lc npm test)",
            "interrupted",
            "compacted",
            "hidden",
        ])
    }

    @Test func codexFailuresShowAsFailed() throws {
        let blocks = LiveChat.blocks(try items("codex-full.jsonl", .codex))
        #expect(Self.tool(blocks, "call_2")?.status == .completed)
        #expect(Self.tool(blocks, "call_1")?.status == .failed)
        #expect(Self.tool(blocks, "call_3")?.status == .failed)
    }

    @Test func codexPatchIsOneRowPerFile() throws {
        let blocks = LiveChat.blocks(try items("codex-full.jsonl", .codex))
        let changes = Self.changes(blocks, "call_2")
        #expect(changes.map(\.path) == ["src/a.ts", "src/b.ts", "src/c.ts"])
    }

    @Test func codexInterruptStopsTheOpenRow() throws {
        let items = try items("codex-full.jsonl", .codex)
        // The turn the user stopped: its shell call has no result, and turn_aborted ends it.
        let blocks = LiveChat.blocks(items)
        #expect(Self.tool(blocks, "call_4")?.status == .stopped)
        #expect(blocks.filter { $0.content == .quiet(.stopped) }.count == 1)
    }

    @Test func codexPeekTurns() throws {
        let turns = try #require(AgentTranscript.turns(tail: Data("cut\n".utf8) + (try data("codex-full.jsonl")), kind: .codex))
        #expect(turns == [
            AgentTranscript.Turn(role: .user, text: "Make the build pass"),
            AgentTranscript.Turn(role: .agent, text: "The build passes now.", tools: 3),
            AgentTranscript.Turn(role: .user, text: "Run the tests again"),
            AgentTranscript.Turn(role: .agent, text: "", tools: 1),
        ])
        #expect(AgentTranscript.text(turns, agent: "codex", mask: .empty) == """
            You: Make the build pass

            codex: The build passes now.  (ran 3 tools)

            You: Run the tests again

            codex ran 1 tool
            """)
    }

    @Test func codexUsageIsTheLastTokenCount() throws {
        let usage = AgentUsage.read(tail: try data("codex-full.jsonl"), kind: .codex)
        #expect(usage == AgentUsage(used: 4300, window: 258_400, limits: [
            .init(minutes: 300, usedPercent: 12.5, resetsAt: Date(timeIntervalSince1970: 1_767_232_800)),
            .init(minutes: 10080, usedPercent: 40, resetsAt: Date(timeIntervalSince1970: 1_767_600_000)),
        ], breakdown: .init(input: 1000, cacheRead: 3000, cacheWritten: 0, output: 300)))
    }

    @Test func codexSpendIsTheLastRunningTotalNotASum() throws {
        // The second token_count's total_token_usage: (9,000 - 6,000 cached) + 700. The first is not added to it.
        var spend = TokenSpend(kind: .codex)
        spend.feed(try data("codex-full.jsonl"))
        #expect(spend.total == 3700)
    }

    // MARK: Command Code

    @Test func commandCodeChatItemsInOrder() throws {
        let items = try items("commandcode-full.jsonl", .commandCode)
        #expect(items.map { Self.render($0.kind) } == [
            "user: Rename the helper",
            "thinking: Find every use first.",
            "text: Renaming it now.",
            "tool cc_t1 edit_file(/work/demo/util.ts) diff /work/demo/util.ts",
            "result cc_t1: Edited /work/demo/util.ts",
            "tool cc_t2 run_command(npm test)",
            "result cc_t2: Exit code 1",
            "text: Two tests still fail.",
            "hidden",
        ])
        // One record's blocks share its line, told apart by their index.
        #expect(items.dropFirst().prefix(3).map(\.id) == ["285#0", "285#1", "285#2"])
        let change = Self.changes(LiveChat.blocks(items), "cc_t1")
        #expect(change.map { [$0.added, $0.removed] } == [[1, 1]])
    }

    // MARK: A long session

    /// A session of over 1 MB, made here: prompts and answers, each answer's usage 2 tokens.
    static func longSession(pairs: Int) -> (data: Data, offsets: [Int]) {
        var text = ""
        var offsets: [Int] = []
        let padding = String(repeating: "x", count: 200)
        for index in 0..<pairs {
            offsets.append(text.utf8.count)
            text += #"{"type":"user","message":{"role":"user","content":"Prompt \#(index)"},"uuid":"u\#(index)"}"# + "\n"
            offsets.append(text.utf8.count)
            text += #"{"type":"assistant","message":{"id":"m\#(index)","role":"assistant","model":"claude-opus-4-5","content":[{"type":"text","text":"Answer \#(index) \#(padding)"}],"usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":50,"output_tokens":1}},"uuid":"a\#(index)"}"# + "\n"
        }
        return (Data(text.utf8), offsets)
    }

    @Test func overOneMegabyteTheChatStartsAfterTheCutAndTheBudgetFromTheStart() {
        let pairs = 4000
        let (data, offsets) = Self.longSession(pairs: pairs)
        #expect(data.count > LiveChat.startBytes)
        let start = LiveChat.Reader.start(size: data.count)
        #expect(start == data.count - LiveChat.startBytes)
        var reader = LiveChat.Reader(agent: .claude, start: start, masks: false)
        let items = reader.feed(data.subdata(in: start..<data.count))
        // Only the lines that start after the cut: the one it falls in is dropped, never read in part.
        let whole = offsets.filter { $0 > start }
        #expect(items.map(\.id) == whole.map { "\($0)#0" })
        let first = items.first
        let words: Set<String> = Set((0..<pairs).flatMap { (index: Int) -> [String] in ["user: Prompt \(index)", "text: Answer \(index) " + String(repeating: "x", count: 200)] })
        #expect(first.map { words.contains(Self.render($0.kind)) } == true)
        #expect(items.allSatisfy { words.contains(Self.render($0.kind)) })
        // The budget reads from byte 0: every answer, cache reads apart.
        var spend = TokenSpend(kind: .claude)
        spend.feed(data)
        #expect(spend.total == pairs * 2)
        // Usage reads the tail's last answer.
        #expect(AgentUsage.read(tail: data.suffix(AgentTranscript.tailBytes), kind: .claude)?.used == 51)
    }
}
