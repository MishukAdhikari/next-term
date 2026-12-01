import AppKit
import NextTermCore

/// The raised card the chat's open permission or question docks above the input as (plan 037 R3, KTD5, KTD6; plan 050
/// R16–R19): the lead ("Claude Code asks to:") and the request as the agent wrote it, selectable so a command can be
/// copied; what "Yes" does (the whole command in a wrapping mono box, or the change's first lines, the rest on Open
/// Diff); its risk and whether it can be undone, in words; why it is stale ("Asked again", "Confirm on the Mac"); then one
/// button per choice, the selected one in the accent colour. With the keyboard: ↑/↓ (and ←/→) move, Return picks the
/// selected choice, 1–9 pick, Esc picks the reject choice, Tab goes back to the composer. Keys within 400 ms of the card
/// appearing are dropped, so a Return already on its way doesn't answer it; while an Allow always waits on the Mac no
/// key or click answers.
final class ChatDecisionCard: ChatCardView {
    private let icon = NSImageView()
    private let lead = NSTextField(labelWithString: "")
    private let stale = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let title = NSTextField(wrappingLabelWithString: "")
    /// What "Yes" does, in a mono box.
    private let previewBox = ChatPreviewBox()
    private let previewMore = NSButton(title: "", target: nil, action: nil)
    /// "Deletes files · can't undo".
    private let riskLine = NSTextField(labelWithString: "")
    private let buttons = ChatButtonRow()
    private let keysLine = NSTextField(labelWithString: "")

    private(set) var decision: ChatDecision?
    /// The choice ↑ and ↓ moved to, which Return picks: the request's own highlight when it first shows.
    private(set) var selected = 0
    /// The change shows whole (Open Diff).
    private var wholeDiff = false
    private var sizes = ChatTextSizes(base: ChatTextSizes.standard)
    private var agent = ""
    private var draftWaits = false
    /// When this request first showed: the 400 ms guard counts from it.
    private var shownAt = Date.distantPast
    private var announced = false

    static let guardInterval: TimeInterval = 0.4

    var onChoose: ((Int) -> Void)?
    /// Tab on the card: the keyboard goes back to the composer.
    var onTabBack: (() -> Void)?

