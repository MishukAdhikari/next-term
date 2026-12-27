import AppKit
import NextTermCore

/// Settings › Secrets' "Agents look here first": what the next-term-secrets copy does, its state, and Remove, or Restore
/// once the user removed it. Next Term writes the copy itself (BuiltInSkillInstall), so there is nothing to add.
@MainActor
final class SecretsSkillSettingView: NSStackView {
    private(set) var restoreButton = NSButton(title: "Restore", target: nil, action: nil)
    private(set) var removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private(set) var stateLabel = ApprovalLayout.help("")
    private let buttonRow = NSStackView()
    private let skill: BuiltInSkill = .secrets

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = ApprovalLayout.groupSpacing
        let heading = NSTextField(labelWithString: BuiltInSkillCopy.secretsTitle)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let help = ApprovalLayout.help(BuiltInSkillCopy.secretsHelp)
        restoreButton.target = self
        restoreButton.action = #selector(restore)
        restoreButton.setAccessibilityLabel("Restore the next-term-secrets skill for your agents")
        removeButton.target = self
        removeButton.action = #selector(remove)
        removeButton.setAccessibilityLabel("Remove the next-term-secrets skill from your agents")
        for button in [restoreButton, removeButton] { buttonRow.addArrangedSubview(button) }
        buttonRow.spacing = 8
        for view in [heading, help, stateLabel, buttonRow] { addArrangedSubview(view) }
        setCustomSpacing(ApprovalLayout.rowSpacing, after: heading)
        setCustomSpacing(ApprovalLayout.rowSpacing, after: stateLabel)
        for view in [help, stateLabel] { view.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true }
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: BuiltInSkillInstall.changed, object: nil)
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc func reload() {
        let state: BuiltInSkillCopy.State = BuiltInSkillInstall.state(skill)
        let declined: Bool = BuiltInSkillInstall.declined.contains(skill.name)
        let ours: Bool = state == .current || state == .stale
        // Which agents have it: the skills folder's, and Claude Code through its link or why not.
        stateLabel.stringValue = BuiltInSkillCopy.secretsSummary(state, declined: declined)
            + (ours ? " " + BuiltInSkillInstall.claudeNote(skill.name) : "")
        stateLabel.setAccessibilityLabel(nil)
        restoreButton.isHidden = !(state == .absent && declined)
        removeButton.isHidden = !ours
        buttonRow.isHidden = restoreButton.isHidden && removeButton.isHidden
    }

    /// A refusal or failure: shown and said, as the other Secrets views say theirs, and the row read again first.
    private func problem(_ text: String) {
        reload()
        stateLabel.stringValue = text
        stateLabel.setAccessibilityLabel("Warning: " + text)
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// After Restore or Remove one button hides: the keyboard goes to the one shown.
    private func focusShownButton() {
        window?.makeFirstResponder(restoreButton.isHidden ? removeButton : restoreButton)
    }

    @objc private func restore() {
        if let text = BuiltInSkillInstall.restore(skill) { problem(text) } else { focusShownButton() }
    }

    @objc private func remove() {
        if let text = BuiltInSkillInstall.remove(skill) { problem(text) } else { focusShownButton() }
    }
}
