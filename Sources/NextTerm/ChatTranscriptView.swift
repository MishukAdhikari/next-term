import AppKit
import NextTermCore

/// A chat tab's transcript (plan 037 KTD4): one read-only, selectable text view holding every block as attributed
/// paragraphs, a range per block id. An update replaces only the blocks that changed, so a streaming message touches
/// its own range. The text sits in the reading column (ChatColumn): the pane's width less a calm margin either side, as
/// the terminal fills it; prose alone stops at about 90 characters, and messages and prompts are drawn again only when
/// the column crosses that measure (plan 050 KTD3). Lines wrap, code and paths by character, so nothing is ever wider than the view and it
/// never scrolls sideways. It stays at the bottom while the user hasn't scrolled up; scrolled up, a Jump to Latest pill
/// shows, and the block at the top stays where it is on screen when blocks above it change height. A row the user folds
/// or unfolds stays where it is, and never raises the pill (plan 050 R24). Main thread.
final class ChatTranscriptView: NSView, NSTextViewDelegate, NSAccessibilityCustomRotorItemSearchDelegate {
    static var sideMargin: CGFloat { CGFloat(ChatColumn.margin) }
    /// The room above the first block and below the last.
    private static let endMargin: CGFloat = 16

    let scrollView: NSScrollView = FindBarScrollView() // Escape or Done in its find bar: the keyboard back to the conversation
    let textView: ChatTextView
    private let jump = NSButton()

    /// The blocks shown, in order, and each one's length in the text.
    private(set) var blocks: [ChatBlock] = []
    private var lengths: [Int] = []
    /// Where each block starts in the text, and the text's length last: a place's block is a binary search away.
    private var starts: [Int] = [0]
    /// Each block's place in `blocks`, by id.
    private var places: [String: Int] = [:]
    private var renderer: ChatBlockRenderer
    /// Tools whose whole output is drawn.
    private var showAll: Set<String> = []
    /// The block the user just folded or unfolded: the next update keeps it where it is on screen.
    private var held: String?
    /// The reading place to take once the view is laid out at its width (a chat built again: ChatViewState).
    private var pendingPlace: (anchor: (id: String, offset: CGFloat)?, follows: Bool)?

    /// The blocks by kind, for VoiceOver's rotors (plan 050 R34): made again from the blocks when a rotor is used after
    /// they changed, so streaming costs it nothing.
    private var segments: ChatSegments?

    /// The agent the chat is with (plan 050 U31): its messages carry its accent, and VoiceOver names it on each. Set
    /// before `show`; a change draws everything again there.
    var agent: AgentIdentity?

    /// A link on Next Term's own scheme was clicked (or Space or Return on a row).
    var onLink: ((ChatLink) -> Void)?
    /// Escape, Tab or Shift-Tab in the conversation: the keyboard back to the composer (the chat sets it).
    var onLeave: (() -> Void)? {
        get { textView.onLeave }
        set { textView.onLeave = newValue }
    }

    /// The conversation takes the keyboard at its last block (the composer's ⇧⇥, or ⌘↑ in an empty composer); ↑ ↓ then
    /// move from block to block.
    @discardableResult
    func takeKeyboard() -> Bool {
        guard let window, window.makeFirstResponder(textView) else { return false }
        let length = textView.textStorage?.length ?? 0
        if length > 0, let last = block(at: length - 1), let range = range(of: last.id) {
            textView.setSelectedRange(NSRange(location: range.location, length: 0))
            textView.scrollRangeToVisible(range)
        }
        return true
    }

