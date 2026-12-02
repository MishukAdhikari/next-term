import Foundation
import Testing
@testable import NextTermCore

/// list_tabs' response_format (MCPTabListing): concise by default, keeping what an agent acts on; detailed as it was.
@Suite struct MCPTabListingTests {
    static let tab: [String: Any] = [
        "id": "a1", "title": "login-test", "directory": "/p", "state": "attention", "front": true, "program": "claude", "agent": true,
        "command": String(repeating: "claude --model opus ", count: 15), "context": ["used": 120_000, "limit": 200_000],
        "tab_bar_position": 2, "question": "Allow edit?", "choices": ["Yes", "No"], "question_id": "q1", "you": true,
        "opened_by": "b2", "note": "Another agent started this tab: open no tabs unless the user asks you to, here.",
        "pinned": true, "needs_restart": true, "checkout": "/p", "sync": "same", "branch": "main", "worktree_offer": "offered",
        "restored": ["action": "applied", "reason": "update", "outcome": "agent_on_the_line", "line_held": true, "held_because": ["typed"],
                     "state_before": "working", "interrupted": true, "note": "a long sentence about what happened"],
        "host": "web-1", "host_id": "h1", "login_prompt": true, "agent_version": "2.1.0", "model": "opus", "view": "chat",
        "herdr_agents": [["id": "a1/w1:p1", "pane": "w1:p1", "name": "codex", "agent": "codex", "state": "blocked", "workspace": "w1",
                          "tab": "t1", "focused": false, "question": "Run?", "question_id": "q2"]],
    ]

    static let answer: [String: Any] = ["windows": [["project": "/p", "name": "p", "front": true, "behind": false,
                                                     "merged_with": ["/q", "/r"], "tabs": [tab]]]]

    func firstTab(_ answer: [String: Any]) throws -> [String: Any] {
        let windows = try #require(answer["windows"] as? [[String: Any]])
        return try #require((windows.first?["tabs"] as? [[String: Any]])?.first)
    }

    @Test func conciseIsTheDefaultAndDetailedIsTheWholeAnswer() throws {
        #expect(MCPTabListing.format([:]) == .concise)
        #expect(MCPTabListing.format(["response_format": "detailed"]) == .detailed)
        #expect(MCPTabListing.format(["response_format": "full"]) == nil && MCPTabListing.format(["response_format": 1]) == nil)
        let detailed = MCPTabListing.shaped(Self.answer, .detailed)
        #expect(MCPServer.json(detailed) == MCPServer.json(Self.answer))
    }

    @Test func conciseKeepsWhatAnAgentActsOn() throws {
        let concise = MCPTabListing.shaped(Self.answer, .concise)
        let tab = try firstTab(concise)
        for key in ["id", "title", "directory", "state", "program", "agent", "question", "choices", "question_id", "you", "opened_by",
                    "note", "pinned", "needs_restart", "sync", "branch", "worktree_offer", "host", "login_prompt", "model", "view",
                    "tab_bar_position"] {
            #expect(tab[key] != nil, "\(key)")
        }
        for key in ["command", "context", "host_id", "agent_version", "checkout"] { #expect(tab[key] == nil, "\(key)") }
        // A restored tab says what the restart did and why, and whether its line is held (send_to_tab refuses one);
        // a herdr agent keeps its id, pane, state and question.
        let restored = try #require(tab["restored"] as? [String: Any])
        #expect(Set(restored.keys) == ["action", "reason", "outcome", "line_held", "held_because"])
        let agent = try #require((tab["herdr_agents"] as? [[String: Any]])?.first)
        #expect(agent["id"] as? String == "a1/w1:p1" && agent["pane"] != nil && agent["question_id"] as? String == "q2")
        #expect(agent["workspace"] == nil && agent["tab"] == nil && agent["focused"] == nil)
        // The window keeps behind; the merged windows' lists, repeated in each, go; the answer says how to get them.
        let window = try #require((concise["windows"] as? [[String: Any]])?.first)
        #expect(window["behind"] != nil && window["merged_with"] == nil && window["project"] as? String == "/p")
        #expect((concise["format"] as? String)?.contains("response_format detailed") == true)
        #expect(MCPServer.json(concise).count < MCPServer.json(Self.answer).count)
    }

    @Test func conciseKeepsACheckoutElsewhere() throws {
        var elsewhere = Self.tab
        elsewhere["sync"] = "elsewhere"
        elsewhere["checkout"] = "/p-wt"
        let tab = try firstTab(MCPTabListing.shaped(["windows": [["tabs": [elsewhere]]]], .concise))
        #expect(tab["checkout"] as? String == "/p-wt")
    }

    @Test func listTabsOffersTheFormat() throws {
        let tool = try #require(MCPServer.tool(named: "list_tabs"))
        let schema = try #require(JSONSerialization.jsonObject(with: Data(tool.inputSchema.utf8)) as? [String: Any])
        let format = try #require((schema["properties"] as? [String: Any])?["response_format"] as? [String: Any])
        #expect(format["enum"] as? [String] == ["concise", "detailed"])
        #expect(tool.description.contains("response_format") && tool.description.contains("get_skill next-term-tabs"))
        // Every field the description leaves to the skill is there.
        for field in ["merged_with", "held_because", "session_created", "worktree_offer", "switched_under", "herdr_layout"] {
            #expect(BuiltInSkill.tabs.text.contains(field), "\(field)")
        }
    }
}
