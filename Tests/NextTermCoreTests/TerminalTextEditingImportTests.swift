import Foundation
import Testing
@testable import NextTermCore

/// Other terminals' key mappings that send a text-editing command's bytes, brought over as that command's key. Configs are
/// written into a fresh temp home per test; the real home is never read.
@Suite struct TerminalTextEditingImportTests {
    var fm: FileManager { .default }

    func root(_ name: String) throws -> String {
        let root = canonicalPath(fm.temporaryDirectory.path) + "/nt-tei-\(name)-" + String(UUID().uuidString.prefix(8))
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }

    func write(_ text: String, _ path: String) throws {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func rows(_ plan: ImportPlan) -> [String] {
        plan.shortcuts.map { "\($0.command) \($0.chord?.display ?? "none")\($0.allowed ? "" : " (not allowed)")" }
    }

    let cmdDelete = KeyChord(key: "\u{8}", command: true)
    let optDelete = KeyChord(key: "\u{8}", option: true)
    let cmdLeft = KeyChord(key: "\u{F702}", command: true)
    let optRight = KeyChord(key: "\u{F703}", option: true)

    // MARK: matching

    @Test func matchesOnlyExactBytes() {
        #expect(TerminalTextEditing.command(sending: [0x15]) == "terminal.deleteToLineStart")
        #expect(TerminalTextEditing.command(sending: [0x1B, 0x7F]) == "terminal.deleteWordBackward")
        #expect(TerminalTextEditing.command(sending: [0x0B]) == "terminal.deleteToLineEnd")
        #expect(TerminalTextEditing.command(sending: [0x15, 0x15]) == nil)
        #expect(TerminalTextEditing.command(sending: []) == nil)
        #expect(TerminalTextEditing.command(sending: Array("ls\r".utf8)) == nil)
    }

    @Test func escapes() {
        let cases: [(String, Bool, String?)] = [
            ("\\x15", false, "terminal.deleteToLineStart"), ("\\u0015", false, "terminal.deleteToLineStart"),
            ("\\u{1}", false, "terminal.lineStart"), ("\\x1bb", false, "terminal.wordLeft"), ("\\eb", false, "terminal.wordLeft"),
            ("\\033f", false, "terminal.wordRight"), ("\\x1b\\x7f", false, "terminal.deleteWordBackward"),
            ("\\27b", true, "terminal.wordLeft"), ("\\27b", false, nil), ("\\x05", false, "terminal.lineEnd"),
            ("\\q", false, nil), ("\\x1", false, nil), ("\\", false, nil), ("password", false, nil),
            ("\u{15}", false, "terminal.deleteToLineStart"),
        ]
        for (text, decimal, expected) in cases {
            #expect(TerminalTextEditing.command(sendingEscaped: text, decimal: decimal) == expected, "\(text)")
        }
    }

    @Test func iTerm2Keys() {
        #expect(TerminalTextEditing.iTerm2Chord("0x7f-0x100000") == cmdDelete)
        #expect(TerminalTextEditing.iTerm2Chord("0x7f-0x80000") == optDelete)
        #expect(TerminalTextEditing.iTerm2Chord("f702-0x300000") == cmdLeft)
        #expect(TerminalTextEditing.iTerm2Chord("0xf703-0x280000-0x7c") == optRight)
        #expect(TerminalTextEditing.iTerm2Chord("nonsense") == nil)
        #expect(TerminalTextEditing.command(iTerm2Action: 11, text: "0x1b 0x7f") == "terminal.deleteWordBackward")
        #expect(TerminalTextEditing.command(iTerm2Action: 11, text: "0x15") == "terminal.deleteToLineStart")
        #expect(TerminalTextEditing.command(iTerm2Action: 10, text: "d") == "terminal.deleteWordForward")
        #expect(TerminalTextEditing.command(iTerm2Action: 12, text: "\\x05") == "terminal.lineEnd")
        #expect(TerminalTextEditing.command(iTerm2Action: 11, text: "0x4") == nil)
        #expect(TerminalTextEditing.command(iTerm2Action: 7, text: "0x15") == nil)
    }

    // MARK: importers

    @Test func ghostty() throws {
        let home = try root("gh")
        defer { try? fm.removeItem(atPath: home) }
        try write("""
            keybind = super+backspace=text:\\x15
            keybind = alt+backspace=esc:\\x7f
            keybind = super+shift+left=text:\\x01
            keybind = ctrl+k=text:\\x0b
            keybind = super+k=text:my secret
            keybind = alt+right=unbind
            """, home + "/.config/ghostty/config")
        let app = try #require(ImportGhostty.detect(home: home, applications: []).first)
        let plan = ImportGhostty.plan(for: app, home: home, fonts: testFonts, applications: [])
        #expect(rows(plan) == [
            "terminal.deleteToLineStart ⌘⌫", "terminal.deleteWordBackward ⌥⌫", "terminal.lineStart ⇧⌘←",
            "terminal.deleteToLineEnd ⌃K (not allowed)", "terminal.wordRight none",
        ])
        #expect(plan.shortcuts.last?.removed == [optRight])
        #expect(!"\(plan)".contains("my secret"))
    }

    @Test func iTerm2NaturalTextEditing() throws {
        let home = try root("it")
        defer { try? fm.removeItem(atPath: home) }
        let preset: [String: Any] = [
            "0x7f-0x80000": ["Text": "0x1b 0x7f", "Action": 11], "f702-0x280000": ["Text": "b", "Action": 10],
            "f703-0x280000": ["Text": "f", "Action": 10], "f728-0x80000": ["Text": "d", "Action": 10],
            "0x7f-0x100000": ["Text": "0x15", "Action": 11], "f703-0x300000": ["Text": "0x5", "Action": 11],
            "f728-0x0": ["Text": "0x4", "Action": 11], "f702-0x300000": ["Text": "0x1", "Action": 11],
            "0x6b-0x100000": ["Text": "hunter2", "Action": 12],
        ]
        let root: [String: Any] = [
            "New Bookmarks": [["Guid": "A", "Name": "Default", "Keyboard Map": preset]],
            "Default Bookmark Guid": "A",
            "GlobalKeyMap": ["0x7f-0x100000": ["Text": "0x17", "Action": 11], "f702-0x100000": ["Text": "0x1", "Action": 11]],
        ]
        let path = home + "/Library/Preferences/com.googlecode.iterm2.plist"
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0).write(to: URL(fileURLWithPath: path))
        let app = DetectedApp(kind: .iTerm2, name: "iTerm2", configPath: path, lastUsed: nil)
        let plan = ImportITerm2.plan(for: app, home: home, fonts: testFonts)
        #expect(Set(rows(plan)) == [
            "terminal.deleteWordBackward ⌥⌫", "terminal.deleteToLineStart ⌘⌫", "terminal.wordLeft ⌥←", "terminal.wordRight ⌥→",
            "terminal.deleteWordForward ⌥⌦", "terminal.lineStart ⌘←", "terminal.lineEnd ⌘→",
        ])
        // The global ⌘⌫ (⌃W) is no command, and the profile's own ⌘← wins over the global one: three others counted.
        #expect(plan.skipped.contains { $0.item == "iTerm2 key mappings (3)" })
        #expect(!"\(plan)".contains("hunter2"))
    }

    @Test func kitty() throws {
        let home = try root("ki")
        defer { try? fm.removeItem(atPath: home) }
        try write("""
            map cmd+backspace send_text all \\x15
            map opt+left send_text normal,application \\x1bb
            map cmd+right send_text application \\x05
            map cmd+k send_text all secret words
            """, home + "/.config/kitty/kitty.conf")
        let app = try #require(ImportKitty.detect(home: home, applications: []).first)
        let plan = ImportKitty.plan(for: app, home: home, fonts: testFonts)
        #expect(rows(plan) == ["terminal.deleteToLineStart ⌘⌫", "terminal.wordLeft ⌥←"])
        #expect(!"\(plan)".contains("secret words"))
    }

    @Test func alacritty() throws {
        let home = try root("al")
        defer { try? fm.removeItem(atPath: home) }
        try write("""
            [[keyboard.bindings]]
            key = "Back"
            mods = "Command"
            chars = "\\u0015"

            [[keyboard.bindings]]
            key = "Left"
            mods = "Alt"
            chars = "\\u001bb"

            [[keyboard.bindings]]
            key = "K"
            mods = "Command"
            chars = "top secret"
            """, home + "/.config/alacritty/alacritty.toml")
        let app = try #require(ImportAlacritty.detect(home: home, applications: []).first)
        let plan = ImportAlacritty.plan(for: app, home: home, fonts: testFonts)
        #expect(rows(plan) == ["terminal.deleteToLineStart ⌘⌫", "terminal.wordLeft ⌥←"])
        #expect(!"\(plan)".contains("top secret"))
    }

    @Test func wezTerm() throws {
        let home = try root("wz")
        defer { try? fm.removeItem(atPath: home) }
        try write("""
            local wezterm = require 'wezterm'
            local act = wezterm.action
            return {
              keys = {
                { key = 'Backspace', mods = 'CMD', action = act.SendString '\\x15' },
                { key = 'LeftArrow', mods = 'OPT', action = act.SendString '\\27b' },
                { key = 'k', mods = 'CMD', action = act.SendString 'secret stuff' },
              },
            }
            """, home + "/.wezterm.lua")
        let app = try #require(ImportWezTerm.detect(home: home, applications: []).first)
        let plan = ImportWezTerm.plan(for: app, home: home, fonts: testFonts)
        #expect(rows(plan) == ["terminal.deleteToLineStart ⌘⌫", "terminal.wordLeft ⌥←"])
        #expect(!"\(plan)".contains("secret stuff"))
    }

    // MARK: settling

    @Test func settlesAgainstTheTerminalsOwnKeys() {
        var current: [String: KeyChord?] = [:]
        for command in TerminalTextEditing.commands { current[command.id] = .some(command.chord) }
        current["undo:"] = .some(KeyChord(key: "z", command: true))
        let plan = ImportPlan(preset: .nextTerm, shortcuts: [
            ImportShortcuts.row("terminal.deleteToLineStart", cmdDelete, source: "same as now"),
            ImportShortcuts.row("terminal.lineStart", KeyChord(key: "\u{F702}", command: true, shift: true), source: "moved"),
            ImportShortcuts.row("terminal.undo", KeyChord(key: "z", command: true), source: "on a menu key"),
        ]).settlingShortcuts(current: current)
        #expect(plan.shortcuts.map(\.source) == ["moved", "on a menu key"])
        #expect(plan.shortcuts[0].ticked && plan.shortcuts[0].title == "Move to Line Start")
        // ⌘Z is Undo's, which a terminal command doesn't take unasked: shown unticked, naming it.
        #expect(!plan.shortcuts[1].ticked && plan.shortcuts[1].note?.contains("Undo") == true)
    }
}