    override init() {
        super.init()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setAccessibilityElement(false)
        for label in [lead, stale, hint, keysLine, riskLine] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        stale.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        hint.alignment = .right
        hint.setAccessibilityElement(false)
        keysLine.setAccessibilityElement(false)
        title.isSelectable = true
        title.translatesAutoresizingMaskIntoConstraints = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewMore.bezelStyle = .inline
        previewMore.controlSize = .small
        previewMore.target = self
        previewMore.action = #selector(toggleDiff)
        previewMore.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let top = Self.headRow([icon, lead, stale, hint])
        let column = addColumn([top, title, previewBox, previewMore, riskLine, buttons, keysLine], spacedAfter: riskLine)
        NSLayoutConstraint.activate([
            top.widthAnchor.constraint(equalTo: column.widthAnchor),
            title.widthAnchor.constraint(equalTo: column.widthAnchor),
            previewBox.widthAnchor.constraint(equalTo: column.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows `decision`. A new request (another id, title or choices, or `fresh`: the card shows again after it was
    /// hidden) restarts the 400 ms guard and the selection. `agent` names who asks; `draftWaits`: the input holds a
    /// draft, so the card says Tab reaches it.
    func show(_ decision: ChatDecision, agent: String, sizes: ChatTextSizes, draftWaits: Bool, fresh: Bool = false) {
        let isNew = fresh || self.decision.map {
            $0.requestID != decision.requestID || $0.title != decision.title || $0.choices != decision.choices
        } ?? true
        if isNew {
            shownAt = Date()
            announced = false
            wholeDiff = false
            selected = decision.highlighted
        }
        self.decision = decision
        self.sizes = sizes
        self.agent = agent
        self.draftWaits = draftWaits
        draw()
    }

    /// The composer gained or lost a draft: the hint says Tab reaches the card.
    func setDraftWaits(_ waits: Bool) {
        guard waits != draftWaits else { return }
        draftWaits = waits
        let words = draftWaits && !hasKeyboard ? "Tab to answer" : ""
        if hint.stringValue != words { hint.stringValue = words }
    }

    private func draw() {
        guard let decision else { return }
        let small = NSFont.systemFont(ofSize: CGFloat(sizes.secondary))
        let loud = decision.risk?.loud ?? !decision.isQuestion
        let symbol = decision.isQuestion ? "questionmark.bubble" : (loud ? "exclamationmark.triangle" : "hand.raised")
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: CGFloat(sizes.secondary) + 1, weight: .medium))
        icon.contentTintColor = loud ? Theme.attention : Theme.system(.secondaryLabel)
        lead.font = .systemFont(ofSize: CGFloat(sizes.secondary), weight: .medium)
        lead.textColor = Theme.system(.secondaryLabel)
        lead.stringValue = decision.lead ?? (agent + " asks")
        // Why the card is not a plain new request, in words.
        stale.font = .systemFont(ofSize: CGFloat(sizes.secondary), weight: .semibold)
        stale.textColor = Theme.attention
        stale.stringValue = decision.stateWords.map { "\u{00B7} " + $0 } ?? ""
        stale.isHidden = decision.stateWords == nil
        hint.font = small
        hint.textColor = Theme.system(.tertiaryLabel)
        hint.stringValue = draftWaits && !hasKeyboard ? "Tab to answer" : ""
        title.font = decision.isQuestion ? .systemFont(ofSize: CGFloat(sizes.body), weight: .medium)
            : .systemFont(ofSize: CGFloat(sizes.body), weight: .regular)
        title.textColor = Theme.system(.label)
        title.stringValue = decision.title
        if let preview = decision.preview {
            let lines = wholeDiff ? preview.all : preview.lines
            previewBox.show(lines, kind: preview.kind, size: CGFloat(sizes.monospaced))
            previewBox.isHidden = false
            previewMore.isHidden = preview.leftOut <= 0
            previewMore.title = wholeDiff ? "Show Less" : "Open Diff (\(preview.leftOut) more lines)"
            previewMore.font = small
        } else {
            previewBox.isHidden = true
            previewMore.isHidden = true
        }
        if let risk = decision.risk {
            // Risk in words, never colour alone (KD3): a risky one in medium weight and the attention colour.
            riskLine.font = .systemFont(ofSize: CGFloat(sizes.secondary), weight: risk.loud ? .semibold : .regular)
            riskLine.textColor = risk.loud ? Theme.attention : Theme.system(.secondaryLabel)
            riskLine.stringValue = risk.words
            riskLine.isHidden = false
        } else {
            riskLine.isHidden = true
        }
        keysLine.font = small
        keysLine.textColor = Theme.system(.tertiaryLabel)
        let count = decision.choices.count
        if decision.confirming {
            keysLine.stringValue = "Answer in the window on your Mac; this card takes no key meanwhile."
        } else {
            var keys = ["\u{2191}\u{2193} move", "Return chooses"]
            if count > 1 { keys.append("1\u{2013}\(min(count, 9)) pick") }
            if decision.rejectIndex != nil { keys.append("Esc rejects") }
            keysLine.stringValue = keys.joined(separator: ChatUsageLine.separator)
        }
        let shown = min(max(selected, 0), max(count - 1, 0))
        buttons.show(decision.choices.map { choice in
            ChatButtonRow.Item(title: choice.name, accent: choice.number - 1 == shown,
                               label: "\(choice.name), \(choice.number) of \(count)",
                               tip: choice.needsMac ? "Asks on your Mac first (\(choice.number))" : "Press \(choice.number)",
                               enabled: !decision.confirming)
        }) { [weak self] index in self?.pick(index, byKey: false) }
        var words = (decision.lead.map { $0 + " " } ?? "") + decision.title
        if let state = decision.stateWords { words += ". " + state }
        if let risk = decision.risk { words += ". " + risk.words }
        setAccessibilityLabel(words)
        setAccessibilityValue(decision.choices.indices.contains(shown) ? decision.choices[shown].name : nil)
        needsLayout = true
    }

    /// Says the request once to VoiceOver, when the tab is in front and its window has the keyboard. False when it
    /// could not be said yet (the window is behind): it is tried again when the window becomes key.
    @discardableResult
    func announceOnce(agent: String) -> Bool {
        guard !announced else { return true }
        guard let decision, let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else { return false }
        announced = true
        let first = decision.choices.first?.name ?? ""
        var words = decision.isQuestion ? "\(agent) asks: \(decision.title)" : "\(agent) asks to run \(decision.title). \(first)"
        if let risk = decision.risk, !decision.isQuestion { words += ". " + risk.words }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        return true
    }

    override func layout() {
        super.layout()
        fitWidth(of: title)
    }

    @objc private func toggleDiff() {
        wholeDiff.toggle()
        draw()
    }

    // MARK: keys

    /// Within the guard: a key on its way from before the card showed.
    private var guarded: Bool { Date().timeIntervalSince(shownAt) < Self.guardInterval }

    /// Moves the selection one choice (up is -1), round neither end.
    func move(_ step: Int) {
        guard let decision, !decision.choices.isEmpty, !decision.confirming else { return }
        let moved = min(max(selected + step, 0), decision.choices.count - 1)
        guard moved != selected else { return }
        selected = moved
        draw()
    }

    private func pick(_ index: Int, byKey: Bool) {
        guard let decision, decision.choices.indices.contains(index), !decision.confirming else { return NSSound.beep() }
        if byKey, guarded { return }
        onChoose?(index)
    }

    override func keyDown(with event: NSEvent) {
        guard let decision else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        guard flags.isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 48: // Tab and Shift-Tab go through the choices as the arrows do; past either end, back to the composer
            let step = event.modifierFlags.contains(.shift) ? -1 : 1
            if !decision.confirming, decision.choices.indices.contains(selected + step) {
                if !guarded { move(step) }
            } else {
                onTabBack?()
            }
        case 126, 123: if !guarded { move(-1) } // ↑ ←
        case 125, 124: if !guarded { move(1) } // ↓ →
        case 36, 76: pick(selected, byKey: true) // Return, Enter
        case 53: if let reject = decision.rejectIndex { pick(reject, byKey: true) } else { NSSound.beep() }
        default:
            if let character = event.charactersIgnoringModifiers?.first, let digit = character.wholeNumberValue, (1...9).contains(digit) {
                pick(digit - 1, byKey: true)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        guard let reject = decision?.rejectIndex else { return }
        pick(reject, byKey: true)
    }

    override func becomeFirstResponder() -> Bool {
        let made = super.becomeFirstResponder()
        if made { hint.stringValue = "" }
        return made
    }

    #if DEBUG
    /// For the self-test: the words the card shows over its choices, its preview's lines and its risk line.
    var shownWords: (stale: String, preview: [String], risk: String) {
        (stale.isHidden ? "" : stale.stringValue, previewBox.isHidden ? [] : previewBox.lines,
         riskLine.isHidden ? "" : riskLine.stringValue)
    }

    /// For the self-test: a key as the user presses it, through the card's own handling.
    func press(keyCode: UInt16, characters: String = "", flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { return }
        keyDown(with: event)
    }
    #endif
}

/// What "Yes" does, in a rounded mono box: a command whole and wrapped, or a change's lines, added ones green and
/// removed ones red, each file's path in the secondary colour.
final class ChatPreviewBox: NSView {
    private let text = NSTextField(wrappingLabelWithString: "")
    private(set) var lines: [String] = []

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        wantsLayer = true
        text.isSelectable = true
        text.translatesAutoresizingMaskIntoConstraints = false
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 6
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.system(.quaternaryLabel).withAlphaComponent(0.12).cgColor
        }
    }

    func show(_ lines: [String], kind: ChatDecision.Preview.Kind, size: CGFloat) {
        self.lines = lines
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let out = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let colour: NSColor
            switch kind {
            case .command: colour = Theme.system(.label)
            case .diff:
                if line.hasPrefix("+") { colour = Theme.system(.green) }
                else if line.hasPrefix("-") { colour = Theme.system(.red) }
                else if line.hasPrefix(" ") || line.isEmpty { colour = Theme.system(.label) }
                else { colour = Theme.system(.secondaryLabel) } // the file's path
            }
            out.append(NSAttributedString(string: (index > 0 ? "\n" : "") + line, attributes: [.font: font, .foregroundColor: colour]))
        }
        text.attributedStringValue = out
        text.setAccessibilityLabel(kind == .command ? "Command" : "Change")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 16
        if width > 0, text.preferredMaxLayoutWidth != width {
            text.preferredMaxLayoutWidth = width
            text.invalidateIntrinsicContentSize()
        }
    }
}

/// The raised panel the decision card and the end card share: a rounded window-coloured fill with a hairline edge,
/// and a focus ring while it has the keyboard.
class ChatCardView: NSView {
    private(set) var hasKeyboard = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        wantsLayer = true
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    /// The card's padding: 12 points above and below, 14 either side.
    private static let padding = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

