import Darwin
import Foundation

/// A live chat of an agent's terminal session (plan 041): the items the agent writes to its own transcript as it runs,
/// read again from where the last read ended. Claude Code's transcript, Codex's rollout and Command Code's session file
/// are each decoded by AgentRecordDecoder, and the chat is a projection of their records (plan 050 KTD5): a record of a
/// type not known is `hidden` (counted, its content not kept), the agent's own bookkeeping is left out, and a line not
/// yet whole waits for the rest. Every text shown is passed through `MCPRedaction` first, so a key pasted into a
/// session is masked in the chat as it is in read_file.
public enum LiveChat {
    /// The agents whose sessions are read for a live chat. Others have none, and their tabs offer no chat view.
    public typealias Agent = AgentFormat

    /// A file's change, as lines that begin with "+", "-" or " ", and what it did to the file when the agent says
    /// (apply_patch's Add, Update and Delete, or Claude Code's create and update).
    public struct Diff: Equatable, Sendable {
        public typealias Action = AgentRecord.Edit.Action
        public var path: String
        public var lines: [String]
        public var action: Action?

        public init(path: String, lines: [String], action: Action? = nil) {
            self.path = path
            self.lines = lines
            self.action = action
        }

        public var added: Int { lines.filter { $0.hasPrefix("+") }.count }
        public var removed: Int { lines.filter { $0.hasPrefix("-") }.count }
    }

    /// One step of a plan or to-do list the agent keeps.
    public struct PlanStep: Equatable, Sendable {
        public enum Status: String, Equatable, Sendable { case pending, active, done }
        public var text: String
        public var status: Status

        public init(text: String, status: Status) {
            self.text = text
            self.status = status
        }
    }

    /// A tool the agent called: its name, one line saying what on (a command, a file, a pattern), and the changes (one
    /// per file, in the order it names them) or a plan when it made them.
    public struct ToolCall: Equatable, Sendable {
        public var id: String?
        public var name: String
        public var summary: String
        public var diffs: [Diff]
        public var plan: [PlanStep]?
        /// Asked to run on in the background (run_in_background).
        public var background: Bool
        /// When the agent made the call, from its record's timestamp: the working row counts its time from it (plan 050
        /// R25), so a chat opened while a build runs says how long it has run. Not part of what the call is: two reads
        /// of the same call are equal with or without it.
        public var started: Date? = nil

        public init(id: String?, name: String, summary: String, diff: Diff? = nil, diffs: [Diff] = [], plan: [PlanStep]? = nil,
                    background: Bool = false) {
            self.id = id
            self.name = name
            self.summary = summary
            self.diffs = diff.map { [$0] + diffs } ?? diffs
            self.plan = plan
            self.background = background
        }

        /// The first file's change.
        public var diff: Diff? { diffs.first }

