import AppKit
import NextTermCore

/// A Markdown file's Preview: the file read as a README reads on GitHub, natively, in the reading look of the shared
/// Markdown renderer (MarkdownDocumentRenderer: a centred column about 70 characters wide, 14-point text at about 1.5
/// lines, code coloured by the editor's syntax engine, local images drawn, web images as chips, GitHub's HTML, callouts
/// and task lists), read-only and selectable. Web links open in the browser, a link to a file opens it in the editor (a
/// Markdown one straight in Preview), and an `#anchor` scrolls to its heading. Nothing is fetched. The file's changes,
/// typed or from disk (an agent's write), are drawn again shortly after, only while the Preview shows, and where the
/// reader was stays where it was. A large file is drawn off the main thread. Escape, or a double-click on the text, goes
/// back to Edit at that place.
final class MarkdownReadingView: NSView, NSTextViewDelegate {
    /// The room above the text: the Edit | Preview control sits in it, over no line.
    static let topMargin: CGFloat = LiveChatStrip.inset * 2 + LiveChatStrip.size.height
    /// How long typing or a write waits before the Preview is drawn again: a burst of changes draws once.
    static let coalesce: TimeInterval = 0.15
    /// A file up to this many UTF-16 units is drawn at once, on the main thread (a few milliseconds); a longer one off it,
    /// shown when it is ready.
    static let drawnAtOnce = 150_000
    private static let queue = DispatchQueue(label: "Next Term Markdown Preview", qos: .userInitiated)

    let document: EditorDocument
    let scrollView: NSScrollView = FindBarScrollView() // Escape or Done in its find bar: the keyboard back to the text
    let textView: MarkdownReadingTextView
    /// Escape or a double-click: back to Edit, at the file's line (0-based) for that place.
    var onEdit: ((Int) -> Void)?
    /// A link was clicked: its destination as written.
    var onLink: ((URL) -> Void)?

    /// The file's text as last drawn, and at what column and sizes.
    private var drawnText: String?
    private var drawnColumn: CGFloat?
    private var drawnSizes: ChatTextSizes?
    /// What was drawn changes with the column's width (images, tables).
    private var dependsOnWidth = false
    private var pending: DispatchWorkItem?
    /// The latest draw asked for: a draw off the main thread that finds a newer one asked for is dropped.
    private var generation = 0
    private(set) var drawingOffMain = false
    private var offMainDraw: (text: String, column: CGFloat, sizes: ChatTextSizes)?
    private var redrawAfter = false
    private var colours: ReadingCodeColours?
    /// An anchor asked for while the file was still being drawn.
    private var pendingAnchor: String?
    private var sizes: ChatTextSizes { LiveChatView.sizes }

    init(document: EditorDocument) {
        self.document = document
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        // A long README lays out only what shows.
        layout.allowsNonContiguousLayout = true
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
        textView.textContainerInset = NSSize(width: MarkdownBlocksRenderer.Reading.sideMargin, height: Self.topMargin)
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

    /// The editor's text size over its standard, for the reading look's sizes.
    private var scale: CGFloat { CGFloat(sizes.body / ChatTextSizes.standard) }

    /// The reading column for a pane `width` wide: about 70 characters of the body font, centred, with room either side;
    /// the pane's width less that room where it is narrower. The side's room is the text's inset.
    func column(width: CGFloat) -> (side: CGFloat, width: CGFloat) {
        let average = ChatBlockRenderer.averageCharacterWidth(body: (14 * scale).rounded())
        let measure = (average * MarkdownBlocksRenderer.Reading.measure).rounded()
        let side = max(MarkdownBlocksRenderer.Reading.sideMargin, ((width - measure) / 2).rounded(.down))
        return (side, max(width - 2 * side, 120))
    }

    override func layout() {
        let visible = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width
        let place = column(width: visible)
        if textView.textContainerInset.width != place.side {
            textView.textContainerInset = NSSize(width: place.side, height: Self.topMargin)
        }
        super.layout()
        if visible > 0, textView.frame.width != visible { textView.setFrameSize(NSSize(width: visible, height: textView.frame.height)) }
        guard !isHidden else { return }
        if drawnText == nil {
            render()
        } else if dependsOnWidth, let drawnColumn, abs(drawnColumn - place.width) > 0.5 {
            // Images and tables fit the new width once the pane stops moving.
            schedule()
        }
    }

    // MARK: drawing

    /// The Preview came into view: drawn now if the file, the column or the sizes changed since.
    func shown() {
        pending?.cancel()
        pending = nil
        render()
    }

    /// The file's text changed: drawn again after a short wait, while the Preview shows; else when it next shows.
    @objc private func documentEdited(_ notification: Notification) {
        guard document.storage.editedMask.contains(.editedCharacters), !isHidden, window != nil else { return }
        schedule()
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.render()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesce, execute: work)
    }

