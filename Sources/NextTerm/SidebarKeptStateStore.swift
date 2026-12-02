import Foundation
import NextTermCore

/// Each project's sidebar as the person left it (SidebarKeptState), in the user's defaults: the groups they closed and
/// the folders they opened. The sidebar writes it a moment after the person opens or closes something, and as its window
/// closes and at the quit; a project the sidebar opens without a memory of its own reads it.
enum SidebarKeptStateStore {
    static var defaults: UserDefaults { .standard }

    /// Kept and read: always, except in a self-test, whose other parts expect every project to open as a new one, until
    /// its own part turns it on.
    static var isOn: Bool { !SelfTest.isRequested || testIsOn }
    static var testIsOn = false

    static func load() -> SidebarKeptState {
        SidebarKeptState(propertyList: defaults.dictionary(forKey: SidebarKeptState.key))
    }

    static func entry(for project: String) -> SidebarKeptState.Entry? {
        guard isOn else { return nil }
        return load().entry(for: project)
    }

    /// `project`'s entry changed by `change`. Nothing is pruned for folders that are gone: the disk is never asked.
    static func update(_ project: String, _ change: (inout SidebarKeptState.Entry) -> Void) {
        guard isOn else { return }
        let kept = load().updating(project, now: Date().timeIntervalSince1970, change)
        defaults.set(kept.propertyList, forKey: SidebarKeptState.key)
    }
}
