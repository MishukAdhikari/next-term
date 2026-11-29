import Foundation

/// The Mac's text-editing keys in a terminal: ⌘⌫ deletes to the line's start, ⌥⌫ a word, ⌘← and ⌘→ go to the line's
/// start and end, ⌥← and ⌥→ a word, ⌥⌦ deletes the word after. Each sends what a shell's line editor (zsh, bash, fish)
/// and the agents' prompts read for it, the bytes other Mac terminals send for these keys by default: ⌃U, ⌃A, ⌃E, and
/// Esc with b, f, d or Delete. They go as they are even while a program has asked for the kitty keyboard protocol, as
/// those terminals send them, and on either screen.
///
/// Each is a command of the terminal's own (KeyBindings.Part.terminal), so Settings › Keyboard Shortcuts lists, moves or
/// removes its key, and list_shortcuts names it. Delete to Line End and Undo Typing have no key until you give one.
public enum TerminalTextEditing {
    public struct Command: Equatable, Sendable {
        public let id: String
        public let title: String
        public let chord: KeyChord?
        public let bytes: [UInt8]
    }

    static let left = "\u{F702}", right = "\u{F703}", delete = "\u{8}", forwardDelete = "\u{F728}"

    public static let commands: [Command] = [
        Command(id: "terminal.deleteToLineStart", title: "Delete to Line Start", chord: KeyChord(key: delete, command: true), bytes: [0x15]),
        Command(id: "terminal.deleteWordBackward", title: "Delete Word Backward", chord: KeyChord(key: delete, option: true), bytes: [0x1B, 0x7F]),
        Command(id: "terminal.deleteWordForward", title: "Delete Word Forward", chord: KeyChord(key: forwardDelete, option: true), bytes: [0x1B, 0x64]),
        Command(id: "terminal.lineStart", title: "Move to Line Start", chord: KeyChord(key: left, command: true), bytes: [0x01]),
        Command(id: "terminal.lineEnd", title: "Move to Line End", chord: KeyChord(key: right, command: true), bytes: [0x05]),
        Command(id: "terminal.wordLeft", title: "Move Word Left", chord: KeyChord(key: left, option: true), bytes: [0x1B, 0x62]),
        Command(id: "terminal.wordRight", title: "Move Word Right", chord: KeyChord(key: right, option: true), bytes: [0x1B, 0x66]),
        Command(id: "terminal.deleteToLineEnd", title: "Delete to Line End", chord: nil, bytes: [0x0B]),
        Command(id: "terminal.undo", title: "Undo Typing", chord: nil, bytes: [0x1F]),
    ]

    /// The bytes the command `id` sends, if it is one of these.
    public static func bytes(for id: String) -> [UInt8]? {
        commands.first { $0.id == id }?.bytes
    }

    /// Whether the terminal sends the command on `chord` itself. With Option as Meta, ⌥ is Meta in the terminal and
    /// every ⌥ key goes as Meta (SwiftTerm's own), so a key with ⌥ is left to it; with ⌘ or ⌃ it is still the command's.
    public static func answers(_ chord: KeyChord, optionAsMeta: Bool) -> Bool {
        !(optionAsMeta && chord.option && !chord.command && !chord.control)
    }

    /// The keys a terminal command may have with ⌥ alone: none of them types a character (⌥ with a letter types é or ∂).
    static let optionKeys: Set<String> = [delete, forwardDelete, "\u{F700}", "\u{F701}", left, right]

    /// Whether `chord` can be a terminal command's key: as any shortcut, or ⌥ (with ⇧ or not) on ⌫, ⌦ or an arrow.
    public static func isUsable(_ chord: KeyChord) -> Bool {
        chord.isUsable || (chord.option && optionKeys.contains(chord.key))
    }
}
