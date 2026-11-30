import Foundation
import Testing
@testable import NextTermCore

/// Which agent a chat is with, at a glance (plan 050 U31): every agent has a name, a mark and a shape; a mark stands 3:1
/// on the chat's paper in every bundled theme; and the name is said once with each of the agent's replies.
@Suite struct AgentIdentityTests {
    @Test func everyKnownAgentHasANameAndAStableMark() {
        for kind in AgentKind.allCases {
            let identity = AgentIdentity(kind: kind)
            #expect(!identity.name.isEmpty && !identity.symbol.isEmpty, "\(kind)")
            #expect(identity.markIndex == UIToken.agentOrder.firstIndex(of: kind.rawValue), "\(kind)")
            #expect(AgentIdentity(kind: kind) == identity)
        }
        // Each its own mark, and its own shape.
        #expect(Set(AgentIdentity.known.map(\.markIndex)).count == AgentKind.allCases.count)
        #expect(Set(AgentIdentity.known.map(\.symbol)).count == AgentKind.allCases.count)
        #expect(AgentIdentity(kind: .claude).name == "Claude Code" && AgentIdentity(kind: .opencode).name == "OpenCode")
    }

    @Test func catalogIDsProgramsAndNamesFindTheSameAgent() {
        let command = AgentIdentity(kind: .commandCode)
        #expect(AgentIdentity.of(id: "commandcode") == command && command.id == "commandcode")
        #expect(AgentIdentity.of(program: "claude") == AgentIdentity(kind: .claude))
        #expect(AgentIdentity.of(program: "make") == nil)
        #expect(AgentIdentity.of(name: "Codex") == AgentIdentity(kind: .codex))
        #expect(AgentIdentity.of(name: "gemini cli") == AgentIdentity(kind: .gemini))
        #expect(AgentIdentity.of(name: "claude") == AgentIdentity(kind: .claude))
        #expect(AgentIdentity.of(name: "my-renamed-pane") == nil)
        // A known agent's session may name itself; its mark stays the agent's.
        let cursor = AgentIdentity.of(id: "cursor", advertised: "Cursor CLI")
        #expect(cursor.name == "Cursor CLI" && cursor.markIndex == AgentIdentity(kind: .cursor).markIndex)
    }

    @Test func anUnknownAgentKeepsItsNameAndADeterministicMark() {
        let first = AgentIdentity.of(id: "example-agent", advertised: "Example Agent")
        let again = AgentIdentity.of(id: "example-agent", advertised: "Example Agent")
        #expect(first.name == "Example Agent" && first == again)
        #expect((0..<8).contains(first.markIndex) && first.symbol == "circle.fill")
        // The id alone picks the mark, whatever case it comes in.
        #expect(AgentIdentity.of(id: "Example-Agent").markIndex == first.markIndex)
        // An ACP agent of the catalog with no name of its own takes the catalog's.
        #expect(AgentIdentity.of(id: "goose").name == "goose")
        #expect(AgentIdentity.of(id: "", advertised: "  ").name == "Agent")
        #expect(AgentIdentity.stableIndex("example-agent") == AgentIdentity.stableIndex("example-agent"))
    }

    /// WCAG 1.4.11: each mark, as the chat draws it, stands 3:1 on the chat's paper in every bundled theme, light and dark.
    @Test func eachMarkStandsOnTheChatsPaper() {
        let identities = AgentIdentity.known + [AgentIdentity.of(id: "example-agent")]
        for palette in ThemePalette.builtIn {
            for identity in identities {
                let ratio = ThemePalette.contrast(identity.mark(in: palette), palette.background)
                #expect(ratio >= AgentIdentity.markRatio, "\(palette.name) \(identity.name): \(ratio)")
            }
        }
        // A mark that stands already keeps the colour its palette gave it.
        let dark = ThemePalette.nextDark
        let claude = AgentIdentity(kind: .claude)
        if ThemePalette.contrast(dark.agentMarks[claude.markIndex], dark.background) >= 3 {
            #expect(claude.mark(in: dark) == dark.agentMarks[claude.markIndex])
        }
    }

    /// The plain text and VoiceOver's label of a reply name the agent once; the user's own prompt stays as it was.
    @Test func aReplyNamesItsAgentOnce() {
        let claude = AgentIdentity(kind: .claude)
        let blocks = [ChatBlock(id: "p", content: .prompt(text: "What changed?")),
                      ChatBlock(id: "m", content: .message(markdown: "Two files.\nBoth tests pass.", streaming: false))]
        let plain = ChatTranscript.plainText(blocks, lastLines: 20, agent: claude)
        #expect(plain == "\u{203A} What changed?\nClaude Code:\nTwo files.\nBoth tests pass.")
        #expect(plain.components(separatedBy: "Claude Code").count == 2)
        // Without an agent, the session tab's words exactly.
        #expect(ChatTranscript.plainText(blocks, lastLines: 20) == "\u{203A} What changed?\nTwo files.\nBoth tests pass.")
        #expect(ChatSegments.label("Two files.\nBoth tests pass.", of: blocks[1], agent: claude) == "Claude Code: Two files.")
        #expect(ChatSegments.label("What changed?", of: blocks[0], agent: claude) == "What changed?")
        #expect(ChatSegments.label("Two files.", of: blocks[1], agent: nil) == "Two files.")
        #expect(claude.reply("") == "Claude Code")
    }
}
