import CryptoKit
import Darwin
import Foundation

/// One block of a chat tab's transcript (plan 037 KTD3): what the native view draws as a tinted block or a row, in
/// order. Its id stays the same as the session grows, so the view replaces only the blocks that changed.
public struct ChatBlock: Equatable, Sendable {
    /// What the block shows. Each case is its own look: the view styles prompts as quiet tinted blocks, messages as full
    /// width Markdown, thinking as one folded row, tools as compact rows with a status, file changes with their counts,
    /// the plan as a checklist, and notes and closing lines as secondary text.
    public enum Content: Equatable, Sendable {
        /// The user's prompt, as typed.
        case prompt(text: String)
        /// The agent's words, as Markdown. `streaming` while chunks still arrive: an unclosed code fence is drawn as
        /// code so the text doesn't jump when it closes.
        case message(markdown: String, streaming: Bool)
        case thought(ChatThought)
        case tool(ChatTool)
        /// Finished reads and searches in a row, as one row (plan 048 R2); only the chat view's pass makes it.
        case group(ChatToolGroup)
        /// A file a tool changed, right after its tool's row.
        case change(ChatChange)
        /// The plan as it stands, updated in place.
        case plan([ACPSession.PlanEntry])
        /// A permission request or question once answered (an open one is the docked card, not a block).
        case answered(action: String, answer: String, outcome: ChatTranscript.Outcome)
        /// A line of Next Term's own: the version, a drift note, an error.
        case note(text: String, tone: ChatTranscript.Tone)
        /// How a turn ended, and the usage on the last one.
        case turnEnded(words: String, usage: String?, reason: ACPSession.StopReason)
        /// One dim line of what the agent's own screen shows outside the conversation (plan 050 KTD7): a command's
        /// output, a notice, a recap, a hook's error, a compaction, a rate limit, a call the user rejected, a turn the
        /// user stopped. It unfolds when it has more than one line.
        case quiet(ChatQuiet)
        /// A line saying the chat leaves something out (plan 050 KTD7): the messages before where its reading started,
        /// with Load earlier, or the records of a turn it can't place, with Open in terminal.
        case marker(ChatMarker)
    }

    public let id: String
    public let content: Content
    /// The pictures on it (plan 050 KTD7, R14): a prompt's, a message's or a tool's answer's, drawn as thumbnails under
    /// it. One that could not be read is not here: the block's words say "[Image]" for it.
    public let images: [ChatPicture]
    /// What became of a prompt the user sent from the chat (plan 050 R41, KTD17): one quiet word under it. Only the
    /// chat view sets it, from its DeliveryLog; builders never do.
    public let receipt: ChatReceipt?

    public init(id: String, content: Content, images: [ChatPicture] = [], receipt: ChatReceipt? = nil) {
        self.id = id
        self.content = content
        self.images = images
        self.receipt = receipt
    }

    /// The same block, its pictures and receipt kept, showing `content`.
    public func with(content: Content) -> ChatBlock {
        ChatBlock(id: id, content: content, images: images, receipt: receipt)
    }

    /// The same block with `receipt` under it.
    public func with(receipt: ChatReceipt?) -> ChatBlock {
        ChatBlock(id: id, content: content, images: images, receipt: receipt)
    }
}

/// The agent's thinking: one folded row ("Thought for 12 s") that opens to its text.
public struct ChatThought: Equatable, Sendable {
    public let text: String
    public let folded: Bool
    /// Whole seconds from its first chunk to its last, when the host timed it.
    public let seconds: Int?
    /// Chunks still arrive: it is the session's last item while a turn runs.
    public let thinking: Bool

    /// The row's words: "Thinking…" while it streams, "Thought for 12 s" folded with a time, else "Thought".
    public var title: String {
        if thinking { return "Thinking\u{2026}" }
        if folded, let seconds { return "Thought for \(seconds)\(ChatUsageLine.unitSpace)s" }
        return "Thought"
    }
}

/// One tool call's row: a status, the whole title, and its detail (the output) when expanded.
public struct ChatTool: Equatable, Sendable {
    public let callID: String
    /// The whole command or path (Claude's `Bash(npm test)`), or empty when the agent gave none.
    public let title: String
    /// ACP's tool kind: execute, edit, read, search, fetch, think, other.
    public let kind: String
    public let status: ACPSession.ToolCall.Status
    /// The tool's output, whole up to the decoder's memory guard (`AgentRecordDecoder.kept`, plan 050 KTD6): the view
    /// caps what it draws until Show all, MCP gets it all.
    public let output: String
    public let expanded: Bool
    /// The rows of the subagent it started (a Task's, plan 050 R13): they show when the row unfolds, as a group's do.
    public let children: [ChatBlock]
    /// The call the open card asks about (plan 050 R16): its row reads "Waiting for you" until the answer arrives. Set
    /// only by the chat view, from the card (ChatDecision.markWaiting).
    public var waiting = false
    /// When the agent made the call, when its file says (a live chat's): the working row's time counts from it.
    public var started: Date? = nil
    /// Left running in the background (run_in_background, or answered that it went on there): it stays open until its
    /// notice ends it, but never waits on the user, so the card never takes it for the call it asks about.
    public var background = false

