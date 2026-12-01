import AppKit
import NextTermCore

/// A list in Settings (and the Secrets window) that answers the keys a Mac list does once it has the keyboard: Return
/// runs the selected row's main action (what a double click does), ⌘⌫ its Delete, through the confirm its button has.
final class SettingsListTable: NSTableView {
    /// Return or Enter on a selected row.
    var onReturn: (() -> Void)?
    /// ⌘⌫ on a selected row.
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if selectedRow >= 0 {
            if flags.isEmpty, event.keyCode == 36 || event.keyCode == 76, let onReturn { return onReturn() }
            if flags == .command, event.keyCode == 51 || event.keyCode == 117, let onDelete { return onDelete() }
        }
        super.keyDown(with: event)
    }
}

/// The Settings window's content: the tab view the toolbar picks a section of, which takes the window's own keys before
/// the menus do. ⌘[ and ⌘] go to the section before and after (as System Settings' do), and Find… (⌘F, or the key
/// Settings gives it) goes to the section's search field: Settings has no text to find.
final class SettingsTabView: NSTabView {
    var onSection: ((_ step: Int) -> Void)?
    /// Find…: true when a search field took the keyboard.
    var onFind: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.isKeyWindow == true, window?.attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, let onSection {
            switch event.charactersIgnoringModifiers {
            case "[": onSection(-1); return true
            case "]": onSection(1); return true
            default: break
            }
        }
        if let chord = KeyboardShortcuts.chord(from: event), chord == SettingsKeys.findChord, let onFind, onFind() { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
enum SettingsKeys {
    /// Find…'s key now (⌘F, unless Settings gave it another).
    static var findChord: KeyChord? {
        let item = KeyboardShortcuts.shared.commands.first { $0.id == "performFindPanelAction:#1" }?.item
        return item.flatMap(KeyboardShortcuts.chord(of:))
    }

    /// The search field `view` shows, if any: the first one in sight.
    static func searchField(in view: NSView?) -> NSSearchField? {
        guard let view, !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let field = view as? NSSearchField, field.isEnabled { return field }
        for subview in view.subviews {
            if let found = searchField(in: subview) { return found }
        }
        return nil
    }

    /// The keyboard to `field`, its text selected; false without one.
    @discardableResult
    static func focus(_ field: NSSearchField?) -> Bool {
        guard let field, let window = field.window else { return false }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        return true
    }
}
