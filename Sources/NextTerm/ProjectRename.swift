import AppKit
import NextTermCore

// Rename Project… (the project's own row in the tree): the name a project shows in Next Term, kept by ProjectNames. Every
// place that names a project reads it there; this tells the open ones it changed.

extension AppDelegate {
    /// `path`'s project has a new name, or its folder's again: its windows' titles, tabs and column rows, their trees'
    /// top rows, and the Welcome window's list show it.
    func projectNameChanged(_ path: String) {
        let key = canonicalPath(path)
        for controller in controllers where !controller.hasClosed && controller.project.map(canonicalPath) == key {
            controller.projectNameChanged()
            indexed(controller)
        }
        for controller in controllers where controller.sidebar.root?.path == key {
            controller.sidebar.showProjectName()
            // A window with no project of its own is named by the project its tab is in.
            if controller.project == nil {
                controller.updateTitle()
                indexed(controller)
            }
        }
        if welcome?.window?.isVisible == true { welcome?.reloadProjects() }
    }

    /// File › New File with no window in front (the Welcome window's, or none): a new window, as ⌘N opens one, with
    /// the Untitled tab in it.
    @objc func newUntitledFile(_ sender: Any?) {
        let controller = openWindow(directory: newWindowDirectory)
        controller.editorArea.newUntitled()
    }
}

extension TerminalWindowController {
    /// File › New File: an "Untitled" tab in this window's editor, named when it is first saved.
    @objc func newUntitledFile(_ sender: Any?) {
        editorArea.newUntitled()
    }
}
