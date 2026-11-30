import Foundation

extension LiveChat {
    /// The live chat's items as the chat renderer's blocks (plan 041 U3):
    /// - prompts as prompts and the agent's words as Markdown;
    /// - reasoning folded;
    /// - each tool call as a row with its result's output and its status, then one row per file it changed (with the
    ///   counts of the agent's own patch when its answer has one, else of the call's input), then its plan;
    /// - errors as notes; compactions, command outputs, notices, recaps, hook errors and rate limits as quiet rows;
    ///   and a turn's end as a closing line.
    ///
    /// A result is drawn in its call's row, never alone. A call ends as its answer says (failed when it is an error or
    /// its command exited with a code that is not 0), rejected when the user said no (a quiet "Rejected" row follows it,
    /// and it changed nothing), or stopped: by a stop while it ran, or by a new prompt that came before its answer. A
    /// stopped call's late answer updates its output only. A call with no answer is running until a later turn end says
    /// the turn is over. A stopped turn ends in one quiet "Stopped" line, not "Done". Records the chat can't place are
    /// one "N items not shown" marker per turn, where the turn's first was (plan 050 R11). `expanded`: the ids of the
    /// rows and reasoning the user opened. `earlier`: the chat starts after the file's beginning, and the first block
    /// says so (R10).
    ///
    /// A subagent's items are its Task row's children (R13), not the conversation's: they show when the row unfolds.
    /// A call left running in the background runs until its task-notification says it ended; while any does, the last
    /// turn's line says how many ("Done · 2 background tasks running", KD2), and the notices of the tasks that ended
    /// are one summary row each turn. `exited`: the agent is gone, and what was still running was stopped.
    ///
    /// Every call builds everything; a chat that updates as the agent writes keeps a `BlockBuilder`, which gives the
    /// same blocks building only the items whose blocks changed.
    public static func blocks(_ items: [Item], expanded: Set<String> = [], earlier: ChatMarker? = nil, exited: Bool = false) -> [ChatBlock] {
        BlockBuilder().blocks(items, expanded: expanded, earlier: earlier, exited: exited)
    }

    /// The live chat's blocks built again as items come in (plan 050 KTD8): each item's blocks are kept with what they
    /// were built from (the item, and what the rest of the chat says about it: its call's answer and status, its
    /// subagent's rows, whether it is unfolded), and built again only when that changed. An item appended at the end
    /// builds its own blocks and those of the items it changes (its call's row, the turn's closing line); the rest are
    /// the blocks of the build before. Reading what the chat says about each item is one light pass over the items.
    public final class BlockBuilder {
        /// How many items' blocks were built, from the first build on: what the tests count.
        public private(set) var builds = 0
        private var cache: [String: (inputs: Inputs, blocks: [ChatBlock])] = [:]
        /// The item ids the last build used: an item no longer in the chat is let go.
        private var used = 0
        /// The last build: what it was built from and what it gave, for the next to start from when it only adds to it.
        private var last: (items: [Item], expanded: Set<String>, earlier: ChatMarker?, exited: Bool, blocks: [ChatBlock])?
        /// How many builds took the short way: the items before were the last build's, and those after changed nothing
        /// of theirs (what the tests count).
        public private(set) var appends = 0

        public init() {}

        public func blocks(_ items: [Item], expanded: Set<String> = [], earlier: ChatMarker? = nil, exited: Bool = false) -> [ChatBlock] {
            if let blocks = appended(items, expanded: expanded, earlier: earlier, exited: exited) {
                appends += 1
                last = (items, expanded, earlier, exited, blocks)
                used = items.count
                return blocks
            }
            let tree = Tree(items)
            var blocks: [ChatBlock] = []
            if let earlier { blocks.append(ChatBlock(id: LiveChat.earlierID, content: .marker(earlier))) }
            var building = Building(tree: tree, expanded: expanded, exited: exited, builder: self)
            blocks += building.blocks(tree.main, top: true, closing: nil)
            // Items that went (the file started again, a subagent's file was read again) are let go now and then.
            if cache.count > 2 * max(used, 64) {
                let ids = Set(items.map(\.id))
                cache = cache.filter { ids.contains($0.key) }
            }
            used = items.count
            last = (items, expanded, earlier, exited, blocks)
            return blocks
        }