    init(sizes: ChatTextSizes) {
        renderer = ChatBlockRenderer(sizes: sizes)
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        // Contiguous layout on purpose: an edit at the end lays out only the new text either way, and non-contiguous
        // layout estimates the height above, so the scroller and the content shift as the user scrolls up.
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = ChatTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), textContainer: container)
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: Self.sideMargin, height: Self.endMargin)
        // Next Term's rows colour themselves; links only get the hand.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.delegate = self
        textView.setAccessibilityLabel("Conversation")
        textView.blockAt = { [weak self] location in self?.block(at: location) }
        textView.blockRange = { [weak self] id in self?.range(of: id) }
        textView.onActivate = { [weak self] id in self?.activate(id) }
        // Messages, Tool calls, Errors and Changes: VoiceOver moves from one to the next of a kind.
        textView.setAccessibilityCustomRotors(ChatSegments.Kind.allCases.map { kind in
            NSAccessibilityCustomRotor(label: kind.title, itemSearchDelegate: self)
        })

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)

        jump.title = "Jump to Latest"
        jump.image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)
        jump.imagePosition = .imageLeading
        jump.bezelStyle = .rounded
        jump.controlSize = .small
        jump.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        jump.target = self
        jump.action = #selector(jumpToLatest)
        jump.isHidden = true
        jump.translatesAutoresizingMaskIntoConstraints = false
        jump.setAccessibilityLabel("Jump to the latest message")
        addSubview(jump)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            jump.centerXAnchor.constraint(equalTo: centerXAnchor),
            jump.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(thumbnailReady(_:)), name: ChatThumbnails.ready, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification,
                                               object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification,
                                               object: scrollView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Where the column starts, from the view's leading edge: the composer lines up with it.
    var columnLeading: CGFloat { textView.textContainerOrigin.x }

    /// Another size (a window merged into another's tab group and its tab bar over it, full screen, a pane split): the
    /// text wraps again and the view's top moves. While the user reads above the end, the block at the top is taken here,
    /// before anything is laid out at the new size, and put back at the top once it is (layout).
    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size, !followsEnd, pendingPlace == nil, window != nil, sizeAnchor == nil, let top = topBlock() {
            sizeAnchor = top
        }
        super.setFrameSize(newSize)
    }

    override func layout() {
        // The column first, so the text is laid out once at its new width.
        let column = ChatColumn.layout(width: Double(bounds.width))
        let side = CGFloat(column.leading)
        if textView.textContainerInset.width != side { textView.textContainerInset = NSSize(width: side, height: Self.endMargin) }
        // Prose takes its measure, or loses it, only as the column crosses it: not on every resize.
        let cap = proseCap(columnWidth: column.width)
        if cap != renderer.proseCap {
            renderer.proseCap = cap
            redrawProse()
        }
        super.layout()
        // Exactly the visible width, always: autoresizing only adds the clip view's changes, so a pane squeezed to
        // nothing (a column or the sidebar opening) and grown again left the text wider than the pane, running under its
        // edge with a scroller along the bottom.
        let visible = scrollView.contentSize.width
        if visible > 0, textView.frame.width != visible { textView.setFrameSize(NSSize(width: visible, height: textView.frame.height)) }
        // Another size: the block the user read at the top goes back there (setFrameSize took it).
        if let kept = sizeAnchor, visible > 0 {
            sizeAnchor = nil
            if pendingPlace == nil, top(of: kept.id) != nil {
                restore(kept, raisesJump: false)
                followsEnd = false
            }
        }
        // A chat built again: back to where the user was reading, now that the text has its width.
        if let place = pendingPlace, window != nil, visible > 0 {
            pendingPlace = nil
            if !place.follows, let anchor = place.anchor, top(of: anchor.id) != nil {
                followsEnd = false
                restore(anchor)
            } else {
                followsEnd = true
                scrollToEnd()
            }
        }
        // The view got shorter (a row showed under it, the window shrank): a user at the end stays at it. One who
        // scrolled up stays where they are.
        if followsEnd, !userScrolling, !isAtBottom { scrollToEnd() }
    }

    // MARK: updating

    /// Shows `new`: only the blocks whose value changed are drawn again. `sizes` or `offersTerminal` changing draws
    /// everything again (View › Bigger and Smaller). `keepsPlace`: blocks came in above the one at the top of the view
    /// (Load earlier), and that block stays where it is on screen rather than the view following the end.
    func show(_ new: [ChatBlock], sizes: ChatTextSizes, offersTerminal: Bool, keepsPlace: Bool = false) {
        // Follows the end only while the user is at it and not scrolling: never pulled back mid-gesture.
        let pinned = isAtBottom && !userScrolling
        // The place to keep: the row the user folded or unfolded; the top block after Load earlier, or whenever the
        // user reads above the end, so a block above that grows or shrinks moves nothing they see.
        let own = held.flatMap(anchor(of:))
        held = nil
        let anchor = own ?? (keepsPlace || !pinned ? topBlock() : nil)
        let restyled = sizes != renderer.sizes || offersTerminal != renderer.offersTerminal || agent != renderer.agent
        if restyled {
            renderer = ChatBlockRenderer(sizes: sizes, showAll: showAll, offersTerminal: offersTerminal)
            renderer.agent = agent
            // Another size, another measure.
            renderer.proseCap = proseCap(columnWidth: ChatColumn.layout(width: Double(bounds.width)).width)
            clear()
        }
        // The blocks both lists start with, walked once for the diff and the update.
        let head = ChatTranscript.commonHead(blocks, new)
        let change = ChatTranscript.diff(old: blocks, new: new, head: head)
        guard !change.isEmpty else { return }
        apply(change, new: new, head: head)
        if let own {
            // The user's own fold: the row stays put, and the pill never shows for it.
            restore(own, raisesJump: false)
        } else if let anchor, keepsPlace {
            restore(anchor)
        } else if let anchor {
            restore(anchor, raisesJump: false)
            jump.isHidden = false
        } else if pinned {
            scrollToEnd()
        } else {
            jump.isHidden = false
        }
        #if DEBUG
        shows += 1
        #endif
    }

    /// No blocks, no text.
    private func clear() {
        blocks = []
        lengths = []
        starts = [0]
        places = [:]
        segments = nil
        textView.textStorage?.setAttributedString(NSAttributedString())
    }

    /// Block `anchor.id` back where it was on screen; nothing when it is there already. The pill then shows while the
    /// view is above the end, or, with `raisesJump` false, is only hidden at the end.
    private func restore(_ anchor: (id: String, offset: CGFloat), raisesJump: Bool = true) {
        let clip = scrollView.contentView
        if let now = lineTop(of: anchor.id), abs(now - clip.bounds.minY - anchor.offset) < 0.5 {
            // Already in place: no scroll.
        } else if let top = top(of: anchor.id) {
            clip.scroll(to: NSPoint(x: 0, y: top - anchor.offset))
            scrollView.reflectScrolledClipView(clip)
        }
        if raisesJump || isAtBottom { jump.isHidden = isAtBottom }
    }

    /// Block `id` (or the block holding it, for a group's member or a subagent's row) and its first line's distance
    /// below the view's top.
    private func anchor(of id: String) -> (id: String, offset: CGFloat)? {
        guard let index = places[id] ?? blocks.firstIndex(where: { Self.holds($0, id) }) else { return nil }
        let block = blocks[index].id
        guard let top = lineTop(of: block) else { return nil }
        return (block, top - scrollView.contentView.bounds.minY)
    }

    /// The next update keeps block `id` where it is on screen: the user folds or unfolds it.
    func holdPlace(of id: String) { held = id }

    /// Where the user reads: at the end (following), or the block at the top and its offset.
    func place() -> (anchor: (id: String, offset: CGFloat)?, follows: Bool) {
        if let pendingPlace { return pendingPlace }
        if isAtBottom { return (nil, true) }
        return (topBlock(), false)
    }

    /// Back to `place` once the view is laid out at its width (a chat built again).
    func restorePlace(_ anchor: (id: String, offset: CGFloat)?, follows: Bool) {
        pendingPlace = (anchor, follows)
        needsLayout = true
    }

    /// The tools whose whole output is drawn, to keep and to give back (ChatViewState).
    var showAllIDs: Set<String> {
        get { showAll }
        set {
            showAll = newValue
            renderer.showAll = newValue
        }
    }

    /// The block at the top of the visible part (past the earlier-messages marker, which stays first whatever comes in
    /// after it), and how far its first line is below the view's top.
    func topBlock() -> (id: String, offset: CGFloat)? {
        guard let layout = textView.layoutManager, let container = textView.textContainer, let storage = textView.textStorage,
              storage.length > 0 else { return nil }
        let clip = scrollView.contentView.bounds
        let y = max(0, clip.minY + scrollView.contentInsets.top - textView.textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
        guard let atTop = block(at: layout.characterIndexForGlyph(at: glyph))?.id, var index = places[atTop] else { return nil }
        if case .marker(let marker) = blocks[index].content, case .earlier = marker.kind, index + 1 < blocks.count { index += 1 }
        let id = blocks[index].id
        guard let top = lineTop(of: id) else { return nil }
        return (id, top - clip.minY)
    }

    /// Where block `id`'s first line starts, in the text view, with the view tall enough for a scroll to reach it.
    func top(of id: String) -> CGFloat? {
        guard let top = lineTop(of: id) else { return nil }
        // The view's height follows the text laid out so far: up to here at least, so the scroll can reach it.
        textView.sizeToFit()
        return top
    }

    /// Where block `id`'s first line starts, in the text view.
    private func lineTop(of id: String) -> CGFloat? {
        guard let range = range(of: id), range.length > 0, let layout = textView.layoutManager else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: range.location)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return line.minY + textView.textContainerOrigin.y
    }

    /// The renderer's prose measure in a column `columnWidth` wide, at its body size: nil when the column is no wider.
    private func proseCap(columnWidth: Double) -> CGFloat? {
        let average = ChatBlockRenderer.averageCharacterWidth(body: CGFloat(renderer.sizes.body))
        return ChatColumn.proseCap(columnWidth: columnWidth, averageCharacterWidth: Double(average)).map { CGFloat($0) }
    }

    /// The blocks that hold prose drawn again at the renderer's measure: messages and prompts, and a subagent's Task,
    /// whose unfolded rows hold its messages. The block at the top of the view stays where it is.
    private func redrawProse() {
        guard let storage = textView.textStorage, !blocks.isEmpty else { return }
        renderer.streamed.runs = [:]
        let anchor = isAtBottom ? nil : topBlock()
        var shift = 0
        storage.beginEditing()
        for index in blocks.indices {
            starts[index] += shift
            let block = blocks[index]
            switch block.content {
            case .prompt, .message: break
            case .tool(let tool) where !tool.children.isEmpty: break
            default: continue
            }
            let text = renderer.render(block, after: index > 0 ? blocks[index - 1] : nil)
            storage.replaceCharacters(in: NSRange(location: starts[index], length: lengths[index]), with: text)
            shift += text.length - lengths[index]
            lengths[index] = text.length
        }
        starts[blocks.count] += shift
        storage.endEditing()
        if let anchor { restore(anchor, raisesJump: false) }
        #if DEBUG
        proseRedraws += 1
        #endif
    }

    /// Draws everything again, once: the appearance changed (the symbols are drawn in its colours). A user at the end
    /// stays at it; one who scrolled up keeps the block at the top of the view where it was (plan 050 R26).
    func redrawAll() {
        let anchor = isAtBottom ? nil : topBlock()
        let all = blocks
        clear()
        apply(ChatTranscript.diff(old: [], new: all), new: all, head: 0)
        if let anchor { restore(anchor) } else { scrollToEnd() }
        #if DEBUG
        redraws += 1
        #endif
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redrawAll()
    }

    /// `head`: how many blocks `blocks` and `new` start with that are the same (ChatTranscript.commonHead). They are
    /// left as they are, unwalked: an update at the end costs the end.
    private func apply(_ change: ChatTranscript.Change, new: [ChatBlock], head: Int) {
        guard let storage = textView.textStorage else { return }
        let removed = Set(change.removed)
        let inserted = Set(change.inserted)
        var dirty = Set(change.updated)
        var old: [ChatBlock] = Array(blocks[head...])
        var oldLengths: [Int] = Array(lengths[head...])
        let base = starts[head]
        storage.beginEditing()
        // Gone blocks first, from the end, so the earlier ranges stay put.
        if !removed.isEmpty {
            var location = starts[blocks.count]
            for index in old.indices.reversed() {
                location -= oldLengths[index]
                guard removed.contains(old[index].id) else { continue }
                storage.deleteCharacters(in: NSRange(location: location, length: oldLengths[index]))
                // The block after it now follows another: its gap may change.
                if index + 1 < old.count { dirty.insert(old[index + 1].id) }
                old.remove(at: index)
                oldLengths.remove(at: index)
            }
        }
        var kept: [String: Int] = [:]
        for (index, block) in old.enumerated() { kept[block.id] = oldLengths[index] }
        var location = base
        var nextLengths: [Int] = []
        nextLengths.reserveCapacity(new.count - head)
        var previous: ChatBlock? = head > 0 ? new[head - 1] : nil
        var previousInserted = false
        for block in new[head...] {
            if inserted.contains(block.id) || kept[block.id] == nil {
                let text = renderer.render(block, after: previous)
                storage.insert(text, at: location)
                nextLengths.append(text.length)
                location += text.length
                previousInserted = true
            } else if let length = kept[block.id] {
                if dirty.contains(block.id) || previousInserted {
                    let text = renderer.render(block, after: previous)
                    storage.replaceCharacters(in: NSRange(location: location, length: length), with: text)
                    nextLengths.append(text.length)
                    location += text.length
                } else {
                    nextLengths.append(length)
                    location += length
                }
                previousInserted = false
            }
            previous = block
        }
        storage.endEditing()
        for block in blocks[head...] { places[block.id] = nil }
        for (offset, block) in new[head...].enumerated() { places[block.id] = head + offset }
        blocks = new
        segments = nil
        lengths.removeSubrange(head...)
        lengths += nextLengths
        starts.removeSubrange((head + 1)...)
        for length in nextLengths { starts.append((starts.last ?? 0) + length) }
    }

    // MARK: blocks by place

    /// The block holding character `location`, or the last one past the end.
    func block(at location: Int) -> ChatBlock? {
        guard !blocks.isEmpty else { return nil }
        guard location < starts[blocks.count] else { return blocks.last }
        // The last block starting at or before it.
        var low = 0, high = blocks.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= location { low = middle } else { high = middle - 1 }
        }
        return blocks[low]
    }

    /// Whether `block` is the block `id` names or holds it: a group's member, a tool's child, at any depth.
    static func holds(_ block: ChatBlock, _ id: String) -> Bool {
        if block.id == id { return true }
        switch block.content {
        case .group(let group): return group.members.contains { holds($0, id) }
        case .tool(let tool): return tool.children.contains { holds($0, id) }
        default: return false
        }
    }

    /// Where block `id` sits in the text.
    func range(of id: String) -> NSRange? {
        guard let index = places[id] else { return nil }
        return NSRange(location: starts[index], length: lengths[index])
    }

    /// Space or Return on a row: a tool or thought unfolds or folds; a file change opens its diff.
    private func activate(_ id: String) {
        guard let index = places[id] else { return }
        let block = blocks[index]
        switch block.content {
        case .tool(let tool) where !tool.output.isEmpty || !tool.children.isEmpty: onLink?(.toggle(id))
        case .thought, .group: onLink?(.toggle(id))
        case .quiet(let quiet) where quiet.folds: onLink?(.toggle(id))
        case .change: onLink?(.diff(id))
        case .marker(let marker):
            switch marker.kind {
            case .earlier(loading: false): onLink?(.loadEarlier)
            case .hidden where renderer.offersTerminal: onLink?(.openInTerminal)
            default: NSSound.beep()
            }
        default: NSSound.beep()
        }
    }

    // MARK: VoiceOver's rotors

    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let kind = ChatSegments.Kind.allCases.first(where: { $0.title == rotor.label }) else { return nil }
        let forward = searchParameters.searchDirection == .next
        guard let found = rotorStep(kind, from: searchParameters.currentItem?.targetRange, forward: forward) else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: textView)
        result.targetRange = found.range
        result.customLabel = found.label
        return result
    }

    /// The next (or previous) block of `kind` from the one holding `range`, from the first (or last) without one: its
    /// range in the text and its row's words.
    func rotorStep(_ kind: ChatSegments.Kind, from range: NSRange?, forward: Bool) -> (range: NSRange, label: String)? {
        if segments == nil { segments = ChatSegments(blocks) }
        let current = range.flatMap { block(at: $0.location) }.flatMap { places[$0.id] }
        guard let index = segments?.step(kind, from: current, forward: forward), let found = self.range(of: blocks[index].id) else { return nil }
        let text = (textView.string as NSString).substring(with: found)
        return (found, ChatSegments.label(text, of: blocks[index], agent: agent))
    }

    // MARK: links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let chat = ChatLink(link) else {
            // Only web links leave the app.
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            if let url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
            return true
        }
        if case .image(let id, let index) = chat {
            // The block's pictures, in Quick Look, at the one clicked.
            guard let block = Self.block(id, in: blocks), !block.images.isEmpty else { NSSound.beep(); return true }
            ChatThumbnails.shared.showPreview(block.images, at: index)
            return true
        }
        onLink?(chat)
        return true
    }

    /// Block `id` among `blocks`, a group's member or a tool's child among them.
    static func block(_ id: String, in blocks: [ChatBlock]) -> ChatBlock? {
        for block in blocks {
            if block.id == id { return block }
            switch block.content {
            case .group(let group): if let found = self.block(id, in: group.members) { return found }
            case .tool(let tool): if let found = self.block(id, in: tool.children) { return found }
            default: break
            }
        }
        return nil
    }

    /// Whether `block`, or a block it holds, shows the picture `key`.
    static func shows(_ block: ChatBlock, picture key: String) -> Bool {
        if block.images.contains(where: { $0.key == key }) { return true }
        switch block.content {
        case .group(let group): return group.members.contains { shows($0, picture: key) }
        case .tool(let tool): return tool.children.contains { shows($0, picture: key) }
        default: return false
        }
    }

    /// A thumbnail is ready: the blocks showing it are drawn again, the block at the top of the view kept in place.
    @objc private func thumbnailReady(_ note: Notification) {
        guard let key = note.userInfo?["key"] as? String, let storage = textView.textStorage else { return }
        let dirty = blocks.indices.filter { Self.shows(blocks[$0], picture: key) }
        guard !dirty.isEmpty else { return }
        let anchor = isAtBottom ? nil : topBlock()
        var shift = 0
        storage.beginEditing()
        for index in blocks.indices {
            starts[index] += shift
            guard dirty.contains(index) else { continue }
            let text = renderer.render(blocks[index], after: index > 0 ? blocks[index - 1] : nil)
            storage.replaceCharacters(in: NSRange(location: starts[index], length: lengths[index]), with: text)
            shift += text.length - lengths[index]
            lengths[index] = text.length
        }
        starts[blocks.count] += shift
        storage.endEditing()
        if let anchor { restore(anchor, raisesJump: false) } else { scrollToEnd() }
    }

    /// Show all: the tool's whole output is drawn. The row may be a group's member or a subagent's: the block that holds
    /// it is drawn again.
    func showWhole(_ id: String) {
        showAll.insert(id)
        renderer.showAll = showAll
        guard let index = places[id] ?? blocks.firstIndex(where: { Self.holds($0, id) }), let storage = textView.textStorage else { return }
        // The row the user clicked stays where it is; its output grows below it.
        let kept = anchor(of: blocks[index].id)
        defer { if let kept { restore(kept, raisesJump: false) } }
        let range = NSRange(location: starts[index], length: lengths[index])
        let text = renderer.render(blocks[index], after: index > 0 ? blocks[index - 1] : nil)
        storage.replaceCharacters(in: range, with: text)
        let grew = text.length - lengths[index]
        lengths[index] = text.length
        for later in (index + 1)..<starts.count { starts[later] += grew }
    }

    // MARK: scrolling

    private var isAtBottom: Bool {
        let clip = scrollView.contentView
        return clip.bounds.maxY >= textView.frame.height - 24
    }

    /// Whether a scroll gesture (or its momentum) is under way.
    private var userScrolling = false
    /// Whether the view was at the end when it last scrolled: a change of the view's own height keeps it there.
    private var followsEnd = true
    /// The block at the top as the view's size changed, to put back once it is laid out at the new size.
    private var sizeAnchor: (id: String, offset: CGFloat)?

    @objc private func liveScrollStarted() { userScrolling = true }

    @objc private func liveScrollEnded() {
        userScrolling = false
        jump.isHidden = isAtBottom
    }

    /// To the end: at once (a new block while at the end), or with the clip view's own animated scroll (Jump to
    /// Latest; at once with Reduce Motion).
    func scrollToEnd(animated: Bool = false) {
        guard let layout = textView.layoutManager, let storage = textView.textStorage else { return }
        // Only the end is laid out: the text view's height follows, and nothing above is touched.
        let tail = max(0, storage.length - 1)
        layout.ensureLayout(forCharacterRange: NSRange(location: tail, length: storage.length - tail))
        let clip = scrollView.contentView
        // A short conversation rests at its top, under any top inset (the chat's floating buttons).
        let y = max(-scrollView.contentInsets.top, textView.frame.height - clip.bounds.height)
        jump.isHidden = true
        let end = NSPoint(x: 0, y: y)
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window != nil else {
            clip.scroll(to: end)
            scrollView.reflectScrolledClipView(clip)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.allowsImplicitAnimation = true
            clip.animator().setBoundsOrigin(end)
        }
    }

    @objc private func jumpToLatest() {
        scrollToEnd(animated: true)
    }

    @objc private func scrolled() {
        followsEnd = isAtBottom
        if followsEnd { jump.isHidden = true }
    }

    #if DEBUG
    /// For the self-test and the snapshot: the text as shown.
    var shownText: String { textView.string }
    /// For the self-test: whether Jump to Latest shows.
    var showsJump: Bool { !jump.isHidden }
    /// For the self-test: how many updates changed what shows, and how many times everything was drawn again.
    var shows = 0
    var redraws = 0
    /// How many times messages and prompts were drawn again for the prose measure.
    var proseRedraws = 0
    /// The prose measure messages are drawn at, nil for none.
    var shownProseCap: CGFloat? { renderer.proseCap }
    #endif
}

