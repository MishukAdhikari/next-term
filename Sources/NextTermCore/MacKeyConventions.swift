import Foundation

/// The keys a shortcut recorder must know about on a Mac (plan R28): the ones macOS keeps for itself, which never reach
/// an app however a command is set (refused, with the reason), and the ones every Mac app gives the same command, which a
/// user can still take after a warning naming what loses it.
public enum MacKeyConventions {
    /// Why macOS never lets `chord` reach Next Term (what it keeps it for, as the importer names it), or nil when it can.
    public static func systemReason(_ chord: KeyChord) -> String? {
        ImportShortcuts.macOSKeys[chord]
    }

    /// A key every Mac app gives the same command: what it does there, and the Next Term command that has it (by its id,
    /// as KeyboardShortcuts.id(of:) gives it).
    public struct Standard: Equatable, Sendable {
        public let name: String
        public let owner: String
    }

    public static func standard(_ chord: KeyChord) -> Standard? {
        standards[chord]
    }

    private static let standards: [KeyChord: Standard] = {
        let cmd = { (key: String) in KeyChord(key: key, command: true) }
        let shiftCmd = { (key: String) in KeyChord(key: key, command: true, shift: true) }
        let optCmd = { (key: String) in KeyChord(key: key, command: true, option: true) }
        return [
            cmd("q"): Standard(name: "Quit", owner: "terminate:"),
            cmd("w"): Standard(name: "Close", owner: "closeTab:"),
            cmd("h"): Standard(name: "Hide", owner: "hide:"),
            optCmd("h"): Standard(name: "Hide Others", owner: "hideOtherApplications:"),
            cmd("m"): Standard(name: "Minimize", owner: "performMiniaturize:"),
            cmd(","): Standard(name: "Settings", owner: "showSettings:"),
            cmd("n"): Standard(name: "New", owner: "newWindow:"),
            cmd("o"): Standard(name: "Open", owner: "openProjectPanel:"),
            cmd("s"): Standard(name: "Save", owner: "saveDocument:"),
            cmd("z"): Standard(name: "Undo", owner: "undo:"),
            shiftCmd("z"): Standard(name: "Redo", owner: "redo:"),
            cmd("x"): Standard(name: "Cut", owner: "cut:"),
            cmd("c"): Standard(name: "Copy", owner: "copy:"),
            cmd("v"): Standard(name: "Paste", owner: "paste:"),
            cmd("a"): Standard(name: "Select All", owner: "selectAll:"),
            cmd("f"): Standard(name: "Find", owner: "performFindPanelAction:#1"),
            cmd("g"): Standard(name: "Find Next", owner: "performFindPanelAction:#2"),
            shiftCmd("g"): Standard(name: "Find Previous", owner: "performFindPanelAction:#3"),
            KeyChord(key: "f", command: true, control: true): Standard(name: "Enter Full Screen", owner: "toggleFullScreen:"),
        ]
    }()

    /// The warning before `id` takes a standard Mac key from the command that has it in every Mac app: nil when the key
    /// is no standard one, `id` is that command, or the two can share it (a part's own key, as the branch popup's ⌘C).
    public static func standardWarning(_ chord: KeyChord, for id: String) -> Standard? {
        guard let standard = standards[chord], standard.owner != id, !KeyBindings.canShareKey(id, standard.owner) else { return nil }
        return standard
    }

    /// ⌘. means Cancel on a Mac: a recorder treats it as Escape, never as a shortcut.
    public static func cancels(_ chord: KeyChord) -> Bool {
        chord == KeyChord(key: ".", command: true)
    }
}