        /// The blocks without reading the whole chat again (plan 050 R27), when the items are the last build's (from the
        /// same unfolded rows, marker and agent) with only items after them that stand alone: the conversation's own
        /// words, thoughts, notes and quiet rows, which change no block before them and take nothing from the rest. Those
        /// add their blocks after the last build's. Nil for anything else (a call, an answer, a prompt, a turn's end, a
        /// subagent's item, the queue at the foot), which reads the whole chat again.
        private func appended(_ items: [Item], expanded: Set<String>, earlier: ChatMarker?, exited: Bool) -> [ChatBlock]? {
            guard let last, items.count >= last.items.count, expanded == last.expanded, earlier == last.earlier,
                  exited == last.exited else { return nil }
            // The queue's prompts and note stay at the foot: blocks after them would go above them.
            if let tail = last.blocks.last, tail.id.hasPrefix("queued:") { return nil }
            let old = last.items
            for index in old.indices where old[index] != items[index] { return nil }
            var blocks = last.blocks
            for item in items[old.count...] {
                guard item.isMain, let made = standalone(item, expanded: expanded) else { return nil }
                blocks += made
            }
            return blocks
        }

        /// The blocks of an item that stands alone (see `appended`): built here, by both ways, so they are the same. Nil
        /// for any other kind.
        func standalone(_ item: Item, expanded: Set<String>) -> [ChatBlock]? {
            var inputs = Inputs(item)
            switch item.kind {
            case .text(let text):
                return cached(inputs) { [ChatBlock(id: item.id, content: .message(markdown: text, streaming: false))] }
            case .thinking(let text, let seconds):
                inputs.expanded = expanded.contains(item.id)
                return cached(inputs) {
                    [ChatBlock(id: item.id, content: .thought(ChatThought(text: text, folded: !inputs.expanded, seconds: seconds,
                                                                         thinking: false)))]
                }
            case .compacted:
                return cached(inputs) { [ChatBlock(id: item.id, content: .quiet(ChatQuiet.compacted))] }
            case .quiet(let quiet):
                inputs.expanded = expanded.contains(item.id)
                return cached(inputs) { [ChatBlock(id: item.id, content: .quiet(quiet.expanded(inputs.expanded)))] }
            case .error(let text):
                return cached(inputs) { [ChatBlock(id: item.id, content: .note(text: text, tone: .error))] }
            default:
                return nil
            }
        }

        /// The blocks of `item` built from `inputs`: the ones kept when they were built from the same, else `make`'s.
        func cached(_ inputs: Inputs, _ make: () -> [ChatBlock]) -> [ChatBlock] {
            if let kept = cache[inputs.item.id], kept.inputs == inputs { return kept.blocks }
            builds += 1
            let made = make()
            cache[inputs.item.id] = (inputs, made)
            return made
        }
    }

    /// Everything an item's blocks are built from: the item, and what the rest of the chat says about it.
    struct Inputs: Equatable {
        var item: Item
        var expanded = false
        /// A Stopped line goes with it (a prompt or an interrupt), or it draws nothing (a stopped turn's end).
        var mark = false
        var status: ACPSession.ToolCall.Status?
        var output: String?
        var answered: Diff?
        var children: [ChatBlock] = []
        /// The pictures its call's answers hold.
        var images: [ChatPicture] = []
        /// A tool call left running in the background (Background.calls).
        var background = false
        /// A summary row's or a closing line's words.
        var text: String?
        var count: Int?

        init(_ item: Item) { self.item = item }
    }

    /// The items split into the conversation's and each subagent's, by the call that started it: a subagent named by
    /// its agent's id belongs to the call whose answer launched that agent. One that can't be placed is not shown.
    struct Tree {
        var main: [Item] = []
        var children: [String: [Item]] = [:]

