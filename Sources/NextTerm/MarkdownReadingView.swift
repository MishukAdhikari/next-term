import AppKit
import NextTermCore

/// A Markdown file's Preview: the file read as the chat reads an agent's message (MarkdownBlocksRenderer through
/// ChatBlockRenderer: the same sizes, code panels, quote bars, tables and prose measure), read-only and selectable, in
/// place of the editor's text. Web links open in the browser, a link to a file opens it in the editor (a Markdown one
/// straight in Preview), and an `#anchor` scrolls to its heading. Images show as their alt text; nothing is fetched. The
/// file's changes, typed or from disk (an agent's write), are drawn again shortly after, only while the Preview shows,
/// and where the reader was stays where it was. Escape, or a double-click on the text, goes back to Edit at about that
/// place.
final class MarkdownReadingView: NSView, NSTextViewDelegate {
    /// The room above the text: the Edit | Preview control sits in it, over no line.
    static let topMargin: CGFloat = LiveChatStrip.inset * 2 + LiveChatStrip.size.height
    /// How long typing or a write waits before the Preview is drawn again: a burst of changes draws once.
    static let coalesce: TimeInterval = 0.15

    let document: EditorDocument
    let scrollView = NSScrollView()
    let textView: MarkdownReadingTextView
    /// Escape or a double-click: back to Edit, at the file's line (0-based) for that place.
    var onEdit: ((Int) -> Void)?
    /// A link was clicked: its destination as written.
    var onLink: ((URL) -> Void)?

    /// The file's text as last drawn, and at what measure and sizes.
    private var drawnText: String?
    private var drawnCap: CGFloat??
    private var drawnSizes: ChatTextSizes?
    private var pending: DispatchWorkItem?
    private var sizes: ChatTextSizes { LiveChatView.sizes }