    public init(callID: String, title: String, kind: String, status: ACPSession.ToolCall.Status, output: String, expanded: Bool,
                children: [ChatBlock] = []) {
        self.callID = callID
        self.title = title
        self.kind = kind
        self.status = status
        self.output = output
        self.expanded = expanded
        self.children = children
    }

    /// The same row with these children.
    public func with(children: [ChatBlock]) -> ChatTool {
        var tool = ChatTool(callID: callID, title: title, kind: kind, status: status, output: output, expanded: expanded, children: children)
        tool.waiting = waiting
        tool.started = started
        tool.background = background
        return tool
    }

    /// The title the row shows: the kind when the agent sent no title.
    public var shownTitle: String { title.isEmpty ? kind : title }

    /// The tools its subagent called, and how many of them failed, at every depth: a failure shows on the folded row.
    public var childTools: Int { Self.tools(in: children).count }
    public var failedChildren: Int { Self.tools(in: children).filter { $0.status == .failed }.count }

    /// Every tool row in `blocks`, a group's members and a tool's children among them.
    public static func tools(in blocks: [ChatBlock]) -> [ChatTool] {
        blocks.flatMap { (block: ChatBlock) -> [ChatTool] in
            switch block.content {
            case .tool(let tool): return [tool] + tools(in: tool.children)
            case .group(let group): return tools(in: group.members)
            default: return []
            }
        }
    }

    /// The row's words about its subagent's tools, when it has any: "3 tools", "3 tools · 1 failed".
    public var childWords: String? {
        let count = childTools
        guard count > 0 else { return nil }
        let failed = failedChildren
        return (count == 1 ? "1 tool" : "\(count) tools") + (failed > 0 ? " \u{00B7} \(failed) failed" : "")
    }

    /// What the native view draws of an expanded output before Show all: at most `lineCap` lines, each at most
    /// `lineCharacters` long, and `characterCap` in all, so one huge line (minified JSON, base64) isn't laid out whole on
    /// the main thread. MCP still reads `output` whole.
    public struct ShownOutput: Equatable, Sendable {
        public var lines: [String]
        /// The output's lines, trailing empty ones left out.
        public var totalLines: Int
        /// Something was left out: Show all draws it whole.
        public var capped: Bool
        /// Lines were left out, not only cut short.
        public var linesLeftOut: Bool { lines.count < totalLines }
    }

    public static let lineCap = 400
    public static let lineCharacters = 2_000
    public static let characterCap = 200_000

    /// The output's lines as the view draws them; `all` (Show all) gives them whole.
    public func shownOutput(all: Bool) -> ShownOutput {
        var lines = Self.cleaned(output).components(separatedBy: "\n")
        while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        let total = lines.count
        guard !all else { return ShownOutput(lines: lines, totalLines: total, capped: false) }
        var shown: [String] = []
        var budget = Self.characterCap
        var capped = total > Self.lineCap
        for line in lines.prefix(Self.lineCap) {
            guard budget > 0 else {
                capped = true
                break
            }
            let limit = min(Self.lineCharacters, budget)
            if let end = line.index(line.startIndex, offsetBy: limit, limitedBy: line.endIndex), end < line.endIndex {
                shown.append(String(line[..<end]) + "\u{2026}")
                capped = true
                budget -= limit
            } else {
                shown.append(line)
                budget -= line.count
            }
        }
        return ShownOutput(lines: shown, totalLines: total, capped: capped)
    }

    /// `text` as a terminal would leave it on screen (plan 050 R9): without OSC sequences (`ESC ]` up to `BEL` or
    /// `ESC \\`: links, titles), each line only as last rewritten after a carriage return (a progress bar's `10%\r100%`
    /// is `100%`; a CRLF ending is only an ending), then without style codes.
    public static func cleaned(_ text: String) -> String {
        var out = text
        if out.contains("\u{1B}]") {
            out = out.replacingOccurrences(of: "\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)", with: "", options: .regularExpression)
        }
        if out.utf8.contains(UInt8(ascii: "\r")) {
            out = out.components(separatedBy: "\n").map { (line: String) -> String in
                var line = line
                while line.hasSuffix("\r") { line.removeLast() }
                guard let last = line.range(of: "\r", options: .backwards) else { return line }
                return String(line[last.upperBound...])
            }.joined(separator: "\n")
        }
        return withoutStyleCodes(out)
    }

