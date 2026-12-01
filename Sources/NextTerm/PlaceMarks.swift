import AppKit
import NextTermCore

// The place mark in the window: the hollow branch glyph after a tab's title (tab bar and pane headers), and
// the sidebar header's "this tab: fix/7027-sso" while the focused tab is marked. Where agents work comes
// from AgentPlaces. Design: claudedocs/2026-10-09-brainstorm-branch-aware-agents (R7–R11, R17).

// MARK: - the mark in the window

extension TerminalWindowController {
    /// The tab bar's items with their place marks: a split tab shows its keyboard pane's, else another pane's.
    func placeMarked(_ items: [TabBarItem]) -> [TabBarItem] {
        zip(items, groups).map { item, group in
            var item = item
            let panes = [group.focused] + group.panes.filter { $0 !== group.focused }
            item.place = panes.lazy.compactMap { self.placeFacts(of: $0) }.first
            return item
        }
    }

    /// What `tab`'s mark says (the tooltip, and VoiceOver); nil without a mark.
    func placeFacts(of tab: TerminalTab) -> String? {
        AgentPlaces.shared.mark(for: tab, in: self).map { $0.facts(agent: AgentName.of(program: tab.status.program), when: { SessionStore.when($0) }) }
    }

    /// The sidebar header's "this tab: fix/7027-sso" while the focused tab is marked.
    func updateTabPlace() {
        let header = sidebar.header
        if header.onTabPlaceClick == nil { header.onTabPlaceClick = { [weak self] in self?.showPlaceChoices() } }
        guard let tab = activeTab, let mark = AgentPlaces.shared.mark(for: tab, in: self) else { return header.showTabPlace(nil) }
        let facts = mark.facts(agent: AgentName.of(program: tab.status.program), when: { SessionStore.when($0) })
        let held = AgentPlaces.shared.offerHeld(tab, in: self)
        header.showTabPlace(TabPlace(prefix: mark.labelPrefix, branch: mark.labelBranch, facts: facts,
                                     hasChoices: mark.switched != nil || held, bringsBackOffer: held))
    }

