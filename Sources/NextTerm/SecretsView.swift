import AppKit
import NextTermCore

/// The list of stored keys, shared by Settings › Secrets and the Secrets window: what guards them, each key with what
/// it's for, its page's host, a lock for one never shown, when its value was set and its last use; the key buttons; the
/// approvals in force; what is paused; and the limits, said plainly. Each change asks for Touch ID or the Mac password
/// once.
@MainActor
final class SecretsView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    /// Whether "Let agents control Next Term" is on (the self-test sets its own, so the socket stays up).
    static var agentControlIsOn: () -> Bool = { AppDelegate.shared.agentControl }
    /// Where the import looks and what runs now (the self-test points it at a temporary home).
    static var importSetup: () -> SecretImportSheet.Setup = {
        var setup = SecretImportSheet.Setup()
        var seen = Set<String>()
        setup.projects = AppDelegate.shared.controllers.compactMap(\.project).filter { seen.insert($0).inserted }
        setup.agentControl = SecretsView.agentControlIsOn()
        setup.isOpen = { SecretsView.isRunning($0) }
        setup.nxtrm = SecretImportSheet.nxtrmCommand()
        return setup
    }

    /// Whether the app with this bundle identifier runs now: asked each time, on any thread.
    nonisolated static func isRunning(_ bundle: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
    }
    static let docsURL = URL(string: "https://nxtrm.mishuk.me/docs/secrets/")!

    static let secureEnclaveLine = "Protected by this Mac’s Secure Enclave. Using a key needs your approval with Touch ID or your password."
    static let recoveryLine = "Protected by this Mac’s Secure Enclave, with a copy of its key in your login keychain so updates keep working. "
        + "Using a key needs your approval with Touch ID or your password."
    static let lessProtectedLine = "Less protected: this Mac has no Secure Enclave. Next Term asks for Touch ID or your password, but the key "
        + "that opens Secrets is in your login keychain."
    static let cantOpenLine = "These keys were saved on another Mac, or this Mac’s Secure Enclave was reset, so they can’t be opened here."
    static let tamperedLine = "Secrets’ file was changed outside Next Term, so no key is released. Start Over, or restore the file from a backup."
    static let tooLargeLine = "Secrets’ file is larger than Next Term can read (8 MB), so no key is released. Start Over, or restore an "
        + "older copy of the file from a backup."
    static let unlistedLine = "Next Term’s list of the vaults it made on this Mac is missing from the login keychain, so it can\u{2019}t tell these "
        + "keys are its own, and no key is released. Start Over to make a new vault."
    static let agentControlLine = "Agents and MCP servers can’t use these keys while “Let agents control Next Term” is off "
        + "(Settings › Editor › Agents)."
    static let writeOnlyLine = "Never shown: Next Term never shows or copies this key. Replace it to change it."
    static let emptyLine = "No keys yet. Add one, or import them from a file or your MCP configs."
    static let footer = "A command you allow gets the key and can send it anywhere. While it runs, other programs and agents running as "
        + "you can read it.\nMasking hides stored keys in what agents read through Next Term, but not keys under 12 characters or keys a "
        + "program changes before printing.\nA key set to \u{201C}Never show this key\u{201D} is never shown or copied, even to you."
    static let revokeHelp = "Stops new starts. A server already running keeps the key until it quits."

    private let content = NSStackView()
    private(set) var statusLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var startOverButton = NSButton(title: "Start Over…", target: nil, action: nil)
    private(set) var agentControlLabel = NSTextField(wrappingLabelWithString: SecretsView.agentControlLine)
    private(set) var table = SettingsListTable()
    private let tableScroll = NSScrollView()
    private(set) var emptyLabel = ApprovalLayout.help(SecretsView.emptyLine)
    private(set) var writeOnlyLabel = ApprovalLayout.help(SecretsView.writeOnlyLine)
    /// Over the buttons that act on a key: which key, or, with none selected, what to do first. It keeps its line either
    /// way, so selecting a key never moves the buttons.
    private(set) var selectionLabel = NSTextField(labelWithString: SecretsView.selectHint)
    static let deleteTitle = "Delete…"
    static let selectHint = "Select a key to edit, reveal or copy it."
    private(set) var actionLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var addButton = NSButton(title: "Add…", target: nil, action: nil)
    private(set) var editButton = NSButton(title: "Edit…", target: nil, action: nil)
    private(set) var replaceButton = NSButton(title: "Replace…", target: nil, action: nil)
    private(set) var rotateButton = NSButton(title: "Rotate…", target: nil, action: nil)
    private(set) var deleteButton = NSButton(title: SecretsView.deleteTitle, target: nil, action: nil)
    private(set) var revealButton = NSButton(title: "Reveal", target: nil, action: nil)
    private(set) var copyButton = NSButton(title: "Copy", target: nil, action: nil)
    /// Never Show This Key…: in the row of value buttons, and in a key's right-click menu, which takes its title.
    private(set) var writeOnlyButton = NSButton(title: SecretsView.neverShowTitle, target: nil, action: nil)
    /// Import From: A File… and MCP Configs….
    private(set) var importMenuButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let allowedBox = NSStackView()
    /// The Always approvals, by key (SecretsViewAlways.swift).
    let alwaysBox = NSStackView()
    private(set) var allowedRows: [(grant: SecretGrant, revoke: NSButton)] = []
    private(set) var revokeAllButton = NSButton(title: "Revoke All", target: nil, action: nil)
    private let pausedBox = NSStackView()
    private(set) var pausedRows: [(text: String, resume: NSButton)] = []
    /// Recent imports.
    let importsBox = NSStackView()
    /// "Remind me in Notification Center" and the reminder new keys start with.
    private(set) var reminderSettings = SecretReminderSettingsView()
    /// New keys: "Never show their values" and "Ask for Touch ID every time they’re used".
    private(set) var newKeySettings = SecretNewKeySettingsView()
    /// "Agents look here first": the next-term-secrets skill added to agents' own skills folder, or not.
    private(set) var skillSetting = SecretsSkillSettingView()
    private var resumeActions: [ObjectIdentifier: () -> Void] = [:]

    private(set) var entries: [SecretVault.Entry] = []
    /// The confirm on screen (Never Show This Key…, Delete…, Start Over…, the Secrets menu's Pause and Revoke All), for the
    /// self-test.
    private(set) var alert: NSAlert?
    private(set) var sheet: SecretEditSheet?
    private(set) var rotateSheet: SecretRotateSheet?
    private(set) var revealPopover: NSPopover?
    private(set) var revealField: NSTextField?
    /// The copy button at the revealed value's right edge, and the value it copies: held only while it shows.
    private(set) var revealCopy: NSButton?
    private var revealedValue: SecretBytes?
    private var revealedName: String?
    private(set) var importSheet: SecretImportSheet?
    /// Import From › A File…'s sheet, while it is open.
    var fileImportSheet: SecretFileImportSheet?
    /// Import From › 1Password…, Bitwarden… or Bitwarden Secrets Manager…, while it is open.
    var managerSheet: SecretManagerImportSheet?
    /// Recent imports' copy-ins, with their Undo buttons.
    var copyInRows: [(record: SecretCopyIn.Record, undo: NSButton)] = []
    /// Recent imports, by batch, with their Undo buttons.
    private(set) var importRows: [(batch: String, backups: [SecretImport.EntryBackup], undo: NSButton)] = []
    /// The checkbox in Undo's confirm: also delete the keys from Secrets.
    private(set) var undoDeleteBox: NSButton?
    private var timer: Timer?
    /// The Mac locking and Next Term hiding end Reveal.
    private var endObservers: [NSObjectProtocol] = []
    /// Watch the window this view is in, whichever it is, for its close and its minimizing.
    private var windowObservers: [NSObjectProtocol] = []
    /// A Reveal still asking for Touch ID.
    private var revealTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: SecretsStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: SecretRequests.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: SecretAlways.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAges), name: SecretReminders.checked, object: nil)
        for name in [SecretsStore.locked, NSApplication.willHideNotification] {
            endObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endReveal() }
            })
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        for observer in endObservers + windowObservers { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        watchWindow()
        guard window != nil else { return endReveal() } // another Settings tab: a revealed key, and one asked for, go with it
        // Time left on approvals, once a minute.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        timer?.tolerance = 5 // its wakeups may join the system's others
        SecretsStore.shared.reloadIfChanged()
        reload()
    }

    /// Closing a window leaves its content view in it, so Settings closing (⌘W) would leave a revealed key behind: the
    /// window's close ends Reveal, whichever window holds this view. So does its minimizing, so a Touch ID up for
    /// Reveal can't be approved for a value nobody would see, and a value shown doesn't come back with the window.
    private func watchWindow() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
        guard let window else { return }
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endReveal() }
            })
        }
    }

    // MARK: layout

    private func build() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = SecretsFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        addSubview(scroll)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = ApprovalLayout.sectionSpacing
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])

        statusLabel.font = .systemFont(ofSize: 12)
        startOverButton.target = self
        startOverButton.action = #selector(startOver)
        startOverButton.bezelStyle = .rounded
        agentControlLabel.font = .systemFont(ofSize: 12)
        agentControlLabel.textColor = .systemOrange
        buildTable()
        selectionLabel.lineBreakMode = .byTruncatingMiddle
        selectionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actionLabel.font = .systemFont(ofSize: 12)
        actionLabel.isHidden = true
        let keyActions: [(NSButton, Selector)] = [(addButton, #selector(add)), (editButton, #selector(edit)), (replaceButton, #selector(replace)),
                                                  (rotateButton, #selector(rotateKey)), (deleteButton, #selector(deleteKey)),
                                                  (revealButton, #selector(reveal)), (copyButton, #selector(copyKey)),
                                                  (writeOnlyButton, #selector(makeWriteOnly)), (revokeAllButton, #selector(revokeAll))]
        for (button, action) in keyActions {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        // Add… is the window's one filled button; what acts on the selected key sits together under its name.
        ApprovalLayout.style(addButton, look: .accent)
        configureImportMenu()
        let addRow = NSStackView(views: [addButton, NSView(), importMenuButton])
        addRow.spacing = 8
        let keyButtons = NSStackView(views: [editButton, replaceButton, rotateButton, deleteButton])
        keyButtons.spacing = 8
        let valueButtons = NSStackView(views: [revealButton, copyButton, writeOnlyButton])
        valueButtons.spacing = 8
        let selectedKey = ApprovalLayout.stack([selectionLabel, keyButtons, valueButtons, writeOnlyLabel], spacing: ApprovalLayout.rowSpacing)
        for box in [allowedBox, alwaysBox, pausedBox, importsBox] {
            box.orientation = .vertical
            box.alignment = .leading
            box.spacing = ApprovalLayout.rowSpacing
        }
        let footer = ApprovalLayout.help(Self.footer)
        let docs = NSButton(title: "What Secrets protects, and what it doesn’t", target: self, action: #selector(openDocs))
        docs.bezelStyle = .rounded
        docs.controlSize = .small
        signInsLabel.font = .systemFont(ofSize: 12)
        signInsLabel.textColor = .secondaryLabelColor
        signOutAllButton.target = self
        signOutAllButton.action = #selector(signOutAll)
        signOutAllButton.bezelStyle = .rounded
        signOutAllButton.controlSize = .small
        signInsRow.setViews([signInsLabel, signOutAllButton], in: .leading)
        signInsRow.spacing = 8
        signInsRow.alignment = .firstBaseline
        let state = ApprovalLayout.stack([statusLabel, startOverButton, agentControlLabel], spacing: ApprovalLayout.rowSpacing)
        let keys = ApprovalLayout.stack([state, tableScroll, emptyLabel, addRow, selectedKey, actionLabel, signInsRow])
        let about = ApprovalLayout.stack([footer, docs], spacing: ApprovalLayout.rowSpacing)
        let sections: [NSView] = [keys, newKeySettings, skillSetting, reminderSettings, allowedBox, alwaysBox, importsBox, pausedBox, about]
        for section in sections {
            content.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        }
        for row in [state, tableScroll, addRow, selectedKey, actionLabel] { row.widthAnchor.constraint(equalTo: keys.widthAnchor).isActive = true }
        for label in [statusLabel, agentControlLabel] { label.widthAnchor.constraint(equalTo: state.widthAnchor).isActive = true }
        for label in [selectionLabel, writeOnlyLabel] { label.widthAnchor.constraint(lessThanOrEqualTo: selectedKey.widthAnchor).isActive = true }
        emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: keys.widthAnchor).isActive = true
        footer.widthAnchor.constraint(lessThanOrEqualTo: about.widthAnchor).isActive = true
        // At least six rows high.
        tableScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 6 * 24 + 28).isActive = true
    }

    /// A column of the list: its widths are shares, which grow and shrink together with the list.
    struct Column {
        let id: String
        let title: String
        let width: CGFloat
        let minWidth: CGFloat
        var maxWidth: CGFloat = 10_000
    }

    /// The list's seven columns. Their widths and gaps add up to under the list at the Secrets window's smallest size, so
    /// the table fills the list from the start and its columns resize together: none is squeezed out, and the list
    /// never scrolls sideways. A cell cut short has its whole text as its tooltip.
    static let columns: [Column] = [Column(id: "name", title: "Name", width: 84, minWidth: 64),
                                    Column(id: "purpose", title: "What it’s for", width: 70, minWidth: 44),
                                    Column(id: "page", title: "Page", width: 78, minWidth: 48),
                                    Column(id: "writeOnly", title: "", width: 24, minWidth: 22, maxWidth: 30),
                                    Column(id: "open", title: "", width: 24, minWidth: 22, maxWidth: 30),
                                    Column(id: "rotated", title: "Rotated", width: 66, minWidth: 48),
                                    Column(id: "used", title: "Last used", width: 64, minWidth: 48)]

    private func buildTable() {
        for spec in Self.columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
            column.title = spec.title
            column.minWidth = spec.minWidth
            column.maxWidth = spec.maxWidth
            column.width = spec.width
            column.resizingMask = [.autoresizingMask, .userResizingMask]
            if spec.id == "writeOnly" {
                // No title, to stay narrow: VoiceOver reads the header as its tooltip says.
                column.headerToolTip = SecretNewKeyDefaults.neverShownHelp
                column.headerCell.setAccessibilityLabel(SecretNewKeyDefaults.neverShownHelp)
            }
            if spec.id == "open" {
                column.headerToolTip = Self.openPageHelp
                column.headerCell.setAccessibilityLabel(Self.openPageHelp)
            }
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.intercellSpacing = NSSize(width: 8, height: table.intercellSpacing.height)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        // Return edits the selected key (its page link opens by click only); ⌘⌫ asks to delete it, as Delete… does.
        table.onReturn = { [weak self] in self?.edit() }
        table.onDelete = { [weak self] in self?.deleteKey() }
        table.setAccessibilityLabel("Stored keys")
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
    }

    // MARK: data

    let signInsLabel = NSTextField(labelWithString: "")
    let signOutAllButton = NSButton(title: "Sign Out of All\u{2026}", target: nil, action: nil)
    private let signInsRow = NSStackView()

    @objc func reload() {
        skillSetting.reload() // a copy added, edited or removed elsewhere shows as it is now
        let store = SecretsStore.shared
        // The selected key, by its id, before the list changes: its row may hold another key after a delete elsewhere,
        // and a rename keeps the id, not the name.
        let selected = selectedEntry?.id
        entries = store.index?.entries ?? []
        table.reloadData()
        if let row = store.index?.row(of: selected) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        statusLabel.stringValue = Self.statusText(store.protection, waitingForKeychain: store.isWaitingForKeychain,
                                                  unlisted: store.isUnlisted, tooLarge: store.isTooLarge)
        let broken = store.protection == .cantOpen || store.protection == .tampered
        statusLabel.textColor = broken ? .systemOrange : .labelColor
        statusLabel.setAccessibilityLabel(broken ? "Warning: \(statusLabel.stringValue)" : nil)
        startOverButton.isHidden = !broken
        agentControlLabel.isHidden = entries.isEmpty || Self.agentControlIsOn()
        emptyLabel.isHidden = !entries.isEmpty || broken
        addButton.isEnabled = !broken
        importMenuButton.isEnabled = !broken
        refreshButtons()
        reloadAllowed()
        reloadAlways()
        reloadImports()
        reloadPaused()
        reloadSignIns()
    }

    /// The sign-ins to MCP servers, kept under a key of the vault's own that no list shows: one line, and Sign Out of
    /// All…, only while there are some.
    func reloadSignIns() {
        let count = MCPHubSignIns.peek()?.records.count ?? 0
        signInsRow.isHidden = count == 0
        signInsLabel.stringValue = "Sign-ins to MCP servers: \(count) \(count == 1 ? "server" : "servers"), kept here for your agents."
        signInsLabel.toolTip = "Next Term signs in to these in Settings \u{203A} MCP Servers, and keeps them signed in. No agent gets them."
    }

    @objc func signOutAll() {
        MCPHubSignIns.signOutAll { [weak self] said in
            self?.reload()
            self?.say(said)
        }
    }

    /// `unlisted`: a refused vault is one this Mac has no record of, not one whose file changed. `tooLarge`: its file is
    /// past the read cap.
    static func statusText(_ protection: SecretsStore.Protection, waitingForKeychain: Bool, unlisted: Bool = false,
                           tooLarge: Bool = false) -> String {
        let line: String
        switch protection {
        case .none: line = SecureEnclaveKeyring.isAvailable ? secureEnclaveLine : lessProtectedLine
        case .secureEnclave: line = secureEnclaveLine
        case .secureEnclaveWithRecovery: line = recoveryLine
        case .lessProtected: line = lessProtectedLine
        case .cantOpen: line = cantOpenLine
        case .tampered: line = tooLarge ? tooLargeLine : unlisted ? unlistedLine : tamperedLine
        }
        return waitingForKeychain ? line + " Waiting for the keychain…" : line
    }

    var selectedEntry: SecretVault.Entry? {
        entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil
    }

    /// Selects the key named `name`, as a click would.
    func select(_ name: String) {
        guard let row = entries.firstIndex(where: { $0.name == name }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        refreshButtons()
    }

    private func refreshButtons() {
        let store = SecretsStore.shared
        let usable = store.protection != .cantOpen && store.protection != .tampered
        let entry = selectedEntry
        let shown = entry.map { !$0.writeOnly } ?? false
        for button in [editButton, replaceButton, rotateButton, deleteButton] { button.isEnabled = usable && entry != nil }
        for button in [revealButton, copyButton, writeOnlyButton] { button.isEnabled = usable && shown }
        // Red only while it can be used. AppKit draws a destructive button red in an alert only, so its title says it here.
        deleteButton.hasDestructiveAction = deleteButton.isEnabled
        deleteButton.title = Self.deleteTitle
        if deleteButton.isEnabled {
            deleteButton.attributedTitle = NSAttributedString(string: Self.deleteTitle, attributes: [
                .font: deleteButton.font ?? .systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.systemRed,
            ])
        }
        writeOnlyLabel.isHidden = entry?.writeOnly != true
        selectionLabel.isHidden = entries.isEmpty || !usable
        selectionLabel.attributedStringValue = Self.selectionText(entry?.name)
        selectionLabel.toolTip = entry?.name // a long name is cut in its middle
    }

    /// "Selected key: OPENAI_KEY", the name as the list has it; the hint with none.
    static func selectionText(_ name: String?) -> NSAttributedString {
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingMiddle
        let secondary: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                                                        .paragraphStyle: cut]
        guard let name else { return NSAttributedString(string: selectHint, attributes: secondary) }
        let text = NSMutableAttributedString(string: "Selected key: ", attributes: secondary)
        text.append(NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                                 .foregroundColor: NSColor.labelColor, .paragraphStyle: cut]))
        return text
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let cell = SecretsCellField.make()
        switch tableColumn?.identifier.rawValue {
        case "name":
            cell.stringValue = entry.name
            cell.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            cell.toolTip = entry.name
        case "purpose":
            cell.stringValue = entry.purpose + (entry.purposeBy == .agent ? " (an agent wrote this)" : "")
            cell.toolTip = cell.stringValue
        case "page":
            Self.fillPageCell(cell, SecretsStore.shared.pageLink(of: entry.name))
        case "writeOnly":
            // A key never shown has its lock; any other, an eye that reveals it (Touch ID first).
            return entry.writeOnly ? Self.neverShownCell(entry) : revealCell(entry, row: row)
        case "open":
            // After the eye: a link that opens the key's page, for a page that can be opened; else nothing.
            guard case .success(let url)? = SecretsStore.shared.pageLink(of: entry.name) else { return NSView() }
            return openPageCell(entry, url: url, row: row)
        case "rotated":
            Self.fillRotatedCell(cell, entry, now: Date())
        default:
            cell.stringValue = SecretsStore.shared.lastUse[entry.name].map(Self.lastUsedText) ?? "Never used"
            cell.textColor = .secondaryLabelColor
            cell.toolTip = cell.stringValue
        }
        return cell
    }

    /// The Page cell: the host a key's link opens (`platform.openai.com`), with the whole link as its tooltip; for a
    /// stored link that fails the link rules, that it can't be opened, and why.
    static func fillPageCell(_ cell: NSTextField, _ page: Result<URL, SecretLink.Refusal>?) {
        switch page {
        case .success(let url):
            cell.stringValue = SecretLink.host(of: url) ?? ""
            cell.toolTip = url.absoluteString
        case .failure(let refusal):
            cell.stringValue = SecretLink.cantOpen
            cell.textColor = .systemOrange
            cell.toolTip = refusal.sentence
        case nil:
            cell.stringValue = ""
        }
    }

    /// The Rotated cell: when the key's value was set ("92 days ago", "Added today"), led by a Due badge once its
    /// "Remind me to rotate" age has passed. The badge shows whether or not reminders go to Notification Center.
    static func fillRotatedCell(_ cell: NSTextField, _ entry: SecretVault.Entry, now: Date) {
        let age: String = SecretAge.text(entry: entry, now: now)
        cell.textColor = .secondaryLabelColor
        guard let help = SecretAge.dueHelp(entry: entry, now: now) else {
            cell.stringValue = age
            cell.toolTip = age
            cell.setAccessibilityLabel(nil)
            return
        }
        let font: NSFont = cell.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        let badge: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.systemOrange, .paragraphStyle: cut,
                                                    .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)]
        let rest: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: cut,
                                                   .font: font]
        let text = NSMutableAttributedString(string: dueBadge, attributes: badge)
        text.append(NSAttributedString(string: " " + age, attributes: rest))
        cell.attributedStringValue = text
        cell.toolTip = help
        cell.setAccessibilityLabel("\(age), due to rotate")
    }

    /// The Rotated cell's badge for a key whose reminder is due.
    static let dueBadge = "Due"

    /// The Rotated column read again after a reminders check, the rest of the list left as it is: a key may have come
    /// due since midnight while the window stayed open.
    @objc func refreshAges() {
        let column: Int? = table.tableColumns.firstIndex { (column: NSTableColumn) -> Bool in column.identifier.rawValue == "rotated" }
        guard let column, !entries.isEmpty else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<entries.count), columnIndexes: IndexSet(integer: column))
    }

    /// "5 min ago by Claude Code in “api”".
    static func lastUsedText(_ line: SecretAudit.Line) -> String {
        let text = SecretApprovalPanel.lastUsedText(line)
        guard let folder = line.folder, !folder.isEmpty else { return text }
        return text + " in “\((folder as NSString).lastPathComponent)”"
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshButtons()
        actionLabel.isHidden = true
    }

    /// The right-click menu: the row's commands.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard entries.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        refreshButtons()
        if let item = pageItem(for: entries[row]) {
            menu.addItem(item)
            menu.addItem(.separator())
        }
        for button in [editButton, replaceButton, rotateButton, revealButton, copyButton, writeOnlyButton, deleteButton] {
            let item = NSMenuItem(title: button.title, action: button.action, keyEquivalent: "")
            item.target = self
            item.isEnabled = button.isEnabled
            menu.addItem(item)
        }
    }

    /// "Open platform.openai.com", naming the host before it opens; for a link that can't be opened, Open Page, off,
    /// with the reason as its tooltip. Nil for a key with no link.
    func pageItem(for entry: SecretVault.Entry) -> NSMenuItem? {
        guard let page = SecretsStore.shared.pageLink(of: entry.name) else { return nil }
        let item = NSMenuItem(title: "Open Page", action: #selector(openPage), keyEquivalent: "")
        item.target = self
        switch page {
        case .success(let url):
            item.title = "Open " + (SecretLink.host(of: url) ?? "Page")
        case .failure(let refusal):
            item.action = nil // off, whatever the menu enables by itself
            item.isEnabled = false
            item.toolTip = refusal.sentence
        }
        return item
    }

    // MARK: approvals and pauses

    private func reloadAllowed() {
        for view in allowedBox.arrangedSubviews { view.removeFromSuperview() }
        allowedRows = []
        let grants = SecretRequests.shared.grants
        allowedBox.isHidden = grants.isEmpty
        guard !grants.isEmpty else { return }
        allowedBox.addArrangedSubview(Self.heading("Allowed now"))
        for grant in grants {
            let revoke = NSButton(title: "Revoke", target: self, action: #selector(revokeOne(_:)))
            revoke.bezelStyle = .rounded
            revoke.identifier = NSUserInterfaceItemIdentifier(grant.id)
            let text = SecretApprovalPanel.label(Self.grantText(grant), size: 12)
            text.preferredMaxLayoutWidth = 420
            let row = NSStackView(views: [text, NSView(), revoke])
            row.spacing = 8
            allowedBox.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: allowedBox.widthAnchor).isActive = true
            allowedRows.append((grant, revoke))
        }
        let help = ApprovalLayout.help(Self.revokeHelp)
        let bottom = NSStackView(views: [help, NSView(), revokeAllButton])
        bottom.spacing = 8
        allowedBox.addArrangedSubview(bottom)
        bottom.widthAnchor.constraint(equalTo: allowedBox.widthAnchor).isActive = true
    }

    /// "Codex: GITHUB_TOKEN for npx -y … in api, 12 min"; a session's: "Claude Code's session: OPENAI_API_KEY for any
    /// command, until it ends".
    static func grantText(_ grant: SecretGrant, now: ContinuousClock.Instant = .now) -> String {
        let binding = grant.binding
        let command = SecretApprovalPanel.sanitized(binding.command.joined(separator: " "), limit: 80)
        if grant.kind == .session, !grant.wide {
            // This exact request again, for its session: outside the tabs that agent process, else its run in its tab.
            let agent = binding.program.isEmpty ? "The agent" : AgentName.of(program: binding.program)
            let outside = grant.session.map(SecretSessions.isOutsideTabs) ?? false
            return "\(agent)\u{2019}s session\(outside ? " outside Next Term\u{2019}s tabs" : ""): \(SecretRun.keysText(binding.names)) for "
                + "\(command), until the session ends"
        }
        if let scope = grant.scope, grant.kind == .worktree || grant.kind == .folder {
            let who = binding.program.isEmpty ? "A command" : AgentName.of(program: binding.program)
            let place = (scope.path as NSString).lastPathComponent
            let where_ = grant.kind == .worktree ? "anywhere in the worktree \u{201C}\(place)\u{201D}" : "in \u{201C}\(place)\u{201D}"
            return "\(who): \(SecretRun.keysText(binding.names)) for \(command) \(where_), until Next Term quits"
        }
        if grant.kind == .session {
            // A wrapper names its agent; run_with_secrets names the command's program, so its tab says whose session it is.
            let tabID: String? = grant.session.flatMap { $0.hasPrefix("tab:") ? $0.split(separator: ":").dropFirst().first.map(String.init) : nil }
            let tab: TerminalTab? = tabID.flatMap { id in AppDelegate.shared.controllers.flatMap(\.tabs).first { $0.id.uuidString == id } }
            // A wrapper names its agent; a run_with_secrets session's is the one in front of its tab (its tab closing ends it).
            let front: String? = tab.flatMap { $0.status.running && $0.status.kind == .agent ? AgentName.of(program: $0.status.program) : nil }
            let agent: String = binding.source == .wrapper && !binding.program.isEmpty ? AgentName.of(program: binding.program) : front ?? "The agent"
            let place: String = tab.map { " in \u{201C}\(SecretApprovalPanel.sanitized($0.title, limit: 60))\u{201D}" } ?? ""
            // Which door it answers: run_with_secrets' commands, or the servers nxtrm secret run starts.
            let door: String = binding.source == .wrapper ? "for any server it starts with nxtrm secret run" : "for any command it runs through Next Term"
            return "\(agent)\u{2019}s session\(place): \(SecretRun.keysText(binding.names)) \(door), until the session ends"
        }
        let who = binding.program.isEmpty ? "A command" : AgentName.of(program: binding.program)
        let folder = (binding.folder as NSString).lastPathComponent
        let left: String
        if let expires = grant.expires {
            let seconds = max(0, SecretRequests.seconds(expires - now))
            left = "\(max(1, Int((seconds / 60).rounded(.up)))) min"
        } else {
            left = "until the Mac locks"
        }
        return "\(who): \(SecretRun.keysText(binding.names)) for \(command) in “\(folder)”, \(left)"
    }

    private func reloadPaused() {
        for view in pausedBox.arrangedSubviews { view.removeFromSuperview() }
        pausedRows = []
        resumeActions = [:]
        let requests = SecretRequests.shared
        let limits = requests.limits
        var rows: [(String, () -> Void)] = []
        if let until = requests.pausedUntil {
            rows.append(("Pausing key requests until \(SecretRequests.clockText(until)).", { requests.resumeAsking() }))
        }
        for (binding, pause) in limits.activePauses(at: requests.now()) {
            let command = SecretApprovalPanel.sanitized(binding.command.joined(separator: " "), limit: 80)
            rows.append(("\(SecretRun.keysText(binding.names)) for \(command): you declined it, so it is paused until "
                         + "\(SecretRequests.clockText(pause.untilDate)).", { requests.resume(binding) }))
        }
        for asker in limits.stopped.sorted() {
            rows.append(("\(Self.askerText(asker)): you chose Don’t Ask Again.", { requests.resume(asker: asker) }))
        }
        for asker in limits.limitedAskers where !limits.stopped.contains(asker) {
            rows.append(("\(Self.askerText(asker)): asked too often this session.", { requests.resume(asker: asker) }))
        }
        pausedBox.isHidden = rows.isEmpty
        guard !rows.isEmpty else { return }
        pausedBox.addArrangedSubview(Self.heading("Paused"))
        for (index, (text, action)) in rows.enumerated() {
            let title = index == 0 && requests.pausedUntil != nil ? "Resume Asking" : "Resume"
            let button = NSButton(title: title, target: self, action: #selector(resume(_:)))
            button.bezelStyle = .rounded
            resumeActions[ObjectIdentifier(button)] = action
            let label = SecretApprovalPanel.label(text, size: 12)
            label.preferredMaxLayoutWidth = 420
            let row = NSStackView(views: [label, NSView(), button])
            row.spacing = 8
            pausedBox.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: pausedBox.widthAnchor).isActive = true
            pausedRows.append((text, button))
        }
    }

    /// Who an asker is, in words.
    static func askerText(_ asker: String) -> String {
        if asker == "outside" { return "Agents outside Next Term’s tabs" }
        if asker.hasPrefix("remote") { return "A remote connection" }
        if asker.hasPrefix("wrapper:") {
            let path = asker.dropFirst("wrapper:".count).split(separator: ":").first.map(String.init) ?? "none"
            return path == "none" ? "nxtrm secret run, with no agent above it" : "nxtrm secret run under \((path as NSString).lastPathComponent)"
        }
        if let tab = AppDelegate.shared.controllers.flatMap(\.tabs).first(where: { $0.id.uuidString == asker }) {
            return "The agent in the tab “\(SecretApprovalPanel.sanitized(tab.title, limit: 60))”"
        }
        return "An agent in a tab that has closed"
    }

    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    @objc private func revokeOne(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        SecretRequests.shared.revoke(id)
    }

    @objc private func revokeAll() { SecretRequests.shared.revokeAll() }

    @objc private func resume(_ sender: NSButton) { resumeActions[ObjectIdentifier(sender)]?() }

    // MARK: key actions

    @objc func add() { openSheet(.add) }

    @objc func edit() {
        guard let entry = selectedEntry else { return }
        openSheet(.edit(entry))
    }

    /// A double-click on a Page cell opens the page; anywhere else on a row, Edit…. One on the header or below the rows
    /// does nothing: no row was clicked, whichever is selected.
    @objc func doubleClicked() {
        let row = table.clickedRow
        guard entries.indices.contains(row), table.selectedRow == row else { return }
        let column = table.clickedColumn
        let isPage: Bool = table.tableColumns.indices.contains(column) && table.tableColumns[column].identifier.rawValue == "page"
        guard isPage, entries[row].link != nil else { return edit() }
        openPage()
    }

    /// Opens the selected key's page in the browser, once the store has checked vault.json's bytes are the ones Next Term
    /// wrote or checked (an unlock first when they aren't) and the link passes the rules again.
    @objc func openPage() {
        guard let entry = selectedEntry else { return }
        Task { @MainActor in
            do {
                let url = try await SecretsStore.shared.checkedPage(of: entry.name)
                ServiceLinks.open(url, from: self.window)
            } catch SecretsStore.Failure.cancelled {
                self.say("Not approved.")
            } catch {
                self.say((error as? LocalizedError)?.errorDescription ?? "Next Term couldn’t open the page.")
            }
            self.reload()
        }
    }

    @objc func replace() {
        guard let entry = selectedEntry else { return }
        openSheet(.replace(entry))
    }

    /// Rotate…: the selected key's page, the paste field and what to do after, in one sheet.
    @objc func rotateKey() {
        guard let entry = selectedEntry else { return }
        openRotateSheet(entry)
    }

    /// Rotate… for the key named `name`, selected first: for a rotation reminder. Only as its button would open it:
    /// not over an open sheet, and not while Secrets can't change its keys. Whether it opened.
    @discardableResult
    func openRotate(named name: String) -> Bool {
        guard !hasOpenSheet else { return false }
        select(name)
        guard let entry = selectedEntry, entry.name == name, rotateButton.isEnabled else { return false }
        openRotateSheet(entry)
        return rotateSheet != nil
    }

    /// Whether a sheet is open on the list's window: Add…, Edit…, Replace…, Rotate…, or a question.
    var hasOpenSheet: Bool {
        sheet != nil || rotateSheet != nil || fileImportSheet != nil || managerSheet != nil || window?.attachedSheet != nil
    }

    private func openRotateSheet(_ entry: SecretVault.Entry) {
        guard sheet == nil, rotateSheet == nil, let window else { return }
        let opened = SecretRotateSheet(entry) { [weak self] said in
            guard let self else { return }
            self.rotateSheet = nil
            if let said, !said.isEmpty { self.say(said) }
            self.reload()
        }
        rotateSheet = opened
        opened.begin(on: window)
    }

    private func openSheet(_ mode: SecretEditSheet.Mode) {
        guard sheet == nil, rotateSheet == nil, let window else { return }
        let opened = SecretEditSheet(mode) { [weak self] saved in
            guard let self else { return }
            self.sheet = nil
            if let saved, !saved.isEmpty { self.say(saved) }
            self.reload()
        }
        sheet = opened
        opened.begin(on: window)
    }

    /// A symbol to click in a key's row, for that key.
    private func rowButton(_ symbol: String, help: String, label: String, row: Int, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.tag = row
        button.toolTip = help
        button.setAccessibilityLabel(label)
        return button
    }

    /// The Touch ID it asks for ends with Reveal (`endReveal`), and an approval that comes after that shows nothing:
    /// the value is dropped, its bytes wiped.
    /// The eye in a key's row: Reveal for that key, one click.
    private func revealCell(_ entry: SecretVault.Entry, row: Int) -> NSView {
        rowButton("eye", help: "Reveal \(entry.name) (asks for Touch ID or your password)", label: "Reveal \(entry.name)",
                  row: row, action: #selector(revealRow(_:)))
    }

    static let openPageHelp = "Open the key\u{2019}s page"

    /// The link in a key's row, after the eye: opens its page, one click, as Open Page does.
    private func openPageCell(_ entry: SecretVault.Entry, url: URL, row: Int) -> NSView {
        let host = SecretLink.host(of: url) ?? url.absoluteString
        return rowButton("link", help: "Open \(host)", label: "Open \(entry.name)\u{2019}s page, \(host)", row: row,
                         action: #selector(openPageRow(_:)))
    }

    @objc private func openPageRow(_ sender: NSButton) {
        guard entries.indices.contains(sender.tag) else { return }
        table.selectRowIndexes(IndexSet(integer: sender.tag), byExtendingSelection: false)
        refreshButtons()
        openPage()
    }

    @objc private func revealRow(_ sender: NSButton) {
        guard entries.indices.contains(sender.tag) else { return }
        table.selectRowIndexes(IndexSet(integer: sender.tag), byExtendingSelection: false)
        refreshButtons()
        reveal()
    }

    @objc func reveal() {
        guard let entry = selectedEntry, !entry.writeOnly else { return }
        revealTask?.cancel() // the newer Reveal asks instead
        revealTask = run(.reveal(name: entry.name)) { [weak self] values in
            guard let self, !Task.isCancelled, let value = values[entry.name] else { return }
            self.revealTask = nil
            self.showReveal(value, for: entry.name)
        }
    }

    @objc func copyKey() {
        guard let entry = selectedEntry, !entry.writeOnly else { return }
        run(.copy(name: entry.name)) { [weak self] values in
            guard let self, let value = values[entry.name] else { return }
            if SecretClipboard.shared.copy(value) { self.say(SecretClipboard.copiedLine) }
        }
    }

    @objc func makeWriteOnly() {
        guard let entry = selectedEntry, !entry.writeOnly else { return }
        let alert = Self.neverShowAlert(entry.name)
        confirm(alert) { [weak self] in self?.run(.makeWriteOnly(name: entry.name)) { _ in } }
    }

    @objc func deleteKey() {
        guard let entry = selectedEntry else { return }
        confirm(Self.deleteAlert(entry.name)) { [weak self] in self?.run(.delete(name: entry.name)) { _ in } }
    }

    /// Secrets › Delete…'s confirm: Return and Escape press Cancel, as every destructive Secrets confirm has it; Delete
    /// takes a click (or Tab to it and Space).
    static func deleteAlert(_ name: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Delete \(name)?"
        alert.informativeText = "Commands and MCP servers that use it will stop getting it. A server already running keeps it until it quits."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.returnCancels()
        return alert
    }

    @objc func startOver() {
        let folder = SecretsStore.shared.folder.url
        let parent = folder.deletingLastPathComponent()
        let name = SecretFolder.oldName(day: SecretFolder.day(of: Date())) { taken in
            FileManager.default.fileExists(atPath: parent.appendingPathComponent(taken).path)
        }
        let alert = NSAlert()
        alert.messageText = "Start over with an empty Secrets?"
        alert.informativeText = "Next Term keeps the old folder as \(name). MCP servers that use these keys won\u{2019}t start until you add them again."
        // Every key goes: Cancel holds Return, and Start Over is marked destructive.
        let over = alert.addButton(withTitle: "Start Over")
        over.keyEquivalent = ""
        over.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        confirm(alert) { [weak self] in
            do {
                try SecretsStore.shared.startOver()
            } catch {
                self?.say((error as? LocalizedError)?.errorDescription ?? "Next Term couldn’t start over.")
            }
        }
    }

    @objc func importKeys() { openMoveImport() }

    /// Import From › MCP Configs…, or, for a file the user picked that it rewrites, that file alone (`only`). `then`
    /// runs once the sheet has closed.
    func openMoveImport(only source: SecretImport.Source? = nil, then: (() -> Void)? = nil) {
        guard importSheet == nil, let window else { return }
        var setup: SecretImportSheet.Setup = Self.importSetup()
        if let source { setup.sources = [source] }
        var after: (() -> Void)? = then
        let sheet = SecretImportSheet(setup) { [weak self] in
            guard let self else { return }
            if self.importSheet?.window?.sheetParent == nil {
                self.importSheet = nil
                let next: (() -> Void)? = after
                after = nil
                next?()
            }
            self.reload()
        }
        importSheet = sheet
        sheet.begin(on: window)
    }

    // MARK: Recent imports

    private func reloadImports() {
        for view in importsBox.arrangedSubviews { view.removeFromSuperview() }
        importRows = []
        copyInRows = []
        let backups = SecretsStore.shared.recentBackups()
        let copyIns = SecretsStore.shared.recentCopyIns()
        importsBox.isHidden = backups.isEmpty && copyIns.isEmpty
        guard !importsBox.isHidden else { return }
        importsBox.addArrangedSubview(Self.heading("Recent imports"))
        addCopyInRows(copyIns)
        var batches: [String] = []
        for backup in backups where !batches.contains(backup.batch) { batches.append(backup.batch) }
        for batch in batches {
            let entries = backups.filter { $0.batch == batch }
            let undo = NSButton(title: "Undo…", target: self, action: #selector(undoImport(_:)))
            undo.bezelStyle = .rounded
            undo.identifier = NSUserInterfaceItemIdentifier(batch)
            let label = SecretApprovalPanel.label(Self.importText(entries), size: 12)
            label.preferredMaxLayoutWidth = 420
            let row = NSStackView(views: [label, NSView(), undo])
            row.spacing = 8
            importsBox.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: importsBox.widthAnchor).isActive = true
            importRows.append((batch, entries, undo))
        }
    }

    /// "9 Oct: GITHUB_TOKEN from 3 entries in 2 files".
    static func importText(_ entries: [SecretImport.EntryBackup]) -> String {
        let names = Array(Set(entries.flatMap(\.names))).sorted()
        let files = Set(entries.map(\.path)).count
        let day = entries.first.map { SecretRequests.dayText($0.date) } ?? ""
        return "\(day): \(SecretRun.keysText(names)) from \(entries.count) \(entries.count == 1 ? "entry" : "entries") in \(files) "
            + (files == 1 ? "file" : "files")
    }

    @objc func undoImport(_ sender: NSButton) {
        guard let batch = sender.identifier?.rawValue, let row = importRows.first(where: { $0.batch == batch }), self.alert == nil,
              let window else { return }
        let names = Array(Set(row.backups.flatMap(\.names))).sorted()
        let alert = NSAlert()
        alert.messageText = "Put \(names.count) \(names.count == 1 ? "key" : "keys") back into these files as plain text?"
        alert.informativeText = Set(row.backups.map(\.path)).sorted().map { "• " + SecretImportSheet.file($0) }.joined(separator: "\n")
        // Keys written into files as plain text: Cancel holds Return, and Put Back is marked destructive.
        let back = alert.addButton(withTitle: "Put Back")
        back.keyEquivalent = ""
        back.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        let box = NSButton(checkboxWithTitle: "Also delete these keys from Secrets", target: nil, action: nil)
        box.state = .off
        alert.accessoryView = box
        undoDeleteBox = box
        self.alert = alert
        let escape: Any? = alert.escapePressesCancel() // Cancel holds Return, so Escape is given back to it
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if let escape { NSEvent.removeMonitor(escape) }
                guard let self else { return }
                self.alert = nil
                let delete = box.state == .on
                self.undoDeleteBox = nil
                if response == .alertFirstButtonReturn { self.putBack(row.backups, names: names, delete: delete) }
            }
        }
    }

    /// One Touch ID, then each entry put back while it is what Next Term wrote; the backups that went back are removed.
    /// An entry that holds a write-only key is left: Next Term never shows that key again, in a file either.
    func putBack(_ backups: [SecretImport.EntryBackup], names: [String], delete: Bool) {
        let importSetup = Self.importSetup()
        let isOpen = importSetup.isOpen
        let lockWait = importSetup.lockWait
        let home = importSetup.home
        let writeOnly = Set(names.filter { SecretsStore.shared.index?.entry(named: $0)?.writeOnly == true })
        let held = backups.filter { !$0.names.contains(where: writeOnly.contains) }
        let refusals = backups.filter { $0.names.contains(where: writeOnly.contains) }.map { backup -> String in
            let name = backup.names.first(where: writeOnly.contains) ?? ""
            return "\(name) is never shown: Next Term never shows it, so it left the “\(backup.location.server)” entry in "
                + "\(SecretImportSheet.file(backup.path)) as it is."
        }
        guard !held.isEmpty else { return say(refusals.joined(separator: " ")) }
        let asked = Array(Set(held.flatMap(\.names))).sorted()
        // Only keys these moves stored themselves are deleted, and none that entries this Undo doesn't put back still
        // name: another import's in the list, or one of this import's left wrapped for its write-only key.
        let ids = Set(held.map(\.id))
        let others: [SecretImport.EntryBackup] = importRows.flatMap { $0.backups }.filter { !ids.contains($0.id) }
        let undoKeys = SecretImport.UndoKeys(undoing: held, others: others)
        let deletable = undoKeys.deletable
        var kept: [String: Data] = [:]
        for backup in held { if let box = backup.keptBox { kept[backup.id] = box } }
        let outcome = UndoOutcome()
        Task { @MainActor in
            do {
                try await SecretsStore.shared.performUndo(names: asked, kept: kept, delete: delete, reason: SecretReason.putBack(asked.count)) { values, opened in
                    var back = Set(asked)
                    for backup in held {
                        let result = SecretImport.undo(backup, values: values, kept: opened[backup.id] ?? [], home: home, lockWait: lockWait,
                                                       isOpen: isOpen)
                        outcome.add(backup, result)
                        if result != .written { back.subtract(backup.names) }
                    }
                    return back.intersection(deletable)
                }
                for (backup, result) in outcome.results where result == .written { SecretsStore.shared.removeBackup(backup) }
                let left = refusals + outcome.results.compactMap { pair -> String? in
                    if case .skipped(let reason) = pair.1 { return reason }
                    return pair.1 == .written ? nil : SecretImportSheet.text(pair.1)
                }
                let back = outcome.results.filter { $0.1 == .written }.count
                var said = left.isEmpty ? "Put \(back) \(back == 1 ? "entry" : "entries") back." : left.joined(separator: " ")
                // Asked to delete the keys: the ones it kept, and why.
                let notBack = Set(outcome.results.filter { $0.1 != .written }.flatMap { $0.0.names })
                let wentBack = Set(asked).subtracting(notBack)
                if delete, let keptText = undoKeys.keptText(wentBack) { said += " " + keptText }
                self.say(said)
            } catch SecretsStore.Failure.cancelled {
                self.say("Not approved.")
            } catch {
                self.say((error as? LocalizedError)?.errorDescription ?? "Next Term couldn’t put the keys back.")
            }
            self.reload()
        }
    }

    @objc private func openDocs() { NSWorkspace.shared.open(Self.docsURL) }

    /// The confirm, as a sheet on the list's window, or over `sheet`, one already on it (Secrets › Pause's, over an
    /// agent's import); `then` runs on its first button, and `ended` however it ends. Escape cancels a confirm whose
    /// Return is Cancel. Whether it showed.
    @discardableResult
    func confirm(_ alert: NSAlert, over sheet: NSWindow? = nil, ended: (() -> Void)? = nil,
                 then: @escaping () -> Void) -> Bool {
        guard self.alert == nil, let host = sheet ?? window else { return false }
        self.alert = alert
        let escape: Any? = alert.escapePressesCancel()
        alert.beginSheetModal(for: host) { [weak self] response in
            MainActor.assumeIsolated {
                if let escape { NSEvent.removeMonitor(escape) }
                self?.alert = nil
                ended?()
                if response == .alertFirstButtonReturn { then() }
            }
        }
        return true
    }

    /// One presence check, then the action; "Not approved." when the user, or macOS, cancelled it. A check this view
    /// cancelled itself (Reveal's end) says nothing: nobody said no.
    @discardableResult
    private func run(_ action: SecretsStore.Action, then: @escaping ([String: SecretBytes]) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                let values = try await SecretsStore.shared.perform(action, facts: SecretsStore.Facts(who: "you, in Settings › Secrets"))
                then(values)
            } catch SecretsStore.Failure.cancelled {
                if !Task.isCancelled { self.say("Not approved.") }
            } catch {
                self.say((error as? LocalizedError)?.errorDescription ?? "Next Term couldn’t do that.")
            }
            self.reload()
        }
    }

    func say(_ text: String) {
        actionLabel.stringValue = text
        actionLabel.isHidden = text.isEmpty
        guard !text.isEmpty, let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Reveal

    /// The value in a popover by its row, in a window kept out of screen sharing and screenshots. It stays until it is
    /// closed, the Mac locks, Next Term hides, or its window closes, minimizes or loses this view. It can't be selected:
    /// Copy, which marks the pasteboard for this Mac only and clears it, is the one way a value reaches the pasteboard.
    private func showReveal(_ value: SecretBytes, for name: String) {
        closeReveal()
        // Only by its row, on screen: never by a table in a closed window or in none.
        guard let window, window.isVisible, table.window === window else { return }
        let field = NSTextField(labelWithString: value.utf8String() ?? "")
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.isSelectable = false
        field.lineBreakMode = .byCharWrapping
        field.preferredMaxLayoutWidth = 320
        field.setAccessibilityLabel("The value of \(name)")
        // The value in a box, as a field shows it, with Copy at its right edge: one click puts it on the clipboard (cleared
        // after 60 seconds), with no second Touch ID, as it is already shown.
        let copy = NSButton(image: Self.copySymbol, target: self, action: #selector(copyRevealed))
        copy.isBordered = false
        copy.bezelStyle = .regularSquare
        copy.contentTintColor = .secondaryLabelColor
        copy.keyEquivalent = "c"
        copy.keyEquivalentModifierMask = .command
        copy.toolTip = "Copy \(name)"
        copy.setAccessibilityLabel("Copy \(name)")
        let box = NSStackView(views: [field, copy])
        box.alignment = .top
        box.spacing = 8
        box.edgeInsets = NSEdgeInsets(top: 7, left: 9, bottom: 7, right: 7)
        box.wantsLayer = true
        box.layer?.cornerRadius = 6
        box.layer?.borderWidth = 1
        box.themedBackground(.textBackgroundColor)
        box.themedBorder(.separatorColor)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let close = NSButton(title: "Done", target: self, action: #selector(hideReveal))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [box, close])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        box.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        let controller = NSViewController()
        controller.view = stack
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .applicationDefined
        let row = entries.firstIndex { $0.name == name } ?? max(0, table.selectedRow)
        let rect = row < entries.count ? table.rect(ofRow: row) : table.bounds
        popover.show(relativeTo: rect, of: table, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.sharingType = .none
        revealPopover = popover
        revealField = field
        revealCopy = copy
        revealedValue = value
        revealedName = name
    }

    private static let copySymbol = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy") ?? NSImage()

    /// Copy beside a revealed value: the value shown, to the clipboard, and a check mark for a moment to say so.
    @objc private func copyRevealed() {
        guard let value = revealedValue, let name = revealedName, SecretClipboard.shared.copy(value) else { return }
        // In the log as Copy is, though no second Touch ID was asked: the reveal before it was.
        SecretsStore.shared.record(SecretAudit.Line(event: .copy, names: [name], who: "you, in Settings › Secrets", outcome: "done"))
        say(SecretClipboard.copiedLine)
        guard let button = revealCopy else { return }
        button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak button] in button?.image = Self.copySymbol }
    }

    @objc private func hideReveal() { closeReveal() }

    /// Reveal ends with the view: its window closing or minimizing, another Settings tab, the Mac locking, Next Term
    /// hiding. The value on screen is wiped and goes, and a Touch ID still up for one is cancelled.
    func endReveal() {
        revealTask?.cancel()
        revealTask = nil
        closeReveal()
    }

    func closeReveal() {
        revealField?.stringValue = ""
        revealField = nil
        revealCopy = nil
        revealedValue = nil
        revealedName = nil
        revealPopover?.close()
        revealPopover = nil
    }
}

/// What an Undo did to each entry, filled on the store's queue while the view waits.
final class UndoOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(SecretImport.EntryBackup, SecretImport.Applied)] = []

    func add(_ backup: SecretImport.EntryBackup, _ result: SecretImport.Applied) {
        lock.lock()
        list.append((backup, result))
        lock.unlock()
    }

    var results: [(SecretImport.EntryBackup, SecretImport.Applied)] {
        lock.lock()
        defer { lock.unlock() }
        return list
    }
}

/// A document view whose rows start at the top.
private final class SecretsFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A cell of the list: one line, cut at its end, set in the middle of its row's height so every column's text shares a
/// baseline.
final class SecretsCellField: NSTextField {
    static func make() -> SecretsCellField {
        let field = SecretsCellField(labelWithString: "")
        field.cell = CenteredCell(textCell: "")
        field.isBordered = false
        field.drawsBackground = false
        field.isEditable = false
        field.isSelectable = false
        field.font = .systemFont(ofSize: 12)
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingTail
        field.cell?.truncatesLastVisibleLine = true
        field.cell?.usesSingleLineMode = true
        return field
    }

    private final class CenteredCell: NSTextFieldCell {
        override func titleRect(forBounds rect: NSRect) -> NSRect {
            var title = super.titleRect(forBounds: rect)
            let height = cellSize(forBounds: rect).height
            if height < title.height {
                title.origin.y += ((title.height - height) / 2).rounded()
                title.size.height = height
            }
            return title
        }

        override func drawInterior(withFrame frame: NSRect, in view: NSView) {
            super.drawInterior(withFrame: titleRect(forBounds: frame), in: view)
        }
    }
}
