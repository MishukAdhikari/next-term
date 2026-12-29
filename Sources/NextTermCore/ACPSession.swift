import Foundation

/// What an agent session holds, as the agent's ACP messages build it: the conversation, each tool call and its status,
/// the plan, a permission request waiting for an answer, and how each turn ended. `nxtrm agent` draws it
/// (`ACPTranscript`) and reports its state to the tab. Plan 030.
public struct ACPSession: Sendable {
    /// Why a turn ended, as the agent's `stopReason` says.
    public enum StopReason: String, Sendable {
        case endTurn = "end_turn"
        case maxTokens = "max_tokens"
        case maxTurnRequests = "max_turn_requests"
        case refusal
        case cancelled

        /// The turn's closing line.
        public var words: String {
            switch self {
            case .endTurn: return "Done"
            case .maxTokens: return "Hit the token limit"
            case .maxTurnRequests: return "Hit the turn limit"
            case .refusal: return "Refused"
            case .cancelled: return "Stopped"
            }
        }
    }

    public struct ToolCall: Equatable, Sendable {
        /// Where the call stands (plan 050's row lifecycle): waiting for the user, running, then how it ended. The first
        /// four are ACP's own; `rejected` (the user said no) and `stopped` (a stop ended the turn while it ran) are
        /// Next Term's, and a later update never changes them.
        public enum Status: String, Sendable {
            case pending, inProgress = "in_progress", completed, failed, rejected, stopped

            /// The call has not ended: it waits for the user or runs.
            public var isOpen: Bool { self == .pending || self == .inProgress }
        }

        public struct FileChange: Equatable, Sendable {
            public let path: String
            public let added: Int
            public let removed: Int
            /// A new file: the agent gave no text before.
            public let created: Bool
        }

        public let id: String
        public var title: String
        public var kind: String
        public var status: Status
        /// The text the tool call shows (its output), joined.
        public var output: String
        public var changes: [FileChange]
        /// The call (a Task) whose subagent made this one, when the driver says (plan 050 R13).
        public var parent: String? = nil
        /// How long it has run, in seconds, as the agent last said while it ran (Claude Code's tool_progress, plan 050
        /// R25): the working row's time. Nil when the agent never says.
        public var elapsed: Double? = nil
        /// The pictures its content holds (plan 050 R14), drawn on its row.
        public var images: [ChatPicture] = []
    }

    public struct PlanEntry: Equatable, Sendable {
        public enum Status: String, Sendable {
            case pending, inProgress = "in_progress", completed
        }

        public let content: String
        public let status: Status

        public init(content: String, status: Status) {
            self.content = content
            self.status = status
        }
    }

    /// A permission request the agent waits on.
    public struct Permission: Equatable, Sendable {
        public struct Option: Equatable, Sendable {
            public let id: String
            public let name: String
            /// allow_once, allow_always, reject_once or reject_always.
            public let kind: String
        }

        /// The agent's request id, which the answer goes back with.
        public let requestID: ACPWire.Value
        /// What the agent asks to do: its tool call's title.
        public let action: String
        /// The agent's options. An allow_always one is answered only once the user approves on the Mac (R16): the tab's
        /// keys can't tell the user from an agent steering the session.
        public let options: [Option]
        /// The option the menu's cursor is on.
        public var highlighted: Int
        /// A question the agent asks (Claude's AskUserQuestion), not a permission: its menu has no "Do you want to
        /// allow" lead, and its options are the answers.
        public var isQuestion = false
        /// The tool call the request is for, when the agent names it: a Reject ends that call as rejected.
        public var toolCallID: String?
    }

    public enum Item: Equatable, Sendable {
        case prompt(String)
        case message(String)
        case thought(String)
        /// A tool call, by id (`tools` holds it).
        case tool(String)
        /// The plan as it stands (one per turn, updated in place).
        case plan
        /// A permission request, open while it is `pending`, and how it was answered after.
        case permission(action: String, answer: String?)
        case turnEnded(StopReason)
        /// A line of Next Term's own: an error, a note.
        case note(String)
        /// One dim line of what the agent's screen shows outside the conversation: a compaction, a rate limit, a mode
        /// change (plan 050 R12).
        case quiet(ChatQuiet)
    }

