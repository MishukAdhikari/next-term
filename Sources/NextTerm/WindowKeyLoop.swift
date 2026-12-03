import AppKit
import NextTermCore

/// Tab and Shift-Tab in a project window, from a view that passes them on (a read-only text view such as a Markdown
/// preview or a diff, a find bar's field, a list): the next or previous view that takes the keyboard, the project
/// sidebar's file tree first in the loop, as a Mac window's key-view loop runs. A terminal (Tab goes to the shell), the
/// code editor (Tab indents), the chat's composer and conversation, and any text view that takes Tab as text keep their
/// own Tab and never come here. The tree reached this way passes Tab and Shift-Tab on along the loop; reached by View ›
/// Focus Project Sidebar (⇧⌘E), Tab still gives the keyboard back where it came from.
@MainActor
enum WindowKeyLoop {
    /// What the loop visits in `window`, in order: the file tree first (when it shows and has rows), then every other view
    /// that takes the keyboard and shows, rows top to bottom, each leading to trailing.
    static func stops(in window: NSWindow) -> [NSView] {
        guard let content = window.contentView else { return [] }
        let tree: SidebarOutlineView? = (window.windowController as? TerminalWindowController)?.sidebar.loopableTree
        let sidebar: NSView? = (window.windowController as? TerminalWindowController)?.sidebar
        var found: [NSView] = []
        var queue: [NSView] = [content]
        while let view = queue.popLast() {
            if view.isHiddenOrHasHiddenAncestor { continue }
            if let sidebar, view === sidebar { continue }
            if view !== content, isStop(view) { found.append(view) }
            // A stop's insides are its own (a text view's, a list's rows, a field's editor).
            if view !== content, found.last === view { continue }
            queue.append(contentsOf: view.subviews.reversed())
        }
        let frames: [CGRect] = found.map { (view: NSView) -> CGRect in view.convert(view.bounds, to: nil) }
        let ordered: [NSView] = DialogKeyOrder.order(frames).map { found[$0] }
        if let tree { return [tree] + ordered }
        return ordered
    }

    private static func isStop(_ view: NSView) -> Bool {
        guard view.bounds.width > 2, view.bounds.height > 2, view.alphaValue > 0.01 else { return false }
        if let text = view as? NSTextView, text.isFieldEditor { return false }
        return view.acceptsFirstResponder && view.canBecomeKeyView
    }

    /// The stop the keyboard is at: the view that has it, or holds the one that has it (a field's editor counts as its
    /// field).
    private static func current(in window: NSWindow, among stops: [NSView], from start: NSView?) -> Int? {
        guard var responder = start ?? (window.firstResponder as? NSView) else { return nil }
        if let text = responder as? NSTextView, text.isFieldEditor, let field = text.delegate as? NSView { responder = field }
        return stops.firstIndex { (stop: NSView) -> Bool in stop === responder || responder.isDescendant(of: stop) }
    }

    /// Moves the keyboard one stop on from `start` (or from what has it); false when there is nowhere to go.
    static func move(in window: NSWindow, from start: NSView?, forward: Bool) -> Bool {
        let all = stops(in: window)
        let here = current(in: window, among: all, from: start)
        var index = here
        // A stop that won't take the keyboard is passed over, once round at most.
        for _ in 0..<all.count {
            guard let next = DialogKeyOrder.next(from: index, count: all.count, forward: forward) else { return false }
            index = next
            if next == here { return false }
            let stop = all[next]
            if let tree = stop as? SidebarOutlineView, let sidebar = tree.files {
                if sidebar.takeKeyboard(fromLoop: true) { return true }
                continue
            }
            if window.makeFirstResponder(stop) { return true }
        }
        return false
    }
}
