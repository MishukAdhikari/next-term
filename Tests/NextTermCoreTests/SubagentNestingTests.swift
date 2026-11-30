import Foundation
import Testing
@testable import NextTermCore

/// Subagents and background tasks (plan 050 U11, R13): a subagent's rows nest under the Task that started it, in the
/// live chat and in agent sessions; a turn whose background tasks still run says so, and their ends are one summary row.
@Suite struct SubagentNestingTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/transcripts")
    static let session = "claude-subagent/0a1b2c3d-0000-4000-8000-000000000002"

    // MARK: Helpers

    static func line(_ record: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: record) }

    /// The live chat's items of Claude Code records, one line each, 100 bytes apart.
    static func items(_ records: [[String: Any]], subagent: LiveChat.Subagent? = nil) -> [LiveChat.Item] {
        records.enumerated().flatMap { (index: Int, record: [String: Any]) -> [LiveChat.Item] in
            LiveChat.items(AgentRecordDecoder.records(line: line(record), format: .claude), at: index * 100, format: .claude,
                           masks: false, subagent: subagent)
        }
    }

    static func user(_ text: String) -> [String: Any] {
        ["type": "user", "message": ["role": "user", "content": text]]
    }

    static func call(_ id: String, _ name: String, _ input: [String: Any], sidechain: String? = nil) -> [String: Any] {
        var record: [String: Any] = ["type": "assistant", "message": ["id": "m" + id, "role": "assistant",
                                                                       "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]]
        if let sidechain {
            record["isSidechain"] = true
            record["agentId"] = sidechain
        }
        return record
    }

    static func result(_ id: String, _ output: String, error: Bool = false, details: [String: Any]? = nil,
                       sidechain: String? = nil) -> [String: Any] {
        var record: [String: Any] = ["type": "user", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": id, "content": output, "is_error": error],
        ]]]
        if let details { record["toolUseResult"] = details }
        if let sidechain {
            record["isSidechain"] = true
            record["agentId"] = sidechain
        }
        return record
    }

    static func turnEnd(_ ms: Int) -> [String: Any] { ["type": "system", "subtype": "turn_duration", "durationMs": ms] }

    static func notice(_ task: String, status: String = "completed", summary: String, usage: String = "") -> [String: Any] {
        user("<task-notification>\n<task-id>\(task)</task-id>\n<status>\(status)</status>\n<summary>\(summary)</summary>\n"
            + usage + "</task-notification>")
    }

    static func tool(_ blocks: [ChatBlock], _ callID: String) -> ChatTool? {
        ChatTool.tools(in: blocks).first { $0.callID == callID }
    }

    static func topTools(_ blocks: [ChatBlock]) -> [String] {
        blocks.compactMap { (block: ChatBlock) -> String? in
            if case .tool(let tool) = block.content { return tool.callID }
            return nil
        }
    }

    static func turnLines(_ blocks: [ChatBlock]) -> [String] {
        blocks.compactMap { (block: ChatBlock) -> String? in
            if case .turnEnded(let words, _, _) = block.content { return words }
            return nil
        }
    }

    static func quiet(_ blocks: [ChatBlock], _ kind: ChatQuiet.Kind) -> [ChatQuiet] {
        blocks.compactMap { (block: ChatBlock) -> ChatQuiet? in
            if case .quiet(let quiet) = block.content, quiet.kind == kind { return quiet }
            return nil
        }
    }

    // MARK: Native sessions

    @Test func aNativeSubagentsCallsGoUnderItsTask() {
        var stream = ClaudeStream()
        var session = ACPSession()
        session.prompted("go")
        let lines = [
            #"{"type":"assistant","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"task_1","name":"Task","input":{"description":"Find it","prompt":"Find it."}}]},"parent_tool_use_id":null}"#,
            #"{"type":"assistant","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"grep_1","name":"Grep","input":{"pattern":"config"}}]},"parent_tool_use_id":"task_1"}"#,
            #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"grep_1","type":"tool_result","content":"src/a.ts:3","is_error":false}]},"parent_tool_use_id":"task_1"}"#,
            #"{"type":"assistant","message":{"id":"m3","role":"assistant","content":[{"type":"tool_use","id":"bash_1","name":"Bash","input":{"command":"false"}}]},"parent_tool_use_id":"task_1"}"#,
            #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"bash_1","type":"tool_result","content":"exit 1","is_error":true}]},"parent_tool_use_id":"task_1"}"#,
            #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"task_1","type":"tool_result","content":"Found in src/a.ts","is_error":false}]},"parent_tool_use_id":null}"#,
        ]
        for line in lines {
            if case .updates(let updates) = stream.decode(Data(line.utf8)) { updates.forEach { session.apply(update: $0) } }
        }
        #expect(session.items == [.prompt("go"), .tool("task_1")])
        #expect(session.children["task_1"] == ["grep_1", "bash_1"])
        let blocks = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        #expect(Self.topTools(blocks) == ["task_1"])
        let task = Self.tool(blocks, "task_1")
        #expect(task?.children.count == 2)
        #expect(Self.tool(blocks, "bash_1")?.status == .failed)
        // The failure survives the fold.
        #expect(task?.expanded == false && task?.failedChildren == 1)
        #expect(task?.childWords == "2 tools \u{00B7} 1 failed")
        // The terminal transcript sets them in under the Task.
        let drawn = ACPTranscript.lines(session, from: 0, width: 80).map(\.text)
        #expect(drawn.contains { $0.hasPrefix("  \u{2713} Grep(config)") })
    }

    @Test func aStoppedNativeTurnStopsItsSubagentsCalls() {
        var stream = ClaudeStream()
        var session = ACPSession()
        session.prompted("go")
        let lines = [
            #"{"type":"assistant","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"task_1","name":"Task","input":{"description":"Build"}}]},"parent_tool_use_id":null}"#,
            #"{"type":"assistant","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"bash_1","name":"Bash","input":{"command":"swift build"}}]},"parent_tool_use_id":"task_1"}"#,
        ]
        for line in lines {
            if case .updates(let updates) = stream.decode(Data(line.utf8)) { updates.forEach { session.apply(update: $0) } }
        }
        session.turnEnded("cancelled")
        #expect(session.tools["task_1"]?.status == .stopped)
        #expect(session.tools["bash_1"]?.status == .stopped)
    }

    // MARK: Live chat

    @Test func theLiveSubagentFixtureNestsItsRowsUnderTheTask() throws {
        let main = try Data(contentsOf: Self.fixtures.appendingPathComponent(Self.session + ".jsonl"))
        let path = Self.fixtures.appendingPathComponent(Self.session + ".jsonl").path
        let subagents = LiveChat.subagents(ofSession: path)
        #expect(subagents.map(\.agentID) == ["a1"])
        #expect(subagents.first?.toolUseID == "toolu_21")
        guard let subagent = subagents.first else { return }
        var reader = LiveChat.Reader(agent: .claude, masks: false)
        var sub = LiveChat.Reader(agent: .claude, masks: false, subagent: subagent)
        let items = reader.feed(main) + sub.feed(try Data(contentsOf: URL(fileURLWithPath: subagent.path)))
        #expect(items.filter { !$0.isMain }.allSatisfy { $0.id.hasPrefix("agent-a1:") && $0.ownerCall == "toolu_21" })
        let blocks = LiveChat.blocks(items)
        #expect(Self.topTools(blocks) == ["toolu_21"])
        let task = Self.tool(blocks, "toolu_21")
        // The subagent's words and its Grep, not its prompt.
        let shown: [String] = (task?.children ?? []).map { (block: ChatBlock) -> String in
            switch block.content {
            case .message(let text, _): return "text: " + text
            case .tool(let tool): return "tool: " + tool.title + " " + tool.statusWord
            case .prompt(let text): return "prompt: " + text
            default: return "other"
            }
        }
        #expect(shown == ["text: Searching for config.json.", "tool: Grep(config.json) done", "text: config.json is read in src/config.ts."])
        // None of it is the conversation's.
        #expect(!blocks.contains { if case .message(let text, _) = $0.content { return text == "Searching for config.json." } else { return false } })
    }

    @Test func aSidechainInTheSessionsOwnFileGoesUnderTheCallThatLaunchedItsAgent() {
        let items = Self.items([
            Self.user("Find it"),
            Self.call("task_1", "Task", ["description": "Find it"]),
            Self.call("grep_1", "Grep", ["pattern": "x"], sidechain: "a7"),
            Self.result("grep_1", "a.ts:1", sidechain: "a7"),
            Self.result("task_1", "Found it", details: ["status": "completed", "agentId": "a7"]),
            Self.turnEnd(2000),
        ])
        let blocks = LiveChat.blocks(items)
        #expect(Self.topTools(blocks) == ["task_1"])
        #expect(Self.tool(blocks, "task_1")?.children.count == 1)
        #expect(Self.tool(blocks, "grep_1")?.status == .completed)
    }

    @Test func aChildsFailureShowsInsideAFoldedTask() {
        let subagent = LiveChat.Subagent(path: "/s/agent-b1.jsonl", agentID: "b1", toolUseID: "task_1")
        let main = Self.items([Self.user("Build"), Self.call("task_1", "Task", ["description": "Build it"])])
        let sub = Self.items([
            Self.call("bash_1", "Bash", ["command": "swift build"], sidechain: "b1"),
            Self.result("bash_1", "error: no such module", error: true, sidechain: "b1"),
            Self.call("bash_2", "Bash", ["command": "swift test"], sidechain: "b1"),
        ], subagent: subagent)
        let blocks = LiveChat.blocks(main + sub)
        let task = Self.tool(blocks, "task_1")
        #expect(task?.status == .inProgress)
        #expect(task?.expanded == false)
        #expect(Self.tool(blocks, "bash_1")?.status == .failed)
        #expect(task?.failedChildren == 1 && task?.childWords == "2 tools \u{00B7} 1 failed")
        // Still running while its Task runs.
        #expect(Self.tool(blocks, "bash_2")?.status == .inProgress)
        // Unfolded, the plain text holds the children too.
        let plain = ChatTranscript.plainText(blocks, lastLines: 50)
        #expect(plain.contains("  \u{2717} Bash(swift build) \u{00B7} failed"))
    }

    @Test func childrenLeftOpenWhenTheTaskEndsAreDoneAndWhenTheAgentExitsStopped() {
        let subagent = LiveChat.Subagent(path: "/s/agent-c1.jsonl", agentID: "c1", toolUseID: "task_1")
        let main = Self.items([Self.user("Go"), Self.call("task_1", "Task", ["description": "Go"])])
        let sub = Self.items([Self.call("bash_1", "Bash", ["command": "sleep 9"], sidechain: "c1")], subagent: subagent)
        // The agent quit with the Task still running: both stopped.
        let exited = LiveChat.blocks(main + sub, exited: true)
        #expect(Self.tool(exited, "task_1")?.status == .stopped)
        #expect(Self.tool(exited, "bash_1")?.status == .stopped)
        // The Task answered: its child left without an answer is over with it.
        let done = Self.items([Self.user("Go"), Self.call("task_1", "Task", ["description": "Go"]), Self.result("task_1", "ok")]) + sub
        #expect(Self.tool(LiveChat.blocks(done), "bash_1")?.status == .completed)
    }

    @Test func backgroundChildrenKeepTheTurnLineSayingTheyRunThenOneSummary() {
        // Covers AE5: a Task starts two background agents, then the main turn ends.
        let started = Self.items([
            Self.user("Watch both builds"),
            Self.call("task_1", "Task", ["description": "Watch the app build", "run_in_background": true]),
            Self.result("task_1", "Async agent launched successfully. agentId: a1",
                        details: ["status": "async_launched", "agentId": "a1", "isAsync": true]),
            Self.call("task_2", "Task", ["description": "Watch the test build", "run_in_background": true]),
            Self.result("task_2", "Async agent launched successfully. agentId: a2",
                        details: ["status": "async_launched", "agentId": "a2", "isAsync": true]),
            Self.turnEnd(3000),
        ])
        let running = LiveChat.blocks(started)
        #expect(Self.turnLines(running) == ["Done in 3\u{00A0}s \u{00B7} 2 background tasks running"])
        #expect(Self.tool(running, "task_1")?.status == .inProgress)
        // Both end: one summary row lists each, and the turn line is plain again.
        let ended = Self.items([
            Self.user("Watch both builds"),
            Self.call("task_1", "Task", ["description": "Watch the app build", "run_in_background": true]),
            Self.result("task_1", "launched", details: ["status": "async_launched", "agentId": "a1"]),
            Self.call("task_2", "Task", ["description": "Watch the test build", "run_in_background": true]),
            Self.result("task_2", "launched", details: ["status": "async_launched", "agentId": "a2"]),
            Self.turnEnd(3000),
            Self.notice("a1", summary: "Agent \"Watch the app build\" completed",
                        usage: "<usage><total_tokens>900</total_tokens><tool_uses>4</tool_uses><duration_ms>62000</duration_ms></usage>\n"),
            Self.notice("a2", status: "failed", summary: "Agent \"Watch the test build\" failed"),
            Self.turnEnd(1000),
        ])
        let blocks = LiveChat.blocks(ended)
        let summaries = Self.quiet(blocks, .backgroundSummary)
        #expect(summaries.count == 1)
        #expect(summaries.first?.text == "2 background tasks ended\nWatch the app build \u{00B7} 1\u{00A0}min 2\u{00A0}s \u{00B7} 4 tools\nWatch the test build \u{00B7} failed")
        #expect(summaries.first?.folds == true)
        // The notices are the summary's, not rows of their own.
        #expect(Self.quiet(blocks, .notification).isEmpty)
        #expect(Self.turnLines(blocks) == ["Done in 3\u{00A0}s", "Done in 1\u{00A0}s"])
        #expect(Self.tool(blocks, "task_1")?.status == .completed)
        #expect(Self.tool(blocks, "task_2")?.status == .failed)
    }

    @Test func aBackgroundCommandEndsByItsToolUseID() {
        let records: [[String: Any]] = [
            Self.user("Serve"),
            Self.call("bash_1", "Bash", ["command": "npm run dev", "run_in_background": true]),
            Self.result("bash_1", "Command running in background with ID: b9", details: ["backgroundTaskId": "b9"]),
            Self.turnEnd(1000),
        ]
        #expect(Self.turnLines(LiveChat.blocks(Self.items(records))) == ["Done in 1\u{00A0}s \u{00B7} 1 background task running"])
        let notice = Self.user("<task-notification>\n<task-id>b9</task-id>\n<tool-use-id>bash_1</tool-use-id>\n<status>killed</status>\n"
            + "<summary>Background command stopped</summary>\n</task-notification>")
        let blocks = LiveChat.blocks(Self.items(records + [notice]))
        #expect(Self.tool(blocks, "bash_1")?.status == .stopped)
        #expect(Self.quiet(blocks, .backgroundSummary).first?.text == "1 background task ended\nnpm run dev \u{00B7} stopped")
        #expect(Self.turnLines(blocks) == ["Done in 1\u{00A0}s"])
    }

    /// A background command stays open until its notice, but never waits on the user: with it running and a command
    /// asked about, the card takes the asked one, preview and all, as if it were the only call open.
    @Test func aBackgroundCommandIsNeverTheCallTheCardAsksAbout() {
        let records: [[String: Any]] = [
            Self.user("Serve, then clean"),
            Self.call("bash_1", "Bash", ["command": "npm run dev", "run_in_background": true]),
            Self.result("bash_1", "Command running in background with ID: b9", details: ["backgroundTaskId": "b9"]),
            Self.call("bash_2", "Bash", ["command": "rm -rf build"]),
        ]
        let blocks = LiveChat.blocks(Self.items(records))
        #expect(Self.tool(blocks, "bash_1")?.background == true && Self.tool(blocks, "bash_1")?.status == .inProgress)
        #expect(Self.tool(blocks, "bash_2")?.background == false)
        #expect(ChatDecision.waitingTool(in: blocks, callID: nil, question: "Do you want to proceed?")?.callID == "bash_2")
        // A Task started in the background, answered only that it launched, is left out the same way.
        let task: [[String: Any]] = [
            Self.user("Watch and edit"),
            Self.call("task_1", "Task", ["description": "Watch the build"]),
            Self.result("task_1", "Async agent launched", details: ["status": "async_launched", "agentId": "a1"]),
            Self.call("edit_1", "Edit", ["file_path": "/work/a.swift", "old_string": "a", "new_string": "b"]),
        ]
        let launched = LiveChat.blocks(Self.items(task))
        #expect(Self.tool(launched, "task_1")?.background == true)
        #expect(ChatDecision.waitingTool(in: launched, callID: nil)?.callID == "edit_1")
    }

    @Test func aNoticeOfATaskNotSeenStartingStaysAQuietRow() {
        let blocks = LiveChat.blocks(Self.items([Self.notice("zz", summary: "Agent \"Old\" completed")]))
        #expect(Self.quiet(blocks, .notification).map(\.text) == ["Agent \"Old\" completed"])
    }

    @Test func theDecoderReadsATaskNotice() {
        let records = AgentRecordDecoder.records(line: Self.line(Self.notice("a1", summary: "Done it",
            usage: "<usage><tool_uses>3</tool_uses><duration_ms>4000</duration_ms></usage>")), format: .claude)
        guard case .quiet(let quiet)? = records.first?.kind else { Issue.record("no quiet record"); return }
        #expect(quiet.task == AgentRecord.TaskNotice(taskID: "a1", status: "completed", summary: "Done it", durationMs: 4000, toolUses: 3))
    }

    @Test func presentationKeepsChildrenAndCountsTheirChanges() {
        let child = ChatBlock(id: "c", content: .change(ChatChange(toolID: "e", path: "/p/a.swift", added: 2, removed: 1, created: false)))
        let task = ChatTool(callID: "t", title: "Task(Edit)", kind: "think", status: .completed, output: "", expanded: true, children: [child])
        let shown = ChatPresentation.shown([ChatBlock(id: "t", content: .tool(task)),
                                            ChatBlock(id: "end", content: .turnEnded(words: "Done", usage: nil, reason: .endTurn))],
                                           folder: "/p", home: nil, expanded: [])
        guard case .tool(let tool) = shown.first?.content, case .change(let change) = tool.children.first?.content else {
            Issue.record("no children"); return
        }
        #expect(change.path == "a.swift")
        guard case .turnEnded(let words, _, _) = shown.last?.content else { Issue.record("no turn line"); return }
        #expect(words == "Done \u{00B7} 1 file changed +2 \u{2212}1")
    }
}
