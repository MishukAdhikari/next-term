import Foundation

/// The file formats agents write their sessions in, read by `AgentRecordDecoder` (plan 050 KTD5): Claude Code's
/// transcript, Codex's rollout and Command Code's session file, each JSON lines, and OpenCode's store, read a part at a
/// time (plan 050 U24). `LiveChat.Agent` and `AgentTranscript.Kind` are its older names.
public enum AgentFormat: String, Equatable, Hashable, Sendable, CaseIterable {
    case claude, codex, commandCode, opencode

    /// The format an agent of this kind writes; nil for the agents whose sessions are not read.
    public init?(_ kind: AgentKind) {
        switch kind {
        case .claude: self = .claude
        case .codex: self = .codex
        case .commandCode: self = .commandCode
        case .opencode: self = .opencode
        default: return nil
        }
    }

    /// From herdr's or a tab's name for what runs ("claude", "codex"): the two formats Peek and the usage line read.
    public init?(agent: String?) {
        switch agent?.lowercased() {
        case "claude", "claude-code", "claude code": self = .claude
        case "codex": self = .codex
        default: return nil
        }
    }
}

/// One thing an agent's session file records, decoded once and read by every projection: the chat's items, Peek's
/// turns, the usage line and the budget's total. Text is as the agent wrote it, never masked or cut here: each
/// projection masks and cuts what it shows.
public struct AgentRecord: Equatable, Sendable {
    public var kind: Kind
    /// Written by a subagent (Claude Code's sidechain), not the main conversation.
    public var isSidechain: Bool
    /// The subagent that wrote it, when the record names one.
    public var agentID: String?
    /// The tool call (a Task) whose subagent wrote it, when the record names it (stream-json's parent_tool_use_id).
    public var ownerToolID: String?
    /// When its line was written, as the line says it (`timestamp`): the chat times a thought by it.
    public var time: String?

    public init(_ kind: Kind, isSidechain: Bool = false, agentID: String? = nil, ownerToolID: String? = nil, time: String? = nil) {
        self.kind = kind
        self.isSidechain = isSidechain
        self.agentID = agentID
        self.ownerToolID = ownerToolID
        self.time = time
    }

    public enum Kind: Equatable, Sendable {
        /// What the user sent: its words (empty for an image alone) and the images with it.
        case prompt(Prompt)
        /// The agent's words.
        case text(String)
        /// Its reasoning.
        case thought(String)
        case toolCall(ToolCall)
        case toolResult(ToolResult)
        /// How a tool call ended, reported apart from its output (Codex's item_completed).
        case toolExit(callID: String, exitCode: Int)
        /// The tokens a request used.
        case usage(Usage)
        /// What the terminal shows outside the conversation: a command's output, a notice, a recap.
        case quiet(Quiet)
        /// The agent compacted its context here.
        case compacted
        /// A turn ended, with how long it took when the agent says.
        case turnEnd(durationMs: Int?)
        /// The user stopped the turn.
        case interrupt
        /// A request failed; `rateLimit` when a rate limit stopped it.
        case error(String, rateLimit: Bool)
        /// A change to the agent's queue of messages typed while it works.
        case queue(QueueChange)
        /// A record of a type not known here, by its type; nil for a line that does not read as a record at all.
        case unknown(String?)
    }

    public struct Prompt: Equatable, Sendable {
        public var text: String
        public var images: [Image]

        public init(text: String, images: [Image] = []) {
            self.text = text
            self.images = images
        }
    }

    /// An image the user or a tool gave: its bytes in base64, or where it is.
    public struct Image: Equatable, Sendable {
        public var mediaType: String?
        public var base64: String?
        public var url: String?

        public init(mediaType: String?, base64: String? = nil, url: String? = nil) {
            self.mediaType = mediaType
            self.base64 = base64
            self.url = url
        }

        /// Where its picture comes from (plan 050 U26): its bytes, decoded from base64 (a data URL's among them), or a
        /// file on this Mac (a path, or a file URL). Nil for a web address, or base64 that is not base64.
        public enum Source: Equatable, Sendable {
            case bytes(Data)
            case file(String)
        }