    init(document: EditorDocument) {
        self.document = document
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = MarkdownReadingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), textContainer: container)
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.drawsBackground = true
        textView.backgroundColor = Theme.background
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: CGFloat(ChatColumn.margin), height: Self.topMargin)
        // The renderer colours links; they only get the hand.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.delegate = self
        textView.setAccessibilityLabel("Preview of \(document.name)")
        textView.onEscape = { [weak self] in self?.leave(at: self?.topLocation()) }
        textView.onDoubleClick = { [weak self] location in self?.leave(at: location) }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.background
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(documentEdited(_:)), name: NSTextStorage.didProcessEditingNotification,
                                               object: document.storage)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func layout() {
        // The chat's column: a calm margin either side, prose stopping at its measure where the pane is wider.
        let column = ChatColumn.layout(width: Double(bounds.width))
        let side = CGFloat(column.leading)
        if textView.textContainerInset.width != side {
            textView.textContainerInset = NSSize(width: side, height: Self.topMargin)
        }
        super.layout()
        let visible = scrollView.contentSize.width
        if visible > 0, textView.frame.width != visible { textView.setFrameSize(NSSize(width: visible, height: textView.frame.height)) }
        // Prose takes its measure, or loses it, only as the column crosses it: not on every resize.
        if !isHidden, drawnCap.map({ $0 != proseCap(columnWidth: column.width) }) ?? true { render() }
    }

    private func proseCap(columnWidth: Double) -> CGFloat? {
        let average = ChatBlockRenderer.averageCharacterWidth(body: CGFloat(sizes.body))
        return ChatColumn.proseCap(columnWidth: columnWidth, averageCharacterWidth: Double(average)).map { CGFloat($0) }
    }

    // MARK: drawing

    /// The Preview came into view: drawn now if the file, the measure or the sizes changed since.
    func shown() {
        pending?.cancel()
        pending = nil
        render()
    }

    /// The file's text changed: drawn again after a short wait, while the Preview shows; else when it next shows.
    @objc private func documentEdited(_ notification: Notification) {
        guard document.storage.editedMask.contains(.editedCharacters), !isHidden, window != nil else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.render()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesce, execute: work)
    }

    /// Draws the file at the column's measure, unless what shows already is it. Where the reader was stays.
    func render() {
        // Past the size limit the file is not drawn: the editor goes back to Edit (CodeEditorView.readingTextChanged).
        guard document.storage.length <= MarkdownSyntax.previewMaxLength else { return }
        let text = document.storage.string
        let column = ChatColumn.layout(width: Double(scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width))
        let cap = proseCap(columnWidth: column.width)
        let sizes = self.sizes
        if text == drawnText, let drawnCap, drawnCap == cap, sizes == drawnSizes { return }
        var renderer = ChatBlockRenderer(sizes: sizes)
        renderer.proseCap = cap
        renderer.readsDocument = true
        let out = NSMutableAttributedString()
        renderer.message(MarkdownReading.prepare(text), into: out)
        let clip = scrollView.contentView
        let kept = clip.bounds.origin.y
        textView.textStorage?.setAttributedString(out)
        if let layout = textView.layoutManager, let container = textView.textContainer { layout.ensureLayout(for: container) }
        textView.sizeToFit()
        let top = min(kept, max(0, textView.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: 0, y: top))
        scrollView.reflectScrolledClipView(clip)
        drawnText = text
        drawnCap = .some(cap)
        drawnSizes = sizes
        #if DEBUG
        renders += 1
        #endif
    }

    /// View › Bigger and Smaller, or the theme: drawn again at once if it shows.
    func restyle() {
        drawnSizes = nil
        if !isHidden { render() }
    }

    // MARK: places

    /// Each heading's paragraph, in order.
    func headingRanges() -> [NSRange] {
        guard let storage = textView.textStorage, storage.length > 0 else { return [] }
        var ranges: [NSRange] = []
        let text = storage.string as NSString
        storage.enumerateAttribute(.markdownHeading, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            // Two headings in a row are one run: one range a paragraph.
            text.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, _ in
                if paragraph.length > 0 { ranges.append(paragraph) }
            }
        }
        return ranges
    }

    /// Scrolls the heading a link's `#anchor` names to the top; false when there is none by that name.
    @discardableResult
    func scroll(toAnchor anchor: String) -> Bool {
        let wanted = (anchor.removingPercentEncoding ?? anchor).lowercased()
        let text = (textView.textStorage?.string ?? "") as NSString
        var used: [String: Int] = [:]
        for range in headingRanges() {
            var slug = MarkdownOutline.slug(text.substring(with: range).trimmingCharacters(in: .whitespaces))
            if let seen = used[slug] {
                used[slug] = seen + 1
                slug += "-\(seen + 1)"
            } else {
                used[slug] = 0
            }
            if slug == wanted {
                scroll(toCharacter: range.location)
                return true
            }
        }
        return false
    }

    /// The line holding `location` at the top of the view, a little below the control.
    func scroll(toCharacter location: Int) {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 0), actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let clip = scrollView.contentView
        let y = min(max(0, rect.minY + textView.textContainerOrigin.y - Self.topMargin), max(0, textView.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The first character on the view's top line.
    func topLocation() -> Int? {
        guard let layout = textView.layoutManager, let container = textView.textContainer, layout.numberOfGlyphs > 0 else { return nil }
        let point = NSPoint(x: 0, y: max(0, scrollView.contentView.bounds.minY + Self.topMargin - textView.textContainerOrigin.y))
        let glyph = layout.glyphIndex(for: point, in: container)
        return layout.characterIndexForGlyph(at: glyph)
    }

    /// The file's line (0-based) that a place in the Preview comes from, about: under the same heading, the line with
    /// the paragraph's first words.
    func sourceLine(at location: Int) -> Int {
        let text = (textView.textStorage?.string ?? "") as NSString
        guard text.length > 0 else { return 0 }
        let place = min(max(0, location), text.length - 1)
        let heading = headingRanges().lastIndex { $0.location <= place }
        var words = text.substring(with: text.paragraphRange(for: NSRange(location: place, length: 0)))
        // A list item's marker or number, before its tab.
        if let tab = words.firstIndex(of: "\t"), words.distance(from: words.startIndex, to: tab) <= 4 {
            words = String(words[words.index(after: tab)...])
        }
        return MarkdownReading.sourceLine(heading: heading, words: words, in: document.storage.string)
    }

    private func leave(at location: Int?) {
        onEdit?(location.map(sourceLine(at:)) ?? 0)
    }

    // MARK: NSTextViewDelegate

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }
        if url.scheme == nil, url.path.isEmpty, let anchor = url.fragment {
            if !scroll(toAnchor: anchor) { NSSound.beep() }
            return true
        }
        onLink?(url)
        return true
    }

    #if DEBUG
    /// For the self-test: how many times the file was drawn.
    var renders = 0
    #endif
}

/// The Preview's text view: the chat's panels under its text; Escape and a double-click go back to Edit.
final class MarkdownReadingTextView: NSTextView {
    var onEscape: (() -> Void)?
    var onDoubleClick: ((Int) -> Void)?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
        let glyphs = layout.glyphRange(forBoundingRect: rect.insetBy(dx: 0, dy: -40), in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        drawChatPanels(in: (storage.string as NSString).paragraphRange(for: visible))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, let onEscape {
            return onEscape()
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape { return onEscape() }
        super.cancelOperation(sender)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            let point = convert(event.locationInWindow, from: nil)
            return onDoubleClick(characterIndexForInsertion(at: point))
        }
        super.mouseDown(with: event)
    }
}

