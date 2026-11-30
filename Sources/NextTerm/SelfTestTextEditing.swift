import AppKit
import NextTermCore

/// The Mac's text-editing keys in a terminal (TerminalTextEditing): the bytes each key sends, as real key events through
/// the window; what zsh does with them; Option as Meta leaving ⌥ to Meta; a key removed in Settings sending nothing of
/// its own; and list_shortcuts naming them.
extension SelfTest {
    static func textEditingChecks(_ c: TerminalWindowController) async {
        #if DEBUG
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-textedit-\(getpid())")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shortcuts = KeyboardShortcuts.shared
        let savedBindings = shortcuts.bindings
        defer {
            shortcuts.bindings = savedBindings
            shortcuts.apply()
        }
        guard let tab = await completionTab(c, in: dir, zshrc: plainZshrc, name: "textEditing"), let window = c.window else { return }
        defer { c.remove(tab) }
        let view = tab.view
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad]
        let keys: [(String, String, UInt16, NSEvent.ModifierFlags, [UInt8])] = [
            ("⌘⌫", "\u{7F}", 51, [.command], [0x15]),
            ("⌥⌫", "\u{7F}", 51, [.option], [0x1B, 0x7F]),
            ("⌥⌦", "\u{F728}", 117, [.option, .function], [0x1B, 0x64]),
            ("⌘←", "\u{F702}", 123, arrows.union(.command), [0x01]),
            ("⌘→", "\u{F703}", 124, arrows.union(.command), [0x05]),
            ("⌥←", "\u{F702}", 123, arrows.union(.option), [0x1B, 0x62]),
            ("⌥→", "\u{F703}", 124, arrows.union(.option), [0x1B, 0x66]),
        ]
        // What each key writes into the tab, caught before the shell would read it.
        var written: [UInt8] = []
        let intercept = view.interceptInput
        view.interceptInput = { written += $0; return true }
        let meta = view.optionAsMetaKey
        view.optionAsMetaKey = false
        for (name, characters, code, flags, bytes) in keys {
            written = []
            pressKey(window, characters, code: code, flags: flags)
            check(written == bytes, "text-editing keys: \(name) sends \(bytes.map { String(format: "%02X", $0) }.joined(separator: " "))",
                  written.map { String(format: "%02X", $0) }.joined(separator: " "))
        }
        // Option as Meta: ⌥ keys are Meta's (SwiftTerm's own), ⌘ keys still the terminal's.
        view.optionAsMetaKey = true
        written = []
        pressKey(window, "\u{F702}", code: 123, flags: arrows.union(.option))
        check(written != [0x1B, 0x62], "text-editing keys: with Option as Meta, ⌥← is Meta's, not Move Word Left's",
              written.map { String(format: "%02X", $0) }.joined(separator: " "))
        written = []
        pressKey(window, "\u{7F}", code: 51, flags: [.command])
        check(written == [0x15], "text-editing keys: with Option as Meta, ⌘⌫ still deletes to the line's start")
        view.optionAsMetaKey = false
        // A key removed in Settings sends nothing of its own (SwiftTerm's nothing, for ⌘⌫).
        shortcuts.set(nil, for: "terminal.deleteToLineStart")
        written = []
        pressKey(window, "\u{7F}", code: 51, flags: [.command])
        check(written.isEmpty, "text-editing keys: ⌘⌫ removed in Settings sends nothing", "\(written)")
        // Moved to another key, it answers there.
        shortcuts.set(KeyChord(key: "\u{8}", option: true, control: true), for: "terminal.deleteToLineStart")
        written = []
        pressKey(window, "\u{7F}", code: 51, flags: [.control, .option])
        check(written == [0x15], "text-editing keys: Delete to Line Start on ⌃⌥⌫ sends ⌃U there", "\(written)")
        // An import (another terminal's key mapping) can put one on a key with ⌥ alone, which no menu shortcut takes.
        shortcuts.setImported([PlannedShortcut(command: "terminal.deleteToLineStart", title: "Delete to Line Start",
                                               chord: KeyChord(key: "\u{8}", shift: true, option: true),
                                               source: "keybind alt+shift+backspace → text:\\x15")])
        written = []
        pressKey(window, "\u{7F}", code: 51, flags: [.shift, .option])
        check(written == [0x15], "text-editing keys: Delete to Line Start imported on ⇧⌥⌫ sends ⌃U there", "\(written)")
        shortcuts.bindings = savedBindings
        shortcuts.apply()
        view.interceptInput = intercept
        view.optionAsMetaKey = meta

        // zsh does what the Mac's keys say.
        typeKeys(window, "echo one two")
        check(await wait(3) { lineEnds(tab, with: "echo one two") }, "text-editing keys: the line is typed", lineToCaret(tab))
        pressKey(window, "\u{7F}", code: 51, flags: [.option])
        check(await wait(3) { lineToCaret(tab).hasSuffix("echo one ") && !promptLine(tab).contains("two") },
              "text-editing keys: ⌥⌫ deletes the word before the caret in zsh", promptLine(tab))
        pressKey(window, "\u{F702}", code: 123, flags: arrows.union(.command))
        check(await wait(3) { lineToCaret(tab) == "$ " }, "text-editing keys: ⌘← goes to the line's start in zsh", lineToCaret(tab).debugDescription)
        pressKey(window, "\u{F703}", code: 124, flags: arrows.union(.option))
        // zsh's forward-word stops at the next word's start, after the space.
        check(await wait(3) { ["$ echo", "$ echo "].contains(lineToCaret(tab)) }, "text-editing keys: ⌥→ goes a word right in zsh", lineToCaret(tab).debugDescription)
        pressKey(window, "\u{F703}", code: 124, flags: arrows.union(.command))
        check(await wait(3) { lineToCaret(tab).hasSuffix("echo one ") }, "text-editing keys: ⌘→ goes to the line's end in zsh",
              lineToCaret(tab).debugDescription)
        pressKey(window, "\u{7F}", code: 51, flags: [.command])
        check(await wait(3) { promptLine(tab).trimmingCharacters(in: .whitespaces) == "$" }, "text-editing keys: ⌘⌫ empties the line in zsh",
              promptLine(tab).debugDescription)

        // An agent finds them with list_shortcuts.
        let listed = ShortcutsMCP.listShortcuts(["query": "delete word backward"]).text
        check(listed.contains("Delete Word Backward") && listed.contains("Terminal") && listed.contains("⌥⌫"),
              "text-editing keys: list_shortcuts names Delete Word Backward, the terminal's, on ⌥⌫", listed)
        #else
        note("text-editing keys: skipped in a release build (its tab needs the debug build's own zsh config)")
        #endif
    }
}