    /// `text` without terminal style codes: whole escape sequences (ESC [ ... letter), and the colour codes an agent's
    /// transcript keeps after dropping their ESC ("[90mTests:[39m" from a test runner), which would show as noise.
    public static func withoutStyleCodes(_ text: String) -> String {
        guard text.contains("[") else { return text }
        var out = text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "\u{1B}", with: "")
        return out.replacingOccurrences(of: "\\[[0-9]{1,3}(;[0-9]{1,3}){0,4}m", with: "", options: .regularExpression)
    }

    /// The status in words, as the session tab's transcript and VoiceOver say it.
    public var statusWord: String { Self.statusWord(status) }

    /// The status glyph of the session tab's transcript (`ACPTranscript`).
    public var glyph: String { Self.glyph(status) }

    /// `status` in words: both transcripts word it so (plan 050 R31).
    public static func statusWord(_ status: ACPSession.ToolCall.Status) -> String {
        switch status {
        case .pending: return "waiting"
        case .inProgress: return "running"
        case .completed: return "done"
        case .failed: return "failed"
        case .rejected: return "rejected"
        case .stopped: return "stopped"
        }
    }

    /// `status`'s glyph in both transcripts.
    public static func glyph(_ status: ACPSession.ToolCall.Status) -> String {
        switch status {
        case .pending: return "\u{25CB}"
        case .inProgress: return "\u{25D0}"
        case .completed: return "\u{2713}"
        case .failed: return "\u{2717}"
        case .rejected: return "\u{2298}"
        case .stopped: return "\u{25A0}"
        }
    }

    /// The SF Symbol the native row draws for the status.
    public var symbolName: String {
        switch status {
        case .pending: return "circle.dotted"
        case .inProgress: return "arrow.triangle.2.circlepath"
        case .completed: return "checkmark.circle"
        case .failed: return "xmark.circle"
        case .rejected: return "hand.raised"
        case .stopped: return "stop.circle"
        }
    }
}

/// A quiet row (plan 050 KTD7): one dim line, by its kind.
public struct ChatQuiet: Equatable, Sendable {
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
        /// The agent compacted its context.
        case compacted
        /// A rate limit the agent reports.
        case rateLimit
        /// The user said no to a call.
        case rejected
        /// The user stopped the turn: it ends here, not with "Done".
        case stopped
        /// What background tasks did.
        case backgroundSummary
    }

    public let kind: Kind
    public let text: String
    /// The user unfolded it: every line shows, not the first alone.
    public let expanded: Bool

    public init(_ kind: Kind, _ text: String, expanded: Bool = false) {
        self.kind = kind
        self.text = text
        self.expanded = expanded
    }

    /// The same row, folded or unfolded.
    public func expanded(_ open: Bool) -> ChatQuiet { ChatQuiet(kind, text, expanded: open) }

    /// The row has more than its one line shows: a second line, or a line longer than `foldsPast` characters.
    public var folds: Bool { text.contains("\n") || text.count > Self.foldsPast }

    /// The longest single line that never folds.
    public static let foldsPast = 120

    /// The words of a rate limit's row: "Rate limit reached · resets at 14:30", or "Close to the rate limit" for a
    /// warning. The reset is in `timeZone`'s local time, with its day when it is not `now`'s.
    public static func rateLimitWords(reached: Bool, resetsAt: Date?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let lead = reached ? "Rate limit reached" : "Close to the rate limit"
        guard let resetsAt else { return lead }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = calendar.isDate(resetsAt, inSameDayAs: now) ? "'at' HH:mm" : "MMM d 'at' HH:mm"
        return lead + " \u{00B7} resets " + formatter.string(from: resetsAt)
    }

    /// The row the user's No leaves beside its call.
    public static let rejected = ChatQuiet(.rejected, "Rejected")
    /// The line a stopped turn ends with.
    public static let stopped = ChatQuiet(.stopped, "Stopped")
    /// Where the agent compacted its context.
    public static let compacted = ChatQuiet(.compacted, "Compacted")
}

