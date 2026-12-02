import Foundation
import Testing
@testable import NextTermCore

/// Claude Code is known by its tab, its environment or its own name in `initialize` (MCPHubClient), and its session's
/// direct tools are deferred; any other client's are loaded, within the standard budget.
@Suite struct MCPHubClientTests {
    @Test func claudeCodeIsKnownThreeWays() {
        #expect(MCPHubClient.defers(agent: "claude", client: nil) && MCPHubClient.defers(agent: nil, client: "claude"))
        #expect(!MCPHubClient.defers(agent: "codex", client: nil) && !MCPHubClient.defers(agent: nil, client: nil))
        #expect(MCPHubClient.isClaudeCode(environment: ["CLAUDECODE": "1"]))
        #expect(MCPHubClient.isClaudeCode(environment: ["CLAUDE_CODE_ENTRYPOINT": "cli"]))
        #expect(!MCPHubClient.isClaudeCode(environment: ["CLAUDECODE": "0", "TERM": "xterm"]))
        #expect(MCPHubClient.isClaudeCode(clientName: "claude-code") == true)
        #expect(MCPHubClient.isClaudeCode(clientName: "Claude-Code") == true)
        #expect(MCPHubClient.isClaudeCode(clientName: "codex-mcp-client") == false)
        #expect(MCPHubClient.isClaudeCode(clientName: "") == nil && MCPHubClient.isClaudeCode(clientName: nil) == nil)
        let initialize: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                         "params": ["clientInfo": ["name": "claude-code", "version": "2.1.0"]]]
        #expect(MCPHubClient.clientName(initialize) == "claude-code")
        #expect(MCPHubClient.clientName(["method": "tools/list", "params": ["clientInfo": ["name": "x"]]]) == nil)
    }

    static func plan(servers: Int, tools: Int) -> MCPHubPlan {
        MCPHubPlan(folder: "/p", servers: (0..<servers).map { index in
            MCPHubPlan.Server(name: "s\(index)", state: .ready, command: "x", list: "/l",
                              tools: (0..<tools).map { MCPHubManifest.Tool(name: "t\($0)") })
        })
    }

    @Test func aPlanIsAdoptedForTheClient() {
        let deferred = Self.plan(servers: 3, tools: 30).adopted(deferring: true)
        #expect(deferred.deferred == true && deferred.budget == MCPHubDirect.deferredBudget && deferred.callLimit == MCPHubUpstream.Limits.longCall)
        // Another client: loaded, a server's tools all or none within the standard budget.
        let loaded = deferred.adopted(deferring: false)
        #expect(loaded.deferred == nil && loaded.callLimit == nil && loaded.budget == nil)
        #expect(loaded.servers.map { $0.tools?.count ?? 0 } == [30, 0, 0])
        // A plan made loaded stays as it was for another client.
        let plain = Self.plan(servers: 1, tools: 5)
        #expect(plain.adopted(deferring: false) == plain)
    }

    @Test func initializeSettlesTheSessionsDirectTools() {
        func session() -> MCPHubSession {
            MCPHubSession(plan: Self.plan(servers: 1, tools: 2), refresh: { nil }, nxtrm: ["nxtrm"], environment: [:], version: "t")
        }
        func loaded(_ session: MCPHubSession) -> [Bool] {
            session.tools.filter { (tool: MCPServer.Tool) -> Bool in MCPHubDirect.isDirectName(tool.name) }.map { (tool: MCPServer.Tool) -> Bool in tool.alwaysLoad }
        }
        let claude = session()
        #expect(loaded(claude) == [true, true])
        claude.adopt(clientName: "claude-code")
        #expect(loaded(claude) == [false, false])
        claude.adopt(clientName: "codex-mcp-client")
        #expect(loaded(claude) == [true, true])
        let unnamed = session()
        unnamed.adopt(clientName: nil)
        #expect(loaded(unnamed) == [true, true])
    }

    /// A plan the app made loaded holds only the tools that fit the standard budget; Claude Code's word in initialize asks
    /// the app again, so every server's tools are its direct tools, deferred.
    @Test func claudeCodeNamedLateGetsEveryServersTools() {
        var trimmed = Self.plan(servers: 3, tools: 30)
        for index in 1..<3 {
            trimmed.servers[index].tools = nil
            trimmed.servers[index].cachedTools = 30
        }
        let asked = Asked()
        let session = MCPHubSession(plan: trimmed, refresh: { asked.count += 1; return Self.plan(servers: 3, tools: 30) },
                                    nxtrm: ["nxtrm"], environment: [:], version: "t")
        func direct() -> [MCPServer.Tool] { session.tools.filter { (tool: MCPServer.Tool) -> Bool in MCPHubDirect.isDirectName(tool.name) } }
        #expect(direct().count == 30)
        session.adopt(clientName: "claude-code")
        #expect(asked.count == 1)
        #expect(direct().count == 90 && direct().allSatisfy { (tool: MCPServer.Tool) -> Bool in !tool.alwaysLoad })
        #expect(session.callOnlyNames.isEmpty)
        // Another client keeps the plan as made, without asking.
        let other = MCPHubSession(plan: trimmed, refresh: { asked.count += 1; return nil }, nxtrm: ["nxtrm"], environment: [:], version: "t")
        other.adopt(clientName: "codex-mcp-client")
        #expect(asked.count == 1)
    }

    final class Asked: @unchecked Sendable { var count = 0 }
}