    /// A click on the header's label: for a branch switched under the focused tab's chat, Keep Going, and Go to
    /// That Tab when another tab made the switch. After Not Now on the tab's worktree strip, the strip again.
    func showPlaceChoices() {
        guard let tab = activeTab else { return }
        if let worktree = AgentPlaces.shared.offerableWorktree(of: tab, in: self),
           AgentPlaces.shared.reoffer(tab, worktree: worktree.path) {
            refresh()
            if AgentPlaces.shared.mark(for: tab, in: self)?.switched == nil { return }
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard addPlaceChoices(for: tab, to: menu) else { return }
        sidebar.header.popUpTabPlaceMenu(menu)
    }

    /// A tab's right-click menu leads with the same choices when the branch was switched under the chat of one
    /// of its panes (the one with the keyboard first), so they don't need the mouse on the header's label.
    func addPlaceChoices(to menu: NSMenu, for group: PaneGroup) {
        let panes = [group.focused] + group.panes.filter { $0 !== group.focused }
        // Open as Project (and Open with New Session) for a worktree its strip offered, or Not Now held: the keyboard's way to it.
        if let (tab, worktree) = panes.lazy.compactMap({ pane in AgentPlaces.shared.offerableWorktree(of: pane, in: self).map { (pane, $0) } }).first {
            let name = (worktree.path as NSString).lastPathComponent
            menu.addBlock("Open \u{201C}\(name)\u{201D} as Project\u{2026}") { AppDelegate.shared.openAsProject(tab: tab, worktree: worktree.path) }
            if AppDelegate.shared.newSessionAgent(of: tab) != nil {
                menu.addBlock("Open \u{201C}\(name)\u{201D} with New Session") { AppDelegate.shared.openWithNewSession(tab: tab, worktree: worktree) }
            }
            menu.addItem(.separator())
        }
        guard let tab = panes.first(where: { AgentPlaces.shared.mark(for: $0, in: self)?.switched != nil }),
              addPlaceChoices(for: tab, to: menu) else { return }
        menu.addItem(.separator())
    }

    /// Keep Going on the branch now checked out, and Go to That Tab when another tab made the switch; false
    /// when `tab`'s branch was not switched under its chat.
    @discardableResult
    func addPlaceChoices(for tab: TerminalTab, to menu: NSMenu) -> Bool {
        guard let switched = AgentPlaces.shared.mark(for: tab, in: self)?.switched else { return false }
        menu.addBlock("Keep Going on \(switched.to.name)") { AgentPlaces.shared.keepGoing(tab) }
        if let key = switched.by.tabKey, let app = AppDelegate.shared,
           let owner = app.controllers.first(where: { $0.tabs.contains { $0.id.uuidString == key } }),
           let other = owner.tabs.first(where: { $0.id.uuidString == key }) {
            menu.addBlock("Go to That Tab (“\(other.title)”)") {
                owner.show(other)
                owner.window?.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }
}

// MARK: - the worktree strip

extension TerminalWindowController {
    /// The strips above the panes of the tab in front: each pane's agent's offer to open its worktree as a project,
    /// once the person isn't typing in it (AgentPlaces.worktreeStrip). Tabs not in front keep theirs until they are.
    func updateWorktreeStrips() {
        guard let group = activeGroup else { return }
        for tab in group.panes {
            let pane = group.paneView(tab)
            let worktree = AgentPlaces.shared.worktreeStrip(for: tab, in: self)
            if let worktree {
                pane.worktreeStrip.onOpen = { [weak tab] in
                    guard let tab else { return }
                    AppDelegate.shared.openAsProject(tab: tab, worktree: worktree.path)
                }
                pane.worktreeStrip.onNewSession = AppDelegate.shared.newSessionAgent(of: tab) == nil ? nil : { [weak tab] in
                    guard let tab else { return }
                    AppDelegate.shared.openWithNewSession(tab: tab, worktree: worktree)
                }
                pane.worktreeStrip.onNotNow = { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    AgentPlaces.shared.dismissOffer(tab, worktree: worktree.path)
                    self.refresh()
                }
            }
            pane.showWorktreeStrip(worktree)
        }
    }
}

// MARK: - the glyph

/// The place mark: a branch with hollow nodes, in the dim text colour, after a tab's title. One sign for an
/// agent elsewhere and a branch switched under a chat; never red and never blinking, and its words are in
/// the tooltip and VoiceOver, so it never relies on colour.
enum PlaceGlyph {
    static func image(size: CGFloat = 11) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let k = size / 12
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * k, y: y * k) }
            let path = NSBezierPath()
            path.lineWidth = 1.2 * k
            path.lineCapStyle = .round
            for (x, y) in [(3.5, 2.5), (3.5, 9.5), (8.5, 9.5)] {
                path.appendOval(in: NSRect(x: (x - 1.7) * k, y: (y - 1.7) * k, width: 3.4 * k, height: 3.4 * k))
            }
            path.move(to: point(3.5, 4.2))
            path.line(to: point(3.5, 7.8))
            path.move(to: point(8.5, 7.8))
            path.curve(to: point(3.5, 4.6), controlPoint1: point(8.5, 5.8), controlPoint2: point(3.5, 6.6))
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Branch mark"
        return image
    }
}

/// What the sidebar header says about the focused tab's place.
struct TabPlace: Equatable {
    /// "this tab:", "chat was on": never cut.
    let prefix: String
    /// "fix/7027-sso": cut in the middle when room is short.
    let branch: String
    /// The whole story, for the tooltip and VoiceOver.
    let facts: String
    /// A click offers Keep Going (a branch switched under the chat), or brings back the worktree strip.
    let hasChoices: Bool
    /// A click brings back the worktree strip Not Now held.
    var bringsBackOffer = false