        public static func == (lhs: ToolCall, rhs: ToolCall) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.summary == rhs.summary && lhs.diffs == rhs.diffs
                && lhs.plan == rhs.plan && lhs.background == rhs.background
        }
    }

    /// How a call ended when its answer alone does not say: the user said no, the user stopped it while it ran, or
    /// the exit code its command ended with (Codex's item_completed).
    public enum CallEnd: Equatable, Sendable {
        case rejected
        case stopped
        case exit(Int)
    }

    /// A background task's end (Claude Code's task-notification): which task, the call that started it, how it ended.
    public typealias TaskEnd = AgentRecord.TaskNotice

    public enum Kind: Equatable, Sendable {
        /// What the user typed, and the pictures sent with it (plan 050 R14).
        case user(String, images: [ChatPicture] = [])
        /// The agent's words.
        case text(String)
        /// Its reasoning, shown folded, and how long the agent thought, when its file says (the whole seconds from the
        /// record before it to its own, plan 050 R28).
        case thinking(String, seconds: Int? = nil)
        case tool(ToolCall)
        /// A tool's answer, for the call with this id. `isError` when the agent marked it so or its command exited
        /// with a code that is not 0.
        case result(callID: String?, output: String, isError: Bool)
        /// The pictures the answer of the call with this id holds (a Read of a screenshot), drawn on its row.
        case images(callID: String?, [ChatPicture])
        /// How the call with this id ended, told apart from its answer.
        case ended(callID: String?, CallEnd)
        /// The call with this id started a subagent or a background task (`taskID`: the agent's id, or the command's
        /// task id), which goes on after its answer when `background`.
        case launched(callID: String?, taskID: String?, background: Bool)
        /// A background task ended (plan 050 R13).
        case taskEnded(TaskEnd)
        /// The user stopped the turn (Esc in Claude Code, Codex's turn_aborted).
        case interrupted
        /// The change a tool's answer says it made (Claude Code's structuredPatch and create or update), for the call
        /// with this id: it stands in for the change the call's input guessed. Empty lines: the answer names how, not
        /// what (a created file's patch is empty).
        case change(callID: String?, diff: Diff)
        /// The agent compacted its context here.
        case compacted
        /// What the agent's screen shows outside the conversation (plan 050 R12): a slash or ! command's output, a
        /// background task's notice, a recap, a notice, a hook's error, a rate limit.
        case quiet(ChatQuiet)
        /// A turn ended, with how long it took when the agent says.
        case turnEnd(durationMs: Int?)
        case error(String)
        /// A message waiting in the agent's queue (Claude Code's queue-operation enqueue): the user's, shown, or one Next Term or
        /// another session sent (a task notice), kept only so the queue's order holds.
        case queued(String, shown: Bool)
        /// A message left the queue: the one with this text (read into the turn, or taken back), or the oldest (nil: taken
        /// as the next prompt, which Claude Code records without its text).
        case unqueued(String?)
        /// Every queued message left it at once (the user took them all back to edit).
        case unqueuedAll
        /// A record the chat can't place (a type not known here): only that there was one is kept, never what it held,
        /// so a turn can say how many it doesn't show (plan 050 R11).
        case hidden
    }

    /// One item of the chat. Its id is where its line starts in the file and which block of the line it is, the same
    /// on every read (a subagent's own file's items start with its name). A subagent's item names whose it is: the
    /// Task call that started it, or its agent's id, which that call's answer names (plan 050 R13).
    public struct Item: Equatable, Sendable {
        public let id: String
        public var kind: Kind
        /// The call (a Task) whose subagent wrote it.
        public var ownerCall: String?
        /// The subagent that wrote it, when its call is not named.
        public var ownerAgent: String?

        public init(id: String, kind: Kind, ownerCall: String? = nil, ownerAgent: String? = nil) {
            self.id = id
            self.kind = kind
            self.ownerCall = ownerCall
            self.ownerAgent = ownerAgent
        }

        /// The main conversation's, not a subagent's.
        public var isMain: Bool { ownerCall == nil && ownerAgent == nil }
    }

    /// A subagent's own file beside a Claude Code session file (`<session>/subagents/agent-<id>.jsonl`), and the Task
    /// call that started it when its meta file names it.
    public struct Subagent: Equatable, Hashable, Sendable {
        public let path: String
        public let agentID: String
        public let toolUseID: String?

        public init(path: String, agentID: String, toolUseID: String?) {
            self.path = path
            self.agentID = agentID
            self.toolUseID = toolUseID
        }
    }

    /// The subagent files of the Claude Code session file at `sessionPath`, by name: none for another agent's file or
    /// a session with no subagents.
    public static func subagents(ofSession sessionPath: String) -> [Subagent] {
        guard sessionPath.hasSuffix(".jsonl") else { return [] }
        let folder = (String(sessionPath.dropLast(6)) as NSString).appendingPathComponent("subagents")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return files.filter { $0.hasPrefix("agent-") && $0.hasSuffix(".jsonl") }.sorted().compactMap { (file: String) -> Subagent? in
            let id = String(file.dropFirst(6).dropLast(6))
            guard !id.isEmpty else { return nil }
            let meta = (folder as NSString).appendingPathComponent("agent-" + id + ".meta.json")
            let fields = (try? Data(contentsOf: URL(fileURLWithPath: meta)))
                .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            return Subagent(path: (folder as NSString).appendingPathComponent(file), agentID: id,
                            toolUseID: fields?["toolUseId"] as? String)
        }
    }

    /// A long transcript is read from this many bytes before its end at first, not from its start.
    public static let startBytes = 1_048_576

    /// Reads one session file in steps: `feed` takes the bytes appended since the last step and gives the items they
    /// complete. A line not yet whole waits for the rest. The file's tail (AgentFileTail) with the chat's projection.
    public struct Reader: Sendable {
        public let agent: Agent
        public private(set) var tail: AgentFileTail

        /// Where in the file the next bytes start.
        public var offset: Int { tail.offset }
        /// Where the first line read starts: 0 when nothing before it was left unread (AgentFileTail.windowStart).
        public var windowStart: Int? { tail.windowStart }

        /// `start`: the byte the reading starts at (0, or `startBytes` before a long file's end). `subagent`: the file
        /// is that subagent's own, and its items are its.
        public init(agent: Agent, start: Int = 0, masks: Bool = true, subagent: Subagent? = nil) {
            self.agent = agent
            self.tail = AgentFileTail(format: agent, offset: start,
                                      projections: [Projection(format: agent, masks: masks, subagent: subagent)])
        }

        /// Where a file of `size` bytes is first read from.
        public static func start(size: Int) -> Int { max(0, size - LiveChat.startBytes) }

        /// The items in `data`, the bytes that follow `offset` in the file.
        public mutating func feed(_ data: Data) -> [Item] {
            tail.feed(data)
            return tail.update(Projection.self) { $0.drain() } ?? []
        }
    }

    /// The chat's projection of a session file's records (plan 050 KTD5): the items each line gives, named by where the
    /// line starts and which of its items each is, gathered until `drain` takes them. Every line is read.
    public struct Projection: AgentRecordProjection {
        public let format: AgentFormat
        public let masks: Bool
        /// The subagent whose own file this is, if it is one.
        public let subagent: Subagent?
        /// The items read since the last `drain`.
        public private(set) var added: [Item] = []
        /// The timestamp of the last record read: a thought's seconds count from it.
        private var time: String?

        public init(format: AgentFormat, masks: Bool = true, subagent: Subagent? = nil) {
            self.format = format
            self.masks = masks
            self.subagent = subagent
        }

        public var markers: [Data]? { nil }

        /// A record handed in without its line's place is named as if its line started the file.
        public mutating func take(_ record: AgentRecord) { take([record], at: 0) }

        public mutating func take(_ records: [AgentRecord], at offset: Int) {
            added += LiveChat.items(records, at: offset, format: format, masks: masks, subagent: subagent, time: &time)
        }

        public mutating func reset() {
            added = []
            time = nil
        }

        /// The items read since the last drain, which are then forgotten here.
        public mutating func drain() -> [Item] {
            defer { added = [] }
            return added
        }
    }

    /// The items of the part of a file before where a chat's reading started (Load earlier, plan 050 R10), and where
    /// they start now: 0 once the file's first byte is reached.
    public struct Earlier: Equatable, Sendable {
        public var items: [Item]
        public var start: Int
    }

    /// The items in `data`, the bytes from `start` up to where the reading started (a line's start): the line `start`
    /// falls in is left out unless `start` is 0, as the tail's first is.
    public static func earlier(_ data: Data, from start: Int, agent: Agent, masks: Bool = true) -> Earlier {
        var tail = AgentFileTail(format: agent, offset: start, projections: [Projection(format: agent, masks: masks)])
        tail.feed(data)
        let items = tail.update(Projection.self) { $0.drain() } ?? []
        return Earlier(items: items, start: tail.windowStart ?? (start + data.count))
    }

    /// Reads `bytes` (`startBytes` by default) of the file at `path` before `before`, where a chat's reading started,
    /// and gives their items; a line longer than that is read whole. Nil when the file can't be read or is no longer
    /// the file `identity` names (it was replaced: the chat starts again anyway). Off the main thread.
    public static func earlier(path: String, before: Int, agent: Agent, identity: AgentFileTail.Identity?, masks: Bool = true,
                               bytes: Int = startBytes) -> Earlier? {
        guard before > 0, bytes > 0, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, Int(info.st_size) >= before else { return nil }
        if let identity, identity != AgentFileTail.Identity(device: Int(info.st_dev), inode: UInt64(info.st_ino)) { return nil }
        var size = bytes
        while true {
            let from = max(0, before - size)
            guard (try? handle.seek(toOffset: UInt64(from))) != nil, let data = try? handle.read(upToCount: before - from),
                  data.count == before - from else { return nil }
            // The line `from` falls in is skipped: it must end before `before`, or nothing would be read.
            if from == 0 || data.dropLast().contains(0x0A) { return earlier(data, from: from, agent: agent, masks: masks) }
            size *= 2
        }
    }

    /// The items of one line: none for an empty or unreadable one (a line cut mid-write is read again only if it ends).
    public static func items(line: Data, at offset: Int, agent: Agent, masks: Bool = true) -> [Item] {
        items(AgentRecordDecoder.records(line: line, format: agent), at: offset, format: agent, masks: masks)
    }

    /// The items of one line's records, which starts at `offset` in the file. A subagent's record is its (by the call
    /// or the agent it names, or `subagent`'s own file); one that names neither is not kept, as it can't be placed.
    public static func items(_ records: [AgentRecord], at offset: Int, format: AgentFormat, masks: Bool = true,
                             subagent: Subagent? = nil) -> [Item] {
        var time: String?
        return items(records, at: offset, format: format, masks: masks, subagent: subagent, time: &time)
    }

    /// The same, `time` the timestamp of the record read before them (kept for the next line's): a thought's seconds
    /// are from it to the thought's own.
    static func items(_ records: [AgentRecord], at offset: Int, format: AgentFormat, masks: Bool, subagent: Subagent?,
                      time: inout String?) -> [Item] {
        let prefix = subagent.map { "agent-" + $0.agentID + ":" } ?? ""
        var out: [Item] = []
        for record in records {
            let thought = thoughtSeconds(record, after: time)
            if let stamp = record.time { time = stamp }
            var call: String?
            var agent: String?
            if let subagent {
                call = subagent.toolUseID
                agent = subagent.agentID
            } else if record.isSidechain || record.ownerToolID != nil {
                call = record.ownerToolID
                agent = record.agentID
                if call == nil, agent == nil { continue }
            }
            for found in kinds([record], format: format) {
                var kind = found
                if case .thinking(let text, nil) = found, let thought { kind = .thinking(text, seconds: thought) }
                out.append(Item(id: prefix + "\(offset)#\(out.count)", kind: masks ? masked(kind) : kind, ownerCall: call, ownerAgent: agent))
            }
        }
        return out
    }

    /// How long the agent thought before `record`, when it is a thought: whole seconds from the record before it
    /// (`after`'s timestamp) to its own, nil under one second or when either has no time.
    static func thoughtSeconds(_ record: AgentRecord, after: String?) -> Int? {
        guard case .thought = record.kind, let after, let stamp = record.time,
              let start = AgentSessions.parseDate(after), let end = AgentSessions.parseDate(stamp) else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard seconds >= 1, seconds < 86_400 else { return nil }
        return Int(seconds.rounded(.down))
    }

    /// What the chat shows of a line's records: the conversation's, a subagent's among them, its outputs as the record
    /// keeps them (whole, up to the decoder's memory guard), how each call ended and where the user stopped a turn.
    /// What the terminal shows outside the conversation is a quiet row (plan 050 R12), a rate limit's error among them.
    /// Usage and lines that are not records are not shown; nor is a Claude Code system record of a kind not known, or an
    /// image sent alone to Codex or Command Code. A prompt's or an answer's pictures go with it (plan 050 R14); one that
    /// can't be read is the words "[Image]".
    public static func kinds(_ records: [AgentRecord], format: AgentFormat) -> [Kind] {
        records.flatMap { (record: AgentRecord) -> [Kind] in
            if case .toolResult(let result) = record.kind {
                let shown = ChatPicture.of(result.images)
                var out: [Kind] = [.result(callID: result.callID, output: ChatPicture.words(result.output, missing: shown.missing),
                                           isError: failed(result))]
                if !shown.pictures.isEmpty { out.append(.images(callID: result.callID, shown.pictures)) }
                // A call the user said no to changed nothing.
                if result.rejected { return out + [.ended(callID: result.callID, .rejected)] }
                if result.interrupted { out.append(.ended(callID: result.callID, .stopped)) }
                if let change = change(result) { out.append(.change(callID: result.callID, diff: change)) }
                if result.agentID != nil || result.background {
                    out.append(.launched(callID: result.callID, taskID: result.agentID ?? result.backgroundTaskID, background: result.background))
                }
                return out
            }
            return kind(record, format: format).map { [$0] } ?? []
        }
    }

    /// What the chat shows of one record that is not a tool's answer.
    static func kind(_ record: AgentRecord, format: AgentFormat) -> Kind? {
        switch record.kind {
        case .prompt(let prompt):
            guard !prompt.text.isEmpty || (!prompt.images.isEmpty && (format == .claude || format == .opencode)) else { return nil }
            let shown = ChatPicture.of(prompt.images)
            return .user(ChatPicture.words(prompt.text, missing: shown.missing), images: shown.pictures)
        case .text(let text): return .text(text)
        case .thought(let text): return .thinking(text)
        case .toolCall(let call):
            var shown = toolCall(call)
            shown.started = record.time.flatMap(AgentSessions.parseDate)
            return .tool(shown)
        case .toolResult(let result):
            return .result(callID: result.callID, output: result.output, isError: failed(result))
        case .toolExit(let callID, let code): return .ended(callID: callID, .exit(code))
        case .interrupt: return .interrupted
        case .compacted: return .compacted
        case .turnEnd(let ms): return .turnEnd(durationMs: ms)
        case .error(let text, let rateLimit):
            return rateLimit ? .quiet(ChatQuiet(.rateLimit, text.isEmpty ? ChatQuiet.rateLimitWords(reached: true, resetsAt: nil) : text)) : .error(text)
        case .quiet(let quiet): return self.quiet(quiet)
        case .queue(.enqueued(let text, let shown)): return .queued(text, shown: shown)
        case .queue(.dequeued(let text)): return .unqueued(text)
        case .queue(.cleared): return .unqueuedAll
        case .unknown(let type?) where !type.hasPrefix("system:"): return .hidden
        case .unknown, .usage: return nil
        }
    }

    /// A quiet record's row: none for one with no words, but a rate limit always says it is one; a hook's error says
    /// it is one.
    static func quiet(_ quiet: AgentRecord.Quiet) -> Kind? {
        let text = quiet.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch quiet.kind {
        case .rateLimit:
            return .quiet(ChatQuiet(.rateLimit, text.isEmpty ? ChatQuiet.rateLimitWords(reached: true, resetsAt: nil) : text))
        case .hookError:
            return text.isEmpty ? nil : .quiet(ChatQuiet(.hookError, "Hook error: " + text))
        case .commandOutput: return text.isEmpty ? nil : .quiet(ChatQuiet(.commandOutput, text))
        case .notification:
            if var task = quiet.task {
                task.summary = text
                return .taskEnded(task)
            }
            return text.isEmpty ? nil : .quiet(ChatQuiet(.notification, text))
        case .recap: return text.isEmpty ? nil : .quiet(ChatQuiet(.recap, text))
        case .info: return text.isEmpty ? nil : .quiet(ChatQuiet(.info, text))
        }
    }

    /// One rule for every agent (plan 050 R5): an answer failed when the agent marked it as an error or its command
    /// exited with a code that is not 0.
    static func failed(_ result: AgentRecord.ToolResult) -> Bool {
        result.isError || (result.exitCode.map { $0 != 0 } ?? false)
    }

    /// The change a tool's answer records: its file, how, and the agent's own patch lines when it has them. Nil when
    /// the answer names neither a patch nor how it changed the file.
    static func change(_ result: AgentRecord.ToolResult) -> Diff? {
        let lines: [String] = (result.patch ?? []).flatMap(\.lines)
        let action: Diff.Action?
        switch result.fileAction {
        case .create?: action = .add
        case .update?: action = .update
        case nil: action = lines.isEmpty ? nil : .update
        }
        guard action != nil || !lines.isEmpty else { return nil }
        return Diff(path: result.filePath ?? "", lines: lines, action: action)
    }

    /// A tool call as the chat shows it: one diff per file it changes, in the order it names them.
    static func toolCall(_ call: AgentRecord.ToolCall) -> ToolCall {
        let diffs: [Diff] = call.edits.map { Diff(path: $0.path, lines: $0.lines, action: $0.action) }
        return ToolCall(id: call.id, name: call.name, summary: call.summary, diffs: diffs, plan: call.plan, background: call.background)
    }

    /// The session file a Command Code tab writes: `id`'s when its line resumed one, else the newest transcript (not its
    /// checkpoints or prompts files) whose header's folder is `folder` and that was written since `since`, the time the
    /// agent started. In ~/.commandcode/projects/<project>/<id>.jsonl. A file in `taken` is another tab's session (a second
    /// agent in the same folder): never this one's newest.
    public static func commandCodeFile(folder: String, since: Date, id: String? = nil, taken: Set<String> = [],
                                       home: String = NSHomeDirectory()) -> String? {
        let base = (home as NSString).appendingPathComponent(".commandcode/projects")
        guard let projects = try? FileManager.default.contentsOfDirectory(atPath: base) else { return nil }
        let want = canonicalPath(folder)
        // An id that is not a plain name could lead out of the folder: it names no file.
        if let id, id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) == nil { return nil }
        var best: (path: String, date: Date)?
        for project in projects where !project.hasPrefix(".") {
            let directory = (base as NSString).appendingPathComponent(project)
            if let id {
                let path = (directory as NSString).appendingPathComponent(id + ".jsonl")
                if FileManager.default.fileExists(atPath: path) { return path }
                continue
            }
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory) else { continue }
            for file in files where file.hasSuffix(".jsonl") && !file.dropLast(6).contains(".") {
                let path = (directory as NSString).appendingPathComponent(file)
                guard !taken.contains(path), let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date, date >= since,
                      date > (best?.date ?? .distantPast),
                      let head = AgentSessions.readHead(path, bytes: 8192),
                      let first = head.split(separator: 0x0A, maxSplits: 1).first,
                      let header = (try? JSONSerialization.jsonObject(with: Data(first))) as? [String: Any],
                      header["type"] as? String == "session", let cwd = header["cwd"] as? String, canonicalPath(cwd) == want else { continue }
                best = (path, date)
            }
        }
        return best?.path
    }

    // MARK: Masking

    static func masked(_ kind: Kind) -> Kind {
        func m(_ text: String) -> String { MCPRedaction.redactSparingPaths(text) }
        switch kind {
        case .user(let text, let images): return .user(m(text), images: images)
        case .text(let text): return .text(m(text))
        case .thinking(let text, let seconds): return .thinking(m(text), seconds: seconds)
        case .error(let text): return .error(m(text))
        case .result(let id, let output, let isError): return .result(callID: id, output: m(output), isError: isError)
        case .tool(var call):
            call.summary = m(call.summary)
            call.diffs = call.diffs.map { Diff(path: $0.path, lines: $0.lines.map(m), action: $0.action) }
            call.plan = call.plan?.map { PlanStep(text: m($0.text), status: $0.status) }
            return .tool(call)
        case .change(let id, let diff): return .change(callID: id, diff: Diff(path: diff.path, lines: diff.lines.map(m), action: diff.action))
        case .quiet(let quiet): return .quiet(ChatQuiet(quiet.kind, m(quiet.text)))
        case .taskEnded(var task):
            task.summary = m(task.summary)
            return .taskEnded(task)
        case .queued(let text, let shown): return .queued(m(text), shown: shown)
        case .unqueued(let text): return .unqueued(text.map(m))
        case .compacted, .turnEnd, .hidden, .unqueuedAll, .ended, .interrupted, .launched, .images: return kind
        }
    }
}

