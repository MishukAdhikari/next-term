import Foundation

/// The chat's VoiceOver rotors (plan 050 R34): which blocks are messages, tool calls, errors and file changes, so a
/// VoiceOver user moves from one to the next of a kind as the mouse user scrolls to it. Built again when the blocks
/// change; a step is a binary search.
public struct ChatSegments: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case messages, tools, errors, changes

        /// The rotor's name, as VoiceOver says it.
        public var title: String {
            switch self {
            case .messages: return "Messages"
            case .tools: return "Tool calls"
            case .errors: return "Errors"
            case .changes: return "Changes"
            }
        }
    }

    /// Each kind's blocks, by their place in the list, in order.
    public private(set) var places: [Kind: [Int]] = [:]

    public init(_ blocks: [ChatBlock] = []) {
        for kind in Kind.allCases { places[kind] = [] }
        for (index, block) in blocks.enumerated() {
            for kind in Self.kinds(of: block) { places[kind, default: []].append(index) }
        }
    }

    /// The kinds a block is found under: a failed call is a tool call and an error.
    public static func kinds(of block: ChatBlock) -> [Kind] {
        switch block.content {
        case .prompt, .message: return [.messages]
        case .tool(let tool): return tool.status == .failed || tool.failedChildren > 0 ? [.tools, .errors] : [.tools]
        case .group(let group): return group.tools.contains { $0.status == .failed } ? [.tools, .errors] : [.tools]
        case .change: return [.changes]
        case .note(_, let tone): return tone == .error ? [.errors] : []
        case .quiet(let quiet): return quiet.kind == .hookError ? [.errors] : []
        case .turnEnded(_, _, let reason): return reason == .refusal ? [.errors] : []
        default: return []
        }
    }

    /// The block of `kind` after (or before) the block at `current`; from nil, the first (or the last). Nil past the end.
    public func step(_ kind: Kind, from current: Int?, forward: Bool) -> Int? {
        let list = places[kind] ?? []
        guard let current else { return forward ? list.first : list.last }
        // The first place past `current`.
        var low = 0, high = list.count
        while low < high {
            let middle = (low + high) / 2
            if list[middle] <= current { low = middle + 1 } else { high = middle }
        }
        if forward { return low < list.count ? list[low] : nil }
        // The last place before `current`.
        var before = low - 1
        if before >= 0, list[before] == current { before -= 1 }
        return before >= 0 ? list[before] : nil
    }

    /// What VoiceOver says for a row: its first line of words, without the marks drawn before them.
    public static func label(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let first = lines.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(Self.marks)) }.first { !$0.isEmpty } ?? ""
        return first
    }

    /// What VoiceOver says for `block`, whose drawn text is `text`: its row's words, and for one of the agent's messages
    /// the agent's name once before them (plan 050 U31), so a rotor through the conversation says who wrote each.
    public static func label(_ text: String, of block: ChatBlock, agent: AgentIdentity?) -> String {
        let words = label(text)
        guard let agent, case .message = block.content else { return words }
        return agent.reply(words)
    }

    /// The attachment character a drawn symbol is, and the object replacement it stands as in plain text.
    private static let marks = CharacterSet(charactersIn: "\u{FFFC}")
}

/// What the chat says to VoiceOver when a turn ends (plan 050 R18): once a turn, at medium priority.
public enum ChatTurnAnnouncement {
    /// The newest closing line among `blocks`, when it is not the one already said (`said`), and the words to say for it.
    /// The chat's first look (`firstLook`) says nothing: a chat opened on a finished turn has nothing new to say, and
    /// its last closing line only becomes the one said.
    public static func next(in blocks: [ChatBlock], said: String?, firstLook: Bool, agent: String) -> (id: String, words: String?)? {
        guard let index = blocks.lastIndex(where: { if case .turnEnded = $0.content { return true } else { return false } }),
              case .turnEnded(let words, _, _) = blocks[index].content else { return nil }
        let id = blocks[index].id
        guard id != said else { return nil }
        return (id, firstLook ? nil : "\(agent): \(words)")
    }
}
