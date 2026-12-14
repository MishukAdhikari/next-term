import Foundation
import Testing
@testable import NextTermCore

/// What Next Term's MCP server costs an agent's context (MCPFootprint), reported on every run and held to budgets, so the
/// tool list can't silently grow back. Run alone to read the numbers: scripts/test.sh --filter MCPFootprintTests.
@Suite struct MCPFootprintTests {
    /// A hub session's tools: the catalog and `count` direct tools of a connected server, each with a plain description.
    static func hubTools(deferred: Bool, count: Int = 37) -> [MCPServer.Tool] {
        let direct = (0..<count).map { index in
            MCPHubDirect.listed(MCPHubDirect.Entry(name: "srv__tool_\(index)", server: "srv",
                                                   tool: MCPHubManifest.Tool(name: "tool_\(index)",
                                                                             description: String(repeating: "Does a thing. ", count: 20),
                                                                             inputSchema: #"{"properties":{"q":{"type":"string"}},"type":"object"}"#)),
                                alwaysLoad: !deferred)
        }
        return MCPHubCatalog.tools + direct
    }

    @Test func report() {
        let claude = MCPFootprint.measure(.claude), other = MCPFootprint.measure(.other)
        let hubClaude = MCPFootprint.measure(.claude, listed: MCPServer.tools + Self.hubTools(deferred: true))
        let hubOther = MCPFootprint.measure(.other, listed: MCPServer.tools + Self.hubTools(deferred: false))
        print("MCP footprint\n" + claude.report() + "\n--\n" + other.report() + "\n-- with the hub (catalog + 37 direct tools)\n"
              + hubClaude.report(top: 0) + "\n--\n" + hubOther.report(top: 0))
        #expect(claude.totalChars == other.totalChars && claude.tools == other.tools)
    }

    // MARK: budgets: raise one only with a reason, in the same change as what needs it

    /// The always-loaded tools' JSON, for Claude Code (BEFORE this budget: 84,295 characters across 60 tools).
    static let loadedBudget = 16_000
    /// Every tool's JSON, for an agent that loads them all (BEFORE: 97,646). 87,000 since list_worktrees and
    /// remove_worktrees (86,354 with them).
    static let totalBudget = 87_000
    /// Each description, and each tool's whole JSON (BEFORE: settings_set's description 2,916; new_tab's JSON 4,010).
    static let descriptionBudget = 1_100
    static let toolBudget = 3_200

    @Test func theFootprintStaysWithinItsBudgets() {
        let claude = MCPFootprint.measure(.claude), other = MCPFootprint.measure(.other)
        #expect(claude.loadedChars <= Self.loadedBudget, "\(claude.loadedChars)")
        #expect(other.totalChars <= Self.totalBudget, "\(other.totalChars)")
        for item in claude.descriptions { #expect(item.chars <= Self.descriptionBudget, "\(item.name): \(item.chars)") }
        for item in claude.entries { #expect(item.chars <= Self.toolBudget, "\(item.name): \(item.chars)") }
        // The instructions: whole within the limit, well under the 4,096 Claude Code keeps; all but the families line
        // within the 2,048 older Claude Code kept.
        #expect(MCPServer.instructionsLimit <= 3_072)
        for said in MCPFootprint.instructionVariants {
            #expect(said.utf16.count <= MCPServer.instructionsLimit && MCPServer.essentials(of: said).utf16.count <= MCPServer.essentialsLimit)
        }
        // Tool search matches the first 4,096 characters of a description: each says what it is for well within them.
        for tool in MCPServer.tools { #expect(tool.description.utf16.count < 4_096, "\(tool.name)") }
    }

    /// Only the core set is loaded upfront for Claude Code; every other tool of Next Term's own is named in the
    /// instructions' task families, so an agent knows to search for it.
    @Test func onlyTheCoreSetIsLoadedAndTheRestAreNamed() {
        let loaded: Set<String> = Set(MCPServer.tools.filter { (tool: MCPServer.Tool) -> Bool in tool.alwaysLoad }.map { (tool: MCPServer.Tool) -> String in tool.name })
        #expect(loaded == ["list_tabs", "new_tab", "send_to_tab", "read_tab", "wait_for_tab", "answer_agent", "list_secrets",
                           "run_with_secrets", "get_skill"])
        #expect(loaded == MCPServer.alwaysLoaded)
        for tool in MCPServer.tools where !tool.alwaysLoad {
            #expect(MCPServer.families.contains(tool.name), "\(tool.name) is deferred but the instructions don't name it")
        }
        // The core set is named outside the families line, where every agent reads it.
        let essentials = MCPServer.essentials(of: MCPServer.instructions)
        for name in ["list_tabs", "new_tab", "send_to_tab", "wait_for_tab", "read_tab", "answer_agent", "list_secrets", "run_with_secrets"] {
            #expect(essentials.contains(name), "\(name)")
        }
    }
}
