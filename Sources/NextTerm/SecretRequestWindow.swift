import AppKit
import NextTermCore

/// `request_secret`'s window: an agent asks the user to type or paste a key into Next Term. The agent gets
/// back only the status and the name. "Where it came from" starts empty and only the user fills it: no argument of the
/// agent's reaches it.
///
/// It is an ordinary window, listed in the Window menu and in the ⌘` cycle, but it never takes the keyboard on
/// its own: it opens in front without becoming key, and clicking a field makes it key. It has no default button, so a
/// Return meant for something else never saves; Return in the value field does, once the key is typed there (the user
/// clicked into it to type it). Closing it declines.
@MainActor
final class SecretRequestWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    struct Content {
        /// "Codex asks you to add STRIPE_KEY".
        var title: String
        /// Who asks, as Next Term knows it.
        var askedBy: String
        /// The agent's reason, in its own words.
        var agentWords: String?
        /// The name the agent asked for.
        var name: String
        /// What it's for, prefilled from the agent's reason (cut to 200 characters).
        var purpose: String
    }

    /// What the user filled in.
    struct Form {
        var name: String
        var purpose: String
        /// `agent` until the user edits what it's for.
        var purposeBy: SecretVault.PurposeBy
        var value: SecretBytes
        var writeOnly: Bool
        /// "Where it came from", as the user typed it or took a suggestion; nil for none.
        var link: String?
        var linkFrom: SecretVault.LinkFrom?
    }

    static let writeOnlyLine = "Next Term never shows or copies this key again. Commands you allow still get it. "
        + "Keep your own copy if you\u{2019}ll need it on another Mac. This can\u{2019}t be undone."
    static let shortLine = "Shorter than 12 characters: Next Term can\u{2019}t hide it by value in what agents read."

    private let content: Content
    private let onSave: (Form) -> Void
    private let onDecline: (_ stopAsking: Bool) -> Void

    private(set) var nameField = NSTextField()
    private(set) var purposeField = NSTextField()
    private(set) var valueField = NSSecureTextField()
    private(set) var writeOnlyBox: NSButton!
    private(set) var saveButton: PrimaryButton!
    private(set) var declineButton: NSButton!
    private(set) var stopButton: NSButton!
    private let savedAsLabel = NSTextField(labelWithString: "")
    /// What Never show means, while it is ticked.
    private var writeOnlyLineLabel: NSTextField?
    private let replaceLabel = NSTextField(wrappingLabelWithString: "")
    private let shortLabel = NSTextField(wrappingLabelWithString: SecretRequestWindow.shortLine)
    private(set) var statusLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var linkField = SecretLinkField()
    private var purposeEdited = false
    /// "Never show this key" as the user left it, or as Settings › Secrets › New keys starts it: what the box shows for
    /// a new name. A stored key never shown shows it ticked and dimmed instead, since it can't be undone.
    private var chosenNeverShow = false
    /// The pastes that reach the value field (`SecretPasteWatch`).
    private var pasteWatch: SecretPasteWatch?
    /// The pasteboard's change count at the last paste into the value field.
    var pastedAt: Int? { pasteWatch?.pastedAt }
    private var answered = false
    private(set) var isBusy = false

    init(_ content: Content, onSave: @escaping (Form) -> Void, onDecline: @escaping (_ stopAsking: Bool) -> Void) {
        self.content = content
        self.onSave = onSave
        self.onDecline = onDecline
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 420), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = SecretApprovalPanel.sanitized(content.title, limit: 200)
        window.keepsItsOwnFrame()
        DialogKeys.join(window) // Tab and Return through its buttons
        window.titleVisibility = .hidden // the heading says it once; the title stays for VoiceOver and the Window menu
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        // A paste into the value field, by ⌘V, Edit › Paste or the field's menu: its change count, never its contents.
        pasteWatch = SecretPasteWatch(valueField)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: building

    private func build() {
        guard let view = window?.contentView else { return }
        let inner = ApprovalLayout.inner(500)
        var top: [NSView] = [ApprovalLayout.heading(SecretApprovalPanel.sanitized(content.title, limit: 200), width: inner)]
        if let words = content.agentWords.map({ SecretApprovalPanel.sanitized($0, limit: 500) }), !words.isEmpty {
            top.append(ApprovalLayout.agentWords(words, who: nil, width: inner))
        }
        let asker = content.askedBy.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
        top.append(ApprovalLayout.secondary("Asked by \(SecretApprovalPanel.sanitized(asker, limit: 300)).", width: inner))
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.isHidden = true
        let fields = ApprovalLayout.group(fieldRows())
        fields.spacing = 6
        let views: [NSView] = [ApprovalLayout.group(top), fields, ApprovalLayout.group([statusLabel, buttonRow()])]

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = ApprovalLayout.groupSpacing
        stack.edgeInsets = DialogFit.insets
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        var constraints = [
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 500),
        ]
        for row in stack.arrangedSubviews { constraints.append(row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40)) }
        for group in stack.arrangedSubviews.compactMap({ $0 as? NSStackView }) {
            for row in group.arrangedSubviews where row is NSTextField || row is NSStackView || row is NSSecureTextField {
                constraints.append(row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40))
            }
        }
        NSLayoutConstraint.activate(constraints)
        // A click into the window puts the keyboard where the user has something to do: the value.
        window?.initialFirstResponder = valueField
        refreshName()
    }

    private func fieldRows() -> [NSView] {
        nameField.stringValue = content.name
        nameField.placeholderString = "NAME"
        nameField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        nameField.delegate = self
        nameField.setAccessibilityLabel("Name")
        savedAsLabel.font = .systemFont(ofSize: 11)
        savedAsLabel.textColor = .secondaryLabelColor
        replaceLabel.font = .systemFont(ofSize: 12)
        replaceLabel.isHidden = true
        purposeField.stringValue = content.purpose
        purposeField.placeholderString = "What it\u{2019}s for (agents see this)"
        purposeField.delegate = self
        purposeField.setAccessibilityLabel("What it\u{2019}s for")
        valueField.placeholderString = "Paste or type the key"
        valueField.delegate = self
        valueField.setAccessibilityLabel("Value, hidden key")
        shortLabel.font = .systemFont(ofSize: 11)
        shortLabel.textColor = .secondaryLabelColor
        shortLabel.isHidden = true
        writeOnlyBox = NSButton(checkboxWithTitle: SecretNewKeyDefaults.keyNeverShowTitle, target: self,
                                action: #selector(neverShowChanged))
        // Ticked when Settings › Secrets › New keys says to never show their values.
        chosenNeverShow = SecretNewKeyDefaults.neverShow
        writeOnlyBox.state = chosenNeverShow ? .on : .off
        let writeOnlyLine = SecretApprovalPanel.label(Self.writeOnlyLine, size: 11)
        writeOnlyLine.textColor = .secondaryLabelColor
        writeOnlyLineLabel = writeOnlyLine
        // Captioned as the other fields are: plain and secondary.
        linkField.captionLabel.font = .systemFont(ofSize: 11)
        linkField.captionLabel.textColor = .secondaryLabelColor
        linkField.onChange = { [weak self] in self?.refreshName() }
        linkField.value = { [weak self] in self.map { SecretBytes(utf8: $0.valueField.stringValue) } }
        linkField.suggest(value: nil, name: content.name)
        // What the user came to do first: the name and its value; then what the key is for and where it came from.
        return [Self.caption("Name"), nameField, savedAsLabel, replaceLabel, Self.caption("Value"), valueField, shortLabel,
                writeOnlyBox, writeOnlyLine, Self.caption("What it\u{2019}s for"), purposeField, linkField]
    }

    /// A field's label: plain and secondary, so the heading stays the one bold line.
    private static func caption(_ text: String) -> NSTextField { ApprovalLayout.caption(text) }

    private func buttonRow() -> NSView {
        stopButton = NSButton(title: "Don’t Ask Again", target: self, action: #selector(declineAndStop))
        declineButton = NSButton(title: "Decline", target: self, action: #selector(decline))
        saveButton = PrimaryButton(title: "Save", target: self, action: #selector(save))
        // Save is the primary, by a click only, even once the window is key; Escape declines.
        return ApprovalLayout.buttonRow(left: [stopButton], decline: declineButton, primary: saveButton)
    }

    // MARK: showing

    /// The windows on screen, kept until they close: one that says Saved outlives its request.
    private static var onScreen: [SecretRequestWindow] = []

    /// In front without taking the keyboard; the Dock icon bounces when Next Term is in the background.
    func present() {
        guard let window else { return }
        Self.onScreen.append(self)
        window.layoutIfNeeded()
        window.center()
        window.orderFront(nil)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// The name as it will be saved: uppercased, spaces and hyphens made `_`.
    nonisolated static func normalized(_ typed: String) -> String {
        String(typed.uppercased().map { $0 == " " || $0 == "-" ? "_" : $0 })
    }

    var name: String { Self.normalized(nameField.stringValue.trimmingCharacters(in: .whitespaces)) }

    /// A paste into the value field, as the self-test makes one (it runs in release builds too): the change count it is
    /// compared with on Save. A real paste is recorded by `pasteWatch` when it reaches the field.
    func recordPaste() {
        pasteWatch?.record()
    }

    /// Return in the value field saves, once Save can: the key was typed or pasted there, so the Return is the user's.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === valueField, selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if saveButton?.isEnabled == true { save() }
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === nameField {
            let shown = Self.normalized(nameField.stringValue)
            if shown != nameField.stringValue { nameField.stringValue = shown }
        } else if field === purposeField {
            purposeEdited = true
        }
        if field === nameField || field === valueField {
            linkField.suggest(value: SecretBytes(utf8: valueField.stringValue), name: name)
        }
        refreshName()
    }

    @objc private func neverShowChanged() {
        // A click reaches the box only while it can change; a stored key never shown keeps its tick.
        if writeOnlyBox.isEnabled { chosenNeverShow = writeOnlyBox.state == .on }
        refreshName()
    }

    /// "Saved as …" or the rule, the replace line for a stored name, the short-value line, "Never show this key" (ticked
    /// and dimmed for a stored key never shown), and Save's state.
    private func refreshName() {
        let name = self.name
        let valid = StoredSecretName.isValid(name)
        savedAsLabel.stringValue = valid ? "Saved as \(name)" : StoredSecretName.rule
        savedAsLabel.textColor = valid ? .secondaryLabelColor : .systemOrange
        // "Saved as" says something only when the name typed is not the one saved.
        savedAsLabel.isHidden = valid && name == nameField.stringValue
        let stored = valid ? SecretsStore.shared.index?.entry(named: name) : nil
        replaceLabel.stringValue = stored.map { Self.replaceLine($0) } ?? ""
        replaceLabel.isHidden = stored == nil
        replaceLabel.setAccessibilityLabel(stored == nil ? nil : "Warning: \(replaceLabel.stringValue)")
        let neverShown: Bool = stored?.writeOnly == true
        let ticked: Bool = neverShown || chosenNeverShow
        writeOnlyBox?.state = ticked ? .on : .off
        writeOnlyBox?.isEnabled = !neverShown && !isBusy && !answered
        writeOnlyBox?.toolTip = neverShown ? Self.neverShownTip : nil
        writeOnlyLineLabel?.isHidden = !ticked
        // A stored key keeps what it's for and its page: Save replaces only its value.
        purposeField.isEnabled = stored == nil && !isBusy
        linkField.setEnabled(stored == nil && !isBusy && !answered)
        linkField.refresh()
        let linkOK: Bool = stored != nil || !linkField.blocksSave
        let length = valueField.stringValue.trimmingCharacters(in: .whitespaces).utf8.count
        shortLabel.isHidden = length == 0 || length >= SecretMask.minimumLength
        saveButton?.isEnabled = !isBusy && !answered && valid && length > 0 && linkOK
    }

    /// The box's tooltip for a stored key never shown.
    static let neverShownTip = "This key is never shown, and stays so."

    /// The line for a name already stored.
    static func replaceLine(_ entry: SecretVault.Entry) -> String {
        let day = SecretRequests.dayText(entry.created)
        let whose = entry.addedByUser ? "the key you added on \(day)" : "the key an agent saved on \(day)"
        return "This replaces \(whose). Commands and MCP servers that use it will get the value you enter here. "
            + "What it\u{2019}s for stays as it is."
    }

    // MARK: answers

    @objc private func save() {
        guard !answered, !isBusy else { return }
        let name = self.name
        guard StoredSecretName.isValid(name) else { return }
        let value = SecretBytes(utf8: valueField.stringValue)
        let purpose = purposeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let link: String? = linkField.text.isEmpty ? nil : linkField.text
        // A stored key never shown stays so, whatever the box says (the vault keeps it too).
        let neverShown: Bool = SecretsStore.shared.index?.entry(named: name)?.writeOnly == true
        let writeOnly: Bool = neverShown || writeOnlyBox.state == .on
        onSave(Form(name: name, purpose: purpose, purposeBy: purposeEdited ? .user : .agent, value: value,
                    writeOnly: writeOnly, link: link, linkFrom: link == nil ? nil : linkField.linkFrom))
    }

    @objc private func decline() { answer(stopAsking: false) }

    @objc private func declineAndStop() { answer(stopAsking: true) }

    private func answer(stopAsking: Bool) {
        guard !answered, !isBusy else { return }
        answered = true
        onDecline(stopAsking)
        close()
    }

    /// Save is waiting for Touch ID or the password.
    func setBusy(_ busy: Bool) {
        isBusy = busy
        for field in [nameField, purposeField, valueField] { field.isEnabled = !busy }
        for button in [stopButton, declineButton] { button?.isEnabled = !busy }
        window?.standardWindowButton(.closeButton)?.isEnabled = !busy
        setStatus(busy ? "Waiting for Touch ID or your password…" : "")
        // refreshName dims "Never show this key" while busy, and for a stored key never shown.
        refreshName()
    }

    /// Touch ID or the password was cancelled or failed: back to where the user was.
    func notApproved(_ text: String = "Not approved.") {
        setBusy(false)
        setStatus(text)
    }

    /// Saved: the value field is emptied, and the window says so, with the clipboard line when it cleared one.
    func showSaved(_ name: String, clearedClipboard: Bool) {
        answered = true
        isBusy = false
        valueField.stringValue = ""
        for field in [nameField, purposeField, valueField] { field.isEnabled = false }
        linkField.setEnabled(false)
        for button in [stopButton, declineButton, writeOnlyBox] { button?.isHidden = true }
        saveButton.title = "Close" // the one button left, still the primary
        saveButton.keyEquivalent = "\r" // nothing left to approve: Return closes
        saveButton.isEnabled = true
        saveButton.action = #selector(closeSaved)
        window?.standardWindowButton(.closeButton)?.isEnabled = true
        setStatus("Saved \(name)." + (clearedClipboard ? " " + SecretClipboard.clearedLine : ""))
    }

    @objc private func closeSaved() { close() }

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.isHidden = text.isEmpty
        guard !text.isEmpty, let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Ends the window after its request was answered elsewhere (a pause, a drop).
    func finish() {
        answered = true
        valueField.stringValue = ""
        close()
    }

    /// Closing the window without choosing is a decline.
    func windowWillClose(_ notification: Notification) {
        valueField.stringValue = ""
        let closing = self
        DispatchQueue.main.async { MainActor.assumeIsolated { Self.onScreen.removeAll { $0 === closing } } }
        guard !answered else { return }
        answered = true
        onDecline(false)
    }
}