/// The transcript's text view: draws the prompt, code and output panels, quote bars and turn rules under the text;
/// ↑ and ↓ move from block to block (the one the caret is in is outlined while the view has the keyboard), and Space or
/// Return opens a tool row's output, a thought or a file change's diff.
final class ChatTextView: NSTextView {
    var blockAt: ((Int) -> ChatBlock?)?
    var blockRange: ((String) -> NSRange?)?
    var onActivate: ((String) -> Void)?
    /// Escape (once the find bar is closed), Tab or Shift-Tab: the keyboard leaves for the composer.
    var onLeave: (() -> Void)?

    private var hasKeyboard = false

    override func becomeFirstResponder() -> Bool {
        let made = super.becomeFirstResponder()
        if made { hasKeyboard = true; needsDisplay = true }
        return made
    }

    override func resignFirstResponder() -> Bool {
        let made = super.resignFirstResponder()
        if made { hasKeyboard = false; needsDisplay = true }
        return made
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if hasKeyboard { needsDisplay = true }
    }

    /// A live resize ends (full screen in or out, a tab merged or torn off): NSTextView scrolls back to the text it showed
    /// as the resize began, after the transcript already put the block the user reads back at the top (its layout), and
    /// that block sat 20 to 160 pt lower. Where the view is scrolled is the transcript's alone: the scroll is undone.
    override func viewDidEndLiveResize() {
        let clip = enclosingScrollView?.contentView
        let kept: NSPoint? = clip?.bounds.origin
        super.viewDidEndLiveResize()
        if let clip, let kept, clip.bounds.origin != kept {
            clip.scroll(to: kept)
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.isEmpty, event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76 {
            if let block = blockAt?(selectedRange().location) { onActivate?(block.id) }
            return
        }
        // Escape: the find bar first, when it shows (one press, one layer), then back to the composer; Tab and Shift-Tab too.
        if flags.isEmpty, event.keyCode == 53, let onLeave {
            if enclosingScrollView?.isFindBarVisible == true {
                let hide = NSMenuItem()
                hide.tag = NSTextFinder.Action.hideFindInterface.rawValue
                return performTextFinderAction(hide)
            }
            return onLeave()
        }
        if flags.subtracting(.shift).isEmpty, event.keyCode == 48, let onLeave { return onLeave() }
        super.keyDown(with: event)
    }

    override func moveDown(_ sender: Any?) { step(1) }
    override func moveUp(_ sender: Any?) { step(-1) }

    /// The caret to the start of the next (or previous) block, scrolled into view.
    private func step(_ direction: Int) {
        guard let current = blockAt?(selectedRange().location), let range = blockRange?(current.id) else { return }
        let target = direction > 0 ? NSMaxRange(range) : max(0, range.location - 1)
        guard target < (textStorage?.length ?? 0), let next = blockAt?(target), let nextRange = blockRange?(next.id) else { return }
        setSelectedRange(NSRange(location: nextRange.location, length: 0))
        scrollRangeToVisible(nextRange)
    }

    #if DEBUG
    /// For the self-test: how many times the text drew.
    var draws = 0
    #endif

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        #if DEBUG
        draws += 1
        #endif
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
        let visibleGlyphs = layout.glyphRange(forBoundingRect: rect.insetBy(dx: 0, dy: -40), in: container)
        let visible = layout.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        // Panels may start above the visible part: widen to whole paragraphs.
        let paragraphs = (storage.string as NSString).paragraphRange(for: visible)
        drawChatPanels(in: paragraphs)
        storage.enumerateAttribute(.chatAccent, in: paragraphs, options: []) { value, range, _ in
            guard let colour = value as? NSColor else { return }
            drawAccent(colour, characters: range, layout: layout, container: container)
        }
        if hasKeyboard, let block = blockAt?(selectedRange().location), let whole = blockRange?(block.id),
           case let range = NSIntersectionRange(whole, paragraphs), range.length > 0 {
            // Only the part near the rect: a long block's outline costs no layout off screen.
            var box = chatLineBox(range, layout: layout, container: container)
            box = box.insetBy(dx: -6, dy: -3)
            Theme.system(.focusRing).withAlphaComponent(0.5).setStroke()
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    /// The agent's rule beside one of its messages (plan 050 U31): 2 points wide, halfway into the margin before the
    /// column, from its first line to its last, so it never crosses the text or a code block's panel.
    private func drawAccent(_ colour: NSColor, characters: NSRange, layout: NSLayoutManager, container: NSTextContainer) {
        var range = characters
        if range.length > 1, (textStorage?.string as NSString?)?.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        let box = chatLineBox(range, layout: layout, container: container)
        guard box.height > 0 else { return }
        let x = max(1, box.minX - textContainerInset.width / 2 - 1)
        colour.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: box.minY + 2, width: 2, height: max(2, box.height - 4)), xRadius: 1, yRadius: 1).fill()
    }
}