/// A marker (plan 050 R10, R11): what the chat leaves out, and what shows it.
public struct ChatMarker: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The chat started after the transcript's beginning; `loading` while Load earlier reads the part before.
        case earlier(loading: Bool)
        /// This many records of a turn the chat can't place.
        case hidden(Int)
    }

    public let kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
    }

    /// What it says is left out: "Earlier messages not shown", "3 items not shown".
    public var words: String {
        switch kind {
        case .earlier(let loading): return loading ? "Loading earlier messages\u{2026}" : "Earlier messages not shown"
        case .hidden(let count): return count == 1 ? "1 item not shown" : "\(count) items not shown"
        }
    }

    /// The link that shows it: "Load earlier", "Open in terminal"; nil while it loads.
    public var action: String? {
        switch kind {
        case .earlier(let loading): return loading ? nil : "Load earlier"
        case .hidden: return "Open in terminal"
        }
    }

    /// The whole line: "Earlier messages not shown · Load earlier".
    public var text: String { words + (action.map { " \u{00B7} " + $0 } ?? "") }
}

/// A file a tool changed: its path, the lines added and removed, and whether it is new. Open Diff shows it.
public struct ChatChange: Equatable, Sendable {
    public let toolID: String
    public let path: String
    public let added: Int
    public let removed: Int
    public let created: Bool

    public init(toolID: String, path: String, added: Int, removed: Int, created: Bool) {
        self.toolID = toolID
        self.path = path
        self.added = added
        self.removed = removed
        self.created = created
    }
}

/// The chat tab's transcript as blocks, the change between two of them, and the plain text MCP reads (plan 037 KTD3).
public enum ChatTranscript {
    /// The file a change row's block id names ("change:<call id>:<n>"): Open Diff's target.
    public static func changePath(_ blockID: String, in session: ACPSession) -> String? {
        guard blockID.hasPrefix("change:"), let colon = blockID.lastIndex(of: ":") else { return nil }
        let start = blockID.index(blockID.startIndex, offsetBy: 7)
        guard colon >= start, let number = Int(blockID[blockID.index(after: colon)...]) else { return nil }
        let callID = String(blockID[start..<colon])
        guard let changes = session.tools[callID]?.changes, number >= 0, number < changes.count else { return nil }
        return changes[number].path
    }

    /// How an answered request went, for its row's tint.
    public enum Outcome: String, Sendable {
        case allowed, rejected, cancelled, answered
    }

    /// A note's weight, for its colour.
    public enum Tone: String, Sendable {
        case info, warning, error
    }

    /// The blocks `session` holds, in order. Ids: `item:<index>` for prompts, messages, thoughts, answers, notes and
    /// closing lines; `tool:<call id>` for a tool and `change:<call id>:<n>` for its file changes; `plan` for the plan,
    /// at the place of the latest plan update (the session keeps only the latest entries).
    ///
    /// A message streams while it is the session's last item and a turn runs. A thought is folded unless its id is in
    /// `expanded`, as a tool's detail opens only when its id is. `thoughtTimes` holds each thought's length in seconds,
    /// by item index, as the host timed it.
    public static func blocks(from session: ACPSession, expanded: Set<String>, thoughtTimes: [Int: TimeInterval]) -> [ChatBlock] {
        SessionBuilder().blocks(from: session, expanded: expanded, thoughtTimes: thoughtTimes)
    }

    /// `blocks(from:)` kept between updates of a session that streams (plan 050 KTD8): each item's blocks are kept with
    /// what they were built from (the item, its tool calls as they stand, whether it streams or is unfolded) and built
    /// again only when that changed, so a reply streaming at the end builds its own block alone.
    public final class SessionBuilder {
        /// How many items' blocks were built, from the first build on: what the tests count.
        public private(set) var builds = 0
        private var cache: [Int: (key: Key, blocks: [ChatBlock])] = [:]

        struct Key: Equatable {
            var item: ACPSession.Item
            var flags: [Bool] = []
            var seconds: Int?
            var tools: [ACPSession.ToolCall] = []
            var plan: [ACPSession.PlanEntry] = []
            var usage: String?
            var images: [ChatPicture] = []
        }

        public init() {}

