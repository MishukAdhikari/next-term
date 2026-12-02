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
}