    /// The repository's top above a folder, for `/`-rooted image paths, by folder.
    private static var roots: [String: String?] = [:]

    private static func root(of folder: String) -> String? {
        if let known = roots[folder] { return known }
        var place = folder
        var found: String?
        while place.count > 1 {
            if FileManager.default.fileExists(atPath: place + "/.git") { found = place; break }
            place = (place as NSString).deletingLastPathComponent
        }
        roots[folder] = found
        return found
    }

    /// Draws the file in the column, unless what shows already is it. Where the reader was stays.
    func render() {
        // Past the size limit the file is not drawn: the editor goes back to Edit (CodeEditorView.readingTextChanged).
        guard document.storage.length <= MarkdownSyntax.previewMaxLength else { return }
        let text = String(document.storage.string)
        let place = column(width: scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        let sizes = self.sizes
        if text == drawnText, sizes == drawnSizes, !dependsOnWidth || drawnColumn == place.width { return }
        // The same draw already under way off the main thread: let it finish rather than start again.
        // Only the column changed (the pane settling as the file opens): that one shows first, then this, if it matters.
        if drawingOffMain, let asked = offMainDraw, asked.text == text, asked.sizes == sizes {
            if asked.column != place.width { redrawAfter = true }
            return
        }
        var reading = MarkdownBlocksRenderer.Reading()
        reading.scale = scale
        reading.columnWidth = place.width
        reading.folder = (document.path as NSString).deletingLastPathComponent
        reading.root = Self.root(of: reading.folder)
        generation += 1
        let wanted = generation
        let whole = (text as NSString).length <= Self.drawnAtOnce
        if whole {
            // A short file draws at once, unless a picture of it must be decoded first: that is done off the main thread.
            let parsed = MarkdownDocument.parse(text)
            let decodes = parsed.images.contains { !$0.isRemote && ReadingImages.shared.needsDecoding($0.source, folder: reading.folder, root: reading.root) }
            if !decodes {
                drawingOffMain = false
                offMainDraw = nil
                apply(MarkdownBlocksRenderer.document(parsed, reading: reading), text: text, column: place.width, sizes: sizes, whole: true)
                return
            }
        }
        drawingOffMain = true
        offMainDraw = (text, place.width, sizes)
        #if DEBUG
        offMainStarts += 1
        #endif
        Self.queue.async { [weak self] in
            let result = MarkdownBlocksRenderer.document(text, reading: reading)
            DispatchQueue.main.async {
                guard let self, self.generation == wanted else { return }
                self.drawingOffMain = false
                self.offMainDraw = nil
                self.apply(result, text: text, column: place.width, sizes: sizes, whole: whole)
            }
        }
    }

    private func apply(_ result: MarkdownBlocksRenderer.ReadingResult, text: String, column: CGFloat, sizes: ChatTextSizes, whole: Bool) {
        colours?.cancel()
        #if DEBUG
        let started = Date()
        defer { applyTimes.append(Date().timeIntervalSince(started)) }
        #endif
        let clip = scrollView.contentView
        let kept = clip.bounds.origin.y
        #if DEBUG
        let replacing = Date()
        #endif
        // A new text storage in place of the old, rather than the old one's text replaced: replacing a long file's text
        // where it was laid out (its tables, its code colours) takes the main thread seconds; a new one, milliseconds.
        if let layout = textView.layoutManager, let old = textView.textStorage, old.length > 0 {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: old.length))
            layout.replaceTextStorage(NSTextStorage(attributedString: result.text))
            // A new storage leaves the selection where it was, maybe past its end now (a shorter file): kept inside it.
            let length = result.text.length
            textView.setSelectedRanges(textView.selectedRanges.map { value -> NSValue in
                let range = value.rangeValue
                let location = min(range.location, length)
                return NSValue(range: NSRange(location: location, length: min(range.length, length - location)))
            }, affinity: .downstream, stillSelecting: false)
        } else {
            textView.textStorage?.setAttributedString(result.text)
        }
        #if DEBUG
        replaceTimes.append(Date().timeIntervalSince(replacing))
        #endif
        if let layout = textView.layoutManager, let container = textView.textContainer {
            if whole {
                layout.ensureLayout(for: container)
            } else {
                // A long file: only where the reader is now, the rest as it scrolls.
                layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: kept, width: container.size.width, height: clip.bounds.height * 2), in: container)
            }
            colours = ReadingCodeColours(runs: result.code, layout: layout)
            colours?.run(budget: 0.03)
        }
        textView.sizeToFit()
        let top = min(kept, max(0, textView.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: 0, y: top))
        scrollView.reflectScrolledClipView(clip)
        drawnText = text
        drawnColumn = column
        drawnSizes = sizes
        dependsOnWidth = result.dependsOnWidth
        if redrawAfter {
            redrawAfter = false
            if dependsOnWidth { schedule() }
        }
        if let anchor = pendingAnchor {
            pendingAnchor = nil
            scroll(toAnchor: anchor)
        }
        #if DEBUG
        renders += 1
        #endif
    }

    /// View › Bigger and Smaller, or the theme: drawn again at once if it shows.
    func restyle() {
        drawnSizes = nil
        if !isHidden { render() }
    }

    /// Whether the code's colours are all on.
    var codeColoured: Bool { colours?.finished ?? true }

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

    /// Where a link's `#anchor` lands (a heading's, by GitHub's rules, a footnote's, an HTML `id`), if anywhere.
    func location(ofAnchor anchor: String) -> Int? {
        var wanted = (anchor.removingPercentEncoding ?? anchor).lowercased()
        if wanted.hasPrefix("user-content-") { wanted.removeFirst("user-content-".count) }
        guard let storage = textView.textStorage, storage.length > 0 else { return nil }
        var found: Int?
        storage.enumerateAttribute(.markdownAnchor, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let anchors = value as? [String], anchors.contains(wanted) else { return }
            found = range.location
            stop.pointee = true
        }
        return found
    }

    /// Scrolls the heading a link's `#anchor` names to the top; false when there is none by that name.
    @discardableResult
    func scroll(toAnchor anchor: String) -> Bool {
        guard let location = location(ofAnchor: anchor) else {
            // Still being drawn (a file just opened at an anchor): there once it shows.
            if drawingOffMain { pendingAnchor = anchor }
            return drawingOffMain
        }
        scroll(toCharacter: location)
        return true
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

    /// The file's line (0-based) that a place in the Preview comes from: its paragraph's, as drawn (a code line's own);
    /// for text drawn without one, about, by the heading it falls under and its first words.
    func sourceLine(at location: Int) -> Int {
        let text = (textView.textStorage?.string ?? "") as NSString
        guard text.length > 0, let storage = textView.textStorage else { return 0 }
        let place = min(max(0, location), text.length - 1)
        if let line = storage.attribute(.markdownSourceLine, at: place, effectiveRange: nil) as? Int { return line }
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
    /// For the self-test: how many times the file was drawn, how many draws began off the main thread, and how long each
    /// draw's main-thread part took.
    var renders = 0
    var offMainStarts = 0
    var applyTimes: [TimeInterval] = []
    var replaceTimes: [TimeInterval] = []
    #endif
}

/// The Preview's text view: its panels, bars and boxes under its text (MarkdownDocumentRenderer), copies as plain text;
/// Escape and a double-click go back to Edit.
final class MarkdownReadingTextView: NSTextView {
    var onEscape: (() -> Void)?
    var onDoubleClick: ((Int) -> Void)?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
        let glyphs = layout.glyphRange(forBoundingRect: rect.insetBy(dx: 0, dy: -40), in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        drawMarkdownDecorations(in: storage.mutableString.paragraphRange(for: visible))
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
