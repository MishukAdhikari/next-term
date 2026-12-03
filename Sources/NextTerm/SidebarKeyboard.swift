import AppKit
import NextTermCore
import Quartz

// The project sidebar from the keyboard: View › Focus Project Sidebar (⇧⌘E) gives the file tree the keyboard, keeping its
// selection; Escape (or Tab) there gives it back to where it came from. The tree is also the first stop of the window's
// Tab / Shift-Tab loop (WindowKeyLoop): reached that way, Tab and Shift-Tab go on along the loop. Once the tree has it, Finder's keys work: Space
// shows the selected files in Quick Look and closes it again, ↩ renames, ⌘↓ opens, ⌘⌫ moves to the Trash, typing a name
// selects its row, and View › Show Hidden Files (⇧⌘.) lists what the tree leaves out.

extension TerminalWindowController {
    /// View › Focus Project Sidebar: the sidebar comes back if hidden, and its tree takes the keyboard.
    @objc func focusProjectSidebar(_ sender: Any?) {
        guard let window else { return }
        let from = window.firstResponder
        if !isSidebarVisible { toggleProjectSidebar(nil) }
        guard sidebar.takeKeyboard(from: from) else { return NSSound.beep() }
    }

    /// Where the keyboard goes when the tree gives it back and nothing it can go back to had it before (the tree was
    /// clicked into, not reached by ⇧⌘E from a view): the tab in front (its chat when it shows one).
    func sidebarGaveKeyboardBack() {
        if let view = activeTab?.view { window?.makeFirstResponder(view) }
    }
}

extension ProjectSidebarView {
    /// The tree takes the keyboard, its selection kept (the file in front, else the first row): true when it took it.
    /// `from` is where the keyboard was, for Escape to go back to.
    @discardableResult
    func takeKeyboard(from: NSResponder?) -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor, !showsNoProject else { return false }
        keyboardCameFrom.from = Self.returnable(from, besides: self)
        keyboardCameFrom.byLoop = false
        if outline.selectedRow < 0, outline.numberOfRows > 0 {
            let first: Int = (0..<outline.numberOfRows).first { outline.item(atRow: $0) is FileNode } ?? 0
            outline.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        }
        guard window.makeFirstResponder(outline) else { return false }
        if outline.selectedRow >= 0 { outline.scrollRowToVisible(outline.selectedRow) }
        return true
    }

    /// The tree as a stop of the window's Tab loop: showing, with rows, in a window with a project.
    var loopableTree: SidebarOutlineView? {
        guard window != nil, !isHiddenOrHasHiddenAncestor, !showsNoProject, !outline.isHiddenOrHasHiddenAncestor,
              outline.numberOfRows > 0 else { return nil }
        return outline
    }

    /// The window's Tab loop reached the tree: it takes the keyboard as ⇧⌘E gives it, and Tab goes on along the loop.
    func takeKeyboard(fromLoop: Bool) -> Bool {
        guard takeKeyboard(from: nil) else { return false }
        keyboardCameFrom.byLoop = fromLoop
        return true
    }

    /// Tab or Shift-Tab in the tree: on along the window's loop when the loop brought the keyboard here, else back where
    /// it came from (as Escape).
    func tabOut(backwards: Bool) {
        if SidebarQuickLook.shared.isShown(for: outline) { SidebarQuickLook.shared.close() }
        guard keyboardCameFrom.byLoop, let window else { return giveKeyboardBack() }
        keyboardCameFrom.byLoop = false
        if !WindowKeyLoop.move(in: window, from: outline, forward: !backwards) { giveKeyboardBack() }
    }

    /// Escape in the tree: Quick Look first when it shows the tree's files (one press, one layer), then the keyboard back
    /// where it came from, or to the tab in front.
    func giveKeyboardBack() {
        if SidebarQuickLook.shared.isShown(for: outline) { return SidebarQuickLook.shared.close() }
        guard let window else { return }
        let back = keyboardCameFrom.from
        keyboardCameFrom.from = nil
        if let back, let view = back as? NSView, view.window === window, !view.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(back) { return }
        (window.windowController as? TerminalWindowController)?.sidebarGaveKeyboardBack()
    }

    /// Space: Quick Look on the selected files and folders, or closed again.
    func toggleQuickLook() {
        let urls: [URL] = selectedNodes.filter { $0 !== root }.map(\.url)
        SidebarQuickLook.shared.toggle(urls, for: outline)
    }

    /// The selection moved while Quick Look shows the tree's files: it shows the new one, as in Finder.
    func quickLookFollowSelection() {
        guard SidebarQuickLook.shared.isShown(for: outline) else { return }
        SidebarQuickLook.shared.update(selectedNodes.filter { $0 !== root }.map(\.url))
    }

    /// A responder Escape can go back to: in this window, outside the sidebar; a field's editor counts as its field.
    private static func returnable(_ responder: NSResponder?, besides sidebar: NSView) -> NSResponder? {
        var found = responder
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { found = field }
        if let view = found as? NSView, view.isDescendant(of: sidebar) { return nil }
        return found is NSView ? found : nil
    }
}

/// Where the keyboard was before the tree took it: kept weakly, per sidebar.
final class KeyboardOrigin {
    weak var from: NSResponder?
    /// The window's Tab loop gave the tree the keyboard (WindowKeyLoop): Tab goes on along it.
    var byLoop = false
}

/// Quick Look for the file tree: one panel for the app (QLPreviewPanel's), showing the selected files of the tree that
/// opened it. The panel comes forward without taking the keyboard, so the tree keeps it: ↑ ↓ move the selection and the
/// panel follows, Space or Escape closes it.
@MainActor
final class SidebarQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = SidebarQuickLook()
    private var urls: [URL] = []
    private weak var tree: NSOutlineView?

    func isShown(for tree: NSOutlineView) -> Bool {
        guard self.tree === tree, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else { return false }
        return panel.isVisible && panel.dataSource === self
    }

    func toggle(_ urls: [URL], for tree: NSOutlineView) {
        if isShown(for: tree) { return close() }
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return NSSound.beep() }
        self.urls = urls
        self.tree = tree
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.orderFront(nil)
    }

    func update(_ urls: [URL]) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }

    func close() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self else { return }
        panel.orderOut(nil)
        tree = nil
    }

    /// For the self-test: what the panel shows now, nil while it is closed.
    var shownURLs: [URL]? {
        guard let tree, isShown(for: tree) else { return nil }
        return urls
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] as NSURL : nil }
    }

    /// A key typed while the panel has the keyboard (after a click in it): the tree's arrows move the tree's selection,
    /// Space closes, as in Finder.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard let event, event.type == .keyDown, let tree else { return false }
            if event.charactersIgnoringModifiers == " " { close(); return true }
            guard [125, 126].contains(event.keyCode) else { return false }
            tree.keyDown(with: event)
            return true
        }
    }
}
