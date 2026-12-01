import AppKit

/// ⌘Z in a terminal (R15). A shell has no undo, and the window's undo manager holds what was done in the sidebar, Find in
/// Files or a diff, minutes ago and out of sight: ⌘Z here never reaches it. It does one thing: while a notice at the
/// bottom of this window offers Undo (a branch deleted, a commit, a rollback), it presses that, as named in Edit › Undo
/// (R14). Otherwise Undo and Redo are off while a terminal has the keyboard.
extension NextTermView {
    @objc func undo(_ sender: Any?) {
        if !GitToast.pressUndo(in: window) { NSSound.beep() }
    }

    @objc func redo(_ sender: Any?) {
        NSSound.beep()
    }

    /// Edit › Undo and Redo while a terminal has the keyboard (NextTermView.validateUserInterfaceItem).
    func validateUndo(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        switch item.action {
        case #selector(undo(_:)):
            let offered = GitToast.offersUndo(in: window)
            (item as? NSMenuItem)?.title = offered ? GitToast.offeredUndoTitle : "Undo"
            return offered
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = "Redo"
            return false
        default:
            return nil
        }
    }
}