        init(_ items: [Item]) {
            var calls: [String: String] = [:]
            for item in items {
                if case .launched(let call?, let task?, _) = item.kind { calls[task] = call }
            }
            for item in items {
                if item.isMain {
                    main.append(item)
                } else if let owner = item.ownerCall ?? item.ownerAgent.flatMap({ calls[$0] }) {
                    children[owner, default: []].append(item)
                }
            }
        }
    }

    /// What a list of items builds, its children's lists among them, each once.
    struct Building {
        let tree: Tree
        let expanded: Set<String>
        let exited: Bool
        let builder: BlockBuilder
        /// The calls whose children were built: a subagent never holds its own Task.
        var built: Set<String> = []

        init(tree: Tree, expanded: Set<String>, exited: Bool, builder: BlockBuilder) {
            self.tree = tree
            self.expanded = expanded
            self.exited = exited
            self.builder = builder
        }

        /// The blocks of `items`: the conversation's (`top`), or a subagent's, which shows no prompts, turn lines or
        /// queue. `closing`: how a subagent's calls left without an answer ended, once its Task is over.
        mutating func blocks(_ list: [Item], top: Bool, closing: ACPSession.ToolCall.Status?) -> [ChatBlock] {
            let items: [Item] = top ? list : list.filter { (item: Item) -> Bool in
                switch item.kind {
                case .user, .turnEnd, .queued, .unqueued, .unqueuedAll: return false
                default: return true
                }
            }
            let outcome = Outcomes(items)
            let background = Background(items)
            let hidden = hiddenCounts(items)
            var results: [String: (output: String, isError: Bool)] = [:]
            var answered: [String: Diff] = [:]
            var pictures: [String: [ChatPicture]] = [:]
            var calls: [String: (call: ToolCall, index: Int)] = [:]
            var lastTurnEnd = -1
            for (index, item) in items.enumerated() {
                switch item.kind {
                case .result(let id?, let output, let isError): results[id] = (output, isError)
                case .change(let id?, let diff): answered[id] = diff
                case .images(let id?, let images): pictures[id, default: []] += images
                case .tool(let call): if let id = call.id { calls[id] = (call, index) }
                case .turnEnd: lastTurnEnd = index
                default: break
                }
            }
            // The background tasks still running at the last turn's end, and the summary rows of those that ended.
            let running = top && !exited ? background.calls.filter { (id: String) -> Bool in
                background.ends[id] == nil && (calls[id]?.index ?? Int.max) < lastTurnEnd
            }.count : 0
            let summaries = background.summaries(items)
            let builder = self.builder
            var blocks: [ChatBlock] = []
            var waiting: [(id: String, text: String, shown: Bool)] = []
            for (index, item) in items.enumerated() {
                var inputs = Inputs(item)
                switch item.kind {
                case .user(let text, let images):
                    inputs.mark = outcome.stopLines.contains(index)
                    blocks += builder.cached(inputs) {
                        (inputs.mark ? [ChatBlock(id: "stopped:" + item.id, content: .quiet(.stopped))] : [])
                            + [ChatBlock(id: item.id, content: .prompt(text: text), images: images)]
                    }
                case .text, .thinking, .compacted, .quiet, .error:
                    blocks += builder.standalone(item, expanded: expanded) ?? []
                case .tool(let call):
                    let result = call.id.flatMap { results[$0] }
                    let exit = call.id.flatMap { outcome.exits[$0] }
                    let status: ACPSession.ToolCall.Status
                    if let id = call.id, outcome.rejected.contains(id) {
                        status = .rejected
                    } else if outcome.stopped.contains(item.id) || call.id.map(outcome.stoppedCalls.contains) == true {
                        status = .stopped
                    } else if let id = call.id, background.calls.contains(id) {
                        // Its answer only says it started: it runs until its notice says it ended.
                        status = background.ends[id].map(Background.status) ?? (exited ? .stopped : .inProgress)
                    } else if result != nil || exit != nil {
                        status = result?.isError == true || (exit.map { $0 != 0 } ?? false) ? .failed : .completed
                    } else if exited {
                        status = .stopped
                    } else if let closing {
                        status = closing
                    } else {
                        status = top && index < lastTurnEnd ? .completed : .inProgress
                    }
                    var children: [ChatBlock] = []
                    if let id = call.id, let kids = tree.children[id], !built.contains(id) {
                        built.insert(id)
                        let ended: ACPSession.ToolCall.Status? = status.isOpen ? nil : (status == .completed ? .completed : .stopped)
                        children = self.blocks(kids, top: false, closing: ended)
                    }
                    inputs.expanded = expanded.contains(item.id)
                    inputs.status = status
                    inputs.output = result?.output
                    inputs.answered = call.id.flatMap { answered[$0] }
                    inputs.children = children
                    inputs.images = call.id.flatMap { pictures[$0] } ?? []
                    inputs.background = call.background || call.id.map(background.calls.contains) == true
                    blocks += builder.cached(inputs) { LiveChat.toolBlocks(item, call, inputs) }
                case .result, .change, .ended, .launched, .images:
                    break
                case .taskEnded(let end):
                    if let ended = summaries[index] {
                        let id = "background:" + item.id
                        inputs.text = Background.summary(ended, ends: background.ends, calls: calls, children: tree.children)
                        inputs.expanded = expanded.contains(id)
                        blocks += builder.cached(inputs) {
                            [ChatBlock(id: id, content: .quiet(ChatQuiet(.backgroundSummary, inputs.text ?? "", expanded: inputs.expanded)))]
                        }
                    } else if background.consumed[index] == nil, !end.summary.isEmpty {
                        // A notice of a task this chat did not see start: as the terminal shows it.
                        inputs.expanded = expanded.contains(item.id)
                        blocks += builder.cached(inputs) {
                            [ChatBlock(id: item.id, content: .quiet(ChatQuiet(.notification, end.summary, expanded: inputs.expanded)))]
                        }
                    }
                case .interrupted:
                    if outcome.stopLines.contains(index) {
                        blocks += builder.cached(inputs) { [ChatBlock(id: item.id, content: .quiet(.stopped))] }
                    }
                case .turnEnd(let durationMs):
                    // A stopped turn already ended in its Stopped line.
                    guard !outcome.quietEnds.contains(index) else { break }
                    var words = turnWords(durationMs)
                    if index == lastTurnEnd, running > 0 {
                        words += " \u{00B7} \(running) background " + (running == 1 ? "task" : "tasks") + " running"
                    }
                    inputs.text = words
                    blocks += builder.cached(inputs) { [ChatBlock(id: item.id, content: .turnEnded(words: words, usage: nil, reason: .endTurn))] }
                case .queued(let text, let shown):
                    waiting.append((item.id, text, shown))
                case .unqueued(let text):
                    // By its text when given, else the oldest: the queue goes first in, first out.
                    if let at = text.map({ text in waiting.firstIndex { $0.text == text } }) ?? (waiting.isEmpty ? nil : 0) {
                        waiting.remove(at: at)
                    }
                case .unqueuedAll:
                    waiting.removeAll()
                case .hidden:
                    if let count = hidden[index] {
                        inputs.count = count
                        blocks += builder.cached(inputs) { [ChatBlock(id: "hidden:" + item.id, content: .marker(ChatMarker(.hidden(count))))] }
                    }
                }
            }
            // Messages still waiting in the agent's queue, at the foot: the user's words, then one line saying they wait.
            waiting.removeAll { !$0.shown }
            for (id, text, _) in waiting { blocks.append(ChatBlock(id: "queued:" + id, content: .prompt(text: text))) }
            if !waiting.isEmpty {
                let words = waiting.count == 1 ? "Queued: the agent reads it when it finishes this step."
                    : "\(waiting.count) queued: the agent reads them when it finishes this step."
                blocks.append(ChatBlock(id: "queued:note:" + (waiting.last?.id ?? ""), content: .note(text: words, tone: .info)))
            }
            return blocks
        }
    }

