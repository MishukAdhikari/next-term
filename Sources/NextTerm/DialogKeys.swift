import AppKit
import NextTermCore

/// Tab and Shift-Tab move through a dialog's buttons and fields, and Return or Space press the button Tab reached, with
/// macOS's Keyboard navigation (Full Keyboard Access) off, as it is by default. Without it AppKit's Tab reaches only text
/// fields, so in an alert with no field Tab did nothing. Every NSAlert, sheet, modal window and Next Term's own dialogs
/// and panels (the approval panels, Welcome, the update and import windows, popovers) take part; a project window, a
/// terminal, a code editor, a text view that takes Tab itself and the system's own panels (Open, Save, Colors, Fonts, and
/// the sheets over them) never do.
///
/// A button can't take the keyboard with Keyboard navigation off, so the one Tab reaches is focused virtually: the
/// keyboard leaves any field, the button is scrolled into view, a focus ring is drawn around it over the window's
/// content, VoiceOver is told its name, and Return or Space press it. While it is reached the window's default button
/// gives up its Return (and its blue), so what Return does and what the dialog shows agree. A segmented control is
/// reached the same way, and Left and Right choose its segment. A field Tab reaches takes the keyboard as usual. With
/// nothing reached, Return presses the window's default button as before, and Escape its Cancel. A click, the keyboard
/// going into a field or view by any way, the window losing the keyboard or the dialog ending forgets the button. With
/// Keyboard navigation on, AppKit moves the keyboard itself: Return presses the default button and Space the one with
/// the keyboard, as everywhere on the Mac. An input method composing keeps every key.
///
/// The approval panels never take the keyboard by themselves (a Return meant for another app must not answer them): a
/// click in one gives it the keyboard, and from there Tab works as anywhere. A Return there with nothing reached presses
/// nothing, so a Return meant for the terminal after a click to read the panel never answers it.
@MainActor
enum DialogKeys {
    /// Windows that take part although they are no sheet, modal window or titled panel: Welcome, the update window.
    private static let joined = NSHashTable<NSWindow>.weakObjects()
    /// Windows that never take part although they would.
    private static let leftOut = NSHashTable<NSWindow>.weakObjects()
    /// Panels that took the keyboard by a click (`clicked`), until they lose it.
    private static let keyedByClick = NSHashTable<NSWindow>.weakObjects()
    private static var installed = false

    /// The button (or segmented control) Tab reached, in its window.
    private(set) static weak var focused: NSControl?
    private static weak var focusWindow: NSWindow?
    /// The window's default button while another is reached: its Return is given back when the button is forgotten.
    private static weak var heldDefault: NSButton?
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
                guard let window = note.object as? NSWindow else { return }
                keyedByClick.remove(window)
                if window === focusWindow { clearFocus() }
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
    /// window, nor the panels that are lists typed into (completions, Go to Anything, Go to File), nor the system's own
    /// panels and the sheets over them (Go to Folder on an Open panel), which keep their own Tab.
    static func takesPart(_ window: NSWindow) -> Bool {
        if leftOut.contains(window) || window is TerminalWindow { return false }
        if window is GoToAnythingPanel || window is GoToFilePanel || window is CompletionPanel { return false }
        if isSystemPanel(window) || window.sheetParent.map(isSystemPanel) == true { return false }
        if joined.contains(window) || window.sheetParent != nil || NSApp.modalWindow === window { return true }
        if window is NSPanel, window.styleMask.contains(.titled) { return true }
        return NSStringFromClass(type(of: window)).contains("Popover")
    }

    /// Open and Save (NSOpenPanel is a save panel), Colors and Fonts.
    private static func isSystemPanel(_ window: NSWindow) -> Bool {
        window is NSSavePanel || window is NSColorPanel || window is NSFontPanel
    }

    /// A dialog that asks and waits: a sheet, the modal window or an alert, where Escape means Cancel.
    private static func asks(_ window: NSWindow) -> Bool {
        window.sheetParent != nil || NSApp.modalWindow === window || window.isSheet
    }

    // MARK: keys