        public var source: Source? {
            if let base64, !base64.isEmpty {
                return Data(base64Encoded: base64, options: .ignoreUnknownCharacters).flatMap { $0.isEmpty ? nil : .bytes($0) }
            }
            guard let url, !url.isEmpty else { return nil }
            if url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") {
                return Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters)
                    .flatMap { $0.isEmpty ? nil : .bytes($0) }
            }
            if url.hasPrefix("file://") { return URL(string: url).map { .file($0.path) } }
            return url.hasPrefix("/") ? .file(url) : nil
        }
    }

    /// A file a tool call changes, as lines that begin with "+", "-" or " ".
    public struct Edit: Equatable, Sendable {
        public enum Action: String, Equatable, Sendable { case add, update, delete }
        public var path: String
        public var lines: [String]
        /// What the call says it does to the file, when it says (apply_patch's Add, Update and Delete).
        public var action: Action?

        public init(path: String, lines: [String], action: Action? = nil) {
            self.path = path
            self.lines = lines
            self.action = action
        }
    }

    public struct ToolCall: Equatable, Sendable {
        public var id: String?
        public var name: String
        /// One line saying what on: a command, a file, a pattern.
        public var summary: String
        /// The files it changes, one each, in the order it names them.
        public var edits: [Edit]
        public var plan: [LiveChat.PlanStep]?
        /// Started to run on in the background (a Task or command with run_in_background).
        public var background: Bool

        public init(id: String?, name: String, summary: String, edits: [Edit] = [], plan: [LiveChat.PlanStep]? = nil,
                    background: Bool = false) {
            self.id = id
            self.name = name
            self.summary = summary
            self.edits = edits
            self.plan = plan
            self.background = background
        }
    }

    /// One hunk of a change a tool made, as Claude Code records it (structuredPatch).
    public struct Hunk: Equatable, Sendable {
        public var oldStart: Int
        public var oldLines: Int
        public var newStart: Int
        public var newLines: Int
        public var lines: [String]

        public init(oldStart: Int, oldLines: Int, newStart: Int, newLines: Int, lines: [String]) {
            self.oldStart = oldStart
            self.oldLines = oldLines
            self.newStart = newStart
            self.newLines = newLines
            self.lines = lines
        }

        public var added: Int { lines.filter { $0.hasPrefix("+") }.count }
        public var removed: Int { lines.filter { $0.hasPrefix("-") }.count }
    }

    public struct ToolResult: Equatable, Sendable {
        public enum FileAction: String, Equatable, Sendable { case create, update }

        public var callID: String?
        /// The output as the agent recorded it: whole, up to the memory guard (`AgentRecordDecoder.kept`).
        public var output: String
        /// The agent marked it as an error.
        public var isError: Bool
        /// The command's exit code, when the agent records one.
        public var exitCode: Int?
        /// The user said no to the call.
        public var rejected: Bool
        /// The user stopped the call while it ran.
        public var interrupted: Bool
        /// The file it changed and how, with the change itself, when the agent records them.
        public var filePath: String?
        public var fileAction: FileAction?
        public var patch: [Hunk]?
        /// A subagent's run: its id, and whether it goes on in the background.
        public var agentID: String?
        public var background: Bool
        /// A command left running in the background: its task's id (Claude Code's backgroundTaskId).
        public var backgroundTaskID: String?
        public var images: [Image]

        public init(callID: String?, output: String, isError: Bool = false, exitCode: Int? = nil, rejected: Bool = false,
                    interrupted: Bool = false, filePath: String? = nil, fileAction: FileAction? = nil, patch: [Hunk]? = nil,
                    agentID: String? = nil, background: Bool = false, backgroundTaskID: String? = nil, images: [Image] = []) {
            self.callID = callID
            self.output = output
            self.isError = isError
            self.exitCode = exitCode
            self.rejected = rejected
            self.interrupted = interrupted
            self.filePath = filePath
            self.fileAction = fileAction
            self.patch = patch
            self.agentID = agentID
            self.background = background
            self.backgroundTaskID = backgroundTaskID
            self.images = images
        }
    }

    /// Tokens by kind. Input is what was not read from a cache.
    public struct Tokens: Equatable, Sendable {
        public var input: Int
        public var cacheRead: Int
        public var cacheWritten: Int
        public var output: Int

        public init(input: Int, cacheRead: Int, cacheWritten: Int, output: Int) {
            self.input = input
            self.cacheRead = cacheRead
            self.cacheWritten = cacheWritten
            self.output = output
        }
    }

    public struct Usage: Equatable, Sendable {
        /// The message these tokens are for: Claude Code repeats a message's usage on every record of it.
        public var messageID: String?
        public var model: String?
        /// The last request's tokens.
        public var last: Tokens?
        /// The session's running total so far, when the agent keeps one (Codex).
        public var total: Tokens?
        /// The context window, when the agent says.
        public var window: Int?
        /// Codex's own count of the last request's tokens (total_tokens), 0 when it gives none.
        public var lastTotal: Int
        public var limits: [AgentUsage.Limit]

        public init(messageID: String? = nil, model: String? = nil, last: Tokens? = nil, total: Tokens? = nil,
                    window: Int? = nil, lastTotal: Int = 0, limits: [AgentUsage.Limit] = []) {
            self.messageID = messageID
            self.model = model
            self.last = last
            self.total = total
            self.window = window
            self.lastTotal = lastTotal
            self.limits = limits
        }
    }

    public struct Quiet: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            /// A slash command's or a ! command's output.
            case commandOutput
            /// A background task's notice.
            case notification
            /// What happened while the user was away.
            case recap
            /// A notice from the agent itself.
            case info
            /// A hook that failed.
            case hookError
            /// A rate limit the agent reports.
            case rateLimit
        }

        public var kind: Kind
        public var text: String
        /// A background task's end, when the notice names one.
        public var task: TaskNotice?

        public init(_ kind: Kind, _ text: String, task: TaskNotice? = nil) {
            self.kind = kind
            self.text = text
            self.task = task
        }
    }

    /// A background task's end, as Claude Code's task-notification tells it: which task (a subagent's id, or a
    /// command's), the call that started it, how it ended, and its usage when given.
    public struct TaskNotice: Equatable, Sendable {
        public var taskID: String?
        public var toolUseID: String?
        /// completed, failed, killed.
        public var status: String?
        public var summary: String
        public var durationMs: Int?
        public var toolUses: Int?

        public init(taskID: String?, toolUseID: String? = nil, status: String? = nil, summary: String = "", durationMs: Int? = nil,
                    toolUses: Int? = nil) {
            self.taskID = taskID
            self.toolUseID = toolUseID
            self.status = status
            self.summary = summary
            self.durationMs = durationMs
            self.toolUses = toolUses
        }
    }

    public enum QueueChange: Equatable, Sendable {
        /// A message waits in the queue: the user's (shown), or one Next Term or another session sent.
        case enqueued(String, shown: Bool)
        /// A message left it: the one with this text, or the oldest (nil).
        case dequeued(String?)
        /// Every message left it at once.
        case cleared
    }
}
