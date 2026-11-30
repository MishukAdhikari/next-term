import Foundation

/// OpenCode's records (plan 050 U24, KTD14). OpenCode keeps a session in its store, not in a file of lines: a `message`
/// row per message (its `data` has the `role`) and a `part` row per piece of one (its `data` has the `type`). A part is
/// written again as it changes (a text as it streams, a tool as it goes from pending to running to completed or error),
/// so the reader (`LiveChat.Opencode`) decodes each part whole each time its row changes. One row reaches the decoder as
/// `{"role": <the message's role>, "part": <the part's data>}`.
///
/// What a part gives:
/// - `text`: the user's prompt or the agent's words; a synthetic one (context OpenCode adds) or an empty one gives nothing.
/// - `reasoning`: a thought.
/// - `tool`: the call, from its `tool` and `state.input`; once completed its output (and the exit code its metadata
///   names), on error the error as a failed answer, a rejected permission as a call the user said no to, an abort as a
///   call the user stopped.
/// - `patch`: the files the step changed, as one quiet line.
/// - `file`: an image the user attached (a data URL or a path), or the name of another file.
/// - `step-finish`: a turn's end, unless the step ended only to run tools.
/// - `compaction`: the context compacted here.
/// - OpenCode's bookkeeping (`step-start`, `snapshot`, `agent`, `subtask`, `retry`) gives nothing; a type not known here
///   is `unknown`.
extension AgentRecordDecoder {
    /// The records of one OpenCode row as the reader hands it.
    static func opencode(_ record: [String: Any]) -> [AgentRecord] {
        guard let part = record["part"] as? [String: Any] else { return [AgentRecord(.unknown(nil))] }
        return opencode(part: part, role: record["role"] as? String)
    }

    /// The records of one part of a message whose role is `role` ("user" or "assistant").
    public static func opencode(part: [String: Any], role: String?) -> [AgentRecord] {
        let type = part["type"] as? String ?? ""
        let time = opencodeTime(part)
        func record(_ kind: AgentRecord.Kind) -> AgentRecord { AgentRecord(kind, time: time) }
        switch type {
        case "text":
            guard part["synthetic"] as? Bool != true, part["ignored"] as? Bool != true,
                  let text = part["text"] as? String, !trim(text).isEmpty else { return [] }
            return [record(role == "user" ? .prompt(.init(text: text)) : .text(text))]
        case "reasoning":
            guard let text = part["text"] as? String, !trim(text).isEmpty else { return [] }
            return [record(.thought(text))]
        case "tool":
            return opencodeTool(part).map(record)
        case "patch":
            let files = (part["files"] as? [String] ?? []).filter { !$0.isEmpty }
            guard !files.isEmpty else { return [] }
            let words = files.count == 1 ? "Changed " + files[0] : "Changed \(files.count) files: " + files.joined(separator: ", ")
            return [record(.quiet(.init(.info, words)))]
        case "file":
            guard role == "user" else { return [] }
            if let image = opencodeImage(part) { return [record(.prompt(.init(text: "", images: [image])))] }
            let name = (part["filename"] as? String) ?? (part["url"] as? String).map { ($0 as NSString).lastPathComponent } ?? ""
            return name.isEmpty ? [] : [record(.prompt(.init(text: "[File: " + name + "]")))]
        case "step-finish":
            return part["reason"] as? String == "tool-calls" ? [] : [record(.turnEnd(durationMs: nil))]
        case "compaction":
            return [record(.compacted)]
        case "step-start", "snapshot", "agent", "subtask", "retry":
            return []
        default:
            return [record(.unknown(type.isEmpty ? nil : "opencode:" + type))]
        }
    }

    /// A tool part's call, and its answer once it has one.
    static func opencodeTool(_ part: [String: Any]) -> [AgentRecord.Kind] {
        let state = part["state"] as? [String: Any] ?? [:]
        let id = (part["callID"] as? String) ?? (part["id"] as? String)
        let name = part["tool"] as? String ?? "tool"
        let input = opencodeInput(state["input"] as? [String: Any] ?? [:])
        var call = toolCall(id: id, name: name, input: input)
        if let patchText = input["patchText"] as? String, call.edits.isEmpty { call.edits = patch(patchText) }
        var out: [AgentRecord.Kind] = [.toolCall(call)]
        switch state["status"] as? String {
        case "completed":
            let metadata = state["metadata"] as? [String: Any] ?? [:]
            let output = state["output"] as? String ?? ""
            let exit = int(metadata["exit"]) ?? int(metadata["exitCode"])
            out.append(.toolResult(.init(callID: id, output: kept(output), exitCode: exit)))
        case "error":
            let error = state["error"] as? String ?? ""
            let lower = error.lowercased()
            let rejected = lower.contains("rejected permission") || lower.contains("permission was rejected")
            let stopped = lower.contains("aborted")
            out.append(.toolResult(.init(callID: id, output: kept(error), isError: !rejected && !stopped, rejected: rejected,
                                         interrupted: stopped)))
        default:
            break // pending or running: the call alone, its row working
        }
        return out
    }

    /// OpenCode's input keys (camelCase) as the shared tool reading names them.
    static func opencodeInput(_ input: [String: Any]) -> [String: Any] {
        var named = input
        for (from, to) in [("filePath", "file_path"), ("oldString", "old_string"), ("newString", "new_string")] {
            if let value = input[from], named[to] == nil { named[to] = value }
        }
        return named
    }

    /// An image file part: a data URL's bytes, or where the file is.
    static func opencodeImage(_ part: [String: Any]) -> AgentRecord.Image? {
        let mime = part["mime"] as? String
        guard mime?.hasPrefix("image/") == true, let url = part["url"] as? String else { return nil }
        if url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") {
            return AgentRecord.Image(mediaType: mime, base64: String(url[url.index(after: comma)...]))
        }
        return AgentRecord.Image(mediaType: mime, url: url)
    }

    /// When the part started, from its `time.start` (or a tool's `state.time.start`), in ms, as an ISO 8601 stamp.
    static func opencodeTime(_ part: [String: Any]) -> String? {
        let time = (part["time"] as? [String: Any]) ?? ((part["state"] as? [String: Any])?["time"] as? [String: Any])
        guard let ms = int(time?["start"]) else { return nil }
        return opencodeStamp(milliseconds: ms)
    }

    static func opencodeStamp(milliseconds ms: Int) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
}
