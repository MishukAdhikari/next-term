import AppKit
import NextTermCore

/// The queued messages over a composer (plan 050, multi-message queue): one compact row each, in order, with its place
/// ("Queued · 2 of 3"), Edit, Send now and Delete; and, while the queue is paused, "Queue paused" with Resume. Rows come
/// and go in a quiet cross-fade (none with Reduce Motion); a row that stays is the same view, so nothing jumps.
final class MessageQueueView: NSView {
    var onEdit: ((UUID) -> Void)?
    var onSendNow: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onResume: (() -> Void)?

    private let stack = NSStackView()
    private let pausedRow = NSStackView()
    private let pausedLabel = NSTextField(labelWithString: "Queue paused")
    let resumeButton = NSButton(title: "Resume", target: nil, action: nil)
    private(set) var rows: [UUID: QueuedRow] = [:]
    /// The rows in the order shown.
    private(set) var order: [UUID] = []

    /// Fading out after the last row went: a message queued meanwhile fades it back in.
    private var hiding = false

    static let fade: TimeInterval = 0.18
    private static var fades: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        pausedLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pausedLabel.textColor = Theme.system(.secondaryLabel)
        resumeButton.controlSize = .small
        resumeButton.bezelStyle = .rounded
        resumeButton.target = self
        resumeButton.action = #selector(resumeClicked)
        resumeButton.toolTip = "Send the queued messages again, one at a time"
        pausedRow.orientation = .horizontal
        pausedRow.spacing = 8
        pausedRow.alignment = .centerY
        pausedRow.addArrangedSubview(pausedLabel)
        pausedRow.addArrangedSubview(resumeButton)
        pausedRow.isHidden = true
        stack.addArrangedSubview(pausedRow)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Queued messages")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows `queue`: rows made for new messages, kept for those still there, faded out for those gone. `editing` reads
    /// "Editing" on its row.
    func show(_ queue: MessageQueue, editing: UUID?) {
        let ids: [UUID] = queue.messages.map(\.id)
        for id in order where !ids.contains(id) {
            guard let row = rows.removeValue(forKey: id) else { continue }
            fadeOut(row)
        }
        for (index, message) in queue.messages.enumerated() {
            let row: QueuedRow
            if let kept = rows[message.id] {
                row = kept
            } else {
                row = QueuedRow(id: message.id)
                row.onEdit = { [weak self] in self?.onEdit?($0) }
                row.onSendNow = { [weak self] in self?.onSendNow?($0) }
                row.onDelete = { [weak self] in self?.onDelete?($0) }
                rows[message.id] = row
                stack.insertArrangedSubview(row, at: min(index, max(stack.arrangedSubviews.count - 1, 0)))
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                fadeIn(row)
            }
            let words: String = editing == message.id ? "Editing" : queue.rowWords(message.id)
            row.show(message, words: words, spoken: queue.spoken(message.id), first: index == 0)
        }
        // Rows in the queue's order, the paused line last.
        for (index, id) in ids.enumerated() {
            guard let row = rows[id], stack.arrangedSubviews.firstIndex(of: row) != index else { continue }
            stack.removeArrangedSubview(row)
            stack.insertArrangedSubview(row, at: index)
        }
        order = ids
        let paused: Bool = queue.paused && !queue.isEmpty
        if pausedRow.isHidden == paused { pausedRow.isHidden = !paused }
        pausedLabel.stringValue = queue.messages.first?.failure != nil ? "Queue paused: the first message was not sent" : "Queue paused"
        let hidden: Bool = queue.isEmpty
        if hidden != isHidden {
            if hidden {
                hiding = true
                fadeOut(self, remove: false)
            } else {
                isHidden = false
                fadeIn(self)
            }
        } else if !hidden, hiding {
            // Queued while it faded out: back in, not left see-through.
            hiding = false
            fadeIn(self)
        }
        setAccessibilityLabel(queue.isEmpty ? "Queued messages" : "Queued messages: " + (queue.countWords ?? ""))
    }