        public func blocks(from session: ACPSession, expanded: Set<String>, thoughtTimes: [Int: TimeInterval]) -> [ChatBlock] {
            let items = session.items
            let lastPlan = items.lastIndex(of: .plan)
            let lastTurnEnd = items.lastIndex { if case .turnEnded = $0 { return true } else { return false } }
            var blocks: [ChatBlock] = []
            blocks.reserveCapacity(items.count)
            if cache.count > items.count { cache = cache.filter { $0.key < items.count } }
            for (index, item) in items.enumerated() {
                let id = "item:\(index)"
                let isLast = index == items.count - 1
                var key = Key(item: item)
                key.images = session.images[index] ?? []
                switch item {
                case .message:
                    key.flags = [isLast && session.working]
                case .thought:
                    key.flags = [!expanded.contains(id), isLast && session.working]
                    key.seconds = ChatTranscript.seconds(thoughtTimes[index])
                case .tool(let callID):
                    var seen: Set<String> = []
                    func walk(_ callID: String) {
                        guard let call = session.tools[callID], !seen.contains(callID) else { return }
                        seen.insert(callID)
                        key.tools.append(call)
                        key.flags.append(expanded.contains("tool:" + callID))
                        for child in session.children[callID] ?? [] { walk(child) }
                    }
                    walk(callID)
                case .plan:
                    guard index == lastPlan else { continue }
                    key.plan = session.plan
                case .turnEnded:
                    key.usage = index == lastTurnEnd ? session.usage : nil
                case .quiet:
                    key.flags = [expanded.contains(id)]
                case .prompt, .permission, .note:
                    break
                }
                if let kept = cache[index], kept.key == key {
                    blocks += kept.blocks
                    continue
                }
                builds += 1
                let made = ChatTranscript.itemBlocks(item, id: id, key: key, session: session, expanded: expanded)
                cache[index] = (key, made)
                blocks += made
            }
            return blocks
        }
    }

    /// The blocks of one of the session's items, from what its key says about it.
    static func itemBlocks(_ item: ACPSession.Item, id: String, key: SessionBuilder.Key, session: ACPSession,
                           expanded: Set<String>) -> [ChatBlock] {
        switch item {
        case .prompt(let text):
            return [ChatBlock(id: id, content: .prompt(text: text), images: key.images)]
        case .message(let text):
            return [ChatBlock(id: id, content: .message(markdown: text, streaming: key.flags.first ?? false), images: key.images)]
        case .thought(let text):
            let thought = ChatThought(text: text, folded: key.flags.first ?? true, seconds: key.seconds,
                                      thinking: key.flags.count > 1 && key.flags[1])
            return [ChatBlock(id: id, content: .thought(thought))]
        case .tool(let callID):
            var built: Set<String> = []
            return toolBlocks(callID, in: session, expanded: expanded, built: &built)
        case .plan:
            return [ChatBlock(id: "plan", content: .plan(key.plan))]
        case .permission(let action, let answer):
            guard let answer else { return [] }
            return [ChatBlock(id: id, content: .answered(action: action, answer: answer, outcome: outcome(of: answer)))]
        case .turnEnded(let reason):
            return [ChatBlock(id: id, content: .turnEnded(words: reason.words, usage: key.usage, reason: reason))]
        case .note(let text):
            return [ChatBlock(id: id, content: .note(text: text, tone: tone(of: text)))]
        case .quiet(let quiet):
            return [ChatBlock(id: id, content: .quiet(quiet.expanded(key.flags.first ?? false)))]
        }
    }

    /// A tool's row and its change rows, its subagent's calls (plan 050 R13) as its children, each once.
    static func toolBlocks(_ callID: String, in session: ACPSession, expanded: Set<String>, built: inout Set<String>) -> [ChatBlock] {
        guard let call = session.tools[callID], !built.contains(callID) else { return [] }
        built.insert(callID)
        let toolID = "tool:" + callID
        var children: [ChatBlock] = []
        for child in session.children[callID] ?? [] {
            children += toolBlocks(child, in: session, expanded: expanded, built: &built)
        }
        let tool = ChatTool(callID: callID, title: call.title, kind: call.kind, status: call.status, output: call.output,
                            expanded: expanded.contains(toolID), children: children)
        var blocks: [ChatBlock] = [ChatBlock(id: toolID, content: .tool(tool), images: call.images)]
        for (number, change) in call.changes.enumerated() {
            let row = ChatChange(toolID: callID, path: change.path, added: change.added, removed: change.removed,
                                 created: change.created)
            blocks.append(ChatBlock(id: "change:\(callID):\(number)", content: .change(row)))
        }
        return blocks
    }

    /// Whole seconds, or nil for a time that is no length.
    static func seconds(_ time: TimeInterval?) -> Int? {
        guard let time, time.isFinite, time >= 0, time < Double(Int32.max) else { return nil }
        return Int(time.rounded(.down))
    }

    /// How an answer went, by the option's name: the names the drivers give (Allow once, Allow always, Reject) and the
    /// session's own Cancelled. Anything else is a question's answer.
    public static func outcome(of answer: String) -> Outcome {
        let word = answer.lowercased()
        if word == "cancelled" { return .cancelled }
        if word.hasPrefix("allow") || word.hasPrefix("always allow") { return .allowed }
        if word.hasPrefix("reject") || word.hasPrefix("deny") || word.hasPrefix("decline") { return .rejected }
        return .answered
    }

