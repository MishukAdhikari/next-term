import Foundation

/// Finished look-ups in a row, shown as one row (plan 048 R2): "Read 5 files · A.swift, B.swift, +3". A click unfolds
/// it into its own rows, each still unfolding on its own.
public struct ChatToolGroup: Equatable, Sendable {
    /// The members, in order, with their own block ids.
    public let members: [ChatBlock]
    public let expanded: Bool

    public var tools: [ChatTool] {
        members.compactMap { if case .tool(let tool) = $0.content { return tool } else { return nil } }
    }

    /// The row's words: what was read and searched, then the files read by name, three at most.
    public var title: String {
        let tools = self.tools
        let reads = tools.filter { $0.kind == "read" }
        let searches = tools.count - reads.count
        var parts: [String] = []
        if !reads.isEmpty { parts.append("Read \(reads.count) file" + (reads.count == 1 ? "" : "s")) }
        if searches > 0 {
            let times = searches == 1 ? "once" : searches == 2 ? "twice" : "\(searches) times"
            parts.append((parts.isEmpty ? "Searched " : "searched ") + times)
        }
        var names: [String] = []
        for tool in reads {
            let name = ChatPresentation.fileName(of: tool.shownTitle)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        var line = parts.joined(separator: ", ")
        if !names.isEmpty {
            let shown = names.prefix(3).joined(separator: ", ")
            line += " \u{00B7} " + shown + (names.count > 3 ? ", +\(names.count - 3)" : "")
        }
        return line
    }
}

/// What the chat view shows of a transcript's blocks (plan 048 KD5): one pure pass over the blocks either builder made
/// (`LiveChat.blocks` for a live tab, `ChatTranscript.blocks` for an agent session), so both chats follow one rule.
/// MCP's plain text is built from the builders' blocks, never from this pass: agents read every call whole.
///
/// - R1: a file tool's path is shown relative to the tab's folder (or the home folder as ~).
/// - R2: two or more finished reads and searches in a row are one group row.
/// - R3: a turn's closing line adds the files that turn changed.
public enum ChatPresentation {
    /// The kinds a group gathers.
    static let lookUps: Set<String> = ["read", "search"]

    /// The blocks as the view shows them. `folder`: the tab's folder; `home`: the user's home folder; `expanded`: the
    /// ids the user unfolded (a group's id is `group:` and its first member's id).
    public static func shown(_ blocks: [ChatBlock], folder: String?, home: String?, expanded: Set<String>) -> [ChatBlock] {
        Pass().shown(blocks, folder: folder, home: home, expanded: expanded)
    }

    /// The same pass kept between updates (plan 050 KTD8): it runs again only from the turn the first changed block is
    /// in. A prompt starts a turn afresh (no look-ups gathering, no changes counted), so everything before the last
    /// unchanged prompt is the pass before's. Another folder, home or set of unfolded ids runs it all again.
    public final class Pass {
        private var input: [ChatBlock] = []
        private var output: [ChatBlock] = []
        /// Each prompt's place in `input`, and how many blocks `output` had once it was shown.
        private var turns: [(input: Int, output: Int)] = []
        private var context: (folder: String?, home: String?, expanded: Set<String>)?
        /// The blocks of the last pass the pass before had already: its first block that may differ.
        public private(set) var kept = 0
        /// How many blocks the last pass was given that the pass before was given too, the same, from the same folder
        /// and unfolded rows: what reads them again after it (ChatChanges.Tally) starts from.
        public private(set) var unchanged = 0

        public init() {}