    /// A tool call's row, then its rejected row, or its change rows and its plan.
    static func toolBlocks(_ item: Item, _ call: ToolCall, _ inputs: Inputs) -> [ChatBlock] {
        let callID = call.id ?? item.id
        let status = inputs.status ?? .inProgress
        var tool = ChatTool(callID: callID, title: title(call), kind: toolKind(call.name), status: status,
                            output: inputs.output ?? "", expanded: inputs.expanded, children: inputs.children)
        tool.started = call.started
        tool.background = inputs.background
        var blocks: [ChatBlock] = [ChatBlock(id: item.id, content: .tool(tool), images: inputs.images)]
        if status == .rejected {
            blocks.append(ChatBlock(id: item.id + "#rejected", content: .quiet(.rejected)))
            return blocks
        }
        for (number, diff) in changes(call, answered: inputs.answered).enumerated() {
            let change = ChatChange(toolID: callID, path: diff.path, added: diff.added, removed: diff.removed,
                                    created: created(diff, tool: call.name))
            blocks.append(ChatBlock(id: item.id + "#change#\(number)", content: .change(change)))
        }
        if let plan = call.plan, !plan.isEmpty {
            let entries: [ACPSession.PlanEntry] = plan.map { step in
                let status: ACPSession.PlanEntry.Status
                switch step.status {
                case .pending: status = .pending
                case .active: status = .inProgress
                case .done: status = .completed
                }
                return ACPSession.PlanEntry(content: step.text, status: status)
            }
            blocks.append(ChatBlock(id: item.id + "#plan", content: .plan(entries)))
        }
        return blocks
    }