    /// The `sessionUpdate` Next Term's own drivers send a quiet row with (`quietUpdate`): not ACP's, so an agent's
    /// update never names it by chance.
    public static let quietKind = "nextterm_quiet"

    /// A quiet row as `session/update` params, for `apply(update:)`: how Claude Code's and Codex's drivers send their
    /// compactions and rate limits, so the journal replays them as it does every other update.
    public static func quietUpdate(_ quiet: ChatQuiet) -> ACPWire.Value {
        .object(["update": .object(["sessionUpdate": .string(quietKind), "kind": .string(quiet.kind.rawValue),
                                    "text": .string(quiet.text)])])
    }

    /// The field of a `tool_call` update Next Term's own drivers name a subagent's Task in (`parentUpdate`): not ACP's.
    public static let parentKey = "nexttermParentToolCallId"

    /// The `sessionUpdate` a driver says how long a running call has run with (`progressUpdate`): not ACP's.
    public static let progressKind = "nextterm_tool_progress"

    /// A running call's time as `session/update` params: Claude Code's tool_progress.
    public static func progressUpdate(callID: String, seconds: Double) -> ACPWire.Value {
        .object(["update": .object(["sessionUpdate": .string(progressKind), "toolCallId": .string(callID),
                                    "seconds": .number(seconds)])])
    }

    /// The `sessionUpdate` a driver sends a running call's new output with (`outputDelta`): not ACP's, whose
    /// tool_call_update sends the whole content each time. It is added to what the call showed.
    public static let outputDeltaKind = "nextterm_output_delta"

    /// Output a running call printed, as `session/update` params: Codex's item/commandExecution/outputDelta.
    public static func outputDelta(callID: String, text: String) -> ACPWire.Value {
        .object(["update": .object(["sessionUpdate": .string(outputDeltaKind), "toolCallId": .string(callID),
                                    "delta": .string(text)])])
    }

    public private(set) var items: [Item] = []
    /// The pictures of the prompts and messages, by their place in `items` (plan 050 R14).
    public private(set) var images: [Int: [ChatPicture]] = [:]
    public private(set) var tools: [String: ToolCall] = [:]
    /// The calls each Task's subagent made, by the Task's id, in order: they are its rows, not the conversation's.
    public private(set) var children: [String: [String]] = [:]
    public private(set) var plan: [PlanEntry] = []
    public private(set) var pending: Permission?
    /// A turn is running: from the prompt until the agent answers it.
    public private(set) var working = false
    /// The index in `items` where the current (or last) turn starts.
    public private(set) var turnStart = 0
    public private(set) var lastStop: StopReason?
    /// Why the last turn failed, on one line, until the next prompt: nil when it ended by itself or was stopped.
    public private(set) var lastFailure: String?
    /// The agent's commands, for the input line's "/" (R12).
    public private(set) var commands: [String] = []
    /// The context used and its size, and the cost so far, when the agent sends them.
    public private(set) var usage: String?
    /// The context the last request used and the model's window, when the agent sends them: the chat's usage line.
    public private(set) var contextUsage: AgentUsage?
    /// The calls that ended as rejected or stopped, by id: what later updates of them can no longer change.
    private var settled: [String: ToolCall.Status] = [:]

    public init() {}

    /// Where each change below is also written (plan 047 D2): the CLI's journal, which the app replays into its chat.
    public var recorder: ACPSessionJournal.Recorder?

    /// The agent's last message of the current or last turn, whole.
    public var lastMessage: String {
        for item in items[turnStart...].reversed() {
            if case .message(let text) = item { return text }
        }
        return ""
    }

