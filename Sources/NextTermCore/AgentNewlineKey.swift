import Foundation

/// ⇧↩ and ⌥↩ in a terminal tab where an agent runs: a new line in its prompt, not the prompt sent. Esc then Return is
/// what the agents' prompts read as a new line (Meta-Return) when the terminal speaks no richer keyboard protocol; an
/// agent that asked for the kitty keyboard protocol gets the key in it, as the terminal encodes it (⇧↩ as CSI 13;2u),
/// and nothing here changes that. At a shell's prompt, or in any other program, the keys go as they always did.
public enum AgentNewlineKey {
    /// Esc, Return.
    public static let bytes: [UInt8] = [0x1B, 0x0D]

    /// The bytes to send for Return (`isReturn`: Return or Enter) with these modifiers, or nil to let the key go as it
    /// would.
    public static func bytes(isReturn: Bool, shift: Bool, option: Bool, command: Bool, control: Bool,
                             kittyKeyboard: Bool, agentInFront: Bool) -> [UInt8]? {
        guard isReturn, agentInFront, !kittyKeyboard, !command, !control, shift != option else { return nil }
        return bytes
    }
}