/// The chat's panels under a text view's text: prompt and code panels, quote bars and turn rules (`ChatPanel`), for the
/// transcript and for a Markdown file's Preview, which draws its code and quotes as the chat does.
extension NSTextView {
    /// The panels of the paragraphs in `paragraphs` (whole paragraphs: a panel may start above the visible part).
    func drawChatPanels(in paragraphs: NSRange) {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
        storage.enumerateAttribute(.chatPanel, in: paragraphs, options: []) { value, range, _ in
            guard let panel = value as? ChatPanel else { return }
            drawChatPanel(panel, characters: range, layout: layout, container: container)
        }
    }

    /// The box around the glyphs of `characters`: the column's width, from the top of their first line to the bottom of
    /// their last, without paragraph spacing.
    func chatLineBox(_ characters: NSRange, layout: NSLayoutManager, container: NSTextContainer) -> NSRect {
        let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var top = CGFloat.greatestFiniteMagnitude
        var bottom: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            top = min(top, used.minY)
            bottom = max(bottom, used.maxY)
        }
        guard top <= bottom else { return .zero }
        let origin = textContainerOrigin
        return NSRect(x: origin.x, y: origin.y + top, width: container.size.width, height: bottom - top)
    }

    fileprivate func drawChatPanel(_ panel: ChatPanel, characters: NSRange, layout: NSLayoutManager, container: NSTextContainer) {
        // The trailing line break belongs to the last line; one alone would add a line of its own.
        var range = characters
        if range.length > 1, (textStorage?.string as NSString?)?.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        let box = chatLineBox(range, layout: layout, container: container)
        guard box.height > 0 else { return }
        switch panel.kind {
        case .prompt:
            var fill = box.insetBy(dx: 0, dy: -8)
            // A prompt at the prose measure: the panel hugs it, 12 points past where its text stops.
            if let tail = paragraphStyle(at: range.location)?.tailIndent, tail > 0 { fill.size.width = min(fill.width, tail + 12) }
            Theme.system(.label).withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: fill, xRadius: 8, yRadius: 8).fill()
        case .code, .detail:
            let indent: CGFloat = panel.kind == .detail ? headIndent(at: range.location) - 10 : 0
            var fill = box.insetBy(dx: 0, dy: panel.kind == .code ? -8 : -6)
            fill.origin.x += indent
            fill.size.width -= indent
            Theme.system(.label).withAlphaComponent(0.05).setFill()
            let path = NSBezierPath(roundedRect: fill, xRadius: 6, yRadius: 6)
            path.fill()
            Theme.system(.separator).withAlphaComponent(0.5).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        case .quote:
            let x = box.minX + headIndent(at: range.location) - 10
            Theme.chat(.faint).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: box.minY, width: 2, height: box.height), xRadius: 1, yRadius: 1).fill()
        case .rule:
            // A hairline from the end of the closing words to the column's end.
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let used = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let origin = textContainerOrigin
            let start = origin.x + used.maxX + 12
            let end = box.maxX
            guard end > start + 8 else { return }
            Theme.system(.separator).setFill()
            NSRect(x: start, y: (box.midY).rounded() + 0.5, width: end - start, height: 1 / max(1, window?.backingScaleFactor ?? 2)).fill()
        }
    }

    fileprivate func headIndent(at location: Int) -> CGFloat {
        paragraphStyle(at: location)?.headIndent ?? 0
    }

    fileprivate func paragraphStyle(at location: Int) -> NSParagraphStyle? {
        textStorage?.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }
}
