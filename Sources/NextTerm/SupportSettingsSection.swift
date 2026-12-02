import AppKit
import NextTermCore

/// Settings › General › Support (plan 051 U4): where the supporter license stands, a field to paste one, the checkout,
/// and restore by email. Only while SupporterProgram.isLive. Paying turns the monthly reminder off and shows Supporter
/// in About; it unlocks nothing else, and nothing ever stops working.
@MainActor
final class SupportSettingsSection: NSStackView {
    static let sectionID = "settings-support"

    let label = NSTextField(labelWithString: "Support:")
    let statusLine = NSTextField(wrappingLabelWithString: "")
    let licenseField = NSTextField()
    let addButton = NSButton(title: "Add License", target: nil, action: nil)
    let removeButton = NSButton(title: "Remove License", target: nil, action: nil)
    let supportButton = NSButton(title: "Support Next Term\u{2026}", target: nil, action: nil)
    let restoreButton = NSButton(title: "Restore by Email\u{2026}", target: nil, action: nil)
    let problemLine = NSTextField(labelWithString: "")
    /// The problem line's row: hidden whole, so no blank row sits there while there is nothing to say.
    private var problemRow: NSView?

    init(noteWidth: CGFloat, row: (NSTextField, [NSView]) -> NSStackView, blank: () -> NSTextField) {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(Self.sectionID)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        statusLine.preferredMaxLayoutWidth = noteWidth
        licenseField.placeholderString = "Paste your license here"
        licenseField.setAccessibilityLabel("Supporter license")
        licenseField.widthAnchor.constraint(equalToConstant: 220).isActive = true
        licenseField.lineBreakMode = .byTruncatingMiddle
        licenseField.cell?.usesSingleLineMode = true
        for (button, action) in [(addButton, #selector(addClicked)), (removeButton, #selector(removeClicked)),
                                 (supportButton, #selector(supportClicked)), (restoreButton, #selector(restoreClicked))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        problemLine.textColor = Theme.system(.red)
        problemLine.font = .systemFont(ofSize: 11)
        let note = NSTextField(wrappingLabelWithString: "Next Term is free, and it stays free. Support turns the monthly "
            + "reminder off and shows Supporter in About. It unlocks nothing else, and nothing ever stops working.")
        note.textColor = Theme.system(.secondaryLabel)
        note.font = .systemFont(ofSize: 11)
        note.preferredMaxLayoutWidth = noteWidth
        supportButton.setAccessibilityHelp(note.stringValue)
        let buttonsRow = row(blank(), [supportButton, restoreButton])
        restoreButton.isHidden = SupporterProgram.current.restoreURL == nil
        let problemRow = row(blank(), [problemLine])
        problemRow.isHidden = true
        self.problemRow = problemRow
        for view in [row(label, [statusLine]), buttonsRow, row(blank(), [licenseField, addButton]), problemRow,
                     row(blank(), [removeButton]), row(blank(), [note])] {
            addArrangedSubview(view)
        }
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(supporterChanged), name: Supporter.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The license changed (added here or by a link, removed, refreshed): an old problem no longer applies.
    @objc private func supporterChanged() {
        showProblem(nil)
        refresh()
    }

    /// Whether the problem row shows.
    var problemShown: Bool { problemRow?.isHidden == false }

    private func showProblem(_ text: String?) {
        problemLine.stringValue = text ?? ""
        problemRow?.isHidden = text == nil
    }

    func refresh() {
        let supporter = Supporter.shared
        let status = supporter.status
        statusLine.stringValue = SupporterLicense.describe(status, kind: supporter.license?.kind, formatter: Supporter.day)
        removeButton.superview?.isHidden = supporter.licenseText == nil
    }

    @objc func addClicked() {
        let text = licenseField.stringValue
        switch Supporter.shared.add(text) {
        case .success:
            licenseField.stringValue = ""
            showProblem(nil)
        case .failure(let problem):
            showProblem(Supporter.words(for: problem))
        }
        refresh()
    }

    @objc private func removeClicked() {
        let alert = NSAlert()
        alert.messageText = "Remove your supporter license?"
        alert.informativeText = "The monthly reminder comes back. You can add the license again at any time."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.returnCancels()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Supporter.shared.remove()
    }

    @objc private func supportClicked() { Supporter.openCheckout() }
    @objc private func restoreClicked() { Supporter.openRestore() }
}
