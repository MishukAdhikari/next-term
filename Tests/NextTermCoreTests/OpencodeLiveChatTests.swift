import Foundation
import SQLite3
import Testing
@testable import NextTermCore

/// OpenCode's live chat (plan 050 U24): its store read a part at a time, each part's items in its own place.
@Suite struct OpencodeLiveChatTests {
    let project = "/Users/me/Code/app"

    func home() throws -> String {
        let home = NSTemporaryDirectory() + "nt-opencode-chat-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        return canonicalPath(home)
    }

    func exec(_ path: String, _ sql: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &error)
        #expect(status == SQLITE_OK, Comment(rawValue: error.map { String(cString: $0) } ?? ""))
        sqlite3_free(error)
        sqlite3_close(db)
    }

    func json(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    /// As SQL text.
    func quoted(_ object: [String: Any]) -> String {
        "'" + json(object).replacingOccurrences(of: "'", with: "''") + "'"
    }

    static let tables = """
        CREATE TABLE session (id TEXT PRIMARY KEY, parent_id TEXT, directory TEXT, title TEXT, model TEXT, time_created INTEGER,
          time_updated INTEGER, time_archived INTEGER);
        CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
        CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
        """

    // The conversation: a prompt, then the agent's words, a tool still running and a tool that completed.
    let prompt: [String: Any] = ["type": "text", "text": "Run the tests"]
    let words: [String: Any] = ["type": "text", "text": "Running them now."]
    func running(_ status: String, output: String? = nil, error: String? = nil) -> [String: Any] {
        var state: [String: Any] = ["status": status, "input": ["command": "swift test"]]
        if let output { state["output"] = output; state["metadata"] = ["exit": 0] }
        if let error { state["error"] = error }
        return ["type": "tool", "callID": "call_run", "tool": "bash", "state": state]
    }
    let read: [String: Any] = ["type": "tool", "callID": "call_read", "tool": "read",
                               "state": ["status": "completed", "input": ["filePath": "/Users/me/Code/app/README.md"], "output": "# App"]]

    func fixture(_ path: String) throws {
        let rows = [
            "INSERT INTO session VALUES ('ses_a', NULL, '\(project)', 'Tests', NULL, 1000, 9000, NULL);",
            "INSERT INTO message VALUES ('msg_1', 'ses_a', 1000, 1000, \(quoted(["role": "user"])));",
            "INSERT INTO message VALUES ('msg_2', 'ses_a', 2000, 2000, \(quoted(["role": "assistant"])));",
            "INSERT INTO part VALUES ('prt_1', 'msg_1', 'ses_a', 1000, 1000, \(quoted(prompt)));",
            "INSERT INTO part VALUES ('prt_2', 'msg_2', 'ses_a', 2000, 2001, \(quoted(words)));",
            "INSERT INTO part VALUES ('prt_3', 'msg_2', 'ses_a', 2000, 2002, \(quoted(read)));",
            "INSERT INTO part VALUES ('prt_4', 'msg_2', 'ses_a', 2000, 2003, \(quoted(running("running"))));",
        ]
        try exec(path, Self.tables + rows.joined(separator: "\n"))
    }

    /// What the items say, in order: the test's own short words for each.
    func said(_ items: [LiveChat.Item]) -> [String] {
        items.map { (item: LiveChat.Item) -> String in
            switch item.kind {
            case .user(let text, _): return "user: " + text
            case .text(let text): return "text: " + text
            case .tool(let call): return "tool: \(call.name)(\(call.summary))"
            case .result(let id, let output, let isError): return "result \(id ?? "-")\(isError ? " failed" : ""): " + output
            case .ended(let id, let end): return "ended \(id ?? "-"): \(end)"
            default: return "\(item.kind)"
            }
        }
    }

    @Test func aFixtureDatabaseGivesTheConversation() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let path = home + "/.local/share/opencode/opencode.db"
        try fixture(path)
        var reader = LiveChat.Opencode(source: .database(path: path, session: "ses_a"))
        let first = reader.poll()
        #expect(said(reader.items) == [
            "user: Run the tests", "text: Running them now.", "tool: read(/Users/me/Code/app/README.md)",
            "result call_read: # App", "tool: bash(swift test)",
        ])
        #expect(first == reader.items)
        #expect(Set(reader.items.map(\.id)).count == reader.items.count)
        // Nothing written since: nothing new.
        #expect(reader.poll().isEmpty)

        // The tool completes: its part is written again, and its answer is the one update.
        try exec(path, "UPDATE part SET time_updated = 3000, data = \(quoted(running("completed", output: "All tests passed"))) WHERE id = 'prt_4';")
        let update = reader.poll()
        #expect(said(update) == ["result call_run: All tests passed"])
        #expect(said(reader.items).filter { $0.hasPrefix("tool: bash") }.count == 1)
        #expect(said(reader.items).last == "result call_run: All tests passed")
        #expect(Set(reader.items.map(\.id)).count == reader.items.count)

        // The chat's rows: both calls finished.
        let tools: [ChatTool] = LiveChat.blocks(reader.items).compactMap { (block: ChatBlock) -> ChatTool? in
            if case .tool(let tool) = block.content { return tool }
            return nil
        }
        #expect(tools.map(\.status) == [.completed, .completed])
    }

    @Test func aStreamedTextReplacesItsOwnItem() throws {
        var reader = LiveChat.Opencode(source: .database(path: "/nowhere", session: "ses_a"))
        func row(_ text: String, at time: Int) -> OpencodeSessions.PartRow {
            OpencodeSessions.PartRow(id: "prt_1", messageID: "msg_1", role: "assistant", messageTime: 1, updated: time,
                                     data: json(["type": "text", "text": text]))
        }
        _ = reader.take([row("Hel", at: 10)])
        let changed = reader.take([row("Hello there", at: 11)])
        #expect(said(changed) == ["text: Hello there"])
        #expect(said(reader.items) == ["text: Hello there"])
        // The same write read again (a part in the newest ms is read twice) changes nothing.
        #expect(reader.take([row("Hello there", at: 11)]).isEmpty)
    }

    @Test func aToolInTheErrorStateIsAFailedRow() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let path = home + "/.local/share/opencode/opencode.db"
        try fixture(path)
        try exec(path, "UPDATE part SET time_updated = 3000, data = \(quoted(running("error", error: "Command failed: exit 1"))) WHERE id = 'prt_4';")
        var reader = LiveChat.Opencode(source: .database(path: path, session: "ses_a"))
        _ = reader.poll()
        #expect(said(reader.items).last == "result call_run failed: Command failed: exit 1")
        let last = LiveChat.blocks(reader.items).compactMap { (block: ChatBlock) -> ChatTool? in
            if case .tool(let tool) = block.content { return tool }
            return nil
        }.last
        #expect(last?.status == .failed)
    }

    @Test func aRejectedPermissionAndAnAbortAreNotFailures() {
        let rejected = AgentRecordDecoder.opencode(part: running("error", error: "The user rejected permission to use this specific tool call."),
                                                   role: "assistant")
        guard case .toolResult(let no)? = rejected.last?.kind else { return #expect(Bool(false)) }
        #expect(no.rejected && !no.isError)
        let aborted = AgentRecordDecoder.opencode(part: running("error", error: "Tool execution aborted"), role: "assistant")
        guard case .toolResult(let stopped)? = aborted.last?.kind else { return #expect(Bool(false)) }
        #expect(stopped.interrupted && !stopped.isError)
    }

    @Test func otherPartsGiveTheirRecords() {
        let thought = AgentRecordDecoder.opencode(part: ["type": "reasoning", "text": "Check the router.", "time": ["start": 1000, "end": 4000]],
                                                  role: "assistant")
        #expect(thought.map(\.kind) == [.thought("Check the router.")])
        let edit = AgentRecordDecoder.opencode(part: ["type": "tool", "callID": "c1", "tool": "edit",
                                                      "state": ["status": "pending", "input": ["filePath": "a.swift", "oldString": "x", "newString": "y"]]],
                                               role: "assistant")
        guard case .toolCall(let call)? = edit.first?.kind else { return #expect(Bool(false)) }
        #expect(call.summary == "a.swift" && call.edits.first?.lines == ["-x", "+y"] && edit.count == 1)
        let patch = AgentRecordDecoder.opencode(part: ["type": "patch", "hash": "abc", "files": ["a.swift", "b.swift"]], role: "assistant")
        #expect(patch.map(\.kind) == [.quiet(.init(.info, "Changed 2 files: a.swift, b.swift"))])
        let image = AgentRecordDecoder.opencode(part: ["type": "file", "mime": "image/png", "filename": "shot.png",
                                                       "url": "data:image/png;base64,iVBORw0KGgo="], role: "user")
        #expect(image.map(\.kind) == [.prompt(.init(text: "", images: [.init(mediaType: "image/png", base64: "iVBORw0KGgo=")]))])
        let file = AgentRecordDecoder.opencode(part: ["type": "file", "mime": "text/plain", "filename": "notes.txt", "url": "file:///x/notes.txt"],
                                               role: "user")
        #expect(file.map(\.kind) == [.prompt(.init(text: "[File: notes.txt]"))])
        #expect(AgentRecordDecoder.opencode(part: ["type": "step-finish", "reason": "tool-calls"], role: "assistant").isEmpty)
        #expect(AgentRecordDecoder.opencode(part: ["type": "step-finish", "reason": "stop"], role: "assistant").map(\.kind) == [.turnEnd(durationMs: nil)])
        #expect(AgentRecordDecoder.opencode(part: ["type": "text", "text": "context", "synthetic": true], role: "user").isEmpty)
        #expect(AgentRecordDecoder.opencode(part: ["type": "step-start"], role: "assistant").isEmpty)
        #expect(AgentRecordDecoder.opencode(part: ["type": "brand-new"], role: "assistant").map(\.kind) == [.unknown("opencode:brand-new")])
        // A thought is timed by its own start and end.
        var reader = LiveChat.Opencode(source: .database(path: "/nowhere", session: "s"))
        let data = json(["type": "reasoning", "text": "Hm.", "time": ["start": 1000, "end": 4000]])
        _ = reader.take([OpencodeSessions.PartRow(id: "p", messageID: "m", role: "assistant", messageTime: 1, updated: 5, data: data)])
        #expect(reader.items.map(\.kind) == [.thinking("Hm.", seconds: 3)])
    }

    @Test func theOlderJSONStorageGivesTheSameItems() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let path = home + "/.local/share/opencode/opencode.db"
        try fixture(path)
        var fromDatabase = LiveChat.Opencode(source: .database(path: path, session: "ses_a"))
        _ = fromDatabase.poll()

        let storage = OpencodePaths.storageFolder(home: home, environment: [:])
        func write(_ object: [String: Any], _ relative: String, at date: Date = Date()) throws {
            let file = storage + "/" + relative
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: file))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
        }
        try write(["id": "ses_a", "directory": project, "title": "Tests", "time": ["created": 1000, "updated": 9000]], "session/proj/ses_a.json")
        try write(["id": "msg_1", "sessionID": "ses_a", "role": "user", "time": ["created": 1000]], "message/ses_a/msg_1.json")
        try write(["id": "msg_2", "sessionID": "ses_a", "role": "assistant", "time": ["created": 2000]], "message/ses_a/msg_2.json")
        let old = Date(timeIntervalSince1970: 1_000_000)
        try write(prompt, "part/msg_1/prt_1.json", at: old)
        try write(words, "part/msg_2/prt_2.json", at: old)
        try write(read, "part/msg_2/prt_3.json", at: old)
        try write(running("running"), "part/msg_2/prt_4.json", at: old)
        var fromStorage = LiveChat.Opencode(source: .storage(folder: storage, session: "ses_a"))
        _ = fromStorage.poll()
        #expect(said(fromStorage.items) == said(fromDatabase.items))
        #expect(fromStorage.items.map(\.id) == fromDatabase.items.map(\.id))
        #expect(fromStorage.poll().isEmpty)
        try write(running("completed", output: "All tests passed"), "part/msg_2/prt_4.json", at: old.addingTimeInterval(60))
        #expect(said(fromStorage.poll()) == ["result call_run: All tests passed"])
    }

    @Test func theSessionIsFoundAsTheSessionListFindsIt() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let path = home + "/.local/share/opencode/opencode.db"
        try fixture(path)
        let since = Date(timeIntervalSince1970: 5)
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, home: home) == .database(path: path, session: "ses_a"))
        // Written before the agent started, and not named: an older session, not this tab's.
        #expect(LiveChat.Opencode.locate(folder: project, since: Date(timeIntervalSince1970: 10), named: nil, home: home) == nil)
        #expect(LiveChat.Opencode.locate(folder: project, since: Date(timeIntervalSince1970: 10), named: "ses_a", home: home)
                    == .database(path: path, session: "ses_a"))
        #expect(LiveChat.Opencode.locate(folder: "/elsewhere", since: since, named: nil, home: home) == nil)
    }

    @Test func aSecondAgentInTheSameFolderKeepsItsOwnSession() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let path = home + "/.local/share/opencode/opencode.db"
        try fixture(path)
        try exec(path, "INSERT INTO session VALUES ('ses_b', NULL, '\(project)', 'Other', NULL, 1500, 9500, NULL);")
        let since = Date(timeIntervalSince1970: 5)
        let a: LiveChat.Opencode.Source = .database(path: path, session: "ses_a")
        let b: LiveChat.Opencode.Source = .database(path: path, session: "ses_b")
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, home: home) == b)
        // The newest is the session another tab follows: this one finds the next newest.
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, taken: [b], home: home) == a)
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, taken: [a, b], home: home) == nil)
        // The same session in another store is not taken; a session the title names is this tab's whoever follows it.
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, taken: [.database(path: "/other.db", session: "ses_b")],
                                         home: home) == b)
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: "ses_b", taken: [b], home: home) == b)

        // The older storage of JSON files: the same rule.
        let storage = OpencodePaths.storageFolder(home: home, environment: [:])
        try? FileManager.default.removeItem(atPath: path)
        for (id, updated) in [("ses_c", 9000), ("ses_d", 9500)] {
            let file = storage + "/session/proj/" + id + ".json"
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let session: [String: Any] = ["id": id, "directory": project, "title": id, "time": ["created": 1000, "updated": updated]]
            try JSONSerialization.data(withJSONObject: session).write(to: URL(fileURLWithPath: file))
        }
        let d: LiveChat.Opencode.Source = .storage(folder: storage, session: "ses_d")
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, home: home) == d)
        #expect(LiveChat.Opencode.locate(folder: project, since: since, named: nil, taken: [d], home: home)
                    == .storage(folder: storage, session: "ses_c"))
    }

    /// Two OpenCode agents in one folder, one chat never opened: its session, claimed by the look at every agent tab, is
    /// never the other tab's even when it is the newest; a session the title names moves the claim.
    @Test func anOpencodeTabWithoutAChatStillKeepsItsSession() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let path = home + "/.local/share/opencode/opencode.db"
        try fixture(path)
        let since = Date(timeIntervalSince1970: 5)
        let a: LiveChat.Opencode.Source = .database(path: path, session: "ses_a")
        let b: LiveChat.Opencode.Source = .database(path: path, session: "ses_b")
        let claims = AgentSessionClaims()
        func find(named: String? = nil) -> (AgentSessionClaims.Taken) -> AgentSessionClaims.Session? {
            { taken in
                LiveChat.Opencode.locate(folder: self.project, since: since, named: named, taken: taken.opencode, home: home)
                    .map(AgentSessionClaims.Session.opencode)
            }
        }
        func holds(named: String?) -> (AgentSessionClaims.Session) -> Bool {
            { session in
                guard let named, case .opencode(let source) = session else { return true }
                return source.session == named
            }
        }
        // Tab A (no chat) claims the folder's only session.
        #expect(claims.settle("A", pid: 10, holds: holds(named: nil), find: find()) == .opencode(a))
        // Tab B's agent starts a session, then A writes again so its session is the newest: B's feed finds its own.
        try exec(path, "INSERT INTO session VALUES ('ses_b', NULL, '\(project)', 'Other', NULL, 1500, 9500, NULL);")
        try exec(path, "UPDATE session SET time_updated = 9900 WHERE id = 'ses_a';")
        #expect(claims.find("B", pid: 20, find()) == .opencode(b))
        #expect(claims.settle("A", pid: 10, holds: holds(named: nil), find: find()) == .opencode(a))
        #expect(claims.taken(except: "B").opencode == [a] && claims.taken(except: "A").opencode == [b])
        // A's title names B's old session after a switch inside OpenCode: the claim follows the title.
        #expect(claims.settle("A", pid: 10, holds: holds(named: "ses_b"), find: find(named: "ses_b")) == .opencode(b))
    }
}