    /// An answered request's row: "Allowed once: Bash(rm -rf build)", "Rejected: …", or a question's
    /// "Which database: Postgres".
    public static func answerLine(action: String, answer: String) -> String {
        switch answer.lowercased() {
        case "allow once", "allow": return "Allowed once: " + action
        case "allow always", "always allow": return "Allowed always: " + action
        case "reject", "deny", "decline": return "Rejected: " + action
        case "cancelled": return "Cancelled: " + action
        default: return action + ": " + answer
        }
    }

    /// A note's weight: an agent's error, a protocol change that ends the session, or anything else.
    public static func tone(of note: String) -> Tone {
        if note.hasPrefix("The agent answered with an error") { return .error }
        if note.hasPrefix(ClaudeStream.driftLead) || note.hasPrefix(CodexAppServer.driftLead) { return .warning }
        return .info
    }

    /// What changed from `old` to `new`, by id and value: blocks new to the list, blocks whose value changed in place,
    /// and blocks gone. A block that moved (the plan, when a later turn updates it) is removed and inserted again.
    public struct Change: Equatable, Sendable {
        public var inserted: [String]
        public var updated: [String]
        public var removed: [String]

        public var isEmpty: Bool { inserted.isEmpty && updated.isEmpty && removed.isEmpty }
    }

    ///
    /// The blocks both start and end with, the same by id and value, are left out first: an update that appends or
    /// changes the last few blocks costs a walk to them, not a diff of the whole transcript (plan 050 KTD8).
    public static func diff(old: [ChatBlock], new: [ChatBlock]) -> Change {
        diff(old: old, new: new, head: commonHead(old, new))
    }

    /// How many blocks `old` and `new` start with that are the same.
    public static func commonHead(_ old: [ChatBlock], _ new: [ChatBlock]) -> Int {
        let shorter = min(old.count, new.count)
        var head = 0
        while head < shorter, old[head] == new[head] { head += 1 }
        return head
    }

    /// `diff(old:new:)` with the blocks both start with counted already (`commonHead`), so a view that needs that count
    /// too walks them once.
    public static func diff(old: [ChatBlock], new: [ChatBlock], head: Int) -> Change {
        let shorter = min(old.count, new.count)
        var tail = 0
        while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let old = old[head..<(old.count - tail)]
        let new = new[head..<(new.count - tail)]
        let oldIDs: [String] = old.map(\.id)
        let newIDs: [String] = new.map(\.id)
        var inserted: [String] = []
        var removed: [String] = []
        for step in newIDs.difference(from: oldIDs) {
            switch step {
            case .insert(_, let id, _): inserted.append(id)
            case .remove(_, let id, _): removed.append(id)
            }
        }
        let touched = Set(inserted).union(removed)
        // A block is updated when anything drawn changes: its content, its pictures or its receipt.
        var before: [String: ChatBlock] = [:]
        for block in old where !touched.contains(block.id) { before[block.id] = block }
        var updated: [String] = []
        for block in new where !touched.contains(block.id) {
            if let was = before[block.id], was != block { updated.append(block.id) }
        }
        return Change(inserted: inserted, updated: updated, removed: removed.reversed())
    }

    /// The transcript as plain text, worded as the session tab's transcript (`ACPTranscript`) words it, by the same
    /// line functions (plan 050 R31), so an agent reads the same lines in either kind: `› prompt`, the message's Markdown
    /// as written, `∴ Thought for 12 s` and its text, a tool row as `✓ Bash(ls) · done` and its whole output, its
    /// changes, the plan's checklist, answers, notes, quiet rows, markers and closing lines. It reads the blocks alone:
    /// what the user folded or unfolded in the view changes nothing here. Nothing is cut to a width. The last
    /// `lastLines` lines. With `agent` (plan 050 U31), each of the agent's messages is led by its name once, on a line
    /// of its own ("Claude Code:"); without it the lines are the session tab's, word for word.
    public static func plainText(_ blocks: [ChatBlock], lastLines: Int, agent: AgentIdentity? = nil) -> String {
        guard lastLines > 0 else { return "" }
        var lines: [String] = []
        for block in blocks {
            if let agent, case .message = block.content { lines.append(agent.name + ":") }
            lines += plainLines(block)
            // Its pictures, as the words that stand for them.
            lines += Array(repeating: ACPSession.imageMarker, count: block.images.count)
        }
        return lines.suffix(lastLines).joined(separator: "\n")
    }

