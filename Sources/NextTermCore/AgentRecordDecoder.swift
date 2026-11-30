import Foundation

/// Turns one line of an agent's session file into the records it holds (plan 050 KTD5): a pure function, the same for
/// the live chat, Peek, the usage line and the budget. Every field is optional: a record missing one gives what it can,
/// a record of a type not known here is `unknown`, and a line that is not JSON is one `unknown(nil)`. The agent's own
/// bookkeeping (titles, modes, snapshots) gives nothing. Nothing is masked or cut here.
public enum AgentRecordDecoder {
    /// The records of one line, without its newline: none for an empty one.
    public static func records(line: Data, format: AgentFormat) -> [AgentRecord] {
        guard !line.isEmpty else { return [] }
        guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return [AgentRecord(.unknown(nil))]
        }
        return records(record, format: format)
    }

    /// The records of one parsed line.
    public static func records(_ record: [String: Any], format: AgentFormat) -> [AgentRecord] {
        var records: [AgentRecord]
        switch format {
        case .claude: records = claude(record)
        case .codex: records = codex(record).map { AgentRecord($0) }
        case .commandCode: records = commandCode(record).map { AgentRecord($0) }
        case .opencode: return opencode(record)
        }
        if let time = record["timestamp"] as? String {
            for index in records.indices { records[index].time = time }
        }
        return records
    }

    // MARK: Claude Code

    /// Claude Code's bookkeeping records: nothing in them is the conversation's.
    static let claudeBookkeeping: Set<String> = [
        "attachment", "last-prompt", "permission-mode", "mode", "atis-latch", "ai-title", "custom-title", "summary",
        "pr-link", "api-request", "api-request-blob", "api-request-shape", "session-owner", "file-history-snapshot",
        "file-history-delta", "tools-used", "cost-state", "tag", "agent-name",
    ]

    /// How messages that are not the user's start, when queued.
    static let machineQueued = ["<task-notification", "<cross-session-message", "<system-reminder", "<command-"]

    static func claude(_ record: [String: Any]) -> [AgentRecord] {
        let sidechain = record["isSidechain"] as? Bool == true
        let agentID = record["agentId"] as? String
        // stream-json names the Task a subagent's line belongs to; a transcript's sidechain names its agent.
        let owner = record["parent_tool_use_id"] as? String
        return claudeKinds(record).map { AgentRecord($0, isSidechain: sidechain, agentID: agentID, ownerToolID: owner) }
    }

    static func claudeKinds(_ record: [String: Any]) -> [AgentRecord.Kind] {
        let type = record["type"] as? String ?? ""
        if type == "queue-operation" { return claudeQueue(record).map { [.queue($0)] } ?? [] }
        // A message typed while Claude Code works, read into the turn as it runs: only an attachment records it.
        if type == "attachment", let attachment = record["attachment"] as? [String: Any],
           attachment["type"] as? String == "queued_command",
           (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
           let prompt = attachment["prompt"] as? String, !trim(prompt).isEmpty {
            return [.prompt(.init(text: prompt))]
        }
        let message = record["message"] as? [String: Any]
        let content = message?["content"]
        switch type {
        case "user":
            return claudeUser(record, content: content)
        case "assistant":
            var kinds: [AgentRecord.Kind] = []
            if record["isApiErrorMessage"] as? Bool == true {
                kinds.append(.error(blockText(content) ?? "The request failed.", rateLimit: record["error"] as? String == "rate_limit"))
            } else if let text = content as? String {
                if !text.isEmpty { kinds.append(.text(text)) }
            } else {
                kinds += (content as? [[String: Any]] ?? []).compactMap(assistantBlock)
            }
            // Usage last, so the conversation's records keep their places in the line.
            if let message, let usage = message["usage"] as? [String: Any] {
                kinds.append(.usage(anthropicUsage(usage, message: message)))
            }
            return kinds
        case "system":
            return claudeSystem(record)
        default:
            return claudeBookkeeping.contains(type) || type.isEmpty ? [] : [.unknown(type)]
        }
    }

    static func claudeUser(_ record: [String: Any], content: Any?) -> [AgentRecord.Kind] {
        var kinds: [AgentRecord.Kind] = []
        let blocks = content as? [[String: Any]] ?? []
        let images = blocks.compactMap(image)
        let raw = trim((content as? String) ?? (blocks.first { $0["type"] as? String == "text" }?["text"] as? String) ?? "")
        if let prompt = AgentSessions.claudePrompt(record) {
            kinds.append(.prompt(.init(text: prompt, images: images)))
        } else if raw.hasPrefix("[Request interrupted by user") {
            kinds.append(.interrupt)
        } else if let quiet = claudeQuiet(raw) {
            kinds.append(.quiet(quiet))
        } else if record["isMeta"] as? Bool != true, !images.isEmpty {
            kinds.append(.prompt(.init(text: "", images: images)))
        }
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        for block in results {
            // The record's toolUseResult is the result of its one tool call.
            kinds.append(.toolResult(claudeResult(block, details: results.count == 1 ? record["toolUseResult"] : nil)))
        }
        return kinds
    }

    /// What Claude Code writes as the user's but the terminal shows as output: a slash command's, a ! command's, a
    /// background task's notice.
    static func claudeQuiet(_ text: String) -> AgentRecord.Quiet? {
        if text.hasPrefix("<local-command-stdout>") || text.hasPrefix("<local-command-stderr>") {
            let output = [between(text, "<local-command-stdout>", "</local-command-stdout>"),
                          between(text, "<local-command-stderr>", "</local-command-stderr>")].compactMap { $0 }.filter { !$0.isEmpty }
            return AgentRecord.Quiet(.commandOutput, output.joined(separator: "\n"))
        }
        if text.hasPrefix("<bash-stdout>") || text.hasPrefix("<bash-stderr>") {
            let output = [between(text, "<bash-stdout>", "</bash-stdout>"),
                          between(text, "<bash-stderr>", "</bash-stderr>")].compactMap { $0 }.filter { !$0.isEmpty }
            return AgentRecord.Quiet(.commandOutput, output.joined(separator: "\n"))
        }
        if text.hasPrefix("<task-notification") {
            let summary = between(text, "<summary>", "</summary>") ?? between(text, "<status>", "</status>") ?? ""
            let field: (String) -> String? = { (name: String) -> String? in
                between(text, "<" + name + ">", "</" + name + ">").map(trim).flatMap { $0.isEmpty ? nil : $0 }
            }
            let usage = field("usage") ?? ""
            let number: (String) -> Int? = { (name: String) -> Int? in
                between(usage, "<" + name + ">", "</" + name + ">").flatMap { Int(trim($0)) }
            }
            let task = AgentRecord.TaskNotice(taskID: field("task-id"), toolUseID: field("tool-use-id"), status: field("status"),
                                              summary: trim(summary), durationMs: number("duration_ms"), toolUses: number("tool_uses"))
            return AgentRecord.Quiet(.notification, trim(summary), task: task)
        }
        return nil
    }

    static func claudeSystem(_ record: [String: Any]) -> [AgentRecord.Kind] {
        let subtype = record["subtype"] as? String ?? ""
        let content = trim(record["content"] as? String ?? "")
        switch subtype {
        case "compact_boundary": return [.compacted]
        case "turn_duration": return [.turnEnd(durationMs: int(record["durationMs"]))]
        case "api_error": return [.error(record["content"] as? String ?? "The request failed.", rateLimit: false)]
        case "away_summary": return content.isEmpty ? [] : [.quiet(.init(.recap, content))]
        case "informational": return content.isEmpty ? [] : [.quiet(.init(.info, content))]
        case "stop_hook_summary":
            let errors = (record["hookErrors"] as? [Any] ?? []).compactMap { ($0 as? String).map(trim) }.filter { !$0.isEmpty }
            return errors.isEmpty ? [] : [.quiet(.init(.hookError, errors.joined(separator: "\n")))]
        default:
            if subtype.contains("rate_limit") { return [.quiet(.init(.rateLimit, content))] }
            if subtype.contains("hook"), record["level"] as? String == "error" || record["level"] as? String == "warning",
               !content.isEmpty {
                return [.quiet(.init(.hookError, content))]
            }
            return [.unknown("system:" + subtype)]
        }
    }

    /// A queue-operation record.
    static func claudeQueue(_ record: [String: Any]) -> AgentRecord.QueueChange? {
        let content = record["content"] as? String ?? ""
        switch record["operation"] as? String {
        case "enqueue":
            let trimmed = trim(content)
            return .enqueued(content, shown: !trimmed.isEmpty && !machineQueued.contains { trimmed.hasPrefix($0) })
        case "dequeue": return .dequeued(nil)
        case "remove": return .dequeued(content.isEmpty ? nil : content)
        case "popAll": return .cleared
        default: return nil
        }
    }

    /// A tool_result block, with what the record's toolUseResult adds: the change made, a rejection, a subagent's run.
    static func claudeResult(_ block: [String: Any], details: Any?) -> AgentRecord.ToolResult {
        let content = block["content"]
        var result = AgentRecord.ToolResult(callID: block["tool_use_id"] as? String, output: kept(blockText(content) ?? ""),
                                            isError: block["is_error"] as? Bool == true,
                                            images: (content as? [[String: Any]] ?? []).compactMap(image))
        if result.isError, result.output.hasPrefix("The user doesn't want to proceed with this tool use") {
            result.rejected = true
        }
        if let words = details as? String, words.hasPrefix("User rejected") { result.rejected = true }
        if let details = details as? [String: Any] {
            result.filePath = details["filePath"] as? String
            result.fileAction = (details["type"] as? String).flatMap(AgentRecord.ToolResult.FileAction.init(rawValue:))
            if let hunks = details["structuredPatch"] as? [[String: Any]] {
                result.patch = hunks.map { hunk in
                    AgentRecord.Hunk(oldStart: int(hunk["oldStart"]) ?? 0, oldLines: int(hunk["oldLines"]) ?? 0,
                                     newStart: int(hunk["newStart"]) ?? 0, newLines: int(hunk["newLines"]) ?? 0,
                                     lines: (hunk["lines"] as? [Any] ?? []).compactMap { $0 as? String })
                }
            }
            result.interrupted = details["interrupted"] as? Bool == true
            result.agentID = details["agentId"] as? String
            result.background = details["status"] as? String == "async_launched" || details["isAsync"] as? Bool == true
                || details["backgroundTaskId"] is String
            result.backgroundTaskID = details["backgroundTaskId"] as? String
            if let code = int(details["exitCode"] ?? details["exit_code"]) { result.exitCode = code }
        }
        return result
    }

    /// Anthropic's usage block: Claude Code's and Command Code's.
    static func anthropicUsage(_ usage: [String: Any], message: [String: Any]) -> AgentRecord.Usage {
        let tokens = AgentRecord.Tokens(input: int(usage["input_tokens"]) ?? 0, cacheRead: int(usage["cache_read_input_tokens"]) ?? 0,
                                        cacheWritten: int(usage["cache_creation_input_tokens"]) ?? 0,
                                        output: int(usage["output_tokens"]) ?? 0)
        return AgentRecord.Usage(messageID: message["id"] as? String, model: message["model"] as? String, last: tokens)
    }

    /// An assistant's content block, shared by Claude Code and Command Code (both write Anthropic's blocks).
    static func assistantBlock(_ block: [String: Any]) -> AgentRecord.Kind? {
        switch block["type"] as? String {
        case "text":
            let text = trim(block["text"] as? String ?? "")
            return text.isEmpty ? nil : .text(text)
        case "thinking":
            let text = trim(block["thinking"] as? String ?? "")
            return text.isEmpty ? nil : .thought(text)
        case "tool_use":
            return .toolCall(toolCall(id: block["id"] as? String, name: block["name"] as? String ?? "tool",
                                      input: block["input"] as? [String: Any] ?? [:]))
        default:
            return nil
        }
    }

    /// An image block: Anthropic's (`source` with base64 data or a URL, or a path), ACP's (`data` and `mimeType`, or a
    /// `uri`), Codex's (`image_url`) or a local image's (`path`). Its picture is `AgentRecord.Image.source`.
    static func image(_ block: [String: Any]) -> AgentRecord.Image? {
        switch block["type"] as? String {
        case "image":
            guard let source = block["source"] as? [String: Any] else {
                return AgentRecord.Image(mediaType: block["mimeType"] as? String, base64: block["data"] as? String,
                                         url: (block["uri"] ?? block["path"]) as? String)
            }
            return AgentRecord.Image(mediaType: source["media_type"] as? String, base64: source["data"] as? String,
                                     url: (source["url"] ?? source["path"]) as? String)
        case "localImage", "local_image":
            return AgentRecord.Image(mediaType: nil, url: block["path"] as? String)
        case "input_image":
            let url = block["image_url"] as? String ?? ""
            if url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") {
                let header = url[url.index(url.startIndex, offsetBy: 5)..<comma]
                let type = header.split(separator: ";").first.map(String.init)
                return AgentRecord.Image(mediaType: type, base64: String(url[url.index(after: comma)...]))
            }
            return AgentRecord.Image(mediaType: nil, url: url.isEmpty ? nil : url)
        default:
            return nil
        }
    }

    // MARK: Tool calls

    /// A tool call from its name and input: a one-line summary from the input's usual keys, the change for an edit or
    /// a file written, a plan for a to-do list.
    static func toolCall(id: String?, name: String, input: [String: Any]) -> AgentRecord.ToolCall {
        let path = (input["file_path"] ?? input["path"] ?? input["notebook_path"]) as? String
        var call = AgentRecord.ToolCall(id: id, name: name, summary: summary(input),
                                        background: input["run_in_background"] as? Bool == true)
        // An edit's lines are a real line diff of the old text against the new, so one changed line of thirty counts
        // +1 −1; the result's structuredPatch, when it comes, has the agent's own.
        if let old = (input["old_string"] ?? input["old_str"]) as? String, let new = (input["new_string"] ?? input["new_str"]) as? String {
            call.edits = [AgentRecord.Edit(path: path ?? "", lines: UnifiedDiff.lineChanges(old: old, new: new), action: .update)]
        } else if let edits = input["edits"] as? [[String: Any]] {
            let all: [String] = edits.flatMap { (edit: [String: Any]) -> [String] in
                UnifiedDiff.lineChanges(old: edit["old_string"] as? String ?? "", new: edit["new_string"] as? String ?? "")
            }
            call.edits = [AgentRecord.Edit(path: path ?? "", lines: all, action: .update)]
        } else if let path, let content = input["content"] as? String, ["write", "write_file", "create_file"].contains(name.lowercased()) {
            call.edits = [AgentRecord.Edit(path: path, lines: lines(content, "+"))]
        }
        if let todos = (input["todos"] ?? input["plan"]) as? [[String: Any]] {
            call.plan = todos.compactMap(planStep)
        }
        return call
    }

    static func planStep(_ todo: [String: Any]) -> LiveChat.PlanStep? {
        guard let text = (todo["content"] ?? todo["step"] ?? todo["text"]) as? String else { return nil }
        let status: LiveChat.PlanStep.Status
        switch todo["status"] as? String {
        case "completed", "done": status = .done
        case "in_progress", "active": status = .active
        default: status = .pending
        }
        return LiveChat.PlanStep(text: text, status: status)
    }

    /// The input's first usual key, on one line: a command, a file, a pattern, an address, a description.
    static func summary(_ input: [String: Any]) -> String {
        for key in ["command", "cmd", "file_path", "path", "notebook_path", "pattern", "query", "url", "description", "skill", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty { return oneLine(value) }
            if let words = input[key] as? [String], !words.isEmpty { return oneLine(words.joined(separator: " ")) }
        }
        return ""
    }

    static func oneLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 200 ? String(trimmed.prefix(200)) + "…" : trimmed
    }

    static func lines(_ text: String, _ mark: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n").map { mark + $0 }
    }

    /// apply_patch's text, one edit per file it names, each with its +/- and context lines. Lines before the first
    /// file go to the first.
    static func patch(_ text: String) -> [AgentRecord.Edit] {
        let headers: [(prefix: String, action: AgentRecord.Edit.Action)] = [
            ("*** Update File: ", .update), ("*** Add File: ", .add), ("*** Delete File: ", .delete),
        ]
        var edits: [AgentRecord.Edit] = []
        var loose: [String] = []
        for line in text.components(separatedBy: "\n") {
            if let header = headers.first(where: { line.hasPrefix($0.prefix) }) {
                var edit = AgentRecord.Edit(path: String(line.dropFirst(header.prefix.count)), lines: [], action: header.action)
                if edits.isEmpty {
                    edit.lines = loose
                    loose = []
                }
                edits.append(edit)
            } else if line.hasPrefix("*** Move to: "), !edits.isEmpty {
                continue
            } else if line.hasPrefix("+") || line.hasPrefix("-") || line.hasPrefix(" ") {
                if edits.isEmpty { loose.append(line) } else { edits[edits.count - 1].lines.append(line) }
            }
        }
        if edits.isEmpty, !loose.isEmpty { edits = [AgentRecord.Edit(path: "", lines: loose)] }
        return edits
    }

    // MARK: Codex

    /// Codex's records: the rollout's `response_item` and `event_msg` lines, and the bare items older rollouts wrote
    /// without a wrapper.
    static func codex(_ record: [String: Any]) -> [AgentRecord.Kind] {
        let payload = record["payload"] as? [String: Any] ?? [:]
        switch record["type"] as? String {
        case "response_item":
            return codexItem(payload)
        case "event_msg":
            return codexEvent(payload)
        case "compacted":
            return [.compacted]
        case "session_meta", "turn_context", "token_usage_record", "world_state":
            return []
        case let type? where codexItemTypes.contains(type) && record["payload"] == nil:
            return codexItem(record)
        case let type?:
            return [.unknown(type)]
        default:
            // A token count written without its wrapper's type, as the budget and the usage line have always read it.
            if payload["type"] as? String == "token_count" { return codexEvent(payload) }
            return record["role"] != nil ? codexItem(record) : []
        }
    }

    /// The item types an older rollout wrote as bare lines.
    static let codexItemTypes: Set<String> = [
        "message", "reasoning", "function_call", "function_call_output", "custom_tool_call", "custom_tool_call_output",
        "local_shell_call", "local_shell_call_output",
    ]

    static func codexEvent(_ payload: [String: Any]) -> [AgentRecord.Kind] {
        switch payload["type"] as? String {
        case "task_complete": return [.turnEnd(durationMs: int(payload["duration_ms"]))]
        case "turn_aborted": return [.interrupt]
        case "error", "stream_error": return [.error(payload["message"] as? String ?? "The request failed.", rateLimit: false)]
        case "token_count": return codexUsage(payload).map { [.usage($0)] } ?? []
        case "item_completed":
            guard let item = payload["item"] as? [String: Any], let id = item["id"] as? String,
                  let code = int(item["exit_code"] ?? item["exitCode"]) else { return [] }
            return [.toolExit(callID: id, exitCode: code)]
        default: return []
        }
    }

    static func codexUsage(_ payload: [String: Any]) -> AgentRecord.Usage? {
        guard let info = payload["info"] as? [String: Any] else { return nil }
        func tokens(_ value: Any?) -> AgentRecord.Tokens? {
            guard let usage = value as? [String: Any] else { return nil }
            // Codex counts cached input inside its input.
            let cached = int(usage["cached_input_tokens"]) ?? 0
            return AgentRecord.Tokens(input: max(0, (int(usage["input_tokens"]) ?? 0) - cached), cacheRead: cached,
                                      cacheWritten: 0, output: int(usage["output_tokens"]) ?? 0)
        }
        var limits: [AgentUsage.Limit] = []
        if let rates = payload["rate_limits"] as? [String: Any] {
            for key in ["primary", "secondary"] {
                guard let limit = rates[key] as? [String: Any], let percent = (limit["used_percent"] as? NSNumber)?.doubleValue else { continue }
                let resets = (limit["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                limits.append(AgentUsage.Limit(minutes: limit["window_minutes"].map { int($0) ?? 0 }, usedPercent: percent, resetsAt: resets))
            }
        }
        let last = info["last_token_usage"] as? [String: Any]
        return AgentRecord.Usage(last: tokens(last), total: tokens(info["total_token_usage"]),
                                 window: int(info["model_context_window"]), lastTotal: int(last?["total_tokens"]) ?? 0,
                                 limits: limits)
    }

    static func codexItem(_ item: [String: Any]) -> [AgentRecord.Kind] {
        switch item["type"] as? String ?? (item["role"] != nil ? "message" : nil) {
        case "message":
            let text = trim(blockText(item["content"]) ?? "")
            let images = (item["content"] as? [[String: Any]] ?? []).compactMap(image)
            switch item["role"] as? String {
            case "user":
                // The context Codex adds as a user message is not the user's.
                if text.hasPrefix("<environment_context>") || text.hasPrefix("<user_instructions>") || text.hasPrefix("# AGENTS.md") { return [] }
                return text.isEmpty && images.isEmpty ? [] : [.prompt(.init(text: text, images: images))]
            case "assistant":
                return text.isEmpty ? [] : [.text(text)]
            default:
                return []
            }
        case "reasoning":
            let summary = (item["summary"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            return summary.isEmpty ? [] : [.thought(summary)]
        case "custom_tool_call":
            let name = item["name"] as? String ?? "tool"
            let input = item["input"] as? String ?? ""
            var call = AgentRecord.ToolCall(id: item["call_id"] as? String, name: name, summary: oneLine(input))
            if name == "apply_patch" {
                call.edits = patch(input)
                if let first = call.edits.first { call.summary = first.path }
            }
            return [.toolCall(call)]
        case "function_call":
            let name = item["name"] as? String ?? "tool"
            let arguments = (item["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any] ?? [:]
            return [.toolCall(toolCall(id: item["call_id"] as? String, name: name, input: arguments))]
        case "local_shell_call":
            let command = ((item["action"] as? [String: Any])?["command"] as? [String] ?? []).joined(separator: " ")
            return [.toolCall(AgentRecord.ToolCall(id: item["call_id"] as? String, name: "shell", summary: oneLine(command)))]
        case "custom_tool_call_output", "function_call_output", "local_shell_call_output":
            let output = item["output"] as? String ?? blockText(item["output"]) ?? ""
            return [.toolResult(AgentRecord.ToolResult(callID: item["call_id"] as? String, output: kept(output),
                                                       exitCode: codexExitCode(output),
                                                       images: (item["output"] as? [[String: Any]] ?? []).compactMap(image)))]
        case "additional_tools":
            return []
        case let type?:
            return [.unknown(type)]
        default:
            return []
        }
    }

    /// The exit code in a Codex tool output: its JSON's metadata.exit_code, or an "Exit code: N" or "exited with code
    /// N" line in plain text.
    static func codexExitCode(_ output: String) -> Int? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] {
            return int((object["metadata"] as? [String: Any])?["exit_code"] ?? object["exit_code"])
        }
        for pattern in [#"(?m)^Exit code: (-?\d+)"#, #"exited with code (-?\d+)"#] {
            if let range = trimmed.range(of: pattern, options: .regularExpression),
               let number = trimmed[range].split(whereSeparator: { !$0.isNumber && $0 != "-" }).last {
                return Int(number)
            }
        }
        return nil
    }

    // MARK: Command Code

    static func commandCode(_ record: [String: Any]) -> [AgentRecord.Kind] {
        switch record["type"] as? String {
        case "message":
            let message = record["message"] as? [String: Any] ?? [:]
            let content = message["content"]
            switch message["role"] as? String {
            case "user":
                var kinds: [AgentRecord.Kind] = []
                let blocks: [[String: Any]] = content as? [[String: Any]] ?? []
                let parts: [String] = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                let raw: String = parts.isEmpty ? (content as? String ?? "") : parts.joined(separator: "\n")
                let text = trim(raw)
                let images = blocks.compactMap(image)
                if !text.isEmpty || !images.isEmpty { kinds.append(.prompt(.init(text: text, images: images))) }
                kinds += blocks.filter { $0["type"] as? String == "tool_result" }.map { .toolResult(claudeResult($0, details: nil)) }
                return kinds
            case "assistant":
                var kinds: [AgentRecord.Kind] = []
                if let text = content as? String {
                    if !text.isEmpty { kinds.append(.text(text)) }
                } else {
                    kinds += (content as? [[String: Any]] ?? []).compactMap(assistantBlock)
                }
                if let usage = record["usage"] as? [String: Any] {
                    var usage = anthropicUsage(usage, message: message)
                    usage.messageID = record["id"] as? String
                    usage.model = record["model"] as? String ?? usage.model
                    kinds.append(.usage(usage))
                }
                return kinds
            default:
                return []
            }
        case "session":
            return []
        case let type?:
            return [.unknown(type)]
        default:
            return []
        }
    }

    // MARK: Helpers

    /// An output longer than this many UTF-8 bytes is not kept whole (plan 050 KTD6): a memory guard, not a display cap.
    public static let outputKeptBytes = 512 * 1024
    /// What a longer output keeps of its start and of its end, where failures are.
    public static let outputHeadBytes = 64 * 1024
    public static let outputTailBytes = 448 * 1024

    /// A tool's output as a record keeps it: whole up to `outputKeptBytes`; past that its first `outputHeadBytes` and
    /// last `outputTailBytes`, cut at line breaks where there are any, with "… N lines not kept …" between them.
    public static func kept(_ output: String) -> String {
        let bytes = output.utf8
        guard bytes.count > outputKeptBytes else { return output }
        let newline = UInt8(ascii: "\n")
        var headEnd = bytes.index(bytes.startIndex, offsetBy: outputHeadBytes)
        if let lastBreak = bytes[..<headEnd].lastIndex(of: newline) { headEnd = bytes.index(after: lastBreak) }
        var tailStart = bytes.index(bytes.endIndex, offsetBy: -outputTailBytes)
        if let firstBreak = bytes[tailStart...].firstIndex(of: newline) { tailStart = bytes.index(after: firstBreak) }
        let head = String(decoding: Array(bytes[..<headEnd]) as [UInt8], as: UTF8.self)
        let tail = String(decoding: Array(bytes[tailStart...]) as [UInt8], as: UTF8.self)
        var dropped = bytes[headEnd..<tailStart].reduce(0) { (count: Int, byte: UInt8) -> Int in byte == newline ? count + 1 : count }
        if bytes[..<tailStart].last != newline { dropped += 1 }
        let gap = "\u{2026} \(dropped) \(dropped == 1 ? "line" : "lines") not kept \u{2026}"
        return head + (head.hasSuffix("\n") ? "" : "\n") + gap + "\n" + tail
    }

    /// The text of content that is a string or a list of text blocks, the blocks' joined by newlines.
    static func blockText(_ content: Any?) -> String? {
        if let string = content as? String { return string }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let texts = blocks.compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    static func between(_ text: String, _ open: String, _ close: String) -> String? {
        guard let start = text.range(of: open), let end = text.range(of: close, range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }

    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A JSON number as an Int, never a JSON true or false.
    static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.intValue
    }
}