// MARK: the editor's Edit | Preview

extension CodeEditorView {
    /// A Markdown file small enough to preview (MarkdownSyntax.previewMaxLength, as Live Preview).
    var canPreviewMarkdown: Bool { isMarkdownFile && document.storage.length <= MarkdownSyntax.previewMaxLength }
    /// Whether the Preview shows in place of the text.
    var showsReading: Bool { reading.map { !$0.isHidden } ?? false }
    /// What takes the keyboard when this editor does: the Preview's text while it shows.
    var focusView: NSView { showsReading ? (reading?.textView ?? textView) : textView }

    /// A Markdown file's Edit | Preview control at the editor's top-right, and the Preview if the file last showed it.
    func setUpReading() {
        guard isMarkdownFile else { return }
        let strip = LiveChatStrip(faces: .markdown)
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(strip, positioned: .above, relativeTo: scrollView)
        let top = strip.topAnchor.constraint(equalTo: topAnchor, constant: LiveChatStrip.inset)
        NSLayoutConstraint.activate([
            top,
            strip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LiveChatStrip.inset - LiveChatStrip.scrollerRoom),
        ])
        strip.onPick = { [weak self] preview in self?.setReading(preview) }
        readingStrip = strip
        readingStripTop = top
        readingWatches = []
        watchFindBar(scrollView)
        if let reading {
            addSubview(strip, positioned: .above, relativeTo: reading)
            reading.textView.setAccessibilityLabel("Preview of \(document.name)")
            watchFindBar(reading.scrollView)
        }
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: document.storage)
        NotificationCenter.default.addObserver(self, selector: #selector(readingTextChanged(_:)), name: NSTextStorage.didProcessEditingNotification,
                                               object: document.storage)
        refreshReadingStrip()
        updateReadingCorner()
        if canPreviewMarkdown, AppDelegate.shared?.markdownReadingChoices.showsPreview(document.path) == true {
            setReading(true, remember: false)
        }
    }

    /// Shows the Preview or the text (`line`, 0-based: the text scrolled to it), remembered for the file. A file too
    /// large stays on Edit.
    func setReading(_ on: Bool, line: Int? = nil, remember: Bool = true) {
        // Going back to Edit always works, even for a file renamed away from Markdown while its Preview showed.
        if on, !canPreviewMarkdown {
            refreshReadingStrip()
            return NSSound.beep()
        }
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        if on {
            let view = reading ?? makeReading()
            scrollView.isHidden = true
            view.isHidden = false
            layoutSubtreeIfNeeded()
            view.shown()
            if hadKeyboard { window?.makeFirstResponder(view.textView) }
        } else {
            reading?.isHidden = true
            scrollView.isHidden = false
            if hadKeyboard || line != nil { window?.makeFirstResponder(textView) }
            if let line { textView.go(toLine: line + 1) }
        }
        readingStrip?.showing(chat: on)
        placeReadingStrip()
        if remember { AppDelegate.shared?.markdownReadingChoices.set(on, for: document.path) }
    }

    func toggleReading() { setReading(!showsReading) }

    /// The file was renamed or moved: a name that is no longer Markdown loses the control and goes back to Edit, a name
    /// that became Markdown gets the control (and the Preview, if that path last showed it).
    func readingFollowsName() {
        if isMarkdownFile {
            if readingStrip == nil { return setUpReading() }
            reading?.textView.setAccessibilityLabel("Preview of \(document.name)")
            return refreshReadingStrip()
        }
        guard readingStrip != nil || showsReading else { return }
        if showsReading { setReading(false, remember: false) }
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: document.storage)
        readingStrip?.removeFromSuperview()
        readingStrip = nil
        readingStripTop = nil
        readingWatches = []
        updateReadingCorner()
    }

    /// The file's text changed: as it grows past the size limit the Preview gives way to Edit and its button turns off,
    /// and the button comes back as it shrinks under it.
    @objc func readingTextChanged(_ notification: Notification) {
        guard document.storage.editedMask.contains(.editedCharacters), let strip = readingStrip else { return }
        let fits = canPreviewMarkdown
        guard strip.chatButton.isEnabled != fits || (!fits && showsReading) else { return }
        // Not while the text storage is still processing its edit.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.canPreviewMarkdown, self.showsReading { self.setReading(false, remember: false) }
            self.refreshReadingStrip()
        }
    }

    private func makeReading() -> MarkdownReadingView {
        let view = MarkdownReadingView(document: document)
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: .above, relativeTo: scrollView)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        view.onEdit = { [weak self] line in self?.setReading(false, line: line) }
        view.onLink = { [weak self] url in self?.openPreviewLink(url) }
        reading = view
        watchFindBar(view.scrollView)
        // The control stays over the Preview.
        if let strip = readingStrip { addSubview(strip, positioned: .above, relativeTo: view) }
        return view
    }

    /// The Preview button says when the file is too large to preview, and is off then.
    func refreshReadingStrip() {
        guard let strip = readingStrip else { return }
        let fits = canPreviewMarkdown
        strip.chatButton.isEnabled = fits
        strip.chatButton.toolTip = fits ? LiveChatStrip.Faces.markdown.second.help
            : "This file is too large to preview (over \(MarkdownSyntax.previewMaxLength / 1024 / 1024) MB)"
    }

    /// The control moves below the find bar while one shows over what is in front.
    func placeReadingStrip() {
        let front = showsReading ? reading?.scrollView : scrollView
        let bar = front?.isFindBarVisible == true ? (front?.findBarView?.frame.height ?? 0) : 0
        guard readingStripTop?.constant != LiveChatStrip.inset + bar else { return }
        readingStripTop?.constant = LiveChatStrip.inset + bar
        // The hover corner moves down with the control.
        updateReadingCorner()
    }

    private func watchFindBar(_ scroll: NSScrollView) {
        readingWatches.append(scroll.observe(\.isFindBarVisible, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.placeReadingStrip() }
        })
    }

    /// The corner whose hover shows the control over the text, as over an agent's terminal.
    func updateReadingCorner() {
        if let readingCorner { removeTrackingArea(readingCorner) }
        readingCorner = nil
        guard let strip = readingStrip else { return }
        let size = LiveChatStrip.hoverRegion
        // Below the find bar while one shows, where the control is then.
        let below = (readingStripTop?.constant ?? LiveChatStrip.inset) - LiveChatStrip.inset
        let corner = NSRect(x: bounds.maxX - size.width, y: isFlipped ? below : bounds.maxY - below - size.height,
                            width: size.width, height: size.height)
            .intersection(bounds)
        guard !corner.isEmpty else { return }
        let area = NSTrackingArea(rect: corner, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: strip)
        addTrackingArea(area)
        readingCorner = area
    }

    /// A link in the Preview: a web address in the browser (as the gate for links from a project's files allows), a
    /// Markdown file beside this one in Preview at its `#anchor`, any other file in the editor.
    func openPreviewLink(_ url: URL) {
        if let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                guard SafeWebLink.isAllowed(url) else { return NSSound.beep() }
                return WebLinks.open(url, from: window)
            }
            if scheme == "mailto" { NSWorkspace.shared.open(url); return }
            return NSSound.beep()
        }
        let destination = url.relativeString
        let parts = destination.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let written = String(parts.first ?? "")
        let path = written.removingPercentEncoding ?? written
        let folder = (document.path as NSString).deletingLastPathComponent
        let target = path.isEmpty ? document.path : ((path.hasPrefix("/") ? path : folder + "/" + path) as NSString).standardizingPath
        guard MarkdownSyntax.isMarkdown(fileName: target), let controller = window?.windowController as? TerminalWindowController else {
            return textView.openMarkdownDestination(destination)
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isFolder), !isFolder.boolValue else { return NSSound.beep() }
        AppDelegate.shared?.markdownReadingChoices.set(true, for: canonicalPath(target))
        controller.openFile(URL(fileURLWithPath: target))
        guard let editor = controller.editorArea.activeEditor, editor.document.path == canonicalPath(target) else { return }
        if !editor.showsReading { editor.setReading(true) }
        if parts.count > 1, !parts[1].isEmpty { editor.reading?.scroll(toAnchor: String(parts[1])) }
    }
}

extension TerminalWindowController {
    /// The Markdown file in front while the editor has the keyboard: ⇧⌘J switches its Edit and Preview.
    var markdownReadingEditor: CodeEditorView? {
        guard isEditorFocused, let editor = editorArea.activeEditor, editor.isMarkdownFile || editor.showsReading else { return nil }
        return editor
    }

    /// View › Editor › Markdown Preview: the Markdown file in front between Edit and Preview, remembered for it.
    @objc func toggleMarkdownReading(_ sender: Any?) {
        guard let editor = editorArea.activeEditor, editor.canPreviewMarkdown || editor.showsReading else {
            return NSSound.beep()
        }
        editor.toggleReading()
    }

    func validateMarkdownReading(_ item: NSMenuItem) -> Bool {
        let editor = editorArea.activeEditor
        let tooLarge = editor?.isMarkdownFile == true && editor?.canPreviewMarkdown == false
        item.title = tooLarge ? "Markdown Preview (file too large)" : "Markdown Preview"
        item.state = editor?.showsReading == true ? .on : .off
        // On while the Preview shows, so it can always be turned off, even after the file grew past the limit.
        return editor?.canPreviewMarkdown == true || editor?.showsReading == true
    }
}
