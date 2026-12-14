import AppKit
import ObjectiveC

/// A window of Next Term's own with no close box of its own that ⌘W closes all the same (Go to File, the branch popup):
/// its window's delegate, its window controller or the window itself says how.
@MainActor
protocol ClosesOnCommandW: AnyObject {
    func closeForCommandW()
}

/// ⌘W, File › Close Tab, closes what is in front, innermost first, as in any Mac app:
/// 1. an open popover (Agent Peek, a review note, Secrets' reveal): its Done when it has one, else it closes;
/// 2. a sheet (Rename Project, a commit, an alert): its Cancel, as Escape does. Save and Open panels are AppKit's own and
///    are left alone;
/// 3. a window or panel of Next Term's own (Settings, Skills, Find in Files, an approval, Go to Anything, Go to File),
///    or Quick Look on the file tree's files, which floats in front without the keyboard: it closes, through its close
///    box when it has one;
/// 4. only with the project window itself in front does it close the project's tab, file or pane
///    (TerminalWindowController.closeTab).
/// Panels, sheets and popovers become key but never main, so AppKit hands ⌘W to the project window behind them: its
/// closeTab asks here first, as AppDelegate's does when no project window is open.
@MainActor
enum CommandW {
    enum Target {
        case popover(NSPopover)
        case sheet(NSWindow)
        case window(NSWindow)
    }

    // MARK: popovers shown

    /// AppKit has no list of the popovers on screen: every one shown is noted here, the latest last, with the window
    /// that had the keyboard when it opened (a popover that never takes the keyboard belongs to it).
    private final class Shown {
        weak var popover: NSPopover?
        weak var owner: NSWindow?
        init(_ popover: NSPopover, owner: NSWindow?) {
            self.popover = popover
            self.owner = owner
        }
    }

    private final class Tracker: NSObject {
        @objc func didShow(_ note: Notification) {
            guard let popover = note.object as? NSPopover else { return }
            MainActor.assumeIsolated { CommandW.noteShown(popover) }
        }

        @objc func didClose(_ note: Notification) {
            guard let popover = note.object as? NSPopover else { return }
            MainActor.assumeIsolated { CommandW.noteClosed(popover) }
        }
    }

    private static var shown: [Shown] = []
    private static var tracker: Tracker?

    /// Once, at launch: from then on every popover shown is known.
    static func start() {
        guard tracker == nil else { return }
        let tracker = Tracker()
        self.tracker = tracker
        NotificationCenter.default.addObserver(tracker, selector: #selector(Tracker.didShow(_:)), name: NSPopover.didShowNotification, object: nil)
        NotificationCenter.default.addObserver(tracker, selector: #selector(Tracker.didClose(_:)), name: NSPopover.didCloseNotification, object: nil)
    }

    private static func noteShown(_ popover: NSPopover) {
        shown.removeAll { $0.popover == nil || $0.popover === popover }
        let own = popover.contentViewController?.view.window
        let key = NSApp.keyWindow
        shown.append(Shown(popover, owner: key === own ? nil : key))
    }

    private static func noteClosed(_ popover: NSPopover) {
        shown.removeAll { $0.popover == nil || $0.popover === popover }
    }

    // MARK: what ⌘W closes

    /// What ⌘W closes before a project's own tab, file or pane; nil when the project window itself (or nothing) is in
    /// front, or when what is in front is AppKit's own (a Save or Open panel).
    static func target(project: NSWindow?) -> Target? {
        guard let key = NSApp.keyWindow else { return nil }
        let open: [Shown] = shown.filter { $0.popover?.isShown == true }
        func window(_ entry: Shown) -> NSWindow? { entry.popover?.contentViewController?.view.window }
        if let entry = open.last(where: { window($0) === key }) ?? open.last(where: { window($0)?.parent === key || $0.owner === key }),
           let popover = entry.popover {
            return .popover(popover)
        }
        if key.sheetParent != nil { return key is NSSavePanel ? nil : .sheet(key) }
        if key === project {
            // Quick Look on the tree's files floats in front without taking the keyboard: it closes first.
            if let panel = SidebarQuickLook.shared.panel(over: key) { return .window(panel) }
            return nil
        }
        return .window(key)
    }

    /// ⌘W from the menu: closes what `target` names. False only when there is nothing in front but `project` itself,
    /// so its own tab, file or pane is what closes. Something that won't close (a Save panel, a download's progress)
    /// beeps, and nothing behind it closes.
    @discardableResult
    static func closeFront(_ sender: Any?, project: NSWindow?) -> Bool {
        guard let key = NSApp.keyWindow else { return false }
        guard let target = target(project: project) else {
            if key === project { return false }
            NSSound.beep() // AppKit's own Save or Open panel: its buttons answer it
            return true
        }
        switch target {
        case let .popover(popover): close(popover)
        case let .sheet(sheet): if !escape(sheet) { NSSound.beep() }
        case let .window(window): close(window, sender)
        }
        return true
    }

    /// A popover: its Escape button (Secrets' Done), else it closes; its delegate tidies up as for a click outside.
    static func close(_ popover: NSPopover) {
        if let view = popover.contentViewController?.view, let done = escapeButton(in: view) { done.performClick(nil) }
        if popover.isShown { popover.performClose(nil) }
    }

    /// File › Close Window (⇧⌘W) and ⌘W with a window or panel of Next Term's own in front: it closes. Its own way first
    /// (ClosesOnCommandW), then its close box (an approval's counts as Decline, as a click on it does), then what Escape
    /// does; a window with none of these (a download's progress) beeps.
    static func close(_ window: NSWindow, _ sender: Any?) {
        if window === SidebarQuickLook.shared.openPanel { return SidebarQuickLook.shared.close() }
        if let own = (window as? ClosesOnCommandW) ?? (window.delegate as? ClosesOnCommandW) ?? (window.windowController as? ClosesOnCommandW) {
            return own.closeForCommandW()
        }
        if window.styleMask.contains(.closable) { return window.performClose(sender) }
        if !escape(window) { NSSound.beep() }
    }

    // MARK: Escape

    private static func escapeEvent(_ window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                         isARepeat: false, keyCode: 53)
    }

    private static func escapeButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.keyEquivalent == "\u{1b}", button.isEnabled, !button.isHidden { return button }
        for sub in view.subviews { if let found = escapeButton(in: sub) { return found } }
        return nil
    }