    /// The calls left running in the background, and how their notices ended them (plan 050 R13).
    struct Background {
        /// The background calls, by call id: asked to run in the background, or answered that they went on there.
        var calls: Set<String> = []
        /// Each call's task id (its agent's, or its command's).
        var tasks: [String: String] = [:]
        /// How each ended, by call id.
        var ends: [String: TaskEnd] = [:]
        /// The notices that ended a background call, by item index: they are its summary's, not rows of their own.
        var consumed: [Int: String] = [:]

        init(_ items: [Item]) {
            for item in items {
                switch item.kind {
                case .tool(let call) where call.background:
                    if let id = call.id { calls.insert(id) }
                case .launched(let call?, let task, true):
                    calls.insert(call)
                    if let task { tasks[call] = task }
                default: break
                }
            }
            for (index, item) in items.enumerated() {
                guard case .taskEnded(let end) = item.kind else { continue }
                var call: String?
                if let use = end.toolUseID, calls.contains(use) { call = use }
                if call == nil, let task = end.taskID { call = tasks.first { $0.value == task }?.key }
                guard let call, ends[call] == nil else { continue }
                ends[call] = end
                consumed[index] = call
            }
        }

        /// The summary rows: the notices of one turn (until the next prompt) gather in the first one's row, by its item
        /// index, with the calls they ended in order.
        func summaries(_ items: [Item]) -> [Int: [String]] {
            var rows: [Int: [String]] = [:]
            var current: Int?
            for (index, item) in items.enumerated() {
                if case .user = item.kind { current = nil }
                guard let call = consumed[index] else { continue }
                if let at = current { rows[at, default: []].append(call) } else {
                    current = index
                    rows[index] = [call]
                }
            }
            return rows
        }

        /// How a notice says its task ended.
        static func status(_ end: TaskEnd) -> ACPSession.ToolCall.Status {
            switch end.status?.lowercased() {
            case "failed"?, "error"?: return .failed
            case "killed"?, "stopped"?, "cancelled"?, "canceled"?: return .stopped
            default: return .completed
            }
        }