    private func fadeIn(_ view: NSView) {
        guard Self.fades, window != nil else { view.alphaValue = 1; return }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fade
            view.animator().alphaValue = 1
        }
    }

    private func fadeOut(_ view: NSView, remove: Bool = true) {
        let finish = { [weak self, weak view] in
            guard let view else { return }
            if remove {
                self?.stack.removeArrangedSubview(view)
                view.removeFromSuperview()
            } else if self?.order.isEmpty == true {
                view.isHidden = true
                view.alphaValue = 1
                self?.hiding = false
            }
        }
        guard Self.fades, window != nil else { return finish() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fade
            view.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { finish() } })
    }

    @objc private func resumeClicked() { onResume?() }

    #if DEBUG
    /// For the self-test: each row's words, in order.
    var shownWords: [String] { order.compactMap { rows[$0]?.status.stringValue } }
    var pausedShown: Bool { !pausedRow.isHidden && !isHidden }
    #endif
}

/// One queued message: its first line, its place, and Edit, Send now and Delete.
final class QueuedRow: NSView {
    let id: UUID
    var onEdit: ((UUID) -> Void)?
    var onSendNow: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    private let summary = NSTextField(labelWithString: "")
    let status = NSTextField(labelWithString: "")
    let edit = QueuedRow.button("pencil", label: "Edit", tip: "Edit this message (\u{2191} in an empty box edits the last)")
    let sendNow = QueuedRow.button("arrow.up.circle", label: "Send now", tip: "Send this one next, as soon as the agent can take it")
    let delete = QueuedRow.button("xmark", label: "Delete", tip: "Delete this message from the queue")

    init(id: UUID) {
        self.id = id
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        summary.font = .systemFont(ofSize: 12)
        summary.textColor = Theme.system(.text)
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        status.textColor = Theme.system(.secondaryLabel)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.init(740), for: .horizontal)
        edit.target = self
        edit.action = #selector(editClicked)
        sendNow.target = self
        sendNow.action = #selector(sendNowClicked)
        delete.target = self
        delete.action = #selector(deleteClicked)
        let row = NSStackView(views: [summary, status, edit, sendNow, delete])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.setCustomSpacing(10, after: summary)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func button(_ symbol: String, label: String, tip: String) -> NSButton {
        let button = ComposerButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = Theme.system(.secondaryLabel)
        button.toolTip = tip
        button.setAccessibilityLabel(label)
        button.refusesFirstResponder = true
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 18).isActive = true
        button.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return button
    }

    func show(_ message: MessageQueue.Message, words: String, spoken: String, first: Bool) {
        if summary.stringValue != message.summary { summary.stringValue = message.summary }
        var shown: String = words
        var extras: [String] = []
        if !message.images.isEmpty, !message.text.isEmpty { extras.append(message.images.count == 1 ? "1 image" : "\(message.images.count) images") }
        if message.comments > 0, !message.text.isEmpty { extras.append(message.comments == 1 ? "1 comment" : "\(message.comments) comments") }
        if !extras.isEmpty { shown = (extras + [words]).joined(separator: ChatUsageLine.separator) }
        if let failure = message.failure { shown = words + ChatUsageLine.separator + failure }
        if status.stringValue != shown { status.stringValue = shown }
        status.textColor = message.failure != nil ? Theme.system(.red) : Theme.system(.secondaryLabel)
        status.toolTip = message.failure
        summary.toolTip = message.text.isEmpty ? nil : String(message.text.prefix(600))
        setAccessibilityLabel(spoken)
    }

    @objc private func editClicked() { onEdit?(id) }
    @objc private func sendNowClicked() { onSendNow?(id) }
    @objc private func deleteClicked() { onDelete?(id) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.system(.label).withAlphaComponent(0.04).setFill()
        path.fill()
        Theme.system(.separator).withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
