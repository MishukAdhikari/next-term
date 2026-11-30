import Foundation

/// The card docked above a chat tab's input while the agent waits on a permission or a question (plan 037 R3, KTD5):
/// the action in full, one choice per option the agent offers, which choice the keys have highlighted, and which one
/// only the Mac's own confirmation may answer.
public struct ChatDecision: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        /// The option's name, as the agent gave it: "Allow once", "Allow always", "Reject", or a question's answer.
        public let name: String
        /// ACP's option kind: allow_once, allow_always, reject_once, reject_always.
        public let kind: String
        /// Allow always: answered only once the user approves on the Mac, never by a key, a click on the card alone,
        /// MCP or a notification's button.
        public let needsMac: Bool
        /// Its digit (1-based): the key that picks it.
        public let number: Int
    }

    /// The action in full (the tool call's title), or the question's own words with their question mark.
    public let title: String
    /// "Claude Code asks to:" above a permission's action; nil for a question.
    public let lead: String?
    public let choices: [Choice]
    /// The choice ↑ and ↓ have moved to: Return picks it.
    public let highlighted: Int
    /// The first reject choice, which Esc picks; nil when the agent offers none (a question).
    public let rejectIndex: Int?
    /// The choice styled as the default button: the first allow_once, else the first.
    public let defaultIndex: Int
    public let isQuestion: Bool
    /// The words the tab reports for it (TabStatus.question), as the session tab's menu words them.
    public let question: String
    /// What "Yes" risks and whether it can be undone, in words (plan 050 R19): from the call it asks about, when known.
    public var risk: ChatRisk.Assessment? = nil
    /// What "Yes" runs: the whole command, or the first lines of the change (plan 050 R16).
    public var preview: Preview? = nil
    /// The same call was rejected before in this session and the agent asks for it again (plan 050 R17).
    public var askedAgain = false
    /// An Allow always is being asked on the Mac: the card takes no key or click meanwhile (plan 050 R17).
    public var confirming = false
    /// Which request this is (a session's request id, or the screen's question id): a choice made on the card answers
    /// only this one, and a new request in the same words is still new.
    public var requestID: String? = nil

    /// What the card shows "Yes" does.
    public struct Preview: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// The whole command, wrapped in a mono box.
            case command
            /// A file change's lines ("+", "-", " "), each file's path first.
            case diff
        }

        public let kind: Kind
        /// The lines the card shows.
        public let lines: [String]
        /// Every line: a diff's rest shows on Open Diff.
        public let all: [String]

        public init(kind: Kind, lines: [String], all: [String]) {
            self.kind = kind
            self.lines = lines
            self.all = all
        }

        /// The diff lines the card leaves out until Open Diff.
        public var leftOut: Int { all.count - lines.count }

        /// A command's preview: the whole of it.
        public static func command(_ text: String) -> Preview {
            let lines = text.components(separatedBy: "\n")
            return Preview(kind: .command, lines: lines, all: lines)
        }

        /// A change's preview: its first `ChatDecision.previewLines` lines, each file's path before its own.
        public static func diff(_ diffs: [LiveChat.Diff]) -> Preview? {
            let all: [String] = diffs.flatMap { (diff: LiveChat.Diff) -> [String] in [diff.path] + diff.lines }
            guard diffs.contains(where: { !$0.lines.isEmpty }) else { return nil }
            return Preview(kind: .diff, lines: Array(all.prefix(ChatDecision.previewLines)), all: all)
        }
    }

    /// The lines of a change the card shows before Open Diff.
    public static let previewLines = 20

    /// The card with what it asks about: `tool` (the call, when known), the change it would make, the calls before it
    /// (a rejected one with the same name and input makes this "Asked again"), and whether an Allow always waits on the
    /// Mac. A question gets no risk or preview: its answers are its own.
    public func about(_ tool: ChatTool?, diffs: [LiveChat.Diff] = [], folder: String?, earlier: [ChatTool],
                      confirming: Bool) -> ChatDecision {
        var card = self
        card.confirming = confirming
        guard !isQuestion, let tool else { return card }
        card.risk = ChatRisk.assess(title: tool.title, kind: tool.kind, folder: folder)
        if let diff = Preview.diff(diffs) {
            card.preview = diff
        } else {
            let parts = ChatRisk.split(title: tool.title)
            let command = parts.name != nil ? parts.input : ChatRisk.commandWords(tool.shownTitle, kind: tool.kind)
            card.preview = .command(command.isEmpty ? tool.shownTitle : command)
        }
        card.askedAgain = Self.askedAgain(tool, earlier: earlier)
        return card
    }

    /// Whether a call like `tool` (the same name and input: its title) was rejected among `earlier`.
    public static func askedAgain(_ tool: ChatTool, earlier: [ChatTool]) -> Bool {
        let key = actionKey(tool.title)
        return earlier.contains { $0.callID != tool.callID && $0.status == .rejected && actionKey($0.title) == key }
    }

    /// A call's name and input, for telling the same call asked again from another: a changed command is a new one.
    static func actionKey(_ title: String) -> String {
        let parts = ChatRisk.split(title: title)
        return (parts.name ?? "") + "\u{0}" + parts.input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The call the open card asks about in `blocks`: the one with `callID` when the request names it. Else (a terminal
    /// agent's screen, which names no call) the call still open, not counting one whose subagent's call runs under it
    /// or one left running in the background (which never waits on the user); with several open (parallel calls), the
    /// one whose command `question` names, and none when that is not one call: the card then leaves out the preview and
    /// risk rather than describe another call.
    public static func waitingTool(in blocks: [ChatBlock], callID: String?, question: String? = nil) -> ChatTool? {
        let tools = ChatTool.tools(in: blocks)
        if let callID { return tools.last { $0.callID == callID } }
        let open = openCalls(tools)
        guard open.count > 1 else { return open.first }
        guard let question, !question.isEmpty else { return nil }
        let named: [ChatTool] = open.filter { (tool: ChatTool) -> Bool in
            let parts = ChatRisk.split(title: tool.title)
            let command = (parts.name != nil ? parts.input : ChatRisk.commandWords(tool.shownTitle, kind: tool.kind))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !command.isEmpty && question.contains(command)
        }
        return named.count == 1 ? named.first : nil
    }

    /// The row that reads "Waiting for you": the card's call when `waitingTool` finds it. Else, with several calls open
    /// and a question naming none, the one open call whose tool asks before it runs (a command, an edit, a fetch, an
    /// MCP tool), when only one does: the reads and searches beside it run without asking. Never a guess between two
    /// that could ask; the card's preview stays empty either way, as `waitingTool` leaves it.
    public static func blockedTool(in blocks: [ChatBlock], callID: String?, question: String? = nil) -> ChatTool? {
        if let tool = waitingTool(in: blocks, callID: callID, question: question) { return tool }
        guard callID == nil else { return nil }
        let asking: [ChatTool] = openCalls(ChatTool.tools(in: blocks)).filter(asksFirst)
        return asking.count == 1 ? asking.first : nil
    }

    /// The calls still open that could be what the agent waits on: not a subagent's parent while a call of its own runs,
    /// and not one left running in the background.
    static func openCalls(_ tools: [ChatTool]) -> [ChatTool] {
        tools.filter { (tool: ChatTool) -> Bool in
            tool.status.isOpen && !tool.background && !ChatTool.tools(in: tool.children).contains { $0.status.isOpen }
        }
    }

    /// Whether the agent asks the user before it runs `tool`: not for reading, searching or planning, and not for
    /// starting a subagent (its own calls ask).
    static func asksFirst(_ tool: ChatTool) -> Bool {
        switch tool.kind {
        case "read", "search", "think": return false
        default:
            let name = ChatRisk.split(title: tool.title).name ?? tool.title
            return !["Task", "Agent"].contains(name)
        }
    }

    /// `blocks` with `tool`'s row marked as waiting for the user, at whatever depth it is.
    public static func markWaiting(_ blocks: [ChatBlock], tool: ChatTool) -> [ChatBlock] {
        blocks.map { (block: ChatBlock) -> ChatBlock in
            guard case .tool(let row) = block.content else { return block }
            if row.callID == tool.callID, row.status.isOpen {
                var marked = row
                marked.waiting = true
                return block.with(content: .tool(marked))
            }
            guard !row.children.isEmpty else { return block }
            var marked = row.with(children: markWaiting(row.children, tool: tool))
            marked.waiting = row.waiting
            return block.with(content: .tool(marked))
        }
    }

    /// The words the card shows over its choices: why it is stale, then the risk.
    public var stateWords: String? {
        if confirming { return "Confirm on the Mac" }
        if askedAgain { return "Asked again" }
        return nil
    }

    /// The card for what an agent's own screen asks (the question and choices answer_agent reads, plan 041 D4). A
    /// choice that reads as "always" or "don't ask again" is the allow_always kind; one that
    /// reads as no or reject is what Esc picks.
    public static func from(question: String, choices names: [String], highlighted: Int, escape: Int?) -> ChatDecision {
        let choices: [Choice] = names.enumerated().map { index, name in
            let lower = name.lowercased()
            let always = lower.contains("always") || lower.contains("don't ask") || lower.contains("dont ask")
            let kind = lower.hasPrefix("no") || lower.contains("reject") || lower.contains("deny") ? "reject_once" : (always ? "allow_always" : "allow_once")
            return Choice(name: name, kind: kind, needsMac: false, number: index + 1) // the user's own click answers it
        }
        let isQuestion = !choices.contains { $0.kind != "allow_once" } && choices.count != 2
        let shown = choices.isEmpty ? 0 : min(max(highlighted, 0), choices.count - 1)
        return ChatDecision(title: question, lead: nil, choices: choices, highlighted: shown, rejectIndex: escape,
                            defaultIndex: shown, isQuestion: isQuestion, question: question)
    }

    /// The card for an agent session's own request (plan 047): its options as the agent gave them, their kinds, and the
    /// highlight the session's menu has. Allow always is asked on the Mac by the session before it answers.
    public static func from(permission: ACPSession.Permission, agent: String) -> ChatDecision {
        let choices = permission.options.enumerated().map { index, option in
            Choice(name: option.name, kind: option.kind, needsMac: option.kind == "allow_always", number: index + 1)
        }
        let reject = choices.firstIndex { $0.kind.hasPrefix("reject") }
        let preferred = choices.firstIndex { $0.kind == "allow_once" } ?? 0
        let shown = choices.isEmpty ? 0 : min(max(permission.highlighted, 0), choices.count - 1)
        return ChatDecision(title: permission.isQuestion ? ACPTranscript.asked(permission.action) : permission.action,
                            lead: permission.isQuestion ? nil : "\(agent) asks to:", choices: choices, highlighted: shown,
                            rejectIndex: reject, defaultIndex: preferred, isQuestion: permission.isQuestion,
                            question: ACPTranscript.question(permission))
    }

    /// The card as the menu MCP and notifications read (MCPControl.fieldMenu): a list, the choices' names, the
    /// highlight, and Esc's reject choice. `question` is the tab's question it answers.
    public func menu(question: String) -> AgentMenu {
        AgentMenu(question: question, style: .list, choices: choices.map(\.name), highlighted: highlighted, escape: rejectIndex)
    }
}

/// Where a chat tab's host is (plan 037's host states): the header says it, and Stop shows only in a turn.
public enum ChatHostState: String, CaseIterable, Sendable {
    /// Brought back after a crash, or in safe mode: no agent runs until Resume.
    case idle
    case starting
    /// Waiting for the user's OK on the Mac to trust the folder (Claude Code).
    case trusting
    case ready
    case working
    case asking
    case ended

    /// The header's words for the state.
    public var words: String {
        switch self {
        case .idle: return "Not running"
        case .starting: return "Starting\u{2026}"
        case .trusting: return "Waiting for your OK"
        case .ready: return "Ready"
        case .working: return "Working"
        case .asking: return "Needs your answer"
        case .ended: return "Ended"
        }
    }

    /// A turn runs: the Stop button shows, and ⌘. stops it.
    public var showsStop: Bool { self == .working || self == .asking }
}

/// The chat tab's header (plan 037 R5): the agent's name, the model, the CLI's version, the folder, the usage and the
/// state.
public struct ChatHeader: Equatable, Sendable {
    public let name: String
    public let model: String?
    public let version: String?
    /// The folder, with the home folder as `~`.
    public let folder: String?
    public let usage: String?
    public let state: ChatHostState

    /// "Claude Code · stand-in-model · 9.9.9 · ~/proj": what is missing is left out, with no doubled separators.
    public var line: String {
        ([name] + [model, version, folder].compactMap { $0 }).joined(separator: " \u{00B7} ")
    }

    public var stateWords: String { state.words }

    public static func make(agent: String, model: String?, version: String?, folder: String?, home: String, usage: String?,
                            state: ChatHostState) -> ChatHeader {
        ChatHeader(name: agent, model: present(model), version: present(version),
                   folder: present(folder).map { RecentProjects.abbreviate($0, home: home) }, usage: present(usage), state: state)
    }

    /// `text` trimmed, or nil when nothing is left.
    static func present(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// What the chat tab's input box allows and says (plan 037 R4).
public struct ChatInputState: Equatable, Sendable {
    /// Return sends the draft.
    public let canSend: Bool
    /// The words in the empty box: how to start, what the session waits on, or why it can't send.
    public let placeholder: String
    /// A turn runs: the Stop button shows, and Esc or ⌘. stops it.
    public let showsStop: Bool

    /// From the session and the host's facts. A waiting line (the folder trust asked on the Mac) wins over everything,
    /// then an ended session, then an open card, then a running turn.
    public static func make(session: ACPSession, waitingLine: String?, ended: Bool, agentName: String) -> ChatInputState {
        let turn = !ended && (session.working || session.pending != nil)
        if let waitingLine, !waitingLine.isEmpty {
            return ChatInputState(canSend: false, placeholder: waitingLine, showsStop: false)
        }
        if ended { return ChatInputState(canSend: false, placeholder: "This session ended.", showsStop: false) }
        if session.pending != nil {
            return ChatInputState(canSend: false, placeholder: agentName + " is asking you something. Answer it above.", showsStop: turn)
        }
        if session.working {
            return ChatInputState(canSend: false, placeholder: agentName + " is working. \u{2318}. stops it.", showsStop: turn)
        }
        return ChatInputState(canSend: true, placeholder: "Message " + agentName, showsStop: false)
    }

    /// The agent's commands the "/" list offers for `typed`: while the box holds only a slash word, the commands that
    /// start with it, any case, each with its slash. The agent may name them with or without one.
    public static func slashMatches(_ typed: String, commands: [String]) -> [String] {
        guard typed.hasPrefix("/"), !typed.contains(where: \.isWhitespace) else { return [] }
        let wanted = typed.dropFirst().lowercased()
        var seen: Set<String> = []
        var matches: [String] = []
        for command in commands {
            let name = command.hasPrefix("/") ? String(command.dropFirst()) : command
            guard !name.isEmpty, !name.contains(where: \.isWhitespace), name.lowercased().hasPrefix(wanted),
                  seen.insert(name).inserted else { continue }
            matches.append("/" + name)
        }
        return matches
    }
}

/// The chat tab's text sizes, which follow View › Bigger and Smaller (the editor's font size): the body at that size,
/// with secondary text, code and headings kept in the proportions of the 13-point design (11, 12 and 15 points).
public struct ChatTextSizes: Equatable, Sendable {
    /// The editor's range of sizes.
    public static let range: ClosedRange<Double> = 8...32
    public static let standard: Double = 13

    public let body: Double
    /// Metadata, notes, the thinking row and closing lines.
    public let secondary: Double
    /// Commands, tool rows and code.
    public let monospaced: Double
    /// A message's headings.
    public let heading: Double
    /// A search field's text, as the session picker's (16 points at the 13-point design).
    public let field: Double

    public init(base: Double) {
        let size = base.isFinite ? min(max(base, Self.range.lowerBound), Self.range.upperBound) : Self.standard
        body = size
        // Secondary text and code step down from the body, but not below 9 points unless the body is smaller.
        secondary = max(size - 2, min(size, 9))
        monospaced = max(size - 1, min(size, 9))
        heading = size + 2
        field = size + 3
    }

    /// A row `standard` points tall at the 13-point design, at this size.
    public func scaled(_ standard: Double) -> Double { (standard * body / Self.standard).rounded() }
}