    static func plainLines(_ block: ChatBlock) -> [String] {
        switch block.content {
        case .prompt(let text):
            return led(text, first: promptLead)
        case .message(let markdown, _):
            var lines = markdown.components(separatedBy: "\n")
            while lines.count > 1, lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            return lines
        case .thought(let thought):
            return thoughtLines(title: thoughtTitle(thinking: thought.thinking, seconds: thought.seconds), text: thought.text)
        case .tool(let tool):
            let head = toolLine(tool.status, title: tool.shownTitle)
            // A subagent's rows always: an agent reads what the subagent did.
            let children: [String] = tool.children.flatMap { plainLines($0).map { "  " + $0 } }
            return [head] + outputLines(tool.output) + children
        case .group(let group):
            return ["\u{2713} " + group.title] + group.members.flatMap { plainLines($0).map { "  " + $0 } }
        case .change(let change):
            return [changeLine(created: change.created, path: change.path, added: change.added, removed: change.removed)]
        case .plan(let entries):
            return entries.map(planLine)
        case .answered(let action, let answer, _):
            return [answeredLine(action: action, answer: answer)]
        case .note(let text, _):
            return led(text, first: noteLead)
        case .turnEnded(let words, let usage, _):
            return [turnLine(words: words, usage: usage)]
        case .quiet(let quiet):
            return led(quiet.text, first: quietLead)
        case .marker(let marker):
            return [quietLead + marker.words]
        }
    }

    // MARK: The words both transcripts write (plan 050 R31)

    /// A prompt's first line's lead.
    public static let promptLead = "\u{203A} "
    /// A note's first line's lead.
    public static let noteLead = "! "
    /// A quiet row's and a marker's first line's lead.
    public static let quietLead = "\u{00B7} "
    /// The lead of a prompt's, note's or quiet row's later lines, and of a thought's text.
    public static let restLead = "  "
    /// The lead of a tool's output lines and its change rows.
    public static let detailLead = "    "

    /// `text`'s lines, the first after `first`, the rest after `restLead`.
    static func led(_ text: String, first: String) -> [String] {
        text.components(separatedBy: "\n").enumerated().map { ($0.offset == 0 ? first : restLead) + $0.element }
    }

    /// A thought's words whatever its fold: "Thinking…" while it streams, "Thought for 12 s" with a time, else "Thought".
    static func thoughtTitle(thinking: Bool, seconds: Int?) -> String {
        if thinking { return "Thinking\u{2026}" }
        return seconds.map { "Thought for \($0)\(ChatUsageLine.unitSpace)s" } ?? "Thought"
    }

    /// A thought's head line, then its text set in.
    static func thoughtLines(title: String, text: String) -> [String] {
        let head = "\u{2234} " + title
        guard !text.isEmpty else { return [head] }
        return [head] + text.components(separatedBy: "\n").map { restLead + $0 }
    }

    /// A tool's row: "✓ Bash(ls) · done".
    static func toolLine(_ status: ACPSession.ToolCall.Status, title: String) -> String {
        ChatTool.glyph(status) + " " + title + " \u{00B7} " + ChatTool.statusWord(status)
    }

    /// A tool's output as a terminal leaves it on screen, set in, without trailing empty lines.
    static func outputLines(_ output: String) -> [String] {
        guard !output.isEmpty else { return [] }
        var lines = ChatTool.cleaned(output).components(separatedBy: "\n")
        while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        if lines == [""] { return [] }
        return lines.map { detailLead + $0 }
    }

    /// A file change's row: "    Edited Sources/A.swift (+3 −1)".
    static func changeLine(created: Bool, path: String, added: Int, removed: Int) -> String {
        detailLead + (created ? "Created" : "Edited") + " " + path + " (+\(added) \u{2212}\(removed))"
    }

    /// A plan step's row: "  ☑ Run the tests".
    static func planLine(_ entry: ACPSession.PlanEntry) -> String {
        let mark: String
        switch entry.status {
        case .pending: mark = "\u{2610}"
        case .inProgress: mark = "\u{25D0}"
        case .completed: mark = "\u{2611}"
        }
        return restLead + mark + " " + entry.content
    }

    /// An answered request's row: "  ↳ Run `rm -rf build`: Reject".
    static func answeredLine(action: String, answer: String) -> String {
        restLead + "\u{21B3} " + action + ": " + answer
    }

    /// A turn's closing line: "Done · 12k tokens".
    static func turnLine(words: String, usage: String?) -> String {
        words + (usage.map { " \u{00B7} " + $0 } ?? "")
    }
}