        public func shown(_ blocks: [ChatBlock], folder: String?, home: String?, expanded: Set<String>) -> [ChatBlock] {
            var resume: (input: Int, output: Int)?
            if let context, context.folder == folder, context.home == home, context.expanded == expanded {
                var same = 0
                let shorter = min(input.count, blocks.count)
                while same < shorter, input[same] == blocks[same] { same += 1 }
                turns.removeAll { $0.input >= same }
                resume = turns.last
                unchanged = same
            } else {
                turns = []
                unchanged = 0
            }
            var out: [ChatBlock] = Array(output.prefix(resume?.output ?? 0))
            kept = out.count
            ChatPresentation.run(blocks, from: resume.map { $0.input + 1 } ?? 0, into: &out, turns: &turns,
                                 folder: folder, home: home, expanded: expanded)
            input = blocks
            output = out
            context = (folder, home, expanded)
            return out
        }
    }

    /// The pass over `blocks` from `start`, a turn's first block after its prompt (or 0), onto `out`; each prompt's
    /// place is noted in `turns`.
    static func run(_ blocks: [ChatBlock], from start: Int, into out: inout [ChatBlock], turns: inout [(input: Int, output: Int)],
                    folder: String?, home: String?, expanded: Set<String>) {
        out.reserveCapacity(blocks.count)
        var run: [ChatBlock] = []
        var turnChanges: [ChatChange] = []

        func flush() {
            if run.count >= 2 {
                let id = "group:" + run[0].id
                out.append(ChatBlock(id: id, content: .group(ChatToolGroup(members: run, expanded: expanded.contains(id)))))
            } else {
                out += run
            }
            run = []
        }

        for index in start..<max(start, blocks.count) {
            let block = blocks[index]
            switch block.content {
            // Only finished look-ups gather: anything else between them, the agent's words above all (plan 048's
            // addendum, plan 050 R15), shows and splits the run.
            case .tool(let tool):
                var shownTool = relative(tool, folder: folder, home: home)
                // A subagent's rows follow the same rules, and the files it changed are its turn's (plan 050 R13).
                if !tool.children.isEmpty {
                    shownTool = shownTool.with(children: shown(tool.children, folder: folder, home: home, expanded: expanded))
                    turnChanges += changes(in: shownTool.children)
                }
                let shownBlock = block.with(content: .tool(shownTool))
                // A row with pictures shows them: it never folds into a group.
                if lookUps.contains(tool.kind), tool.status == .completed, tool.children.isEmpty, block.images.isEmpty {
                    run.append(shownBlock)
                } else {
                    flush()
                    out.append(shownBlock)
                }
            case .change(let change):
                flush()
                turnChanges.append(change)
                out.append(block.with(content: .change(relative(change, folder: folder, home: home))))
            case .prompt:
                flush()
                turnChanges = []
                out.append(block)
                turns.append((index, out.count))
            case .turnEnded(let words, let usage, let reason):
                flush()
                let summary = changesLine(turnChanges)
                turnChanges = []
                out.append(block.with(content: .turnEnded(words: words + (summary.map { " \u{00B7} " + $0 } ?? ""),
                                                                       usage: usage, reason: reason)))
            default:
                flush()
                out.append(block)
            }
        }
        flush()
    }

    /// The change rows in `blocks`, a tool's children's among them.
    static func changes(in blocks: [ChatBlock]) -> [ChatChange] {
        blocks.flatMap { (block: ChatBlock) -> [ChatChange] in
            switch block.content {
            case .change(let change): return [change]
            case .tool(let tool): return changes(in: tool.children)
            default: return []
            }
        }
    }

    /// "3 files changed +40 −12", "1 file changed +2 −0", or nil when nothing changed.
    public static func changesLine(_ changes: [ChatChange]) -> String? {
        guard !changes.isEmpty else { return nil }
        let files = Set(changes.map(\.path)).count
        let added = changes.reduce(0) { $0 + $1.added }
        let removed = changes.reduce(0) { $0 + $1.removed }
        return "\(files) file" + (files == 1 ? "" : "s") + " changed +\(added) \u{2212}\(removed)"
    }