// MARK: - OpenCode

extension LiveChat {
    /// The live chat of an OpenCode session (plan 050 U24, KTD14): OpenCode keeps it in its store, not in a file, and
    /// writes a part again each time it changes, so the store is read, not followed. Each read takes the parts written
    /// since the last read's newest (`poll`), decodes each one whole (AgentRecordDecoder.opencode) and puts its items in
    /// its place: a part read again replaces its own items, so a tool that completed gives its answer once, not its row
    /// twice. Items are named by their part's id and which of its items each is, the same on every read.
    public struct Opencode: Sendable {
        /// Where the session is: in one of OpenCode's databases, or in its older storage of JSON files.
        public enum Source: Equatable, Hashable, Sendable {
            case database(path: String, session: String)
            case storage(folder: String, session: String)

            public var session: String {
                switch self {
                case .database(_, let session), .storage(_, let session): return session
                }
            }
        }

        public let source: Source
        public let masks: Bool
        /// Every item read, in the conversation's order.
        public private(set) var items: [Item] = []

        private struct Part: Sendable {
            var key: Key
            var items: [Item]
            var updated: Int
        }

        /// A part's place: its message's start and id, then its own id (OpenCode's ids grow with time).
        private struct Key: Comparable, Sendable {
            var messageTime: Int
            var messageID: String
            var partID: String