    /// The user sends a prompt: a new turn starts.
    public mutating func prompted(_ text: String) {
        recorder?.record(.prompted(text))
        // A new prompt while calls are still open: they were stopped.
        stopOpenCalls()
        turnStart = items.count
        items.append(.prompt(text))
        working = true
        lastStop = nil
        lastFailure = nil
    }

    /// The agent answered the prompt: the turn is over. An open permission request is gone with it.
    public mutating func turnEnded(_ raw: String?) {
        recorder?.record(.turnEnded(raw))
        let reason = raw.flatMap(StopReason.init(rawValue:)) ?? .endTurn
        if pending != nil { answered("Cancelled") }
        // A stopped turn's open calls were stopped with it; a turn that ended on its own leaves them as the agent said.
        if reason == .cancelled { stopOpenCalls() }
        working = false
        lastStop = reason
        lastFailure = nil
        items.append(.turnEnded(reason))
    }

    /// The prompt failed: the agent answered it with an error.
    public mutating func turnFailed(_ message: String) {
        recorder?.record(.turnFailed(message))
        if pending != nil { answered("Cancelled") }
        working = false
        lastStop = nil
        let words = Self.oneLine(message, limit: Self.wholeLimit)
        lastFailure = words
        items.append(.note("The agent answered with an error: " + words))
    }

    public mutating func note(_ text: String) {
        recorder?.record(.note(text))
        items.append(.note(text))
    }

    /// A `session/update` notification's params.
    public mutating func apply(update params: ACPWire.Value) {
        recorder?.record(.update(params))
        guard let update = params["update"], let kind = update["sessionUpdate"]?.string else { return }
        switch kind {
        case "agent_message_chunk":
            append(content: update["content"], as: .message(""))
        case "agent_thought_chunk":
            append(text: Self.text(of: update["content"]), as: .thought(""))
        case "user_message_chunk":
            // A replay (session/load) sends the user's words back; a live turn already shows them.
            if !working { append(content: update["content"], as: .prompt("")) }
        case "tool_call":
            guard let id = update["toolCallId"]?.string else { return }
            var call = ToolCall(id: id, title: "", kind: "other", status: .pending, output: "", changes: [])
            merge(update, into: &call)
            if tools[id] == nil {
                // A subagent's call under its Task, when the Task is known and is not this call.
                if let parent = update[Self.parentKey]?.string, parent != id, tools[parent] != nil {
                    call.parent = parent
                    children[parent, default: []].append(id)
                } else {
                    items.append(.tool(id))
                }
            } else {
                call.parent = tools[id]?.parent
            }
            tools[id] = call
        case "tool_call_update":
            guard let id = update["toolCallId"]?.string else { return }
            if var call = tools[id] {
                merge(update, into: &call)
                tools[id] = call
            } else {
                var call = ToolCall(id: id, title: "", kind: "other", status: .pending, output: "", changes: [])
                merge(update, into: &call)
                tools[id] = call
                items.append(.tool(id))
            }
        case "plan":
            plan = (update["entries"]?.array ?? []).compactMap { entry in
                guard let content = entry["content"]?.string else { return nil }
                return PlanEntry(content: Self.oneLine(content, limit: Self.wholeLimit),
                                 status: entry["status"]?.string.flatMap(PlanEntry.Status.init(rawValue:)) ?? .pending)
            }
            if !items[turnStart...].contains(.plan) { items.append(.plan) }
        case Self.progressKind:
            // Only while it runs: a late report never reopens a call that ended.
            guard let id = update["toolCallId"]?.string, tools[id]?.status.isOpen == true,
                  case .number(let seconds)? = update["seconds"], seconds >= 0 else { return }
            tools[id]?.elapsed = seconds
        case Self.outputDeltaKind:
            // Added in order while the call runs; its end sends the whole output, which replaces this.
            // In place, so a long build's thousands of lines are not copied once a line; past the memory guard (and
            // a slack, so it is not cut again on every line) its middle goes, as a record's would.
            guard let id = update["toolCallId"]?.string, tools[id]?.status.isOpen == true,
                  let text = update["delta"]?.string, !text.isEmpty else { return }
            tools[id]?.output.append(text)
            if let output = tools[id]?.output, output.utf8.count > AgentRecordDecoder.outputKeptBytes + 64 * 1024 {
                tools[id]?.output = AgentRecordDecoder.kept(output)
            }
        case "available_commands_update":
            commands = (update["availableCommands"]?.array ?? []).compactMap { $0["name"]?.string }
        case Self.quietKind:
            guard let raw = update["kind"]?.string, let quietKind = ChatQuiet.Kind(rawValue: raw) else { return }
            let text = update["text"]?.string ?? ""
            guard !text.isEmpty else { return }
            items.append(.quiet(ChatQuiet(quietKind, text)))
        case "current_mode_update":
            guard let mode = update["currentModeId"]?.string ?? update["modeId"]?.string, !mode.isEmpty else { return }
            items.append(.quiet(ChatQuiet(.info, "Mode: " + Self.oneLine(mode, limit: 200))))
        case "usage_update":
            usage = Self.usage(update)
            if let used = update["used"]?.int, let size = update["size"]?.int, used > 0, size > 0 {
                contextUsage = AgentUsage(used: used, window: size)
            }
        default:
            break
        }
    }

