import AppKit
import NextTermCore

/// Each project's window as the user left it (ProjectLayouts), in the user's defaults: its frame and screen, its sidebar's
/// width and the editor's share. A project window writes it as it is moved, resized or dragged, as it closes and at the
/// quit; a window opened for the project reads it, so the project comes back at that size whichever way it is opened.
enum ProjectLayoutStore {
    static var defaults: UserDefaults { .standard }

    /// Kept and read: always, except in a self-test, whose other parts check the widths shared by every window, until its
    /// own part turns it on.
    static var isOn: Bool { !SelfTest.isRequested || testIsOn }
    static var testIsOn = false

    static func load() -> ProjectLayouts {
        ProjectLayouts(propertyList: defaults.dictionary(forKey: ProjectLayouts.key))
    }

    static func entry(for project: String?) -> ProjectLayouts.Entry? {
        guard let project, isOn else { return nil }
        return load().entry(for: project)
    }

    /// `project`'s entry changed by `change`. Nothing is pruned here: a project on a disk that is unplugged keeps its
    /// layout for when the disk is back, a stalled network share never holds up a window drag, and the least recently
    /// set past `ProjectLayouts.limit` go anyway.
    static func update(_ project: String, _ change: (inout ProjectLayouts.Entry) -> Void) {
        guard isOn else { return }
        let kept = load().updating(project, now: Date().timeIntervalSince1970, change)
        defaults.set(kept.propertyList, forKey: ProjectLayouts.key)
    }

    /// The screens there are now, the main one first, by name with the part windows may use.
    static var screens: [WindowPlacement.Screen] {
        NSScreen.screens.map { (screen: NSScreen) -> WindowPlacement.Screen in
            WindowPlacement.Screen(name: screen.localizedName, visible: screen.visibleFrame)
        }
    }

    /// Where `project`'s window opens: its saved frame on its screen, brought onto it whole. Nil with none saved.
    static func frame(for project: String?) -> NSRect? {
        guard let saved = entry(for: project), let frame = saved.frame else { return nil }
        return WindowPlacement.placed(frame, screen: saved.screen, screens: screens, minimum: TerminalWindowController.minimumSize)
    }
}