        /// "2 background tasks ended", then a line each: what it was, how it ended when not done, how long it ran and
        /// how many tools it used, when known.
        static func summary(_ ended: [String], ends: [String: TaskEnd], calls: [String: (call: ToolCall, index: Int)],
                            children: [String: [Item]]) -> String {
            let head = ended.count == 1 ? "1 background task ended" : "\(ended.count) background tasks ended"
            let lines: [String] = ended.map { (id: String) -> String in
                let call = calls[id]?.call
                var parts: [String] = [call.map { $0.summary.isEmpty ? $0.name : $0.summary } ?? "Task"]
                let end = ends[id]
                if let end {
                    switch status(end) {
                    case .failed: parts.append("failed")
                    case .stopped: parts.append("stopped")
                    default: break
                    }
                }
                if let words = LiveChat.durationWords(end?.durationMs) { parts.append(words) }
                let tools = end?.toolUses ?? children[id].map { (kids: [Item]) -> Int in
                    kids.filter { (item: Item) -> Bool in if case .tool = item.kind { return true } else { return false } }.count
                }
                if let tools, tools > 0 { parts.append(tools == 1 ? "1 tool" : "\(tools) tools") }
                return parts.joined(separator: " \u{00B7} ")
            }
            return ([head] + lines).joined(separator: "\n")
        }
    }

    /// The earlier-messages marker's block id.
    public static let earlierID = "marker:earlier"

    /// The marker a chat whose items start at `start` in its file opens with: none from the file's first byte, or
    /// before the first line has ended (nil).
    public static func earlierMarker(start: Int?, loading: Bool = false) -> ChatMarker? {
        guard let start, start > 0 else { return nil }
        return ChatMarker(.earlier(loading: loading))
    }

    /// The records each turn can't place, counted at the index of the turn's first: a prompt or a turn's end starts
    /// the count again.
    static func hiddenCounts(_ items: [Item]) -> [Int: Int] {
        var counts: [Int: Int] = [:]
        var first: Int?
        for (index, item) in items.enumerated() {
            switch item.kind {
            case .hidden:
                if let at = first { counts[at, default: 0] += 1 } else {
                    first = index
                    counts[index] = 1
                }
            case .user, .turnEnd:
                first = nil
            default:
                break
            }
        }
        return counts
    }

    /// How the calls of a chat ended, read in order once: which the user rejected, which a stop or a new prompt ended
    /// while they ran, the exit codes reported apart, and where a stopped turn's one Stopped line goes.
    struct Outcomes {
        /// Calls the user said no to, by call id.
        var rejected: Set<String> = []
        /// Calls an answer says were stopped, by call id.
        var stoppedCalls: Set<String> = []
        /// Calls still open when the turn was stopped, by item id.
        var stopped: Set<String> = []
        var exits: [String: Int] = [:]
        /// The items a Stopped line goes at: an interrupt, or a prompt that came while calls were open (the line goes
        /// before it).
        var stopLines: Set<Int> = []
        /// Turn ends of stopped turns, which draw nothing.
        var quietEnds: Set<Int> = []

        init(_ items: [Item]) {
            var open: [(item: String, call: String?)] = []
            var turnStopped = false
            for (index, item) in items.enumerated() {
                switch item.kind {
                case .tool(let call):
                    open.append((item.id, call.id))
                case .result(let id?, _, _):
                    open.removeAll { $0.call == id }
                case .ended(let id?, let end):
                    switch end {
                    case .rejected: rejected.insert(id)
                    case .stopped: stoppedCalls.insert(id)
                    case .exit(let code): exits[id] = code
                    }
                    open.removeAll { $0.call == id }
                case .interrupted:
                    stopped.formUnion(open.map(\.item))
                    open = []
                    if !turnStopped { stopLines.insert(index) }
                    turnStopped = true
                case .user:
                    if !open.isEmpty, !turnStopped {
                        stopped.formUnion(open.map(\.item))
                        stopLines.insert(index)
                    }
                    open = []
                    turnStopped = false
                case .turnEnd:
                    if turnStopped { quietEnds.insert(index) }
                    open = []
                default:
                    break
                }
            }
        }
    }