            static func < (a: Key, b: Key) -> Bool {
                if a.messageTime != b.messageTime { return a.messageTime < b.messageTime }
                if a.messageID != b.messageID { return a.messageID < b.messageID }
                return a.partID < b.partID
            }
        }

        private var parts: [String: Part] = [:]
        private var order: [String] = []
        /// The newest part write read, in ms: the next read starts there (a part written in the same ms is read again
        /// and, unchanged, skipped).
        private var cursor = 0

        public init(source: Source, masks: Bool = true) {
            self.source = source
            self.masks = masks
        }

        /// Where an OpenCode tab's session is, as the session list finds it (OpencodeSessions.chatSource): `named`'s
        /// (resumed by the agent's line, or named by its title), else the folder's newest written since `since` that is
        /// not in `taken`, the sessions other tabs follow. Never on the main thread.
        public static func locate(folder: String, since: Date, named: String?, taken: Set<Source> = [], home: String) -> Source? {
            OpencodeSessions.chatSource(folder: folder, since: since, named: named, taken: taken, home: home)
        }

        /// Reads what was written since the last read and gives the items it added or changed. Off the main thread.
        public mutating func poll() -> [Item] {
            switch source {
            case .database(let path, let session):
                return take(OpencodeSessions.parts(path, session: session, since: cursor))
            case .storage(let folder, let session):
                let seen = parts.mapValues(\.updated)
                return take(OpencodeSessions.storageParts(folder, session: session, seen: seen))
            }
        }