    /// The pinned plan row (R4): "Plan · 2 of 7 done · Running the tests", while the latest plan, given after the latest
    /// prompt, has steps left. Nil otherwise.
    public static func planLine(_ blocks: [ChatBlock]) -> String? {
        var entries: [ACPSession.PlanEntry]?
        for block in blocks.reversed() {
            if case .plan(let found) = block.content { entries = found; break }
            if case .prompt = block.content { return nil }
        }
        guard let entries, !entries.isEmpty, entries.contains(where: { $0.status != .completed }) else { return nil }
        let done = entries.filter { $0.status == .completed }.count
        let current = entries.first { $0.status == .inProgress } ?? entries.first { $0.status == .pending }
        let step = current.map { " \u{00B7} " + $0.content.replacingOccurrences(of: "\n", with: " ") } ?? ""
        return "Plan \u{00B7} \(done) of \(entries.count) done" + step
    }

    /// A tool's title with its paths made short: kept whole for commands, where a path is part of what runs.
    static func relative(_ tool: ChatTool, folder: String?, home: String?) -> ChatTool {
        guard tool.kind != "execute" else { return tool }
        let title = shorten(tool.title, folder: folder, home: home)
        guard title != tool.title else { return tool }
        var shown = ChatTool(callID: tool.callID, title: title, kind: tool.kind, status: tool.status, output: tool.output,
                             expanded: tool.expanded, children: tool.children)
        shown.waiting = tool.waiting
        shown.started = tool.started
        shown.background = tool.background
        return shown
    }

    static func relative(_ change: ChatChange, folder: String?, home: String?) -> ChatChange {
        let path = shorten(change.path, folder: folder, home: home)
        guard path != change.path else { return change }
        return ChatChange(toolID: change.toolID, path: path, added: change.added, removed: change.removed, created: change.created)
    }

    /// `text` with the folder's absolute paths made relative to it, and the home folder's written as ~. Only a path
    /// that starts with the folder (plan 050 R32): `/backup/src/a.swift` in a tab at `/src` stays whole.
    static func shorten(_ text: String, folder: String?, home: String?) -> String {
        var out = text
        if let folder, folder.count > 1 {
            out = replacingLeading(folder.hasSuffix("/") ? folder : folder + "/", with: "", in: out)
        }
        if let home, home.count > 1 {
            out = replacingLeading(home.hasSuffix("/") ? home : home + "/", with: "~/", in: out)
        }
        return out
    }

    /// `text` with `prefix` replaced where a path starts with it: at the start, or after a character no path name holds
    /// unquoted (a space, a bracket, a quote, `=`, `,`, `:`, `;`, `|`, `<`, `>`). After a letter, a digit, `/`, `.`, `~` or
    /// any other name character, it is the inside of another path and stays.
    static func replacingLeading(_ prefix: String, with replacement: String, in text: String) -> String {
        guard !prefix.isEmpty, text.contains(prefix) else { return text }
        var out = ""
        var cursor = text.startIndex
        while let found = text.range(of: prefix, range: cursor..<text.endIndex) {
            out += text[cursor..<found.lowerBound]
            let starts = found.lowerBound == text.startIndex || pathStarts(after: text[text.index(before: found.lowerBound)])
            out += starts ? replacement : prefix
            cursor = found.upperBound
        }
        out += text[cursor...]
        return out
    }

    /// The characters a path may start after.
    static func pathStarts(after character: Character) -> Bool {
        character.isWhitespace || "([{<>\"'`=,:;|".contains(character)
    }

    /// The file a look-up row names: the last path part of what is in its parentheses ("Read(Sources/A.swift)" gives
    /// "A.swift"), or of the whole title.
    static func fileName(of title: String) -> String {
        var inner = title
        if let open = title.firstIndex(of: "("), let close = title.lastIndex(of: ")"), open < close {
            inner = String(title[title.index(after: open)..<close])
        }
        // A read may carry a range after the path ("A.swift:10-40", "A.swift, lines 10–40").
        let path = inner.split(separator: ",").first.map(String.init) ?? inner
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.trimmingCharacters(in: .whitespaces)
    }
}
