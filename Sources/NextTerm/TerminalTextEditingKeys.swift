import AppKit
import NextTermCore

/// The Mac's text-editing keys in a terminal (TerminalTextEditing): ⌘⌫, ⌥⌫, ⌘←, ⌘→, ⌥←, ⌥→ and ⌥⌦, or the keys Settings ›
/// Keyboard Shortcuts gives them. SwiftTerm sends nothing for most of them, and a word jump for ⌘← and ⌘→; here each
/// sends what a line editor reads for it, as a key the user pressed (TerminalWindow.sendEvent, after Tab completion's
/// list and the suggestion while typing).
extension TerminalWindowController {
    /// True: `event` was one of them, and its bytes went to the program in `view`.
    static func sendTextEditing(_ event: NSEvent, in view: NextTermView) -> Bool {
        guard view.acceptsInput,
              let id = KeyboardShortcuts.shared.terminalEditingCommand(for: event, optionAsMeta: view.optionAsMetaKey),
              let bytes = TerminalTextEditing.bytes(for: id) else { return false }
        view.selectNone() // as any key typed: SwiftTerm's keyDown ends a selection
        view.send(data: bytes[...])
        return true
    }
}
