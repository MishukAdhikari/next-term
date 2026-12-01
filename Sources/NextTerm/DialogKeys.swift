import AppKit
import NextTermCore

/// Tab and Shift-Tab move through a dialog's buttons and fields, and Return or Space press the button Tab reached, with
/// macOS's Keyboard navigation (Full Keyboard Access) off, as it is by default. Without it AppKit's Tab reaches only text
/// fields, so in an alert with no field Tab did nothing. Every NSAlert, sheet, modal window and Next Term's own dialogs
/// and panels (the approval panels, Welcome, the update and import windows, popovers) take part; a project window, a
/// terminal, a code editor and a text view that takes Tab itself never do.
///
/// A button can't take the keyboard with Keyboard navigation off, so the one Tab reaches is focused virtually: the
/// keyboard leaves any field, a focus ring is drawn around the button over the window's content, and Return or Space
/// press it. A field Tab reaches takes the keyboard as usual. With nothing reached, Return presses the window's default
/// button as before, and Escape its Cancel. A click, the window losing the keyboard or the dialog ending forgets the
/// button. With Keyboard navigation on, AppKit moves the keyboard itself and Return here presses the button that has it.
///
/// The approval panels never take the keyboard by themselves (a Return meant for another app must not answer them): a
/// click in one gives it the keyboard, and from there Tab and Return work as anywhere.
@MainActor
enum DialogKeys {
    /// Windows that take part although they are no sheet, modal window or titled panel: Welcome, the update window.
    private static let joined = NSHashTable<NSWindow>.weakObjects()
    /// Windows that never take part although they would.
    private static let leftOut = NSHashTable<NSWindow>.weakObjects()
    private static var installed = false

    /// The button Tab reached, in its window.
    private(set) static weak var focused: NSControl?
    private static weak var focusWindow: NSWindow?
    private static var ring: FocusRingOverlay?

    #if DEBUG
    /// For the self-test: as with Keyboard navigation off, whatever the Mac's setting.
    static var actsAsIfKeyboardNavigationOff = false
    #endif

    /// Whether AppKit moves the keyboard to buttons itself (System Settings › Keyboard › Keyboard navigation).
    static var keyboardNavigationOn: Bool {
        #if DEBUG
        if actsAsIfKeyboardNavigationOff { return false }
        #endif
        return NSApp.isFullKeyboardAccessEnabled
    }

    static func join(_ window: NSWindow?) {
        guard let window else { return }
        joined.add(window)
    }

    static func leaveOut(_ window: NSWindow?) {
        guard let window else { return }
        leftOut.add(window)
    }

    /// Once, at launch: the keys, the clicks and the windows taking the keyboard, in every window of the app.
    static func install() {
        guard !installed else { return }
        installed = true
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { (event: NSEvent) -> NSEvent? in
            MainActor.assumeIsolated { handle(event) ? nil : event }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { (event: NSEvent) -> NSEvent? in
            MainActor.assumeIsolated { clicked(event) }
            return event
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { (note: Notification) in
            MainActor.assumeIsolated {
                if let window = note.object as? NSWindow, window === focusWindow { clearFocus() }
            }
        }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { (note: Notification) in
            MainActor.assumeIsolated {
                if let window = note.object as? NSWindow, takesPart(window) { keepReturnSafe(in: window) }
            }
        }
    }

    // MARK: which windows

    /// A dialog of the app's own: a sheet, the modal window, a titled panel, a popover or one that joined. Never a project
    /// window, nor the panels that are lists typed into (completions, Go to Anything, Go to File).
    static func takesPart(_ window: NSWindow) -> Bool {
        if leftOut.contains(window) || window is TerminalWindow { return false }
        if window is GoToAnythingPanel || window is GoToFilePanel || window is CompletionPanel { return false }
        if joined.contains(window) || window.sheetParent != nil || NSApp.modalWindow === window { return true }
        if window is NSPanel, window.styleMask.contains(.titled) { return true }
        return NSStringFromClass(type(of: window)).contains("Popover")
    }

    /// A dialog that asks and waits: a sheet, the modal window or an alert, where Escape means Cancel.
    private static func asks(_ window: NSWindow) -> Bool {
        window.sheetParent != nil || NSApp.modalWindow === window || window.isSheet
    }

    // MARK: keys

    /// Whether the key was this one's to act on; false lets it go on as it would have.
    static func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window ?? NSApp.keyWindow, window.isKeyWindow, takesPart(window) else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if focusWindow !== window { clearFocus() }
        switch event.keyCode {
        case 48 where flags.isEmpty || flags == .shift: // Tab, Shift-Tab
            guard !keyboardNavigationOn, !typesTab(window.firstResponder) else { return false }
            return move(in: window, forward: flags.isEmpty)
        case 36, 76: // Return, Enter
            guard flags.isEmpty else { return false }
            if let control = focused, control.window === window { return press(control) }
            if keyboardNavigationOn, let button = window.firstResponder as? NSButton, button.keyEquivalent != "\r",
               button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
                button.performClick(nil)
                return true
            }
            return false
        case 49 where flags.isEmpty: // Space
            guard let control = focused, control.window === window else { return false }
            return press(control)
        case 53 where flags.isEmpty: // Escape
            clearFocus()
            return escape(in: window)
        default:
            return false
        }
    }

