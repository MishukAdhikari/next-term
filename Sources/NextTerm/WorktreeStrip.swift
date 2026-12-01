import AppKit
import NextTermCore

/// The slim strip above an agent's pane when its agent works in another linked worktree of the window's repository:
/// the place glyph, "This tab's agent works in xcloud-wt-11650 (fix/11650).", a quiet Not Now, Open with New Session (a
/// fresh session of the same agent in the worktree's window, the tab left working where it is) when Next Term can start
/// that agent with a prompt, and Open as Project, the one primary. It lies over the pane's top rows and never resizes
/// the terminal (each resize redraws the agent's screen), never covers the bottom rows where agents keep their input, and takes no key: Return still goes to the
/// terminal, and no button joins the key-view loop (the tab's menu has both Opens for the keyboard). In a pane too
/// narrow for all three buttons and some of the message, Open with New Session gives way (the tab's menu still has it).
/// WorktreeLifecycle.Offers decides when it shows; TerminalWindowController.updateWorktreeStrips feeds it.
final class WorktreeStrip: NSView {
    static let height: CGFloat = 32

    private let glyph = NSImageView()
    private let message = NSTextField(labelWithString: "")
    private let notNow = MCPConnectorBar.quiet("Not Now")
    private let secondary = WorktreeStrip.secondaryButton("Open with New Session")
    private let primary = PrimaryButton(title: "Open as Project", target: nil, action: nil)

    var onOpen: (() -> Void)?
    /// Open with New Session; nil hides that button (an agent Next Term can't start with a prompt).
    var onNewSession: (() -> Void)? {
        didSet { updateSecondary() }
    }
    /// Whether the strip is wide enough for Open with New Session and some of the message beside it.
    private var secondaryFits = true
    /// The least the message keeps before Open with New Session gives way.
    static let messageRoom: CGFloat = 120
    var onNotNow: (() -> Void)?

    /// The worktree it offers now, nil while hidden.
    private(set) var worktree: Checkout?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        themedBackground(Theme.bar)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Worktree")

        glyph.image = PlaceGlyph.image(size: 13)
        glyph.contentTintColor = Theme.textDim
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        message.font = .systemFont(ofSize: 12)
        message.textColor = Theme.text
        Typography.singleLine(message, truncation: .byTruncatingMiddle)
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setContentHuggingPriority(.defaultLow, for: .horizontal)

        notNow.setAccessibilityLabel("Not Now")
        notNow.target = self
        notNow.action = #selector(notNowClicked)
        primary.keyEquivalent = "" // Return stays the terminal's
        secondary.setAccessibilityLabel("Open with New Session")
        secondary.toolTip = "Open the worktree as a project with a new session of this agent, which reads it first. This tab keeps working here."
        secondary.target = self
        secondary.action = #selector(newSessionClicked)
        secondary.isHidden = true
        for button in [notNow, secondary, primary] { button.refusesFirstResponder = true } // a click never takes the terminal's keyboard
        primary.setAccessibilityLabel("Open as Project")
        primary.target = self
        primary.action = #selector(openClicked)

        let lead = NSStackView(views: [glyph, message])
        lead.orientation = .horizontal
        lead.spacing = 7
        let trail = NSStackView(views: [notNow, secondary, primary])
        trail.orientation = .horizontal
        trail.spacing = 10
        trail.setHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [lead, trail])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        // Its bottom edge over the terminal: a line that is always seen.
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Theme.divider
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: line.topAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 14),
            glyph.heightAnchor.constraint(equalToConstant: 14),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let fits = newSize.width >= widthForSecondary
        guard fits != secondaryFits else { return }
        secondaryFits = fits
        updateSecondary()
    }

    /// The width that holds the glyph, the message's least room and all three buttons, with the row's insets and gaps.
    private var widthForSecondary: CGFloat {
        let buttons = [notNow, secondary, primary].reduce(0) { $0 + $1.intrinsicContentSize.width }
        return 12 + 14 + 7 + Self.messageRoom + 12 + buttons + 2 * 10 + 10
    }

    private func updateSecondary() {
        secondary.isHidden = onNewSession == nil || !secondaryFits
    }

    /// What it says for `worktree`: its folder's name and its branch (or the commit it is detached at).
    static func words(for worktree: Checkout) -> String {
        let name = (worktree.path as NSString).lastPathComponent
        let head: String
        switch worktree.head {
        case let .branch(branch): head = branch
        case let .detached(commit): head = String(commit.prefix(7))
        }
        return "This tab\u{2019}s agent works in \(name) (\(head))."
    }

    /// Shows the offer for `worktree`, or hides the strip for nil. A newer worktree takes its words in place.
    func show(_ worktree: Checkout?) {
        guard worktree != self.worktree else { return }
        self.worktree = worktree
        guard let worktree else { return setVisible(false) }
        let words = Self.words(for: worktree)
        let name = (worktree.path as NSString).lastPathComponent
        let text = NSMutableAttributedString(string: words, attributes: [.foregroundColor: Theme.text, .font: NSFont.systemFont(ofSize: 12)])
        if let range = words.range(of: name) {
            text.addAttribute(.font, value: NSFont.systemFont(ofSize: 12, weight: .semibold), range: NSRange(range, in: words))
        }
        message.attributedStringValue = text
        message.toolTip = words + "\n" + worktree.path
        setAccessibilityLabel(words)
        let appearing = isHidden
        setVisible(true)
        if appearing {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    /// A short fade in and out, none with Reduce Motion. Its frame never changes, so nothing under it moves.
    private func setVisible(_ visible: Bool) {
        guard visible == isHidden else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if visible {
            alphaValue = reduce ? 1 : 0
            isHidden = false
        }
        guard !reduce else {
            alphaValue = 1
            isHidden = !visible
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            animator().alphaValue = visible ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.worktree == nil else { return }
                self.isHidden = true
            }
        })
    }

    /// The quiet button's look, in the strip's text colour rather than Not Now's dim one: the second choice, below the
    /// primary and above Not Now.
    private static func secondaryButton(_ title: String) -> NSButton {
        let button = MCPConnectorBar.quiet(title)
        button.contentTintColor = Theme.text
        button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: Theme.text, .font: NSFont.systemFont(ofSize: 11)])
        return button
    }

    @objc private func openClicked() { onOpen?() }
    @objc private func newSessionClicked() { onNewSession?() }
    @objc private func notNowClicked() { onNotNow?() }

    #if DEBUG
    /// The words shown, for the self-test.
    var messageForTest: String { message.stringValue }
    /// The buttons shown, left to right.
    var buttonsForTest: [String] { isHidden ? [] : [notNow, secondary, primary].filter { !$0.isHidden }.map(\.title) }
    var primaryKeyForTest: String { primary.keyEquivalent }
    var buttonsTakeKeysForTest: Bool { [notNow, secondary, primary].contains { !$0.refusesFirstResponder } }
    /// The secondary sits directly left of the primary, as laid out.
    var secondaryLeftOfPrimaryForTest: Bool {
        layoutSubtreeIfNeeded()
        let a = secondary.convert(secondary.bounds, to: self), b = primary.convert(primary.bounds, to: self)
        return !secondary.isHidden && a.maxX <= b.minX && b.minX - a.maxX <= 12
    }
    /// The message's width as laid out.
    var messageWidthForTest: CGFloat {
        layoutSubtreeIfNeeded()
        return message.frame.width
    }
    func pressForTest(_ title: String) {
        [notNow, secondary, primary].first { !isHidden && !$0.isHidden && $0.title == title }?.performClick(nil)
    }
    #endif
}
