import Foundation
import Testing
@testable import NextTermCore

/// The live chat's readers (plan 041 U1), on made-up lines in each agent's shape.
@Suite struct LiveChatTests {
    private func line(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func read(_ lines: [String], _ agent: LiveChat.Agent, masks: Bool = false) -> [LiveChat.Kind] {
        var reader = LiveChat.Reader(agent: agent, masks: masks)
        return reader.feed(Data((lines.joined(separator: "\n") + "\n").utf8)).map(\.kind)
    }

    @Test func claudeTurnsReadAsPromptThinkingToolResultTextAndEnd() {
        let kinds = read([
            line(["type": "permission-mode", "permissionMode": "default"]),
            line(["type": "mode", "mode": "x"]),
            line(["type": "atis-latch", "atis": true]),
            line(["type": "session-owner", "accountUuid": "a"]),
            line(["type": "user", "message": ["role": "user", "content": "Fix the login test"]]),
            line(["type": "user", "isMeta": true, "message": ["role": "user", "content": "<local-command-caveat>x</local-command-caveat>"]]),
            line(["type": "assistant", "message": ["content": [["type": "thinking", "thinking": "Look at the test first."]]]]),
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "npm test\nmore"]]]]]),
            line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "1 failing", "is_error": true]]]]),
            line(["type": "assistant", "message": ["content": [["type": "text", "text": "The redirect loops."]]]]),
            line(["type": "system", "subtype": "turn_duration", "durationMs": 4200]),
            line(["type": "assistant", "isSidechain": true, "message": ["content": [["type": "text", "text": "a subagent's"]]]]),
            line(["type": "brand-new-record", "x": 1]),
        ], .claude)
        #expect(kinds == [
            .user("Fix the login test"),
            .thinking("Look at the test first."),
            .tool(LiveChat.ToolCall(id: "t1", name: "Bash", summary: "npm test")),
            .result(callID: "t1", output: "1 failing", isError: true),
            .text("The redirect loops."),
            .turnEnd(durationMs: 4200),
            .hidden,
        ])
    }

    @Test func editsWritesAndToDosBecomeDiffsAndPlans() {
        let kinds = read([
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "e", "name": "Edit",
                                                                "input": ["file_path": "/p/a.swift", "old_string": "a\nb", "new_string": "c"]]]]]),
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "w", "name": "Write",
                                                                "input": ["file_path": "/p/new.md", "content": "one\ntwo"]]]]]),
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "p", "name": "TodoWrite",
                                                                "input": ["todos": [["content": "Read", "status": "completed"],
                                                                                    ["content": "Fix", "status": "in_progress"],
                                                                                    ["content": "Test", "status": "pending"]]]]]]]),
        ], .claude)
        guard kinds.count == 3, case .tool(let edit) = kinds[0], case .tool(let write) = kinds[1], case .tool(let plan) = kinds[2] else {
            Issue.record("\(kinds)")
            return
        }
        #expect(edit.diff == LiveChat.Diff(path: "/p/a.swift", lines: ["-a", "-b", "+c"], action: .update))
        #expect(edit.diff?.added == 1 && edit.diff?.removed == 2)
        #expect(write.diff == LiveChat.Diff(path: "/p/new.md", lines: ["+one", "+two"]))
        #expect(plan.plan?.map(\.status) == [.done, .active, .pending])
    }

    @Test func codexRolloutReadsMessagesReasoningCallsPatchesAndTheEnd() {
        let kinds = read([
            line(["type": "session_meta", "payload": ["id": "x"]]),
            line(["type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "<environment_context>cwd</environment_context>"]]]]),
            line(["type": "response_item", "payload": ["type": "message", "role": "developer", "content": [["type": "input_text", "text": "rules"]]]]),
            line(["type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Add rate limits"]]]]),
            line(["type": "response_item", "payload": ["type": "reasoning", "summary": [["type": "summary_text", "text": "Plan it."]]]]),
            line(["type": "response_item", "payload": ["type": "function_call", "name": "shell", "call_id": "c1",
                                                      "arguments": "{\"command\":[\"rg\",\"limit\"]}"]]),
            line(["type": "response_item", "payload": ["type": "function_call_output", "call_id": "c1", "output": "none"]]),
            line(["type": "response_item", "payload": ["type": "custom_tool_call", "name": "apply_patch", "call_id": "c2",
                                                      "input": "*** Begin Patch\n*** Update File: src/a.ts\n@@\n-old\n+new\n*** End Patch"]]),
            line(["type": "response_item", "payload": ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "Added a token bucket."]]]]),
            line(["type": "event_msg", "payload": ["type": "token_count"]]),
            line(["type": "event_msg", "payload": ["type": "task_complete", "duration_ms": 900]]),
            line(["type": "compacted", "payload": ["message": "x"]]),
        ], .codex)
        #expect(kinds.count == 8)
        #expect(kinds[0] == .user("Add rate limits"))
        #expect(kinds[1] == .thinking("Plan it."))
        #expect(kinds[2] == .tool(LiveChat.ToolCall(id: "c1", name: "shell", summary: "rg limit")))
        #expect(kinds[3] == .result(callID: "c1", output: "none", isError: false))
        if case .tool(let patch) = kinds[4] {
            #expect(patch.diff == LiveChat.Diff(path: "src/a.ts", lines: ["-old", "+new"], action: .update) && patch.summary == "src/a.ts")
        } else {
            Issue.record("\(kinds[4])")
        }
        #expect(kinds[5] == .text("Added a token bucket."))
        #expect(kinds[6] == .turnEnd(durationMs: 900))
        #expect(kinds[7] == .compacted)
    }

    @Test func commandCodeSessionsReadLikeAnthropicBlocks() {
        let kinds = read([
            line(["type": "session", "version": 3, "id": "s"]),
            line(["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Tidy the readme"]]]]),
            line(["type": "message", "message": ["role": "assistant", "content": [["type": "thinking", "thinking": "Read it."],
                                                                                  ["type": "tool_use", "id": "r", "name": "read_file", "input": ["file_path": "README.md"]]]]]),
            line(["type": "message", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "r", "content": [["type": "text", "text": "# Title"]]]]]]),
            line(["type": "message", "message": ["role": "assistant", "content": [["type": "text", "text": "Done."]]]]),
        ], .commandCode)
        #expect(kinds == [
            .user("Tidy the readme"),
            .thinking("Read it."),
            .tool(LiveChat.ToolCall(id: "r", name: "read_file", summary: "README.md")),
            .result(callID: "r", output: "# Title", isError: false),
            .text("Done."),
        ])
    }

    /// A line still being written waits; the ids are where each line starts, the same however the bytes arrive.
    @Test func aPartLineWaitsAndIdsAreTheLinesOffsets() {
        let first = line(["type": "user", "message": ["content": "one"]])
        let second = line(["type": "assistant", "message": ["content": [["type": "text", "text": "two"]]]])
        let bytes = Data((first + "\n" + second + "\n").utf8)
        var reader = LiveChat.Reader(agent: .claude, masks: false)
        let cut = first.utf8.count + 10
        let early = reader.feed(bytes.prefix(cut))
        let late = reader.feed(bytes.suffix(from: cut))
        #expect(early.map(\.id) == ["0#0"] && early.map(\.kind) == [.user("one")])
        #expect(late.map(\.id) == ["\(first.utf8.count + 1)#0"] && late.map(\.kind) == [.text("two")])
        #expect(reader.offset == bytes.count)
        var whole = LiveChat.Reader(agent: .claude, masks: false)
        #expect(whole.feed(bytes).map(\.id) == (early + late).map(\.id))
    }

    /// Read from inside a long file, the first (possibly cut) line is dropped.
    @Test func startedInsideAFileItDropsTheFirstLine() {
        let a = line(["type": "user", "message": ["content": "first"]])
        let b = line(["type": "user", "message": ["content": "second"]])
        let bytes = Data((a + "\n" + b + "\n").utf8)
        var reader = LiveChat.Reader(agent: .claude, start: 5, masks: false)
        #expect(reader.feed(bytes.suffix(from: 5)).map(\.kind) == [.user("second")])
        #expect(LiveChat.Reader.start(size: 10) == 0 && LiveChat.Reader.start(size: LiveChat.startBytes + 7) == 7)
    }

    @Test func keysInWhatIsShownAreMasked() {
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let kinds = read([
            line(["type": "user", "message": ["content": "my token is \(token) ok"]]),
            line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t", "content": "API_KEY=\(token)"]]]]),
        ], .claude, masks: true)
        let shown = kinds.map { "\($0)" }.joined()
        #expect(!shown.contains(token) && shown.contains(MCPRedaction.mask))
    }

    private func result(_ output: String) -> String? {
        let kinds = read([line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t",
                                                                          "content": output]]]])], .claude)
        guard case .result(_, let kept, _) = kinds.first else { return nil }
        return kept
    }

    /// AE1: a 90 KB output keeps its last line, and Show all draws it.
    @Test func longOutputsAreKeptWhole() throws {
        let lines: [String] = (1...3_000).map { "ok \($0) - case \($0) passes in 0.01s" } + ["FAIL: 1 of 3001 tests failed"]
        let output = lines.joined(separator: "\n")
        #expect(output.utf8.count > 90_000)
        let kept = try #require(result(output))
        #expect(kept == output)
        let tool = ChatTool(callID: "t", title: "Bash(swift test)", kind: "execute", status: .failed, output: kept, expanded: true)
        #expect(tool.shownOutput(all: false).capped)
        #expect(tool.shownOutput(all: true).lines.last == "FAIL: 1 of 3001 tests failed")
    }

    /// Past the memory guard (KTD6) an output keeps 64 KiB of its start and 448 KiB of its end, at line breaks, and
    /// says how many lines were not kept.
    @Test func hugeOutputsKeepTheirHeadAndTail() throws {
        let row = String(repeating: "x", count: 99) // 100 bytes with its line break
        let count = 20_000 // 2 MB
        let output = (1...count).map { (n: Int) -> String in String(format: "%07d", n) + row.dropFirst(7) }.joined(separator: "\n")
        let kept = try #require(result(output))
        let parts = kept.components(separatedBy: "\n")
        let gap = try #require(parts.firstIndex { $0.hasPrefix("\u{2026}") })
        let head = parts[..<gap], tail = parts[(gap + 1)...]
        #expect(head.count == 64 * 1024 / 100 && tail.count == 448 * 1024 / 100)
        #expect(head.first == String(format: "%07d", 1) + row.dropFirst(7) && tail.last == String(format: "%07d", count) + row.dropFirst(7))
        #expect(parts[gap] == "\u{2026} \(count - head.count - tail.count) lines not kept \u{2026}")
        #expect(kept.utf8.count <= AgentRecordDecoder.outputKeptBytes + 100)
        // Up to the guard, whole.
        let edge = String(repeating: "y", count: AgentRecordDecoder.outputKeptBytes)
        #expect(AgentRecordDecoder.kept(edge) == edge)
    }

    /// A Command Code tab's file: the resumed id's, else the newest written since the agent started in that folder.
    @Test func aCommandCodeTabsFileIsTheNewestOfItsFolderOrItsResumedOne() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-livechat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent(".commandcode/projects/p")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let folder = canonicalPath(home.path)
        func write(_ id: String, cwd: String, ago: TimeInterval) throws {
            let url = project.appendingPathComponent(id + ".jsonl")
            try (line(["type": "session", "id": id, "cwd": cwd]) + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: url.path)
        }
        try write("old", cwd: folder, ago: 3600)
        try write("new", cwd: folder, ago: 10)
        try write("elsewhere", cwd: "/somewhere/else", ago: 1)
        try "x".write(to: project.appendingPathComponent("new.checkpoints.jsonl"), atomically: true, encoding: .utf8)
        let since = Date().addingTimeInterval(-600)
        #expect(LiveChat.commandCodeFile(folder: folder, since: since, home: home.path)?.hasSuffix("/new.jsonl") == true)
        #expect(LiveChat.commandCodeFile(folder: folder, since: since, id: "old", home: home.path)?.hasSuffix("/old.jsonl") == true)
        #expect(LiveChat.commandCodeFile(folder: folder, since: Date().addingTimeInterval(5), home: home.path) == nil)
        #expect(LiveChat.commandCodeFile(folder: folder, since: since, id: "../x", home: home.path) == nil)
        // A second agent in the same folder: the file another tab follows is its own, so this one finds the next newest.
        let newest: String = project.appendingPathComponent("new.jsonl").path
        try write("mine", cwd: folder, ago: 60)
        #expect(LiveChat.commandCodeFile(folder: folder, since: since, taken: [newest], home: home.path)?.hasSuffix("/mine.jsonl") == true)
        #expect(LiveChat.commandCodeFile(folder: folder, since: since, taken: [newest, project.appendingPathComponent("mine.jsonl").path,
                                                                                project.appendingPathComponent("old.jsonl").path],
                                         home: home.path) == nil)
    }

    /// Two Command Code agents in one folder, one chat never opened: the look at every agent tab claims that tab's file
    /// without a feed, and the other's feed then finds its own; the claim stays the tab's however new the other's file.
    @Test func aCommandCodeTabWithoutAChatStillKeepsItsSession() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-claims-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent(".commandcode/projects/p")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let folder = canonicalPath(home.path)
        func write(_ id: String, ago: TimeInterval) throws -> String {
            let url = project.appendingPathComponent(id + ".jsonl")
            try (line(["type": "session", "id": id, "cwd": folder]) + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: url.path)
            return url.path
        }
        let since = Date().addingTimeInterval(-600)
        let claims = AgentSessionClaims()
        func find(_ taken: AgentSessionClaims.Taken) -> AgentSessionClaims.Session? {
            LiveChat.commandCodeFile(folder: folder, since: since, taken: taken.files, home: home.path).map(AgentSessionClaims.Session.file)
        }
        func holds(_ session: AgentSessionClaims.Session) -> Bool {
            if case .file(let path) = session { return isRegularFile(path) }
            return false
        }
        // Tab A (no chat) wrote first: the look claims its file.
        let a = try write("a", ago: 60)
        #expect(claims.settle("A", pid: 10, holds: holds, find: find) == .file(a))
        // Tab B's agent writes a newer file; A's claim holds, and B's feed finds its own, not A's.
        let b = try write("b", ago: 5)
        #expect(claims.settle("A", pid: 10, holds: holds, find: find) == .file(a))
        #expect(claims.find("B", pid: 20, find) == .file(b))
        // A writes again, now the folder's newest: B's feed still follows its own file.
        _ = try write("a", ago: 0)
        #expect(claims.find("B", pid: 20, find) == .file(b))
        #expect(claims.taken(except: "B").files == [a] && claims.taken(except: "A").files == [b])
        // Nothing found keeps the claim there was; a look that may not find yet only reads it.
        #expect(claims.find("B", pid: 20) { _ in nil } == nil && claims.session(of: "B", pid: 20) == .file(b))
        #expect(claims.settle("C", pid: 30, holds: holds, find: nil) == nil)
        // A new run of A's agent claims again; A's tab closed frees its file.
        #expect(claims.session(of: "A", pid: 11) == nil)
        claims.release("A")
        #expect(claims.find("B", pid: 20, find) == .file(a))
        claims.keep(only: [])
        #expect(claims.taken(except: "Z") == AgentSessionClaims.Taken())
    }

    /// Items as the renderer's blocks: a result goes into its call's row, a call with no result runs until a turn end,
    /// an edit is followed by its change and a to-do list by its plan.
    @Test func itemsBecomeBlocksWithResultsInTheirRows() {
        let items: [LiveChat.Item] = [
            .init(id: "1", kind: .user("Fix it")),
            .init(id: "2", kind: .thinking("Look.")),
            .init(id: "3", kind: .tool(.init(id: "a", name: "Bash", summary: "npm test"))),
            .init(id: "4", kind: .result(callID: "a", output: "1 failing", isError: true)),
            .init(id: "5", kind: .tool(.init(id: "b", name: "Edit", summary: "/p/a.swift",
                                             diff: .init(path: "/p/a.swift", lines: ["-a", "+b", "+c"])))),
            .init(id: "6", kind: .tool(.init(id: "c", name: "TodoWrite", summary: "", plan: [.init(text: "Fix", status: .active)]))),
            .init(id: "7", kind: .text("Fixed.")),
            .init(id: "8", kind: .turnEnd(durationMs: 4_200)),
            .init(id: "9", kind: .tool(.init(id: "d", name: "Read", summary: "x"))),
            .init(id: "10", kind: .hidden),
        ]
        let blocks = LiveChat.blocks(items, expanded: ["2"])
        #expect(blocks.map(\.id) == ["1", "2", "3", "5", "5#change#0", "6", "6#plan", "7", "8", "9", "hidden:10"])
        guard case .thought(let thought) = blocks[1].content, case .tool(let bash) = blocks[2].content,
              case .tool(let edit) = blocks[3].content, case .change(let change) = blocks[4].content,
              case .plan(let plan) = blocks[6].content, case .turnEnded(let words, _, _) = blocks[8].content,
              case .tool(let running) = blocks[9].content else {
            Issue.record("\(blocks)")
            return
        }
        #expect(!thought.folded)
        #expect(bash.title == "Bash(npm test)" && bash.kind == "execute" && bash.status == .failed && bash.output == "1 failing")
        #expect(edit.status == .completed && edit.kind == "edit")
        #expect(change.added == 2 && change.removed == 1 && change.path == "/p/a.swift")
        #expect(plan.map(\.status) == [.inProgress])
        #expect(words == "Done in 4\u{00A0}s")
        #expect(running.status == .inProgress && running.kind == "read")
    }

    /// A question the agent's own screen asks, as the chat's card: "always" needs the Mac, "No" is Esc's.
    @Test func aScreensQuestionBecomesACard() {
        let card = ChatDecision.from(question: "Do you want to proceed?", choices: ["Yes", "Yes, and don't ask again", "No"],
                                     highlighted: 0, escape: 2)
        #expect(card.choices.map(\.number) == [1, 2, 3])
        #expect(card.choices.allSatisfy { !$0.needsMac })
        #expect(card.choices.map(\.kind) == ["allow_once", "allow_always", "reject_once"])
        #expect(card.rejectIndex == 2 && card.highlighted == 0 && !card.isQuestion)
        let pick = ChatDecision.from(question: "Which file?", choices: ["a.ts", "b.ts", "c.ts"], highlighted: 7, escape: nil)
        #expect(pick.isQuestion && pick.highlighted == 2)
    }

    @Test func onlyClaudeCodexCommandCodeAndOpencodeHaveALiveChat() {
        #expect(LiveChat.Agent(.claude) == .claude && LiveChat.Agent(.codex) == .codex && LiveChat.Agent(.commandCode) == .commandCode)
        #expect(LiveChat.Agent(.opencode) == .opencode) // plan 050 U24
        #expect(LiveChat.Agent(.gemini) == nil)
    }

    // MARK: One tail for the chat, the usage line and the budget (plan 050 U5)

    /// Counts every record it is handed, and the lines they came in.
    private struct Counting: AgentRecordProjection {
        var records = 0
        var lines: [Int] = []
        var markers: [Data]? { nil }
        mutating func take(_ record: AgentRecord) { records += 1 }
        mutating func take(_ records: [AgentRecord], at offset: Int) {
            self.records += records.count
            lines.append(offset)
        }
        mutating func reset() { self = Counting() }
    }

    private static func assistant(_ id: String, _ text: String, input: Int, output: Int) -> String {
        #"{"type":"assistant","message":{"id":"\#(id)","model":"claude-opus-5-5","content":[{"type":"text","text":"\#(text)"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":0,"cache_read_input_tokens":100,"output_tokens":\#(output)}}}"#
    }

    private static let prompt = #"{"type":"user","message":{"content":"Fix the login test"}}"#

    private func file(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nt-chat-tail-\(UUID().uuidString).jsonl")
        try Data(text.utf8).write(to: url)
        return url
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func drain(_ tail: inout AgentFileTail) -> [LiveChat.Kind] {
        (tail.update(LiveChat.Projection.self) { $0.drain() } ?? []).map(\.kind)
    }

    @Test func theChatTheUsageLineAndTheBudgetReadAnAppendOnce() throws {
        let url = try file(Self.prompt + "\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var tail = AgentFileTail(format: .claude, projections: [
            LiveChat.Projection(format: .claude, masks: false), TokenSpend(kind: .claude), AgentUsage.Fold(format: .claude), Counting(),
        ])
        tail.read(path: url.path)
        #expect(drain(&tail) == [.user("Fix the login test")])
        #expect(tail.decodedLines == 1)
        try append(Self.assistant("m1", "Found it.", input: 10, output: 5) + "\n", to: url)
        tail.read(path: url.path)
        // One more line decoded, its two records (text and usage) handed to each projection once.
        #expect(tail.decodedLines == 2)
        #expect(tail.projection(Counting.self)?.records == 3 && tail.projection(Counting.self)?.lines.count == 2)
        #expect(drain(&tail) == [.text("Found it.")])
        #expect(tail.projection(TokenSpend.self)?.total == 15)
        #expect(tail.projection(AgentUsage.Fold.self)?.usage?.used == 110)
        // The same as each read by itself.
        var spend = TokenSpend(kind: .claude)
        spend.feed(try Data(contentsOf: url))
        #expect(spend.total == 15)
        var reader = LiveChat.Reader(agent: .claude, masks: false)
        #expect(reader.feed(try Data(contentsOf: url)).map(\.kind) == [.user("Fix the login test"), .text("Found it.")])
    }

    @Test func theBudgetCaughtUpFromTheStartRidesOnTheChatsTail() throws {
        // Long enough that the chat starts inside it, after the first message.
        let first = Self.assistant("m1", String(repeating: "x", count: 300), input: 1_000, output: 1)
        let url = try file(first + "\n" + Self.prompt + "\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var chat = AgentFileTail(format: .claude, start: .last(100), projections: [LiveChat.Projection(format: .claude, masks: false)])
        chat.read(path: url.path)
        #expect(drain(&chat) == [.user("Fix the login test")])
        // The budget from the first byte, behind the chat: it is read up to the chat's place, then moved onto it.
        var budget = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        budget.read(path: url.path, upTo: 10)
        let adopted1 = chat.adopt(TokenSpend.self, from: budget, path: url.path)
        #expect(adopted1)
        #expect(chat.projection(TokenSpend.self)?.total == 1_001)
        try append(Self.assistant("m2", "Done.", input: 10, output: 5) + "\n", to: url)
        chat.read(path: url.path)
        #expect(drain(&chat) == [.text("Done.")])
        var whole = TokenSpend(kind: .claude)
        whole.feed(try Data(contentsOf: url))
        #expect(chat.projection(TokenSpend.self)?.total == whole.total && whole.total == 1_016)
        // Taken back out with its place, it reads on by itself.
        var alone = try #require(chat.keeping(only: TokenSpend.self))
        #expect(alone.projections.count == 1 && alone.offset == chat.offset)
        try append(Self.assistant("m3", "More.", input: 1, output: 1) + "\n", to: url)
        alone.read(path: url.path)
        #expect(alone.projection(TokenSpend.self)?.total == 1_018)
        let removed = chat.remove(TokenSpend.self)
        #expect(removed != nil && chat.projection(TokenSpend.self) == nil)
    }

    @Test func aBudgetOfAnotherFileIsReadAgainAndOneAheadIsNotAdopted() throws {
        let one = try file(Self.prompt + "\n")
        let two = try file(Self.prompt + "\n" + Self.prompt + "\n")
        defer {
            try? FileManager.default.removeItem(at: one)
            try? FileManager.default.removeItem(at: two)
        }
        var chat = AgentFileTail(format: .claude, projections: [LiveChat.Projection(format: .claude)])
        chat.read(path: one.path)
        // Another file's total: it starts again on this file, from its first byte, before it is adopted.
        try append(Self.assistant("m1", "Hi.", input: 3, output: 4) + "\n", to: two)
        var budget = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        budget.read(path: two.path)
        #expect(budget.projection(TokenSpend.self)?.total == 7)
        let adopted2 = chat.adopt(TokenSpend.self, from: budget, path: one.path)
        #expect(adopted2)
        #expect(chat.projection(TokenSpend.self)?.total == 0)
        let removed = chat.remove(TokenSpend.self)
        #expect(removed != nil)
        // One read further than the chat is not.
        var ahead = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        try append(Self.prompt + "\n", to: one)
        ahead.read(path: one.path)
        let adopted3 = chat.adopt(TokenSpend.self, from: ahead, path: one.path)
        #expect(!adopted3)
    }

    @Test func aFileCutShortStartsTheChatAgain() throws {
        let url = try file(Self.prompt + "\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var tail = AgentFileTail(format: .claude, start: .last(LiveChat.startBytes), projections: [LiveChat.Projection(format: .claude)])
        tail.read(path: url.path)
        #expect(drain(&tail).count == 1)
        try Data((#"{"type":"user","message":{"content":"Again"}}"# + "\n").utf8).write(to: url)
        let read = tail.read(path: url.path)
        #expect(read.reset)
        #expect(drain(&tail) == [.user("Again")])
    }

    // MARK: Change rows (plan 050 U7)

    private func items(_ lines: [String], _ agent: LiveChat.Agent) -> [LiveChat.Item] {
        var reader = LiveChat.Reader(agent: agent, masks: false)
        return reader.feed(Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    private func changes(_ blocks: [ChatBlock]) -> [(id: String, change: ChatChange)] {
        blocks.compactMap { (block: ChatBlock) -> (id: String, change: ChatChange)? in
            if case .change(let change) = block.content { return (block.id, change) }
            return nil
        }
    }

    @Test func anEditOfOneLineInThirtyCountsOneEach() {
        let old = (1...30).map { "line \($0)" }.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "line 12", with: "line twelve")
        let found = changes(LiveChat.blocks(items([
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "e", "name": "Edit",
                                                                "input": ["file_path": "/p/a.txt", "old_string": old, "new_string": new]]]]]),
        ], .claude)))
        #expect(found.map { [$0.change.added, $0.change.removed] } == [[1, 1]])
        #expect(found.first?.change.created == false)
    }

    @Test func aWriteReadsCreatedOrUpdatedAsItsAnswerSays() {
        let blocks = LiveChat.blocks(items([
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "u", "name": "Write",
                                                                "input": ["file_path": "/p/c.json", "content": "{\n  \"a\": 2\n}"]]]]]),
            line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "u", "content": "ok"]]],
                  "toolUseResult": ["type": "update", "filePath": "/p/c.json",
                                    "structuredPatch": [["oldStart": 1, "oldLines": 3, "newStart": 1, "newLines": 3,
                                                         "lines": [" {", "-  \"a\": 1", "+  \"a\": 2", " }"]]]]]),
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "n", "name": "Write",
                                                                "input": ["file_path": "/p/new.md", "content": "one\ntwo\nthree"]]]]]),
            line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "n", "content": "ok"]]],
                  "toolUseResult": ["type": "create", "filePath": "/p/new.md", "structuredPatch": [] as [Any]]]),
        ], .claude))
        let found = changes(blocks)
        #expect(found.map(\.change.path) == ["/p/c.json", "/p/new.md"])
        #expect(found.map(\.change.created) == [false, true])
        #expect(found.map { [$0.change.added, $0.change.removed] } == [[1, 1], [3, 0]])
        // The change rows stay with their results in.
        #expect(found.map(\.id).allSatisfy { $0.hasSuffix("#change#0") })
    }

    @Test func aPatchOfThreeFilesGivesThreeRowsAndThreeTargets() {
        let patch = "*** Begin Patch\n*** Update File: src/a.ts\n@@\n-old\n+new\n*** Update File: src/b.ts\n@@\n keep\n+one\n+two\n"
            + "*** Add File: src/c.ts\n+made\n*** End Patch"
        let all = items([
            line(["type": "response_item", "payload": ["type": "custom_tool_call", "name": "apply_patch", "call_id": "c2", "input": patch]]),
            line(["type": "response_item", "payload": ["type": "custom_tool_call_output", "call_id": "c2", "output": "Done"]]),
            line(["type": "event_msg", "payload": ["type": "task_complete", "duration_ms": 900]]),
        ], .codex)
        let blocks = LiveChat.blocks(all)
        let found = changes(blocks)
        #expect(found.map(\.change.path) == ["src/a.ts", "src/b.ts", "src/c.ts"])
        #expect(found.map { [$0.change.added, $0.change.removed] } == [[1, 1], [2, 0], [1, 0]])
        #expect(found.map(\.change.created) == [false, false, true])
        let ids = found.map(\.id)
        #expect(ids.map { String($0.suffix(9)) } == ["#change#0", "#change#1", "#change#2"])
        #expect(ids.compactMap { LiveChat.changePath($0, in: all) } == ["src/a.ts", "src/b.ts", "src/c.ts"])
        #expect(LiveChat.changePath("nothing#change#0", in: all) == nil && LiveChat.changePath(ids[0] + "9", in: all) == nil)
        let shown = ChatPresentation.shown(blocks, folder: nil, home: nil, expanded: [])
        let closing = shown.compactMap { (block: ChatBlock) -> String? in
            if case .turnEnded(let words, _, _) = block.content { return words }
            return nil
        }
        #expect(closing == ["Done in 1\u{00A0}s \u{00B7} 3 files changed +4 \u{2212}1"])
    }
}