    /// `session/request_permission`: the menu opens. Nil, with nothing changed, when the agent offers no option the
    /// tab can give. A `question` is the agent asking the user one (its title is the question, its options the answers).
    @discardableResult
    public mutating func requested(permission id: ACPWire.Value, params: ACPWire.Value, question: Bool = false) -> Permission? {
        recorder?.record(.requested(id: id, params: params, question: question))
        let call = params["toolCall"]
        if let call, let callID = call["toolCallId"]?.string {
            if var known = tools[callID] {
                merge(call, into: &known)
                tools[callID] = known
            }
        }
        let title = call?["title"]?.string ?? call?["toolCallId"]?.string.flatMap { tools[$0]?.title } ?? ""
        let options: [Permission.Option] = (params["options"]?.array ?? []).compactMap { option in
            guard let optionID = option["optionId"]?.string, let name = option["name"]?.string,
                  let kind = option["kind"]?.string else { return nil }
            return Permission.Option(id: optionID, name: Self.oneLine(name, limit: 60), kind: kind)
        }
        guard !options.isEmpty else { return nil }
        // Whole (R5, plan 035): the menu wraps it and the tab's question carries it; only a runaway input is cut.
        // Its question marks kept (plan 050 R16): the card shows the request as the agent wrote it.
        let action = Self.oneLine(title.isEmpty ? "act" : title, limit: Self.wholeLimit)
        var permission = Permission(requestID: id, action: action, options: options, highlighted: 0, isQuestion: question)
        permission.toolCallID = call?["toolCallId"]?.string
        pending = permission
        items.append(.permission(action: action, answer: nil))
        return permission
    }

    /// Moves the menu's cursor (up is -1), round neither end.
    public mutating func moveHighlight(_ step: Int) {
        recorder?.record(.highlight(step))
        guard var permission = pending else { return }
        permission.highlighted = min(max(permission.highlighted + step, 0), permission.options.count - 1)
        pending = permission
    }

    /// Option `index` of the open request, unanswered.
    public func option(at index: Int) -> Permission.Option? {
        guard let permission = pending, permission.options.indices.contains(index) else { return nil }
        return permission.options[index]
    }

    /// Picks option `index` of the open request: the agent's request id and the option's id to answer with, or nil
    /// when there is no such option.
    public mutating func choose(_ index: Int) -> (requestID: ACPWire.Value, optionID: String)? {
        recorder?.record(.chose(index))
        guard let permission = pending, permission.options.indices.contains(index) else { return nil }
        let option = permission.options[index]
        answered(option.name)
        if option.kind.hasPrefix("reject"), let callID = permission.toolCallID { settle(callID, as: .rejected) }
        return (permission.requestID, option.id)
    }

