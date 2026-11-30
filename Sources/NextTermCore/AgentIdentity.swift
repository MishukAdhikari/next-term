import Foundation

/// Which coding agent a chat, a row of Go to Agent or a notification belongs to (plan 050 U31): its name, its mark's
/// place in the palette's agent marks (`ThemePalette.agentMarks`, in `UIToken.agentOrder`) and a symbol whose shape
/// tells the agents apart without their colour. The name is always shown with the mark, so the colour is never the only
/// sign. An agent Next Term does not know (an ACP agent of the user's own) keeps the name it advertises and a mark picked
/// from its id, the same one every time.
public struct AgentIdentity: Equatable, Hashable, Sendable {
    /// The catalog id (`AgentCLIs.Agent.id`, `ACPAgent.id`): "claude", "commandcode", "gemini".
    public let id: String
    /// As the chat says it: "Claude Code", "Codex", "OpenCode".
    public let name: String
    /// Its mark's place among the palette's agent marks; taken modulo their count.
    public let markIndex: Int
    /// An SF Symbol's name, drawn in the mark's colour.
    public let symbol: String

    public init(id: String, name: String, markIndex: Int, symbol: String) {
        self.id = id
        self.name = name
        self.markIndex = markIndex
        self.symbol = symbol
    }

    /// One of the agents Next Term knows.
    public init(kind: AgentKind) {
        self.init(id: Self.catalogID(kind), name: kind.name, markIndex: Self.markIndex(kind), symbol: Self.symbol(kind))
    }

    /// Every agent Next Term knows, in the marks' order.
    public static var known: [AgentIdentity] { AgentKind.allCases.map(AgentIdentity.init(kind:)) }

    /// The agent with catalog id `id`; `advertised` is the name the agent gave itself (an ACP session's), used for one
    /// Next Term does not know and before the catalog's.
    public static func of(id: String, advertised: String? = nil) -> AgentIdentity {
        let name = advertised.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        if let kind = kind(id: id) {
            let known = AgentIdentity(kind: kind)
            return name.map { AgentIdentity(id: known.id, name: $0, markIndex: known.markIndex, symbol: known.symbol) } ?? known
        }
        let key = id.isEmpty ? (name ?? "") : id
        return AgentIdentity(id: id, name: name ?? ACPAgent.named(id)?.name ?? (id.isEmpty ? "Agent" : id),
                             markIndex: stableIndex(key.lowercased()), symbol: "circle.fill")
    }

    /// The agent a tab runs, from its program's name (`CommandClassifier.programName`); nil for a program that is no
    /// agent Next Term knows.
    public static func of(program: String) -> AgentIdentity? {
        AgentKind(program: program).map(AgentIdentity.init(kind:))
    }

    /// The agent named `name` as Next Term or the catalog names it ("Claude Code", "Codex"), or by its program
    /// ("claude"); nil when it is none of them (a herdr agent the user renamed).
    public static func of(name: String) -> AgentIdentity? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        if let kind = AgentKind.allCases.first(where: { $0.name.lowercased() == wanted || $0.rawValue.lowercased() == wanted }) {
            return AgentIdentity(kind: kind)
        }
        if let kind = AgentKind(program: wanted) { return AgentIdentity(kind: kind) }
        if let agent = ACPAgent.known.first(where: { $0.name.lowercased() == wanted || $0.id == wanted }) {
            return of(id: agent.id, advertised: agent.name)
        }
        return nil
    }

    /// The mark's colour in `palette`, made to stand 3:1 on the chat's paper (`background`), WCAG 1.4.11's least for a
    /// mark, in light and dark alike; its hue kept.
    public func mark(in palette: ThemePalette) -> UInt32 {
        let marks = palette.agentMarks
        guard !marks.isEmpty else { return palette.accent }
        let rgb = marks[((markIndex % marks.count) + marks.count) % marks.count]
        return ThemePalette.readable(rgb, on: palette.background, ratio: Self.markRatio)
    }

    /// The least contrast of a mark with the chat's paper.
    public static let markRatio: Double = 3

    /// What VoiceOver and the plain text say for one of its replies: its name once, then the reply's words.
    public func reply(_ words: String) -> String {
        words.isEmpty ? name : "\(name): \(words)"
    }

    // MARK: The known agents

    static func catalogID(_ kind: AgentKind) -> String {
        kind == .commandCode ? "commandcode" : kind.rawValue
    }

    static func kind(id: String) -> AgentKind? {
        let lowered = id.lowercased()
        return AgentKind.allCases.first { catalogID($0) == lowered || $0.rawValue.lowercased() == lowered }
    }

    static func markIndex(_ kind: AgentKind) -> Int {
        UIToken.agentOrder.firstIndex(of: kind.rawValue) ?? stableIndex(kind.rawValue)
    }

    /// A shape for each, so two agents whose colours a user can't tell apart still differ.
    static func symbol(_ kind: AgentKind) -> String {
        switch kind {
        case .claude: return "sparkle"
        case .codex: return "hexagon.fill"
        case .commandCode: return "command"
        case .gemini: return "diamond.fill"
        case .qwen: return "triangle.fill"
        case .opencode: return "square.fill"
        case .cursor: return "cursorarrow"
        case .copilot: return "airplane"
        }
    }

    /// A place among the marks from `key` alone (FNV-1a, never Swift's seeded hash), so it is the same in every launch.
    static func stableIndex(_ key: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in Array(key.utf8) as [UInt8] {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % 8)
    }
}
