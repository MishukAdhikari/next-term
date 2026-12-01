import AppKit
import NextTermCore

// The standard Mac menu commands a project window answers (plan R24, R27): File › Duplicate, Save As…, Revert To › Last
// Saved, Print… and Export as PDF… for what is in front, Rename Project…, and Window › Move Tab Left / Right.

extension TerminalWindowController {
    @objc func duplicateDocument(_ sender: Any?) { editorArea.duplicateActive() }
    @objc func saveDocumentAs(_ sender: Any?) { editorArea.saveActiveAs() }
    @objc func revertDocumentToSaved(_ sender: Any?) { editorArea.revertActive() }

    /// File › Print…: the file in front in the editor while the editor has the keyboard (its Markdown Preview, when that
    /// shows), else the terminal's text, scrollback and all. On paper: black on white, whatever the theme.
    @objc func printFront(_ sender: Any?) {
        guard let window, let content = printable() else { return NSSound.beep() }
        let operation = NSPrintOperation(view: Printing.page(content.text, info: Printing.info()), printInfo: Printing.info())
        operation.jobTitle = content.name
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// File › Export as PDF…: what Print… prints, saved as a PDF where you choose.
    @objc func exportFrontAsPDF(_ sender: Any?) {
        guard let window, let content = printable() else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.title = "Export “\(content.name)” as PDF"
        panel.nameFieldStringValue = ((content.name as NSString).deletingPathExtension.isEmpty ? content.name : (content.name as NSString).deletingPathExtension) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        if let folder = editorArea.activeEditor?.document.url.deletingLastPathComponent(), isEditorFocused,
           editorArea.activeEditor?.document.isUntitled == false {
            panel.directoryURL = folder
        }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Printing.writePDF(content.text, to: url, title: content.name)
        }
    }

    /// What Print… and Export as PDF… take: the editor's file while the editor has the keyboard, else the terminal in front.
    func printable() -> (name: String, text: NSAttributedString)? {
        if isEditorFocused, let editor = editorArea.activeEditor {
            if let reading = editor.reading, !reading.isHidden, let storage = reading.textView.textStorage, storage.length > 0 {
                return (editor.document.name, storage)
            }
            return (editor.document.name, NSAttributedString(string: editor.document.text))
        }
        guard let tab = activeTab else { return nil }
        let rows = tab.screenTail(1_000_000)
        guard !rows.isEmpty else { return nil }
        let title = window?.title ?? ""
        return (title.isEmpty ? "Terminal" : title, NSAttributedString(string: rows.joined(separator: "\n")))
    }

    /// File › Rename Project…, as the project's own row in the tree has it.
    @objc func renameProject(_ sender: Any?) { sidebar.renameProject() }

    /// Window › Move Tab Left / Right (⌃⇧⌘← / ⌃⇧⌘→): the tab in front one place along, among the editor's files while
    /// the editor has the keyboard and the terminal's tabs anywhere else, as ⌃Tab chooses. Pinned tabs stay first.
    @objc func moveTabLeft(_ sender: Any?) { moveFrontTab(by: -1) }
    @objc func moveTabRight(_ sender: Any?) { moveFrontTab(by: 1) }

    private func moveFrontTab(by delta: Int) {
        guard let (count, index) = frontTabPosition(), count > 1 else { return NSSound.beep() }
        let target = index + delta
        guard target >= 0, target < count else { return NSSound.beep() }
        if isEditorFocused {
            editorArea.tabBar(editorArea.tabBar, didMove: index, to: target)
        } else {
            tabBar(tabBar, didMove: index, to: target)
        }
    }

    /// The number of tabs in the area ⌃Tab would cycle, and which is in front.
    private func frontTabPosition() -> (Int, Int)? {
        if isEditorFocused { return editorArea.isEmpty ? nil : (editorArea.panes.count, editorArea.activeIndex) }
        guard let active = activeGroup, let index = groups.firstIndex(where: { $0 === active }) else { return nil }
        return (groups.count, index)
    }

    /// The menu items above, or nil for another's.
    func validateStandardCommand(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(duplicateDocument(_:)), #selector(saveDocumentAs(_:)):
            return editorArea.activeEditor != nil && window?.attachedSheet == nil
        case #selector(revertDocumentToSaved(_:)):
            return editorArea.canRevertActive && window?.attachedSheet == nil
        case #selector(printFront(_:)), #selector(exportFrontAsPDF(_:)):
            // Not printable() itself: the menu bar asks on every opening, and a long scrollback is read only to print it.
            let content = isEditorFocused ? editorArea.activeEditor != nil : activeTab != nil
            return window?.attachedSheet == nil && content
        case #selector(renameProject(_:)):
            return sidebar.root != nil && !sidebar.browsingOnly && window?.attachedSheet == nil
        case #selector(moveTabLeft(_:)), #selector(moveTabRight(_:)):
            guard let (count, index) = frontTabPosition() else { return false }
            return item.action == #selector(moveTabLeft(_:)) ? index > 0 : index < count - 1
        default:
            return nil
        }
    }
}

/// Text on paper: black on white in the editor's monospaced face (a Markdown Preview keeps its fonts), whatever the theme.
enum Printing {
    static func info() -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.isHorizontallyCentered = false
        return info
    }

    /// A text view the width of the page's printable area holding `text`, recoloured for paper.
    static func page(_ text: NSAttributedString, info: NSPrintInfo) -> NSTextView {
        let width = max(200, info.paperSize.width - info.leftMargin - info.rightMargin)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.isRichText = true
        view.drawsBackground = true
        view.backgroundColor = .white
        view.textContainerInset = .zero
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        let paper = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: paper.length)
        let mono = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
        // A file's or a terminal's text has no font of its own: the monospaced one throughout.
        paper.enumerateAttribute(.font, in: whole) { value, range, _ in
            if value == nil { paper.addAttribute(.font, value: mono, range: range) }
        }
        paper.removeAttribute(.backgroundColor, range: whole)
        paper.addAttribute(.foregroundColor, value: NSColor.black, range: whole)
        view.textStorage?.setAttributedString(paper)
        view.sizeToFit()
        return view
    }

    /// `text` as a PDF at `url`, paged as Print… pages it, with no panels.
    static func writePDF(_ text: NSAttributedString, to url: URL, title: String) {
        let info = info()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let operation = NSPrintOperation(view: page(text, info: info), printInfo: info)
        operation.jobTitle = title
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.run()
    }
}

extension AppDelegate {
    static let helpURL = URL(string: "https://nxtrm.mishuk.me/docs/")!

    /// Help › Next Term Help: the docs site in the browser. ⌘? stays the Help menu's search.
    @objc func showNextTermHelp(_ sender: Any?) { NSWorkspace.shared.open(Self.helpURL) }

    /// Next Term › Quit and Keep Windows (⌥⌘Q, Quit's ⌥ alternate): Next Term brings its windows back on every quit, so
    /// this quits as Quit does.
    @objc func quitKeepingWindows(_ sender: Any?) { NSApp.terminate(sender) }
}

extension DiffPane {
    /// View › Next Change / Previous Change (F7 / ⇧F7): as the header's arrows, while this diff has the keyboard.
    @objc func nextChange(_ sender: Any?) { stepChange(forward: true) }
    @objc func previousChange(_ sender: Any?) { stepChange(forward: false) }

    /// Off with no change to step to.
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(nextChange(_:)) || item.action == #selector(previousChange(_:)) { return hunkCount > 0 }
        return true
    }

    /// Whether the keyboard is in this diff (either side, the unified column or a find bar over them).
    var hasKeyboard: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }
}
