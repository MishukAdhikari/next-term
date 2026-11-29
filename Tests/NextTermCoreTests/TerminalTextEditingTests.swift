import Testing
@testable import NextTermCore

@Suite struct TerminalTextEditingTests {
    private func command(_ id: String) -> TerminalTextEditing.Command? { TerminalTextEditing.commands.first { $0.id == id } }

    @Test func theMacKeysSendWhatOtherMacTerminalsSend() {
        let expected: [(String, String?, [UInt8])] = [
            ("terminal.deleteToLineStart", "⌘⌫", [0x15]),
            ("terminal.deleteWordBackward", "⌥⌫", [0x1B, 0x7F]),
            ("terminal.deleteWordForward", "⌥⌦", [0x1B, 0x64]),
            ("terminal.lineStart", "⌘←", [0x01]),
            ("terminal.lineEnd", "⌘→", [0x05]),
            ("terminal.wordLeft", "⌥←", [0x1B, 0x62]),
            ("terminal.wordRight", "⌥→", [0x1B, 0x66]),
            ("terminal.deleteToLineEnd", nil, [0x0B]),
            ("terminal.undo", nil, [0x1F]),
        ]
        #expect(TerminalTextEditing.commands.map(\.id) == expected.map(\.0))
        for (id, key, bytes) in expected {
            #expect(command(id)?.chord?.display == key, "\(id)")
            #expect(TerminalTextEditing.bytes(for: id) == bytes, "\(id)")
        }
        #expect(TerminalTextEditing.bytes(for: "sidebar.open") == nil)
    }

    @Test func theyAreTheTerminalsOwnKeysInSettings() {
        let ids = TerminalTextEditing.commands.map(\.id)
        let parts = KeyBindings.partCommands.filter { ids.contains($0.id) }
        #expect(parts.count == ids.count && parts.allSatisfy { $0.part == .terminal })
        #expect(KeyBindings.Part.terminal.name == "Terminal")
        #expect(KeyBindings.scope(of: "terminal.deleteWordBackward") == .part(.terminal))
        // Every default key is one Settings would take for it.
        for command in TerminalTextEditing.commands { if let chord = command.chord { #expect(KeyBindings.isUsable(chord, for: command.id)) } }
    }

    @Test func optionAloneIsAKeyOnlyWhereItTypesNothing() {
        let word = "terminal.deleteWordBackward"
        #expect(KeyBindings.isUsable(KeyChord(key: "\u{8}", option: true), for: word))
        #expect(KeyBindings.isUsable(KeyChord(key: "\u{F702}", shift: true, option: true), for: word))
        #expect(!KeyBindings.isUsable(KeyChord(key: "a", option: true), for: word)) // ⌥A types å
        #expect(!KeyBindings.isUsable(KeyChord(key: "\u{8}"), for: word))          // ⌫ alone deletes a character
    }

    @Test func theyShareKeysWithTheOtherPartsButNotWithACommandForEverywhere() {
        #expect(KeyBindings.canShareKey("terminal.deleteToLineStart", "deleteLine:"))  // ⌘⌫: Delete Line in the editor
        #expect(KeyBindings.canShareKey("terminal.deleteToLineStart", "sidebar.trash")) // and Move to Trash in the sidebar
        #expect(KeyBindings.canShareKey("terminal.deleteToLineStart", "branchPopup.delete"))
        #expect(!KeyBindings.canShareKey("terminal.lineStart", "newTab:"))
        let note = KeyBindings.sharingNote(KeyChord(key: "\u{8}", command: true), ["sidebar.trash", "terminal.deleteToLineStart"]) {
            ["sidebar.trash": "Move to Trash", "terminal.deleteToLineStart": "Delete to Line Start"][$0] ?? $0
        }
        #expect(note == "⌘⌫ is Move to Trash while the project sidebar has the keyboard, Delete to Line Start while a terminal has the keyboard")
    }

    @Test func optionAsMetaKeepsTheOptionKeysForMeta() {
        let optionDelete = KeyChord(key: "\u{8}", option: true)
        #expect(TerminalTextEditing.answers(optionDelete, optionAsMeta: false))
        #expect(!TerminalTextEditing.answers(optionDelete, optionAsMeta: true))
        #expect(TerminalTextEditing.answers(KeyChord(key: "\u{8}", command: true), optionAsMeta: true))
        #expect(TerminalTextEditing.answers(KeyChord(key: "\u{F702}", command: true, option: true), optionAsMeta: true))
    }
}