/// What the live chat leaves out, and Load earlier (plan 050 R10, R11), on made-up Claude Code lines.
@Suite struct LiveChatEarlierTests {
    private func line(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self) + "\n"
    }

    private func prompt(_ text: String) -> String { line(["type": "user", "message": ["role": "user", "content": text]]) }
    private func answer(_ text: String) -> String {
        line(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]])
    }

    /// A file of these lines in a folder of the test's own, and where each line starts.
    private func file(_ lines: [String]) -> (path: String, offsets: [Int], size: Int) {
        let folder = NSTemporaryDirectory() + "nt-earlier-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = folder + "/session.jsonl"
        var offsets: [Int] = []
        var size = 0
        for line in lines {
            offsets.append(size)
            size += line.utf8.count
        }
        FileManager.default.createFile(atPath: path, contents: Data(lines.joined().utf8))
        return (path, offsets, size)
    }

    /// The reader of a file from `start`, fed to its end.
    private func reader(_ path: String, start: Int) -> LiveChat.Reader {
        var reader = LiveChat.Reader(agent: .claude, start: start, masks: false)
        let data = FileManager.default.contents(atPath: path) ?? Data()
        _ = reader.feed(data.subdata(in: start..<data.count))
        return reader
    }

    @Test func aChatStartingPastOneMegabyteOpensWithTheEarlierMarker() {
        let padding = String(repeating: "x", count: 500)
        let lines: [String] = (0..<3000).flatMap { [prompt("Prompt \($0)"), answer("Answer \($0) " + padding)] }
        let made = file(lines)
        #expect(made.size > LiveChat.startBytes)
        let start = LiveChat.Reader.start(size: made.size)
        var reader = LiveChat.Reader(agent: .claude, start: start, masks: false)
        let data = FileManager.default.contents(atPath: made.path) ?? Data()
        let items = reader.feed(data.subdata(in: start..<data.count))
        // The window starts at the first whole line after the cut.
        #expect(reader.windowStart == made.offsets.first { $0 > start })
        let blocks = LiveChat.blocks(items, earlier: LiveChat.earlierMarker(start: reader.windowStart))
        #expect(blocks.first?.id == LiveChat.earlierID)
        guard case .marker(let marker)? = blocks.first?.content else { Issue.record("\(String(describing: blocks.first))"); return }
        #expect(marker.text == "Earlier messages not shown \u{00B7} Load earlier")
        #expect(LiveChat.earlierMarker(start: reader.windowStart, loading: true)?.text == "Loading earlier messages\u{2026}")
    }

    @Test func aChatUnderOneMegabyteHasNoMarker() {
        let made = file([prompt("Fix it"), answer("Fixed.")])
        let start = LiveChat.Reader.start(size: made.size)
        #expect(start == 0)
        let reader = reader(made.path, start: start)
        #expect(reader.windowStart == 0)
        #expect(LiveChat.earlierMarker(start: reader.windowStart) == nil)
        #expect(!LiveChat.blocks([], earlier: LiveChat.earlierMarker(start: reader.windowStart)).contains { $0.id == LiveChat.earlierID })
    }

    @Test func loadEarlierJoinsAnOrphanedResultToItsCallAndStopsAtTheFirstByte() {
        let lines = [
            prompt("Run the tests"),
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "npm test"]]]]]),
            line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "3 passing"]]]]),
            answer("All pass."),
        ]
        let made = file(lines)
        // The start falls on the call's line, so the chat opens at its result.
        let start = made.offsets[2] - 1
        var late = LiveChat.Reader(agent: .claude, start: start, masks: false)
        let data = FileManager.default.contents(atPath: made.path) ?? Data()
        var items = late.feed(data.subdata(in: start..<data.count))
        #expect(late.windowStart == made.offsets[2])
        #expect(!LiveChat.blocks(items).contains { if case .tool = $0.content { return true } else { return false } })

        // A first read that reaches back past the call but not to the file's start: the marker stays.
        let bytes = made.offsets[2] - made.offsets[1] + 5
        guard let first = LiveChat.earlier(path: made.path, before: made.offsets[2], agent: .claude, identity: nil, masks: false,
                                           bytes: bytes) else { Issue.record("no earlier read"); return }
        #expect(first.items.map(\.id) == ["\(made.offsets[1])#0"])
        #expect(first.start == made.offsets[1])
        items = first.items + items
        let blocks = LiveChat.blocks(items, earlier: LiveChat.earlierMarker(start: first.start))
        #expect(blocks.first?.id == LiveChat.earlierID)
        let tools = blocks.compactMap { (block: ChatBlock) -> ChatTool? in if case .tool(let tool) = block.content { return tool } else { return nil } }
        #expect(tools.map(\.output) == ["3 passing"] && tools.map(\.status) == [.completed])

        // Again, to byte 0: the prompt comes in and the marker goes.
        guard let second = LiveChat.earlier(path: made.path, before: first.start, agent: .claude, identity: nil, masks: false,
                                            bytes: bytes) else { Issue.record("no second read"); return }
        #expect(second.start == 0 && second.items.map(\.id) == ["0#0"])
        items = second.items + items
        #expect(LiveChat.earlierMarker(start: second.start) == nil)
        #expect(LiveChat.blocks(items).first.map { if case .prompt("Run the tests") = $0.content { return true } else { return false } } == true)
    }

    @Test func loadEarlierWhileTheTailAppendsKeepsBothInOrder() {
        let padding = String(repeating: "y", count: 300)
        let lines: [String] = (0..<20).flatMap { [prompt("Prompt \($0)"), answer("Answer \($0) " + padding)] }
        let made = file(lines)
        let start = made.offsets[20] + 3
        var reader = LiveChat.Reader(agent: .claude, start: start, masks: false)
        let data = FileManager.default.contents(atPath: made.path) ?? Data()
        var items = reader.feed(data.subdata(in: start..<data.count))
        guard let before = reader.windowStart else { Issue.record("no window"); return }
        // The agent appends while the earlier part is read; each set lands on its side.
        let appended = prompt("One more") + answer("Done.")
        if let handle = FileHandle(forWritingAtPath: made.path) {
            handle.seekToEndOfFile()
            handle.write(Data(appended.utf8))
            try? handle.close()
        }
        let earlier = LiveChat.earlier(path: made.path, before: before, agent: .claude, identity: nil, masks: false)
        items += reader.feed(Data(appended.utf8))
        items = (earlier?.items ?? []) + items
        let offsets = items.compactMap { Int($0.id.prefix { $0 != "#" }) }
        #expect(earlier?.start == 0)
        #expect(offsets == offsets.sorted() && Set(offsets).count == offsets.count)
        #expect(offsets.count == lines.count + 2)
    }

    @Test func aReplacedFileGivesNoEarlierPart() {
        let made = file([prompt("Fix it"), answer("Fixed.")])
        let wrong = AgentFileTail.Identity(device: -1, inode: 0)
        #expect(LiveChat.earlier(path: made.path, before: made.offsets[1], agent: .claude, identity: wrong) == nil)
    }

    @Test func threeUnknownRecordsInOneTurnAreOneMarkerAndKeepNothing() {
        let text = [
            prompt("Fix it"),
            line(["type": "brand-new-record", "secret": "payload-one"]),
            answer("Looking."),
            line(["type": "another-new-record", "secret": "payload-two"]),
            line(["type": "third-new-record", "secret": "payload-three"]),
            line(["type": "system", "subtype": "turn_duration", "durationMs": 1000]),
            prompt("And this"),
            line(["type": "brand-new-record", "secret": "payload-four"]),
        ].joined()
        var reader = LiveChat.Reader(agent: .claude, masks: false)
        let items = reader.feed(Data(text.utf8))
        #expect(items.filter { $0.kind == .hidden }.count == 4)
        // Only that there was one: no type, no payload.
        let kept = AgentRecordGoldenTests.strings(items).joined(separator: "\n")
        #expect(!kept.contains("payload") && !kept.contains("new-record"))
        let markers = LiveChat.blocks(items).compactMap { (block: ChatBlock) -> String? in
            if case .marker(let marker) = block.content { return marker.text } else { return nil }
        }
        #expect(markers == ["3 items not shown \u{00B7} Open in terminal", "1 item not shown \u{00B7} Open in terminal"])
    }
}