    /// The open request's id, closed as cancelled (the user stopped the turn).
    public mutating func cancelPending() -> ACPWire.Value? {
        recorder?.record(.cancelled)
        guard let permission = pending else { return nil }
        answered("Cancelled")
        return permission.requestID
    }

    /// Ends a call for good as `status`: rejected or stopped, whatever its later updates say.
    private mutating func settle(_ callID: String, as status: ToolCall.Status) {
        settled[callID] = status
        tools[callID]?.status = status
    }

    /// Every call of the current turn still waiting or running ends as stopped.
    private mutating func stopOpenCalls() {
        var calls: [String] = []
        for item in items[turnStart...] {
            if case .tool(let callID) = item { calls.append(callID) }
        }
        // A subagent's calls stop with its Task.
        var seen: Set<String> = []
        while let callID = calls.popLast() {
            guard seen.insert(callID).inserted else { continue }
            calls += children[callID] ?? []
            if tools[callID]?.status.isOpen == true { settle(callID, as: .stopped) }
        }
    }

    private mutating func answered(_ answer: String) {
        guard let permission = pending else { return }
        pending = nil
        if let at = items.lastIndex(of: .permission(action: permission.action, answer: nil)) {
            items[at] = .permission(action: permission.action, answer: answer)
        }
    }

    /// A content block of a prompt or a message: a picture goes on the item (joined to the last when it is the same
    /// kind, else on a new one); anything else is its text.
    private mutating func append(content: ACPWire.Value?, as kind: Item) {
        guard let picture = Self.picture(of: content) else { return append(text: Self.text(of: content), as: kind) }
        var joins = false
        if let last = items.last, items.count > turnStart {
            switch (last, kind) {
            case (.message, .message): joins = true
            case (.prompt, .prompt): joins = !working
            default: break
            }
        }
        if !joins {
            switch kind {
            case .message: items.append(.message(""))
            case .prompt:
                turnStart = items.count
                items.append(.prompt(""))
            default: return
            }
        }
        images[items.count - 1, default: []].append(picture)
    }

    /// The picture an image content block is, when it can be shown: its base64 `data`, or the file its `uri` names.
    static func picture(of block: ACPWire.Value?) -> ChatPicture? {
        guard let block, block["type"]?.string == "image" else { return nil }
        let image = AgentRecord.Image(mediaType: block["mimeType"]?.string, base64: block["data"]?.string, url: block["uri"]?.string)
        return ChatPicture.of(image)
    }

    /// A chunk joins the last item when it is the same kind, else starts one.
    private mutating func append(text: String, as kind: Item) {
        guard !text.isEmpty else { return }
        if let last = items.last, items.count > turnStart {
            switch (last, kind) {
            case (.message(let before), .message):
                items[items.count - 1] = .message(before + text)
                return
            case (.thought(let before), .thought):
                items[items.count - 1] = .thought(before + text)
                return
            case (.prompt(let before), .prompt) where !working:
                items[items.count - 1] = .prompt(before + text)
                return
            default: break
            }
        }
        switch kind {
        case .message: items.append(.message(text))
        case .thought: items.append(.thought(text))
        case .prompt:
            turnStart = items.count
            items.append(.prompt(text))
        default: break
        }
    }