    /// A choice titled Cancel, for a dialog whose Cancel holds Return rather than Escape (one that destroys something,
    /// where Return must not press the destructive choice): Escape still presses it there, and so does ⌘W.
    private static func cancelButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Cancel", button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
            return button
        }
        for sub in view.subviews { if let found = cancelButton(in: sub) { return found } }
        return nil
    }

    /// What Escape does in `window`, without a key typed: its Escape button (a sheet's Cancel, an alert's Cancel), else
    /// its choice titled Cancel when no button holds Escape (a destructive alert whose Cancel holds Return), else
    /// its search field's own Escape (Go to File closes), else a cancelOperation Next Term wrote along its responder
    /// chain (the layout picker's Skip). Never AppKit's own cancelOperation: in a text view that is word completion.
    /// False when the window has none of these.
    static func escape(_ window: NSWindow) -> Bool {
        if let esc = escapeEvent(window), window.performKeyEquivalent(with: esc) { return true }
        if let view = window.contentView, escapeButton(in: view) == nil, let cancel = cancelButton(in: view) {
            cancel.performClick(nil)
            return true
        }
        let cancel = #selector(NSResponder.cancelOperation(_:))
        if let field = window.firstResponder as? NSTextView, field.isFieldEditor,
           field.delegate?.textView?(field, doCommandBy: cancel) == true {
            return true
        }
        var responder: NSResponder? = window.firstResponder
        var seen: [ObjectIdentifier] = []
        while let current = responder {
            seen.append(ObjectIdentifier(current))
            if ownCancel(current) { current.perform(cancel, with: nil); return true }
            responder = current.nextResponder
        }
        for other in [window.delegate as AnyObject?, window.windowController as AnyObject?] {
            guard let other = other as? NSObject, !seen.contains(ObjectIdentifier(other)), ownCancel(other) else { continue }
            other.perform(cancel, with: nil)
            return true
        }
        return false
    }

    /// Whether `object`'s class, or one of Next Term's classes it comes from, wrote its own cancelOperation: AppKit's
    /// classes come from another bundle.
    private static func ownCancel(_ object: NSObject) -> Bool {
        let cancel = #selector(NSResponder.cancelOperation(_:))
        let own: AnyClass = type(of: object)
        var base: AnyClass? = own
        while let current = base, Bundle(for: current) == Bundle.main { base = class_getSuperclass(current) }
        guard let appKit = base, appKit !== own else { return false } // AppKit's own (a plain window or panel): never
        return object.responds(to: cancel) && class_getMethodImplementation(own, cancel) != class_getMethodImplementation(appKit, cancel)
    }
}

// The popups over a project window with no close box: ⌘W closes them as Escape on an empty search does.
extension GoToFileController: ClosesOnCommandW { func closeForCommandW() { close() } }
extension GoToHeadingController: ClosesOnCommandW { func closeForCommandW() { close() } }
extension SessionsPanelController: ClosesOnCommandW { func closeForCommandW() { close() } }
extension BranchPopupController: ClosesOnCommandW { func closeForCommandW() { close() } }
extension GoToAnythingPanel: ClosesOnCommandW { func closeForCommandW() { close() } }