    /// Whether the key was this one's to act on; false lets it go on as it would have.
    static func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window ?? NSApp.keyWindow, window.isKeyWindow, takesPart(window) else { return false }
        // An input method composing: Escape drops its candidate, Tab and Return end it, as in any field.
        if let input = window.firstResponder as? NSTextInputClient, input.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if focusWindow !== window { clearFocus() }
        // The keyboard went into a field or view since Tab reached the button (Cmd-F to a search, a field's own key): the
        // button is forgotten, so Return and Space are that field's.
        if focused != nil, !holdsNothing(window) { clearFocus() }
        switch event.keyCode {
        case 48 where flags.isEmpty || flags == .shift: // Tab, Shift-Tab
            guard !keyboardNavigationOn, !typesTab(window.firstResponder) else { return false }
            return move(in: window, forward: flags.isEmpty)
        case 36, 76: // Return, Enter
            guard flags.isEmpty else { return false }
            if let button = focused as? NSButton, button.window === window { return press(button) }
            // A panel given the keyboard by a click, nothing reached: the Return was likely meant for the terminal.
            if keyedByClick.contains(window), holdsNothing(window) { return true }
            return false
        case 49 where flags.isEmpty: // Space
            guard let control = focused, control.window === window else { return false }
            if control is NSSegmentedControl { return true }
            return press(control)
        case 123 where flags.isEmpty, 124 where flags.isEmpty: // Left, Right on a segmented control reached
            guard let segments = focused as? NSSegmentedControl, segments.window === window else { return false }
            choose(in: segments, step: event.keyCode == 123 ? -1 : 1)
            return true
        case 53 where flags.isEmpty: // Escape
            clearFocus()
            return escape(in: window)
        default:
            return false
        }
    }

    /// No field or view has the keyboard in `window`: only the window itself, as `focus` leaves it.
    private static func holdsNothing(_ window: NSWindow) -> Bool {
        window.firstResponder == nil || window.firstResponder === window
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
        // Pressed, the button may stay (a checkbox, a disclosure): the ring stays with it, over anything the press added.
        // A window it closed takes the ring with it.
        if focused === control, window?.isVisible == true {
            ring?.needsDisplay = true
            DispatchQueue.main.async { raiseRing() }
        } else if window?.isVisible != true {
            clearFocus()
        }
        return true
    }

    /// The next enabled segment `step` away, chosen and sent, as a click on it would.
    private static func choose(in segments: NSSegmentedControl, step: Int) {
        var index = segments.selectedSegment
        repeat {
            index += step
        } while segments.segmentCount > 0 && (0..<segments.segmentCount).contains(index) && !segments.isEnabled(forSegment: index)
        guard (0..<segments.segmentCount).contains(index) else { return }
        segments.selectedSegment = index
        segments.sendAction(segments.action, to: segments.target)
        ring?.needsDisplay = true
        announce(segments, in: segments.window)
    }

    /// Escape in a sheet, alert or titled panel where no button holds Escape's key (AppKit then gives Escape to nothing):
    /// a Cancel that holds Return or no key, else the dialog's other safe answer (Not Now, Later, Keep…), else the OK or
    /// Done of one that just tells (DialogDefaults.escapeButton). Never a button that destroys something, nor a go-ahead.
    private static func escape(in window: NSWindow) -> Bool {
        guard asks(window) || (window is NSPanel && window.styleMask.contains(.titled)), let content = window.contentView else { return false }
        // A search field with text clears first (its own cancelOperation:); the next Escape answers the dialog (R2).
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate is NSSearchField, !editor.string.isEmpty {
            return false
        }
        let buttons: [NSButton] = allViews(in: content).compactMap { $0 as? NSButton }
            .filter { (button: NSButton) -> Bool in
                button.isEnabled && !button.isHiddenOrHasHiddenAncestor && !(button is NSPopUpButton) && isPushButton(button)
            }
        let chosen: Int? = DialogDefaults.escapeButton(titles: buttons.map(\.title),
                                                       holdsEscape: buttons.map { $0.keyEquivalent == "\u{1b}" },
                                                       destructive: buttons.map(\.hasDestructiveAction))
        guard let chosen else { return false }
        buttons[chosen].performClick(nil)
        return true
    }

    /// A button that answers (a push button, an alert's), never a checkbox or radio button (they show their state by
    /// their image) nor a disclosure.
    private static func isPushButton(_ button: NSButton) -> Bool {
        guard !button.title.isEmpty, let cell = button.cell as? NSButtonCell else { return false }
        return !cell.showsStateBy.contains(.contentsCellMask) && button.bezelStyle != .disclosure && button.bezelStyle != .pushDisclosure
    }

    // MARK: moving

    /// What Tab visits in `window`, in order: its buttons, segmented controls, fields, text views and lists that show and
    /// can be used.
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
        case let segments as NSSegmentedControl:
            return segments.isEnabled && segments.segmentCount > 0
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

    /// The keyboard to `view`: a button or segmented control is reached virtually (the ring), anything else takes the
    /// keyboard.
    static func focus(_ view: NSView, in window: NSWindow) {
        guard let control = view as? NSControl, control is NSButton || control is NSSegmentedControl else {
            clearFocus()
            window.makeFirstResponder(view)
            return
        }
        clearFocus() // the default held for the button before, given back
        window.makeFirstResponder(nil) // typing leaves the field
        focused = control
        focusWindow = window
        control.scrollToVisible(control.bounds)
        if let button = control as? NSButton { holdDefault(for: button, in: window) }
        showRing(around: control, in: window)
        NSAccessibility.post(element: control, notification: .focusedUIElementChanged)
        announce(control, in: window)
    }

    /// VoiceOver says what Tab reached: the button can't be the focused element while it can't take the keyboard.
    private static func announce(_ control: NSControl, in window: NSWindow?) {
        var name: String = control.accessibilityLabel() ?? ""
        if name.isEmpty, let button = control as? NSButton { name = button.title }
        let words: String
        if let segments = control as? NSSegmentedControl {
            let index = segments.selectedSegment
            let chosen: String = index >= 0 ? (segments.label(forSegment: index) ?? "") : ""
            words = [name, chosen, "segmented control"].filter { !$0.isEmpty }.joined(separator: ", ")
        } else {
            words = name.isEmpty ? "button" : "\(name), button"
        }
        NSAccessibility.post(element: window ?? control, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// While `button` is reached, the window's default button (another) gives up Return and its blue: Return presses the
    /// one with the ring.
    private static func holdDefault(for button: NSButton, in window: NSWindow) {
        guard let content = window.contentView else { return }
        let others: [NSButton] = allViews(in: content).compactMap { $0 as? NSButton }
        guard let current = others.first(where: { $0.keyEquivalent == "\r" }), current !== button else { return }
        current.keyEquivalent = ""
        heldDefault = current
    }

    static func clearFocus() {
        if let held = heldDefault, held.keyEquivalent.isEmpty { held.keyEquivalent = "\r" }
        heldDefault = nil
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

    /// The ring back on top of the content, where a view added since (a disclosure's details, a row) went above it.
    static func raiseRing() {
        guard let overlay = ring, let content = overlay.superview, content.subviews.last !== overlay else { return }
        overlay.removeFromSuperview()
        overlay.frame = content.bounds
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
        overlay.needsDisplay = true
    }

    // MARK: clicks

    private static func clicked(_ event: NSEvent) {
        guard let window = event.window else { return }
        if window === focusWindow { clearFocus() }
        // An approval panel never takes the keyboard by itself: a click in it gives it the keyboard, for Tab.
        if !window.isKeyWindow, window.canBecomeKey, takesPart(window), (window as? NSPanel)?.becomesKeyOnlyIfNeeded == true {
            DispatchQueue.main.async { [weak window] in
                guard let window, window.isVisible, !window.isKeyWindow else { return }
                window.makeKey()
                if window.isKeyWindow { keyedByClick.add(window) }
            }
        }
    }

    /// A panel the user went to on purpose (Go to Next Agent Needing You): as after a click in it, Tab reaches its buttons and
    /// a Return with nothing reached presses none of them.
    static func keyedByUser(_ window: NSWindow) {
        if window.isKeyWindow { keyedByClick.add(window) }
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
            if view is NSButton || view is NSTextField || view is NSSegmentedControl || view is NSTableView || view is FocusRingOverlay { continue }
            queue.append(contentsOf: view.subviews.reversed())
        }
        return found
    }
}

/// The ring around the button Tab reached, drawn over the window's content in the system's focus colour and the button's
/// own shape, cut to the part of a scroll view that shows and following its scrolling. It takes no clicks.
@MainActor
final class FocusRingOverlay: NSView {
    weak var target: NSControl? {
        didSet {
            let center = NotificationCenter.default
            if let old = oldValue { center.removeObserver(self, name: NSView.frameDidChangeNotification, object: old) }
            if let clip = watchedClip { center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
            watchedClip = nil
            guard let target else { return }
            target.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: target)
            if let clip = target.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
                watchedClip = clip
            }
        }
    }

    private weak var watchedClip: NSClipView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    /// The button moved (a disclosure opened above it): redrawn, and back on top of whatever was added.
    @objc private func moved() {
        needsDisplay = true
        DispatchQueue.main.async { DialogKeys.raiseRing() }
    }

    @objc private func scrolled() { needsDisplay = true }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let control = target, control.window === window, !control.isHiddenOrHasHiddenAncestor else { return }
        let rect = convert(control.bounds, from: control)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let clip = control.enclosingScrollView?.contentView {
            let shows = convert(clip.bounds, from: clip)
            guard shows.intersects(rect) else { return } // scrolled out of sight: no ring over what lies there
            NSBezierPath(rect: shows).addClip()
        }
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