/// A picture on a chat row (plan 050 U26, KTD18): what the agent was sent or saw, as a file Quick Look can open. Bytes
/// the agent's file held are written once to a 0600 file in Next Term's temporary folder (`ChatPictureStore`) and not
/// kept in memory; a file the agent named is shown where it is.
public struct ChatPicture: Equatable, Hashable, Sendable {
    /// The thumbnail cache's key: the bytes' hash, or the file's path.
    public let key: String
    /// The file it is.
    public let path: String

    public init(key: String, path: String) {
        self.key = key
        self.path = path
    }

    /// The picture of `image`, or nil when there is none to show: a web address, base64 that is not, bytes that are not
    /// a picture, a file that is not there.
    public static func of(_ image: AgentRecord.Image, store: ChatPictureStore = .shared) -> ChatPicture? {
        switch image.source {
        case .bytes(let data)?: return store.picture(data)
        case .file(let path)?:
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
            return ChatPicture(key: "file:" + path, path: path)
        case nil: return nil
        }
    }

    /// The pictures of `images`, and the words standing in for the ones that can't be shown: "[Image]" each, or nil.
    public static func of(_ images: [AgentRecord.Image], store: ChatPictureStore = .shared) -> (pictures: [ChatPicture], missing: String?) {
        let pictures: [ChatPicture] = images.compactMap { of($0, store: store) }
        let missing = images.count - pictures.count
        return (pictures, missing > 0 ? Array(repeating: ACPSession.imageMarker, count: missing).joined(separator: " ") : nil)
    }

    /// `text` with `missing` after it on a line of its own, or `missing` alone.
    public static func words(_ text: String, missing: String?) -> String {
        guard let missing else { return text }
        return text.isEmpty ? missing : text + "\n" + missing
    }
}

/// Where the chat's pictures are written (KTD18): one private folder a run, named `prefix` and more, in the folder pasted
/// images go to, so the same rule removes it after a day (`ImagePaste.removeOld`). Each picture is written once, by the
/// hash of its bytes, 0600, never over a file or through a link at its name. Any thread.
public final class ChatPictureStore: @unchecked Sendable {
    public static let shared = ChatPictureStore(parent: ImagePaste.parent)
    public static let prefix = "chat-image-"

    let parent: URL
    private let lock = NSLock()
    private var folder: PrivateFolder?
    private var written: [String: String] = [:]

    public init(parent: URL) {
        self.parent = parent
    }

    /// The picture `data` is, written to its file when it is not there yet; nil for bytes that are not a picture or a
    /// write that fails.
    public func picture(_ data: Data) -> ChatPicture? {
        guard let fileExtension = Self.fileExtension(data) else { return nil }
        let key = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        lock.lock()
        defer { lock.unlock() }
        if let path = written[key], PrivateFolder.isOwnFile(path) { return ChatPicture(key: key, path: path) }
        // Twice: the folder may have gone (a day old, removed under a long run).
        for _ in 0..<2 {
            if folder == nil || !PrivateFolder.isPrivate(folder?.url.path ?? "") {
                folder = try? PrivateFolder.make(in: parent, prefix: Self.prefix)
            }
            guard let folder else { return nil }
            let path = folder.url.appendingPathComponent(key + "." + fileExtension).path
            if Self.write(data, to: path) || PrivateFolder.isOwnFile(path) {
                written[key] = path
                return ChatPicture(key: key, path: path)
            }
            self.folder = nil
        }
        return nil
    }

    /// `data` in a new file at `path`, 0600: false when anything is at the name already or the write fails, and then
    /// nothing is left behind.
    static func write(_ data: Data, to path: String) -> Bool {
        let descriptor: Int32 = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            return true
        } catch {
            unlink(path)
            return false
        }
    }

    /// The file extension of the picture `data` is, by its first bytes: PNG, JPEG, GIF, WebP, TIFF, BMP or HEIC. Nil
    /// for anything else.
    public static func fileExtension(_ data: Data) -> String? {
        let head: [UInt8] = Array(data.prefix(12))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset..<(offset + bytes.count)]) == bytes
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "jpg" }
        if starts([0x47, 0x49, 0x46, 0x38]) { return "gif" }
        if starts([0x52, 0x49, 0x46, 0x46]), starts([0x57, 0x45, 0x42, 0x50], at: 8) { return "webp" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if starts([0x42, 0x4D]) { return "bmp" }
        if starts([0x66, 0x74, 0x79, 0x70], at: 4), starts([0x68, 0x65, 0x69], at: 8) || starts([0x6D, 0x69, 0x66, 0x31], at: 8) {
            return "heic"
        }
        return nil
    }
}