    /// A text view that takes Tab as text (a commit message, a draft): Tab stays its own there.
    private static func typesTab(_ responder: NSResponder?) -> Bool {
        guard let text = responder as? NSTextView, !text.isFieldEditor, text.isEditable else { return false }
        return true
    }

    private static func press(_ control: NSControl) -> Bool {
        guard control.isEnabled, !control.isHiddenOrHasHiddenAncestor else { return false }
        let window = control.window
        control.performClick(nil)
        // Pressed, the button may stay (a checkbox, a disclosure): the ring stays with it. A window it closed takes the
        // ring with it.
        if focused === control, window?.isVisible == true { ring?.needsDisplay = true } else if window?.isVisible != true { clearFocus() }
        return true
    }

    /// Escape in a sheet or alert whose Cancel holds Return, or no key at all (so AppKit gives Escape to nothing): Cancel.
    private static func escape(in window: NSWindow) -> Bool {
        guard asks(window), let content = window.contentView else { return false }
        let buttons: [NSButton] = allViews(in: content).compactMap { $0 as? NSButton }
            .filter { (button: NSButton) -> Bool in button.isEnabled && !button.isHiddenOrHasHiddenAncestor }
        guard !buttons.contains(where: { $0.keyEquivalent == "\u{1b}" }),
              let cancel = buttons.first(where: { $0.title == "Cancel" }) else { return false }
        cancel.performClick(nil)
        return true
    }

    // MARK: moving

    /// What Tab visits in `window`, in order: its buttons, fields, text views and lists that show and can be used.
    static func stops(in window: NSWindow) -> [NSView] {
        guard let content = window.contentView else { return [] }
        let found: [NSView] = allViews(in: content).filter(isStop)
        let frames: [CGRect] = found.map { (view: NSView) -> CGRect in view.convert(view.bounds, to: nil) }
        return DialogKeyOrder.order(frames).map { found[$0] }
    }

