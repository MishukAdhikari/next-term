import AppKit
import NextTermCore

/// File and Window keys pressed in a panel over a project window (R16): Go to File, Go to Anything, the branch popup,
/// Find in Files, an approval. A panel never becomes main, so AppKit hands a nil-targeted menu command it doesn't answer
/// itself to the project window behind it: ⌘T opened a tab there, ⌘D split its terminal, ⌘1 switched its tab, out of
/// sight behind the panel the user is looking at. Here such a key goes to the panel first, and beeps when the panel
/// doesn't take it; the project window is never touched from a panel. ⌘W and ⇧⌘W are File › Close Tab and Close
/// Window's, which close the panel itself (CommandW), and are left to them, as is a palette's own key.
@MainActor
enum PanelWindowKeys {
    private static var installed = false
    /// Commands left to their own handling: ⌘W and ⇧⌘W close what is in front; a palette's own key shows it again
    /// (Go to File's ⌘P over Go to File).
    static let leftAlone: Set<String> = ["closeTab:", "closeWindow:", "goToFile:", "goToAnything:", "goToHeading:"]

    /// Once, at launch.
    static func install() {
        guard !installed else { return }
        installed = true
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { (event: NSEvent) -> NSEvent? in
            MainActor.assumeIsolated { handle(event) ? nil : event }
        }
    }

    /// True: `event` was a File or Window key pressed in a panel over a project window, and the panel took it or it beeped.
    static func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let key = NSApp.keyWindow, let main = NSApp.mainWindow, key !== main,
              key.sheetParent == nil, !(key is NSSavePanel), main.windowController is TerminalWindowController,
              let item = projectItem(for: event), let action = item.action,
              !leftAlone.contains(NSStringFromSelector(action)),
              lands(NSApp.target(forAction: action, to: item.target, from: item), in: main) else { return false }
        if key.performKeyEquivalent(with: event) { return true } // the panel's own use of the key
        NSSound.beep()
        return true
    }

    /// The File or Window menu item `event` presses, if any.
    static func projectItem(for event: NSEvent) -> NSMenuItem? {
        guard let chord = KeyboardShortcuts.chord(from: event), let menu = NSApp.mainMenu else { return nil }
        for title in ["File", "Window"] {
            if let submenu = menu.item(withTitle: title)?.submenu, let item = find(chord, in: submenu) { return item }
        }
        return nil
    }

    private static func find(_ chord: KeyChord, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if let submenu = item.submenu {
                if let found = find(chord, in: submenu) { return found }
                continue
            }
            guard item.action != nil, var own = KeyboardShortcuts.chord(of: item) else { continue }
            // A capital letter in a menu's key is ⇧ with it.
            if own.key.count == 1, own.key != own.key.lowercased() { own = KeyChord(key: own.key.lowercased(), command: own.command, shift: true,
                                                                                      option: own.option, control: own.control) }
            if own == chord { return item }
        }
        return nil
    }

    /// Whether the menu's target is the project window `main`, or something in it.
    private static func lands(_ target: Any?, in main: NSWindow) -> Bool {
        guard let target = target as AnyObject? else { return false }
        if target === main || target === main.windowController || target === main.delegate { return true }
        if let view = target as? NSView { return view.window === main }
        if let controller = target as? NSViewController { return controller.isViewLoaded && controller.view.window === main }
        return false
    }
}