        /// Takes `rows`, parts read from the store: each one's items replace the ones it gave before. Gives the items
        /// that are new or changed.
        mutating func take(_ rows: [OpencodeSessions.PartRow]) -> [Item] {
            var changed: [Item] = []
            var moved = false
            for row in rows {
                cursor = max(cursor, row.updated)
                if let had = parts[row.id], had.updated == row.updated, row.updated != 0 { continue }
                guard let part = (try? JSONSerialization.jsonObject(with: Data(row.data.utf8))) as? [String: Any] else { continue }
                let made = items(of: part, row: row)
                let key = Key(messageTime: row.messageTime, messageID: row.messageID, partID: row.id)
                let before = parts[row.id]?.items ?? []
                for item in made where !before.contains(item) { changed.append(item) }
                if parts[row.id] == nil { insert(row.id, key: key) }
                if before != made { moved = true }
                parts[row.id] = Part(key: key, items: made, updated: row.updated)
            }
            if moved { items = order.flatMap { parts[$0]?.items ?? [] } }
            return changed
        }

        private mutating func insert(_ id: String, key: Key) {
            // Almost always the last: found from the end.
            var index = order.count
            while index > 0, let previous = parts[order[index - 1]], key < previous.key { index -= 1 }
            order.insert(id, at: index)
        }

        /// One part's items, named by the part, a thought timed from its own start and end.
        private func items(of part: [String: Any], row: OpencodeSessions.PartRow) -> [Item] {
            let records = AgentRecordDecoder.opencode(part: part, role: row.role)
            let found = LiveChat.items(records, at: 0, format: .opencode, masks: masks)
            let time = part["time"] as? [String: Any]
            let seconds: Int? = {
                guard let start = AgentRecordDecoder.int(time?["start"]), let end = AgentRecordDecoder.int(time?["end"]) else { return nil }
                let whole = (end - start) / 1000
                return whole >= 1 && whole < 86_400 ? whole : nil
            }()
            return found.enumerated().map { (index: Int, item: Item) -> Item in
                var kind = item.kind
                if case .thinking(let text, nil) = kind, let seconds { kind = .thinking(text, seconds: seconds) }
                return Item(id: row.id + "#\(index)", kind: kind)
            }
        }
    }
}
