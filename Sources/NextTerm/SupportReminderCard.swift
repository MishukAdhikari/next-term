import AppKit
import NextTermCore

/// The supporter reminder (plan 051 U5): a small card at the bottom right of the user's window, at most once a month.
/// Never modal and never takes the keyboard: the window behind keeps working, and the card goes with it. Support Next
/// Term opens the checkout in the browser, I Already Support opens Settings › General › Support, Skip closes it.
@MainActor
final class SupportReminderCard: NSPanel {
    static let cardID = "support-reminder-card"

    var onSupport: (() -> Void)?
    var onAlready: (() -> Void)?
    var onSkip: (() -> Void)?
    private(set) weak var host: NSWindow?
    let supportButton = NSButton(title: SupportReminder.supportButton, target: nil, action: nil)
    let alreadyButton = NSButton(title: SupportReminder.alreadyButton, target: nil, action: nil)
    let skipButton = NSButton(title: SupportReminder.skipButton, target: nil, action: nil)

    init(over window: NSWindow) {
        host = window
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        identifier = NSUserInterfaceItemIdentifier(Self.cardID)
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        setAccessibilityLabel(SupportReminder.title)

        let title = NSTextField(labelWithString: SupportReminder.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let message = NSTextField(wrappingLabelWithString: SupportReminder.message)
        message.font = .systemFont(ofSize: 12)
        message.textColor = Theme.system(.secondaryLabel)
        message.preferredMaxLayoutWidth = 308
        for (button, action) in [(supportButton, #selector(supportClicked)), (alreadyButton, #selector(alreadyClicked)),
                                 (skipButton, #selector(skipClicked))] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.target = self
            button.action = action
            button.keyEquivalent = ""
        }
        supportButton.bezelColor = Theme.system(.accent)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [supportButton, alreadyButton, spacer, skipButton])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        let stack = NSStackView(views: [title, message, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: message)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 340),
        ])
        contentView = background
        background.layoutSubtreeIfNeeded()
        setContentSize(stack.fittingSize)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Over its window's bottom right, as a child window that moves and hides with it.
    func present() {
        guard let host else { return }
        let margin: CGFloat = 16
        let frame = host.frame
        setFrameOrigin(NSPoint(x: frame.maxX - self.frame.width - margin, y: frame.minY + margin + 28))
        host.addChildWindow(self, ordered: .above)
        orderFront(nil)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: SupportReminder.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func dismiss() {
        host?.removeChildWindow(self)
        orderOut(nil)
        close()
    }

    @objc private func supportClicked() { onSupport?() }
    @objc private func alreadyClicked() { onAlready?() }
    @objc private func skipClicked() { onSkip?() }
}