    private static func isStop(_ view: NSView) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 2, view.bounds.height > 2, view.alphaValue > 0.01 else { return false }
        if view.identifier == skipIdentifier { return false }
        switch view {
        case let button as NSButton:
            return button.isEnabled && (button.action != nil || button is NSPopUpButton || !button.title.isEmpty || button.image != nil)
        case let field as NSTextField:
            return field.isEditable && field.isEnabled
        case let text as NSTextView:
            return text.isEditable && !text.isFieldEditor
        case let table as NSTableView:
            return table.numberOfRows > 0 && table.acceptsFirstResponder
        case is NSControl:
            return false
        default:
            // A view that opted in to the keyboard itself (an agent's question card).
            return view.acceptsFirstResponder && view.canBecomeKeyView
        }
    }

    /// A view Tab skips, as `NSView.identifier`: a disclosure's triangle, whose words are the stop.
    static let skipIdentifier = NSUserInterfaceItemIdentifier("DialogKeys.skip")

    /// The stop the keyboard is at in `window`: the button Tab reached, else the view that has the keyboard (a field's
    /// editor counts as its field).
    private static func current(in window: NSWindow, among stops: [NSView]) -> Int? {
        if let control = focused, control.window === window, let index = stops.firstIndex(where: { $0 === control }) { return index }
        guard var responder = window.firstResponder as? NSView else { return nil }
        if let text = responder as? NSTextView, text.isFieldEditor, let field = text.delegate as? NSView { responder = field }
        return stops.firstIndex { (stop: NSView) -> Bool in stop === responder || responder.isDescendant(of: stop) }
    }

    private static func move(in window: NSWindow, forward: Bool) -> Bool {
        let all = stops(in: window)
        guard let next = DialogKeyOrder.next(from: current(in: window, among: all), count: all.count, forward: forward) else { return false }
        focus(all[next], in: window)
        return true
    }

    /// The keyboard to `view`: a button is reached virtually (the ring), anything else takes the keyboard.
    static func focus(_ view: NSView, in window: NSWindow) {
        if let button = view as? NSButton {
            window.makeFirstResponder(nil) // typing leaves the field
            focused = button
            focusWindow = window
            showRing(around: button, in: window)
            NSAccessibility.post(element: button, notification: .focusedUIElementChanged)
        } else {
            clearFocus()
            window.makeFirstResponder(view)
        }
    }

    static func clearFocus() {
        focused = nil
        focusWindow = nil
        ring?.removeFromSuperview()
        ring = nil
    }

    private static func showRing(around control: NSControl, in window: NSWindow) {
        guard let content = window.contentView else { return }
        let overlay = ring ?? FocusRingOverlay()
        if overlay.superview !== content || content.subviews.last !== overlay {
            overlay.removeFromSuperview()
            overlay.frame = content.bounds
            overlay.autoresizingMask = [.width, .height]
            content.addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        overlay.target = control
        overlay.needsDisplay = true
        ring = overlay
    }

    // MARK: clicks

    private static func clicked(_ event: NSEvent) {
        guard let window = event.window else { return }
        if window === focusWindow { clearFocus() }
        // An approval panel never takes the keyboard by itself: a click in it gives it the keyboard, for Tab and Return.
        if !window.isKeyWindow, window.canBecomeKey, takesPart(window), (window as? NSPanel)?.becomesKeyOnlyIfNeeded == true {
            DispatchQueue.main.async { [weak window] in
                guard let window, window.isVisible, !window.isKeyWindow else { return }
                window.makeKey()
            }
        }
    }

    // MARK: Return's default

    /// Return never presses a button that destroys or loses something: it goes to Cancel (DialogDefaults). An alert made
    /// anywhere in the app keeps to it, whatever its maker set.
    static func keepReturnSafe(in window: NSWindow) {
        guard let content = window.contentView else { return }
        let buttons: [NSButton] = allViews(in: content).compactMap { $0 as? NSButton }
        guard let current = buttons.firstIndex(where: { $0.keyEquivalent == "\r" }), buttons[current].hasDestructiveAction else { return }
        let chosen = DialogDefaults.returnButton(current: current, titles: buttons.map(\.title), destructive: buttons.map(\.hasDestructiveAction))
        buttons[current].keyEquivalent = ""
        if let chosen { buttons[chosen].keyEquivalent = "\r" }
    }

    private static func allViews(in root: NSView) -> [NSView] {
        var found: [NSView] = []
        var queue: [NSView] = [root]
        while let view = queue.popLast() {
            if view !== root { found.append(view) }
            if view is NSButton || view is NSTextField || view is NSTableView || view is FocusRingOverlay { continue }
            queue.append(contentsOf: view.subviews.reversed())
        }
        return found
    }
}

/// The ring around the button Tab reached, drawn over the window's content in the system's focus colour and the button's
/// own shape. It takes no clicks.
@MainActor
final class FocusRingOverlay: NSView {
    weak var target: NSControl? {
        didSet {
            if let old = oldValue { NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: old) }
            if let target {
                target.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: target)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    @objc private func moved() { needsDisplay = true }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let control = target, control.window === window, !control.isHiddenOrHasHiddenAncestor else { return }
        let rect = convert(control.bounds, from: control)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSFocusRingPlacement.only.set()
        if Self.drawsOwnMask(control) {
            let transform = NSAffineTransform()
            let flips = control.isFlipped != isFlipped
            transform.translateX(by: rect.minX, yBy: flips ? rect.maxY : rect.minY)
            if flips { transform.scaleX(by: 1, yBy: -1) }
            transform.translateX(by: -control.bounds.minX, yBy: -control.bounds.minY)
            transform.concat()
            control.drawFocusRingMask()
        } else {
            let shape = rect.insetBy(dx: 1, dy: 1)
            NSBezierPath(roundedRect: shape, xRadius: min(6, shape.height / 2), yRadius: min(6, shape.height / 2)).fill()
        }
    }

    /// A bordered button (its bezel's shape) or one that draws its own: its mask; anything else a rounded box.
    private static func drawsOwnMask(_ control: NSControl) -> Bool {
        if control is PrimaryButton || control is LayoutCard || control is FillButton { return true }
        guard let button = control as? NSButton else { return false }
        return button.isBordered && !button.focusRingMaskBounds.isEmpty
    }
}

extension NSAlert {
    /// Return presses Cancel, never the choice that destroys or loses something; Escape still cancels (DialogKeys).
    func returnCancels() {
        for button in buttons where button.keyEquivalent == "\r" { button.keyEquivalent = "" }
        buttons.first { $0.title == "Cancel" }?.keyEquivalent = "\r"
    }
}
