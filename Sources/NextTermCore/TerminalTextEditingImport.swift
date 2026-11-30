import Foundation

// Another terminal's key mappings that send what one of Next Term's text-editing commands sends (TerminalTextEditing):
// iTerm2's Natural Text Editing preset, Ghostty's `keybind = super+backspace=text:\x15`, kitty's `send_text`,
// Alacritty's `chars`, WezTerm's `SendString`. Only an exact match is taken; any other text a key sends is never
// kept or shown, since it can hold anything (a password typed by a key, a command).

extension TerminalTextEditing {
    /// The command that sends exactly `bytes` (nil: none of them does).
    public static func command(sending bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        return commands.first { $0.bytes == bytes }?.id
    }

    /// The command that sends exactly what `text` spells, read with the escapes the terminals' configs use: `\xHH`,
    /// `\uHHHH`, `\u{H…}`, `\e`, octal (`\033`), and `\a \b \t \n \v \f \r \\ \' \"`. Nil when it is none of them, or
    /// when it has an escape not read here. `decimal`: `\ddd` is decimal, as in Lua (WezTerm's `'\27b'`).
    public static func command(sendingEscaped text: String, decimal: Bool = false) -> String? {
        unescaped(text, decimal: decimal).flatMap { command(sending: $0) }
    }

    /// The bytes `text` spells (UTF-8), or nil for an escape not read here. At most 16 bytes: none of the commands
    /// sends more than two, so longer text is never decoded.
    static func unescaped(_ text: String, decimal: Bool = false) -> [UInt8]? {
        var bytes: [UInt8] = []
        var scalars = Array(text.unicodeScalars)[...]
        func hex(_ count: Int) -> UInt32? {
            guard scalars.count >= count else { return nil }
            let digits = String(String.UnicodeScalarView(scalars.prefix(count)))
            guard digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
            scalars.removeFirst(count)
            return value
        }
        func append(_ value: UInt32) -> Bool {
            guard let scalar = Unicode.Scalar(value) else { return false }
            bytes += Array(String(Character(scalar)).utf8)
            return true
        }
        let simple: [Character: UInt8] = ["a": 0x07, "b": 0x08, "t": 0x09, "n": 0x0A, "v": 0x0B, "f": 0x0C, "r": 0x0D,
                                          "e": 0x1B, "E": 0x1B, "\\": 0x5C, "'": 0x27, "\"": 0x22]
        while let scalar = scalars.popFirst() {
            if bytes.count > 16 { return nil }
            guard scalar == "\\" else {
                guard append(scalar.value) else { return nil }
                continue
            }
            guard let next = scalars.popFirst() else { return nil }
            if let byte = simple[Character(next)] {
                bytes.append(byte)
            } else if next == "x" {
                guard let value = hex(2) else { return nil }
                bytes.append(UInt8(value))
            } else if next == "u", scalars.first == "{" {
                scalars.removeFirst()
                guard let close = scalars.firstIndex(of: "}"), close > scalars.startIndex, close - scalars.startIndex <= 6,
                      let value = hex(close - scalars.startIndex), append(value) else { return nil }
                scalars.removeFirst()
            } else if next == "u" {
                guard let value = hex(4), append(value) else { return nil }
            } else if (decimal ? "0"..."9" : "0"..."7").contains(Character(next)) {
                let base: UInt32 = decimal ? 10 : 8
                var value = next.value - 0x30
                for _ in 0..<2 {
                    guard let digit = scalars.first, (decimal ? "0"..."9" : "0"..."7").contains(Character(digit)) else { break }
                    value = value * base + (digit.value - 0x30)
                    scalars.removeFirst()
                }
                guard value <= 0xFF else { return nil }
                bytes.append(UInt8(value))
            } else {
                return nil
            }
        }
        return bytes
    }

    /// The text-editing commands Ghostty binds by default (its Config.zig), by trigger: `unbind` of one of these keys
    /// means the user wanted that key to do nothing of the sort.
    static let ghosttyDefaults: [String: String] = [
        "super+backspace": "terminal.deleteToLineStart",
        "super+left": "terminal.lineStart", "super+arrow_left": "terminal.lineStart",
        "super+right": "terminal.lineEnd", "super+arrow_right": "terminal.lineEnd",
        "alt+left": "terminal.wordLeft", "alt+arrow_left": "terminal.wordLeft",
        "alt+right": "terminal.wordRight", "alt+arrow_right": "terminal.wordRight",
    ]

    /// The command a Ghostty keybind action amounts to: `text:` with exactly a command's bytes, or `esc:` and the
    /// one character that follows Esc in them (`esc:b` is Move Word Left).
    public static func command(ghosttyAction action: String) -> String? {
        if action.hasPrefix("text:") { return command(sendingEscaped: String(action.dropFirst(5))) }
        if action.hasPrefix("esc:") {
            guard let rest = unescaped(String(action.dropFirst(4))), !rest.isEmpty else { return nil }
            return command(sending: [0x1B] + rest)
        }
        return nil
    }

    /// The command Ghostty's own text-editing binding on `trigger` is, when it is one of those (`unbind` takes it).
    public static func ghosttyDefault(_ trigger: String) -> String? {
        let parts = trigger.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last else { return nil }
        let modifiers = parts.dropLast().map { ["cmd": "super", "command": "super", "opt": "alt", "option": "alt"][$0] ?? $0 }
        return ghosttyDefaults[(modifiers.sorted() + [key]).joined(separator: "+")]
    }

    /// The command an iTerm2 key mapping amounts to: action 11 (hex codes, "0x1b 0x7f"), 10 (Esc and the text) or
    /// 12 (text, with escapes), when what it sends is exactly a command's bytes.
    public static func command(iTerm2Action action: Int, text: String) -> String? {
        switch action {
        case 11:
            var bytes: [UInt8] = []
            for word in text.split(whereSeparator: { $0 == " " || $0 == "," }) {
                var digits = word.lowercased()
                if digits.hasPrefix("0x") { digits.removeFirst(2) }
                guard let value = UInt8(digits, radix: 16) else { return nil }
                bytes.append(value)
            }
            return command(sending: bytes)
        case 10:
            guard let rest = unescaped(text), !rest.isEmpty else { return nil }
            return command(sending: [0x1B] + rest)
        case 12:
            return command(sendingEscaped: text)
        default:
            return nil
        }
    }

    /// An iTerm2 key mapping's key ("0x7f-0x80000", "f702-0x280000", with a key code after a third "-" in newer
    /// versions) as a chord: the character, then the modifier flags (⌘ 0x100000, ⌥ 0x80000, ⌃ 0x40000, ⇧ 0x20000;
    /// the numeric-pad and function marks arrow keys carry are left out). Delete (0x7f) is the ⌫ key.
    public static func iTerm2Chord(_ key: String) -> KeyChord? {
        let parts = key.split(separator: "-").map { $0.lowercased().replacingOccurrences(of: "0x", with: "") }
        guard parts.count >= 2, let character = UInt32(parts[0], radix: 16), let flags = UInt32(parts[1], radix: 16),
              let scalar = Unicode.Scalar(character) else { return nil }
        var text = String(Character(scalar))
        if character == 0x7F || character == 0x08 { text = "\u{8}" }
        if character == 0x0D { text = "\r" }
        let shift = flags & 0x20000 != 0
        if shift, text.count == 1, text.lowercased() != text { text = text.lowercased() }
        return KeyChord(key: text, command: flags & 0x100000 != 0, shift: shift, option: flags & 0x80000 != 0,
                        control: flags & 0x40000 != 0)
    }
}