    private func merge(_ update: ACPWire.Value, into call: inout ToolCall) {
        if let title = update["title"]?.string { call.title = Self.oneLine(title, limit: Self.wholeLimit) }
        if let kind = update["kind"]?.string { call.kind = kind }
        if let status = update["status"]?.string.flatMap(ToolCall.Status.init(rawValue:)) { call.status = status }
        // A rejected or stopped call keeps its end: a late result updates its output only.
        if let settled = settled[call.id] { call.status = settled }
        guard let content = update["content"]?.array else { return }
        var output: [String] = []
        var pictures: [ChatPicture] = []
        var changes: [ToolCall.FileChange] = []
        var sentDiff = false
        for block in content {
            switch block["type"]?.string {
            case "content":
                if let picture = Self.picture(of: block["content"]) {
                    pictures.append(picture)
                    continue
                }
                let text = Self.text(of: block["content"])
                if !text.isEmpty { output.append(text) }
            case "terminal":
                // A terminal the agent ran the call in: its output when the agent sends it along, else its name, so
                // the row never reads empty.
                let text = Self.terminalText(block)
                if !text.isEmpty { output.append(text) }
            case "diff":
                sentDiff = true
                guard let path = block["path"]?.string else { continue }
                let old = block["oldText"]?.string
                let new = block["newText"]?.string ?? ""
                let (added, removed) = Self.counts(old: old ?? "", new: new)
                changes.append(.init(path: path, added: added, removed: removed, created: old == nil))
            default:
                break
            }
        }
        // Content replaces what the call showed (ACP's tool_call_update sends the whole list), but an update with no
        // diff keeps the change shown before: an agent's result often sends its output alone.
        call.output = output.joined(separator: "\n")
        call.images = pictures
        if sentDiff { call.changes = changes }
    }

    /// Lines added and removed from `old` to `new`.
    static func counts(old: String, new: String) -> (Int, Int) {
        let before = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let after = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var added = 0, removed = 0
        for change in after.difference(from: before) {
            switch change {
            case .insert: added += 1
            case .remove: removed += 1
            }
        }
        return (added, removed)
    }

    /// A content block's text: a text block's, a resource link's name, "[Image]" for an image that can't be shown
    /// (one that can is a picture, `picture(of:)`); nothing for audio.
    static func text(of block: ACPWire.Value?) -> String {
        guard let block else { return "" }
        switch block["type"]?.string {
        case "text": return block["text"]?.string ?? ""
        case "resource_link": return block["name"]?.string ?? block["uri"]?.string ?? ""
        case "resource": return block["resource"]?["text"]?.string ?? ""
        case "image": return imageMarker
        default: return ""
        }
    }

    /// What stands in for an image the chat can't draw.
    public static let imageMarker = "[Image]"

    /// A terminal block's text: the output the agent sends with it (`output`, or `_meta.terminal_output.data`), else
    /// "Terminal <id>".
    static func terminalText(_ block: ACPWire.Value) -> String {
        if let output = block["output"]?.string, !output.isEmpty { return output }
        if let output = block["_meta"]?["terminal_output"]?["data"]?.string, !output.isEmpty { return output }
        guard let id = block["terminalId"]?.string, !id.isEmpty else { return "" }
        return "Terminal " + id
    }

    static func usage(_ update: ACPWire.Value) -> String? {
        var parts: [String] = []
        if let used = update["used"]?.int, let size = update["size"]?.int, size > 0 {
            parts.append("Context \(compact(used)) of \(compact(size))")
        }
        if let cost = update["cost"], let amount = cost["amount"].flatMap({ value -> Double? in
            if case .number(let number) = value { return number }
            return nil
        }) {
            let currency = cost["currency"]?.string ?? "USD"
            parts.append(currency == "USD" ? String(format: "$%.2f", amount) : String(format: "%.2f %@", amount, currency))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    static func compact(_ count: Int) -> String {
        count >= 1000 ? String(format: count >= 10_000 ? "%.0fk" : "%.1fk", Double(count) / 1000) : String(count)
    }

    /// The longest tool title or permission action kept: a whole command or path (R5, plan 035), cut only when it is
    /// past anything a screen could show.
    public static let wholeLimit = 16_384

    /// One line, control characters out, at most `limit` characters.
    public static func oneLine(_ text: String, limit: Int) -> String {
        let flat = String(text.unicodeScalars.map { scalar -> Character in
            scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) ? " " : Character(scalar)
        }).trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "\u{2026}" : flat
    }
}
