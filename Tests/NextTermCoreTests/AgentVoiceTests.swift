import Foundation
import Testing
@testable import NextTermCore

/// Which agents get the composer's mic (plan 050 U29, R38, KD1), and which can hand off to the agent's own voice mode.
@Suite struct AgentVoiceTests {
    @Test func claudeCodeFrom2_1_69() {
        #expect(AgentVoice.supports(agent: "claude", version: "2.1.69"))
        #expect(AgentVoice.supports(agent: "claude", version: "2.1.70 (Claude Code)"))
        #expect(AgentVoice.supports(agent: "claude", version: "2.1.100"))
        #expect(AgentVoice.supports(agent: "claude", version: "3.0.0"))
        #expect(!AgentVoice.supports(agent: "claude", version: "2.1.68"))
        #expect(!AgentVoice.supports(agent: "claude", version: "2.0.99"))
        #expect(!AgentVoice.supports(agent: "claude", version: nil))
        #expect(!AgentVoice.supports(agent: "claude", version: "unknown"))
    }

    @Test func codexAndOpenCodeNever() {
        for version in ["0.1.0", "0.154.0", "9.9.9", nil] as [String?] {
            #expect(!AgentVoice.supports(agent: "codex", version: version))
            #expect(!AgentVoice.supports(agent: "opencode", version: version))
        }
        for id in ["qwen", "cursor", "commandcode", "commandCode", "amp"] {
            #expect(!AgentVoice.supports(agent: id, version: "99.0.0"))
        }
        #expect(!AgentVoice.supports(agent: nil, version: "2.1.70"))
    }

    @Test func geminiFrom0_41() {
        #expect(AgentVoice.supports(agent: "gemini", version: "0.41.0"))
        #expect(AgentVoice.supports(agent: "gemini", version: "0.42.1"))
        #expect(!AgentVoice.supports(agent: "gemini", version: "0.40.9"))
    }

    @Test func copilotAtAnyVersion() {
        #expect(AgentVoice.supports(agent: "copilot", version: nil))
        #expect(AgentVoice.supports(agent: "copilot", version: "0.0.1"))
    }

    @Test func acpAgentByItsAudioFlag() {
        #expect(AgentVoice.supports(agent: "goose", version: "1.0.0", audio: true))
        #expect(!AgentVoice.supports(agent: "goose", version: "1.0.0", audio: false))
        #expect(AgentVoice.supports(agent: nil, version: nil, audio: true))
    }

    @Test func handOffOnlyForALocalTerminalClaude() {
        #expect(AgentVoice.canHandOff(agent: "claude", version: "2.1.70", remote: false, session: false))
        #expect(!AgentVoice.canHandOff(agent: "claude", version: "2.1.70", remote: true, session: false))
        #expect(!AgentVoice.canHandOff(agent: "claude", version: "2.1.70", remote: false, session: true))
        #expect(!AgentVoice.canHandOff(agent: "claude", version: "2.1.68", remote: false, session: false))
        #expect(!AgentVoice.canHandOff(agent: "gemini", version: "0.41.0", remote: false, session: false))
        #expect(!AgentVoice.canHandOff(agent: "copilot", version: nil, remote: false, session: false))
    }

    @Test func versionOrder() {
        #expect(AgentVoice.atLeast("2.1.69", "2.1.69"))
        #expect(AgentVoice.atLeast("2.2", "2.1.69"))
        #expect(AgentVoice.atLeast("0.41", "0.41.0"))
        #expect(AgentVoice.atLeast("2.1.69-beta.1", "2.1.69"))
        #expect(!AgentVoice.atLeast("2.1.9", "2.1.69"))
        #expect(!AgentVoice.atLeast("", "0.1"))
    }
}