    /// "this tab: fix/7027-sso".
    var label: String { prefix + " " + branch }
}

/// The sidebar header's label after the branch: the glyph and "this tab: fix/7027-sso", the branch cut in the
/// middle (never "this tab:"), down to the glyph alone when the header is narrow, and to nothing when even
/// that would cut the window's own branch. The full text is in its tooltip.
final class TabPlaceView: NSView {
    private let glyph = NSImageView()
    private let prefix = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private(set) var place: TabPlace?
    var onClick: (() -> Void)?

    /// What it shows: the words, the glyph alone, or nothing.
    enum Room { case words, glyph, none }
    var room = Room.words {
        didSet {
            guard room != oldValue else { return }
            prefix.isHidden = room != .words
            label.isHidden = room != .words
            glyph.isHidden = room == .none
            setAccessibilityElement(room != .none)
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        glyph.image = PlaceGlyph.image(size: 13)
        glyph.contentTintColor = Theme.textDim
        glyph.imageScaling = .scaleNone
        for field in [prefix, label] {
            field.font = .systemFont(ofSize: 11.5)
            field.textColor = Theme.textDim
            field.setAccessibilityElement(false)
        }
        Typography.singleLine(prefix, truncation: .byClipping)
        Typography.singleLine(label, truncation: .byTruncatingMiddle)
        glyph.setAccessibilityElement(false)
        [glyph, prefix, label].forEach(addSubview)
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ place: TabPlace) {
        guard place != self.place else { return }
        self.place = place
        prefix.stringValue = place.prefix
        label.stringValue = place.branch
        toolTip = place.facts + (place.bringsBackOffer ? "\nClick to offer Open as Project again." : place.hasChoices ? "\nClick for Keep Going." : "")
        setAccessibilityRole(place.hasChoices ? .button : .staticText)
        setAccessibilityLabel(place.facts)
        needsLayout = true
    }

    /// The glyph, a gap and the words in full.
    var fullWidth: CGFloat { 14 + 3 + prefixWidth + Self.width(of: label) + 1 }
    /// The least room for the words: "this tab:" whole and the branch cut to about "fix/…sso".
    var readableWidth: CGFloat { 14 + 3 + prefixWidth + Self.branchLeast }
    static let glyphWidth: CGFloat = 14
    static let branchLeast: CGFloat = 40
    private var prefixWidth: CGFloat { Self.width(of: prefix) }
    /// A label's cell, which needs a few points of margin beyond its text.
    private static func width(of field: NSTextField) -> CGFloat { ceil(field.cell?.cellSize.width ?? field.intrinsicContentSize.width) }

    /// The words as shown ("" with the glyph alone or nothing), for the self-test.
    var shownText: String { room == .words ? prefix.stringValue + " " + label.stringValue : "" }
    var showsGlyph: Bool { room != .none }
    /// The branch is cut (the words before it never are).
    var isTruncated: Bool {
        layoutSubtreeIfNeeded()
        return room == .words && label.cell?.expansionFrame(withFrame: label.bounds, in: label) != .zero
    }
    var prefixIsWhole: Bool {
        layoutSubtreeIfNeeded()
        return room != .words || prefix.frame.width >= prefixWidth
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        glyph.frame = NSRect(x: 0, y: (h - 14) / 2, width: 14, height: 14)
        let labelHeight = label.intrinsicContentSize.height
        let width = min(prefixWidth, max(0, bounds.width - 17))
        prefix.frame = NSRect(x: 17, y: (h - labelHeight) / 2, width: width, height: labelHeight)
        label.frame = NSRect(x: prefix.frame.maxX, y: (h - labelHeight) / 2, width: max(0, bounds.width - prefix.frame.maxX), height: labelHeight)
    }

    override func mouseDown(with event: NSEvent) {
        if place?.hasChoices == true, let onClick { return onClick() }
        window?.performDrag(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if place?.hasChoices == true { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard place?.hasChoices == true, let onClick else { return false }
        onClick()
        return true
    }
}
