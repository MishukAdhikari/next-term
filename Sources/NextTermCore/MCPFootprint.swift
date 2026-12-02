import Foundation

/// What Next Term's MCP server costs an agent's context, measured from the tools as `tools/list` lists them: each tool
/// serialised as compact JSON (keys sorted), the characters counted. Claude Code loads only the tools marked
/// `anthropic/alwaysLoad` upfront (the rest wait for its tool search); every other agent (Codex, Gemini, OpenCode, Qwen,
/// Cursor) loads them all. The server instructions are always loaded. A unit test reports these numbers and holds them
/// to budgets (MCPFootprintTests), so the footprint can't grow back unnoticed.
public struct MCPFootprint: Sendable, Equatable {
    public enum Caller: String, Sendable { case claude, other }

    public struct Item: Sendable, Equatable {
        public let name: String
        public let chars: Int
    }

    public let caller: Caller
    /// Every tool listed, and those listed loaded (all of them for an agent with no tool search).
    public let tools: Int
    public let loaded: Int
    /// Characters of JSON: every tool, the loaded ones, and the descriptions alone.
    public let totalChars: Int
    public let loadedChars: Int
    public let descriptionChars: Int
    /// The longest instructions any variant says (in a tab or not, offering tabs or not).
    public let instructionsChars: Int
    /// Each tool's description length, and its whole JSON's, longest first.
    public let descriptions: [Item]
    public let entries: [Item]

    /// What reaches the context before any tool is used: the loaded tools and the instructions.
    public var upfrontChars: Int { loadedChars + instructionsChars }

    /// The footprint of `listed` (Next Term's own by default, then any hub tools) for `caller`.
    public static func measure(_ caller: Caller, listed: [MCPServer.Tool] = MCPServer.tools,
                               instructions: [String] = MCPFootprint.instructionVariants) -> MCPFootprint {
        let entries = MCPServer.listing(listed)
        var total = 0, loadedChars = 0, loaded = 0
        var sizes: [Item] = []
        for entry in entries {
            let chars = jsonChars(entry)
            sizes.append(Item(name: entry["name"] as? String ?? "", chars: chars))
            total += chars
            let meta = entry["_meta"] as? [String: Any] ?? [:]
            if caller == .other || meta["anthropic/alwaysLoad"] as? Bool == true {
                loaded += 1
                loadedChars += chars
            }
        }
        let items: [Item] = listed.map { (tool: MCPServer.Tool) -> Item in Item(name: tool.name, chars: tool.description.count) }
            .sorted { (a: Item, b: Item) -> Bool in a.chars > b.chars }
        return MCPFootprint(caller: caller, tools: listed.count, loaded: loaded, totalChars: total, loadedChars: loadedChars,
                            descriptionChars: items.reduce(0) { $0 + $1.chars },
                            instructionsChars: instructions.map(\.utf16.count).max() ?? 0, descriptions: items,
                            entries: sizes.sorted { (a: Item, b: Item) -> Bool in a.chars > b.chars })
    }

    /// Every variant of the instructions, without the hub's line (which only replaces sentences within the limit).
    public static var instructionVariants: [String] {
        [false, true].flatMap { (inTab: Bool) -> [String] in
            [false, true].map { (offering: Bool) -> String in MCPServer.instructions(inTab: inTab, offeringTabs: offering) }
        }
    }

    static func jsonChars(_ object: Any) -> Int {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return 0 }
        return String(decoding: data, as: UTF8.self).count
    }

    /// The numbers, a line each, with the `top` longest descriptions.
    public func report(top: Int = 12) -> String {
        var lines = [
            "caller: \(caller.rawValue)",
            "tools: \(tools), loaded upfront: \(loaded)",
            "tools/list JSON: \(totalChars) chars; loaded upfront: \(loadedChars)",
            "descriptions: \(descriptionChars) chars",
            "instructions (longest variant): \(instructionsChars) chars",
            "upfront (loaded tools + instructions): \(upfrontChars) chars",
        ]
        guard top > 0 else { return lines.joined(separator: "\n") }
        lines.append("largest descriptions: " + descriptions.prefix(top).map { "\($0.name) \($0.chars)" }.joined(separator: ", "))
        lines.append("largest tools (JSON): " + entries.prefix(top).map { "\($0.name) \($0.chars)" }.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }
}