    /// The files a call changed, one each: the call's own, with its answer's change standing in for a lone file's (the
    /// agent's patch and whether it created or updated the file). A file with no lines is left out.
    static func changes(_ call: ToolCall, answered: Diff?) -> [Diff] {
        var diffs = call.diffs
        if let answered {
            if diffs.count <= 1 {
                var diff = diffs.first ?? Diff(path: answered.path, lines: [])
                if !answered.path.isEmpty { diff.path = answered.path }
                if !answered.lines.isEmpty { diff.lines = answered.lines }
                if let action = answered.action { diff.action = action }
                diffs = [diff]
            }
        }
        return diffs.filter { !$0.lines.isEmpty }
    }

    /// The file a change row's block id names ("<item>#change#<n>"), as the agent wrote its path: Open Diff's target.
    public static func changePath(_ blockID: String, in items: [Item]) -> String? {
        guard let mark = blockID.range(of: "#change#", options: .backwards), let number = Int(blockID[mark.upperBound...]),
              number >= 0 else { return nil }
        let itemID = String(blockID[..<mark.lowerBound])
        guard let item = items.first(where: { $0.id == itemID }), case .tool(let call) = item.kind else { return nil }
        var answered: Diff?
        if let callID = call.id {
            for later in items.reversed() {
                if case .change(let id, let diff) = later.kind, id == callID { answered = diff; break }
            }
        }
        let diffs = changes(call, answered: answered)
        return number < diffs.count ? diffs[number].path : nil
    }

    /// The change the call with `callID` (a tool row's id) asks to make, as its input says: what the approval card
    /// previews before the call runs (plan 050 R16).
    public static func proposedDiffs(of callID: String, in items: [Item]) -> [Diff] {
        for item in items.reversed() {
            guard case .tool(let call) = item.kind, (call.id ?? item.id) == callID else { continue }
            return call.diffs
        }
        return []
    }

    /// Whether a change created its file: the agent says so, or (when it does not) a write tool added every line.
    static func created(_ diff: Diff, tool: String) -> Bool {
        if let action = diff.action { return action == .add }
        return diff.removed == 0 && ["write", "write_file", "create_file"].contains(tool.lowercased())
    }

    /// A tool row's title as the agents' own screens write it: `Bash(npm test)`, or the name alone.
    static func title(_ call: ToolCall) -> String {
        call.summary.isEmpty ? call.name : call.name + "(" + call.summary + ")"
    }

    /// ACP's tool kind for a tool's name, which picks the row's look.
    static func toolKind(_ name: String) -> String {
        switch name.lowercased() {
        case "bash", "shell", "exec", "exec_command", "local_shell", "run_command", "bashoutput": return "execute"
        case "edit", "multiedit", "write", "notebookedit", "apply_patch", "edit_file", "write_file", "create_file", "str_replace": return "edit"
        case "read", "read_file", "view", "notebookread": return "read"
        case "grep", "glob", "search", "find", "ls", "list_directory", "grep_search", "file_search": return "search"
        case "webfetch", "websearch", "web_fetch", "web_search", "fetch": return "fetch"
        case "todowrite", "update_plan", "think": return "think"
        default: return "other"
        }
    }

    /// The closing line of a turn: "Done in 4 s", or "Done".
    static func turnWords(_ durationMs: Int?) -> String {
        durationWords(durationMs).map { "Done in " + $0 } ?? "Done"
    }

    /// A length of time as the chat says it: "4 s", "2 min 5 s", each unit held to its number; nil for none.
    static func durationWords(_ durationMs: Int?) -> String? {
        guard let durationMs, durationMs > 0 else { return nil }
        let seconds = Int((Double(durationMs) / 1000).rounded())
        let unit = ChatUsageLine.unitSpace
        if seconds < 60 { return "\(max(seconds, 1))\(unit)s" }
        return "\(seconds / 60)\(unit)min \(seconds % 60)\(unit)s"
    }
}
