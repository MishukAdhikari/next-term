import Foundation

/// Where the newest turn is, said once and in the same words wherever it shows (plan 050, Turn status): the chat's row
/// under the newest prompt, the tab's mark, the triage inbox, Agents Waiting and notifications. It is worked out only
/// from evidence (the transcript's records, an open card, the process or session saying it works), never from a guess on
/// a timer. Only `needsYou` is loud.
public enum TurnStatus: Equatable, Sendable {
    /// The user sent a prompt that the transcript has not shown yet.
    case sent
    /// The transcript has the prompt; nothing else of the turn yet.
    case accepted
    /// The agent works: the call it runs, when known, and the whole minutes since its last record when that is a
    /// minute or more.
    case working(ChatProgress?, silentMinutes: Int?)
    /// A decision blocks it: what it would do, when known, and the question.
    case needsYou(action: String?, question: String?)
    /// The turn ended.
    case done(Summary)
    /// The turn ended in an error.
    case failed(reason: String)
    /// The user stopped it.
    case stopped

    /// What a finished turn did.
    public struct Summary: Equatable, Sendable {
        /// Files it changed.
        public var files: Int
        /// Calls that failed.
        public var failures: Int
        /// Background tasks and subagents still running after it.
        public var background: Int

        public init(files: Int = 0, failures: Int = 0, background: Int = 0) {
            self.files = files
            self.failures = failures
            self.background = background
        }
    }

    /// How the transcript says the newest turn ended.
    public enum End: Equatable, Sendable {
        case done(Summary)
        case failed(String)
        case stopped
    }

    /// What is known now.
    public struct Evidence: Equatable, Sendable {
        /// The user sent a prompt from the chat that the transcript has not shown yet.
        public var sent = false
        /// The transcript has a prompt.
        public var promptRecorded = false
        /// The agent's screen or session says it works.
        public var working = false
        /// The call it runs.
        public var running: ChatProgress? = nil
        /// A card is open, or the screen asks: the action, when known, and the question.
        public var action: String? = nil
        public var question: String? = nil
        public var asks = false
        /// How the newest turn ended, when the transcript says so.
        public var ended: End? = nil
        /// When the transcript last changed.
        public var lastRecord: Date? = nil
        public var now = Date()

        public init(sent: Bool = false, promptRecorded: Bool = false, working: Bool = false, running: ChatProgress? = nil,
                    asks: Bool = false, action: String? = nil, question: String? = nil, ended: End? = nil,
                    lastRecord: Date? = nil, now: Date = Date()) {
            self.sent = sent
            self.promptRecorded = promptRecorded
            self.working = working
            self.running = running
            self.asks = asks
            self.action = action
            self.question = question
            self.ended = ended
            self.lastRecord = lastRecord
            self.now = now
        }
    }

    /// Silence this long while working is said, as how long it has been ("no output for 1 min"), never as "stuck".
    public static let silenceAfter: TimeInterval = 60

    /// The state the evidence shows; nil before anything was sent. A decision comes first, then work, then how the turn
    /// ended, then the prompt's receipt.
    public static func of(_ evidence: Evidence) -> TurnStatus? {
        if evidence.asks { return .needsYou(action: evidence.action, question: evidence.question) }
        if evidence.working {
            var silent: Int?
            if let last = evidence.lastRecord {
                let gap = evidence.now.timeIntervalSince(last)
                if gap >= silenceAfter { silent = Int(gap / 60) }
            }
            return .working(evidence.running, silentMinutes: silent)
        }
        if evidence.sent && !evidence.promptRecorded { return .sent }
        switch evidence.ended {
        case .done(let summary): return .done(summary)
        case .failed(let reason): return .failed(reason: reason)
        case .stopped: return .stopped
        case nil: break
        }
        return evidence.promptRecorded ? .accepted : nil
    }

    /// The only loud state.
    public var isLoud: Bool {
        if case .needsYou = self { return true }
        return false
    }

    /// The state in words: "Bash · swift build · 2 min 14 s", "Approve Bash: swift build", "Done · 3 files changed",
    /// "Failed · the reason". `agent` names it while it works on nothing the chat can name.
    public func words(agent: String) -> String {
        let dot = ChatUsageLine.separator
        switch self {
        case .sent: return "Sent"
        case .accepted: return "Accepted"
        case .working(let progress, let silent):
            let quiet = silent.map { "no output for \(max($0, 1))\(ChatUsageLine.unitSpace)min" }
            if let progress {
                var parts: [String] = [progress.words]
                if let quiet { parts.append(quiet) }
                return parts.joined(separator: dot)
            }
            if let quiet { return "Still working" + dot + quiet }
            return "\(agent.isEmpty ? "The agent" : agent) is working\u{2026}"
        case .needsYou(let action, let question):
            if let action { return "Approve " + action }
            return question ?? "Needs your decision"
        case .done(let summary):
            var parts = ["Done"]
            if summary.files > 0 { parts.append("\(summary.files) file\(summary.files == 1 ? "" : "s") changed") }
            if summary.failures > 0 { parts.append("\(summary.failures) failed") }
            if summary.background > 0 {
                parts.append("\(summary.background) background task\(summary.background == 1 ? "" : "s") running")
            }
            return parts.joined(separator: dot)
        case .failed(let reason):
            return reason.isEmpty ? "Failed" : "Failed" + dot + reason
        case .stopped: return "Stopped"
        }
    }

    /// How the transcript's blocks say the newest turn ended, from its newest prompt on: nil while it goes on (or no
    /// prompt was recorded). Background tasks are the background calls still running at its end.
    public static func ended(in blocks: [ChatBlock]) -> End? {
        guard let start = blocks.lastIndex(where: { if case .prompt = $0.content { return true } else { return false } }) else { return nil }
        let turn = Array(blocks[(start + 1)...])
        var end: End?
        var files = Set<String>()
        for block in turn {
            switch block.content {
            case .turnEnded(_, _, let reason):
                end = reason == .cancelled ? .stopped : .done(Summary())
            case .quiet(let quiet) where quiet.kind == .stopped:
                end = .stopped
            case .note(let text, let tone) where tone == .error:
                end = .failed(text)
            case .change(let change):
                files.insert(change.path)
            default:
                continue
            }
        }
        guard case .done = end else { return end }
        let tools = ChatTool.tools(in: turn)
        let failures = tools.filter { $0.status == .failed }.count
        let background = tools.filter { $0.status == .inProgress }.count
        return .done(Summary(files: files.count, failures: failures, background: background))
    }

    /// Whether the blocks have a prompt.
    public static func hasPrompt(_ blocks: [ChatBlock]) -> Bool {
        blocks.contains { if case .prompt = $0.content { return true } else { return false } }
    }
}
