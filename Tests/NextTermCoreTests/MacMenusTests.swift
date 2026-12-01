import Foundation
import Testing
@testable import NextTermCore

/// The standard Mac menus and the shortcut recorder's rules (plan R23–R28).
@Suite struct MacMenusTests {
    @Test func spellingIsOnForMarkdownAndPlainTextOnly() {
        for name in ["README.md", "notes.markdown", "todo.txt", "LOG.TEXT", "Plan.MD"] {
            #expect(ProseFiles.checksSpelling(fileName: name), "\(name)")
        }
        for name in ["main.swift", "app.py", "package.json", "Makefile", ".env", "Untitled", "page.mdx", "notes.md.bak"] {
            #expect(!ProseFiles.checksSpelling(fileName: name), "\(name)")
        }
    }

    @Test func theNewMenuKeysInNextTermsSet() {
        let keys = MenuKeys.defaults
        #expect(keys["duplicateDocument:"]?.display == "⇧⌘S")
        #expect(keys["pasteAsPlainText:"]?.display == "⌥⇧⌘V")
        #expect(keys["showGuessPanel:"]?.display == "⌘:")
        #expect(keys["checkSpelling:"]?.display == "⌘;")
        #expect(keys["nextChange:"]?.display == "F7")
        #expect(keys["previousChange:"]?.display == "⇧F7")
        #expect(keys["moveTabLeft:"]?.display == "⌃⇧⌘←")
        #expect(keys["moveTabRight:"]?.display == "⌃⇧⌘→")
        // Print… and Export as PDF… have none: ⌘P is Go to File.
        #expect(keys["printFront:"] == nil && keys["exportFrontAsPDF:"] == nil)
        #expect(keys["goToFile:"]?.display == "⌘P")
    }

    @Test func duplicateAndTheMoveTabKeysAreFreeInEverySet() {
        let bindings = KeyBindings()
        for preset in KeymapPreset.allCases {
            let keys = MenuKeysTests.defaults(under: preset)
            for id in ["duplicateDocument:", "moveTabLeft:", "moveTabRight:", "pasteAsPlainText:", "showGuessPanel:", "checkSpelling:"] {
                guard let chord = keys[id] ?? nil else {
                    Issue.record("\(preset.name): \(id) has no key")
                    continue
                }
                #expect(bindings.owners(of: chord, defaults: keys, except: id).isEmpty, "\(preset.name): \(id)")
            }
        }
    }

    @Test func nextAndPreviousChangeKeepToADiffSoTerminalsKeepF7() {
        // Kept to the editor's area as its own commands are: their items hold no key while the menus are closed.
        #expect(KeyBindings.diffCommands == ["nextChange:", "previousChange:"])
        #expect(KeyBindings.diffCommands.isSubset(of: KeyBindings.editorCommands))
        #expect(KeyBindings.scope(of: "nextChange:") == .part(.editor))
        // A terminal command can share F7 with them.
        #expect(KeyBindings.canShareKey("nextChange:", "splitRight:"))
    }

    @Test func theRecorderRefusesKeysMacOSKeeps() {
        for chord in [KeyChord(key: "\t", command: true), KeyChord(key: " ", command: true), KeyChord(key: "4", command: true, shift: true),
                      KeyChord(key: "q", command: true, control: true), KeyChord(key: "\u{F702}", control: true),
                      KeyChord(key: "\u{F700}", control: true), KeyChord(key: " ", control: true)] {
            #expect(MacKeyConventions.systemReason(chord) != nil, "\(chord.display)")
        }
        #expect(MacKeyConventions.systemReason(KeyChord(key: "d", command: true)) == nil)
        #expect(MacKeyConventions.systemReason(KeyChord(key: "\u{F702}", command: true, shift: true, control: true)) == nil)
        // No default in any set is one of them.
        for preset in KeymapPreset.allCases {
            for (id, chord) in MenuKeysTests.defaults(under: preset) {
                guard let chord else { continue }
                #expect(MacKeyConventions.systemReason(chord) == nil, "\(preset.name): \(id) \(chord.display)")
            }
        }
    }

    @Test func theRecorderWarnsBeforeTakingAStandardMacKey() {
        let commandC = KeyChord(key: "c", command: true)
        #expect(MacKeyConventions.standardWarning(commandC, for: "gitFetch:")?.name == "Copy")
        #expect(MacKeyConventions.standardWarning(KeyChord(key: "q", command: true), for: "newTab:")?.name == "Quit")
        // Not for the command that has it on every Mac, nor for a part's own key beside it (the branch popup's ⌘C).
        #expect(MacKeyConventions.standardWarning(commandC, for: "copy:") == nil)
        #expect(MacKeyConventions.standardWarning(commandC, for: "branchPopup.copyName") == nil)
        #expect(MacKeyConventions.standardWarning(KeyChord(key: "j", command: true), for: "gitFetch:") == nil)
        // Every standard key's owner is a menu command with that key in Next Term's set.
        for (chord, id) in [(commandC, "copy:"), (KeyChord(key: "q", command: true), "terminate:"), (KeyChord(key: "w", command: true), "closeTab:"),
                            (KeyChord(key: "f", command: true), "performFindPanelAction:#1")] {
            #expect(MacKeyConventions.standard(chord)?.owner == id)
            #expect(MenuKeys.defaults[id] == chord, "\(id)")
        }
    }

    @Test func commandPeriodCancelsARecording() {
        #expect(MacKeyConventions.cancels(KeyChord(key: ".", command: true)))
        #expect(!MacKeyConventions.cancels(KeyChord(key: ".", command: true, shift: true)))
    }
}
