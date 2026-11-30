import Foundation

/// Which agents take voice input, and so get the composer's microphone (plan 050 R38, KD1, KTD4). The mic itself is
/// macOS dictation into the composer: Next Term records nothing. It shows only for an agent with a voice input of its
/// own, as the owner asked:
/// - Claude Code from 2.1.69 (`/voice`, hold Space to talk), in any tab;
/// - Gemini CLI from 0.41 (`/voice`, checked in 0.41.0's own commands; 0.40 has none);
/// - Copilot CLI, at any version;
/// - an ACP agent whose `initialize` advertised `promptCapabilities.audio`.
///
/// Codex, OpenCode, Qwen Code, Cursor and Command Code get no mic. A terminal Claude Code tab on this Mac (not over ssh,
/// not an agent session) can also hand off to Claude Code's own voice mode: the mic's menu shows the terminal with the
/// key to hold.
public enum AgentVoice {
    /// The first version with a voice input, by agent id (the catalog's, `AgentCLIs`); nil: every version.
    public static let minimums: [String: String?] = ["claude": "2.1.69", "gemini": "0.41", "copilot": nil]

    /// The agent `id` at `version` takes voice input, or (an ACP session) its initialize said its prompts take audio.
    /// A version unknown for an agent with a minimum is no: the mic waits until it is known.
    public static func supports(agent id: String?, version: String?, audio: Bool = false) -> Bool {
        if audio { return true }
        guard let id, let entry = minimums[id] else { return false }
        guard let minimum = entry else { return true }
        guard let version, let found = AgentSessionVersion.parse(version) else { return false }
        return atLeast(found, minimum)
    }

    /// The mic's menu offers Claude Code's own voice: a Claude Code that has it, running in a terminal tab on this Mac.
    /// A tab over ssh, or an agent session (`claude -p`, the Codex app-server, ACP), has no voice mode to hand off to.
    public static func canHandOff(agent id: String?, version: String?, remote: Bool, session: Bool) -> Bool {
        guard id == "claude", !remote, !session else { return false }
        return supports(agent: id, version: version)
    }

    /// The menu item that hands off, and the line the terminal shows then.
    public static let handOffTitle = "Use Claude Code\u{2019}s Voice"
    public static let handOffHint = "Hold Space to talk, or type /voice to turn it on"

    /// `version` is `minimum` or later, number by number ("2.1.69" against "2.1.69" is; "2.1.100" is after "2.1.69").
    /// A pre-release suffix ("-beta.1") is left out; a missing number counts as 0.
    public static func atLeast(_ version: String, _ minimum: String) -> Bool {
        let have: [Int] = numbers(version)
        let need: [Int] = numbers(minimum)
        guard !have.isEmpty else { return false }
        let count: Int = max(have.count, need.count)
        for index in 0..<count {
            let a: Int = index < have.count ? have[index] : 0
            let b: Int = index < need.count ? need[index] : 0
            if a != b { return a > b }
        }
        return true
    }

    private static func numbers(_ version: String) -> [Int] {
        let core: Substring = version.split(separator: "-", maxSplits: 1).first ?? ""
        var found: [Int] = []
        for part in core.split(separator: ".") {
            guard let number = Int(part) else { break }
            found.append(number)
        }
        return found
    }
}