    /// The row along a card's top: its symbol and words, centred on one line.
    static func headRow(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    /// `views` top to bottom inside the card's padding, 8 points apart and 12 after `spaced`; hidden ones take no room.
    func addColumn(_ views: [NSView], spacedAfter spaced: NSView) -> NSStackView {
        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(12, after: spaced)
        column.detachesHiddenViews = true
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        let padding = Self.padding
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: padding.top),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.left),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding.right),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.bottom),
        ])
        return column
    }

    /// A wrapping label wraps at the width inside the card's padding.
    func fitWidth(of label: NSTextField) {
        let width = bounds.width - Self.padding.left - Self.padding.right
        if width > 0, label.preferredMaxLayoutWidth != width {
            label.preferredMaxLayoutWidth = width
            label.invalidateIntrinsicContentSize()
        }
    }

    override func becomeFirstResponder() -> Bool {
        hasKeyboard = true
        noteFocusRingMaskChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        hasKeyboard = false
        noteFocusRingMaskChanged()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        Theme.system(.windowBackground).setFill()
        path.fill()
        Theme.system(.separator).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// A row of push buttons that wraps onto more lines when the card is narrow. The accent one is drawn in the accent
/// colour (the highlighted choice). Buttons are real controls with their own labels and tooltips.
final class ChatButtonRow: NSView {
    struct Item: Equatable {
        var title: String
        var accent: Bool
        var label: String
        var tip: String?
        var enabled = true
    }

    private var items: [Item] = []
    private(set) var buttons: [NSButton] = []
    private var onPick: ((Int) -> Void)?
    private var height: CGFloat = 24

    override var isFlipped: Bool { true }

    func show(_ items: [Item], onPick: @escaping (Int) -> Void) {
        self.onPick = onPick
        guard items != self.items else { return }
        self.items = items
        if buttons.count != items.count {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = items.indices.map { index in
                let button = NSButton(title: "", target: self, action: #selector(clicked(_:)))
                button.bezelStyle = .rounded
                button.controlSize = .regular
                button.tag = index
                addSubview(button)
                return button
            }
        }
        for (button, item) in zip(buttons, items) {
            button.title = item.title
            button.bezelColor = item.accent ? Theme.system(.accent) : nil
            button.keyEquivalent = ""
            button.toolTip = item.tip
            button.isEnabled = item.enabled
            button.setAccessibilityLabel(item.label)
            button.sizeToFit()
        }
        needsLayout = true
        needsDisplay = true
        invalidateIntrinsicContentSize()
    }

    @objc private func clicked(_ sender: NSButton) {
        onPick?(sender.tag)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    /// The highlighted choice also gets an accent outline, which shows in an inactive window too (the accent bezel
    /// shows only while the window is key).
    override func draw(_ dirtyRect: NSRect) {
        guard let index = items.firstIndex(where: \.accent), buttons.indices.contains(index) else { return }
        let frame = buttons[index].frame.insetBy(dx: 1, dy: 2)
        Theme.system(.accent).setStroke()
        let path = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        path.lineWidth = 2
        path.stroke()
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        let gap: CGFloat = 8
        for button in buttons {
            let size = button.fittingSize
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += lineHeight + gap
                lineHeight = 0
            }
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + gap
            lineHeight = max(lineHeight, size.height)
        }
        let total = buttons.isEmpty ? 0 : y + lineHeight
        if total != height {
            height = total
            invalidateIntrinsicContentSize()
        }
    }
}
