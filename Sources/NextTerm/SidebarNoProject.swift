import AppKit
import NextTermCore

// MARK: - a window with no project, its tab in none

/// The sidebar of a window with no project while its tab is in no project (the home folder, /: ProjectRoot.project):
/// "No project open", the projects used last, Open Folder… and Connect to Server…, the Welcome window's ways in, and
/// Browse Home Folder, which shows the home folder's tree in this window (each folder read as the user opens it). No file
/// is listed and nothing is read or watched until then, so a New Terminal window sets off none of macOS's privacy
/// prompts. The tree comes back as the tab goes into a project.
final class NoProjectView: NSView {
    /// At most this many recent projects, the newest first.
    static let recentLimit = 5

    private let title = NSTextField(labelWithString: "No project open")
    private let sentence = NSTextField(wrappingLabelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let recentRows = NSStackView()
    private let stack = NSStackView()
    /// The stack scrolls in a short window, so the ways in below the recent projects stay in reach.
    private let scroll = NSScrollView()
    /// Open Folder… (the folder panel, as the Welcome window's Open…) and Connect to Server….
    let openRow = WayInRow(.open, title: "Open Folder…")
    let connectRow = WayInRow(.connect)
    /// The home folder's files, in this window.
    let browseRow = SidebarActionRow(symbol: "house", title: "Browse Home Folder")
    /// File › New File: an Untitled tab in this window, named when it is saved.
    let newFileRow = SidebarActionRow(symbol: "doc.badge.plus", title: "New File")
    /// New File was clicked.
    var onNewFile: (() -> Void)?
    /// A recent project was chosen.
    var onOpen: ((String) -> Void)?
    /// Browse Home Folder was clicked.
    var onBrowseHome: (() -> Void)?
    /// The projects listed, for the self-test.
    private(set) var listed: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: SidebarSizing.current.title, weight: .semibold)
        title.textColor = Theme.text
        Typography.singleLine(title, truncation: .byTruncatingTail)
        sentence.stringValue = "The terminal works in any folder. Its files show here once the tab is in a project."
        sentence.font = .systemFont(ofSize: SidebarSizing.current.body)
        sentence.textColor = Theme.textDim
        sentence.maximumNumberOfLines = 4
        sentence.cell?.truncatesLastVisibleLine = true
        heading.attributedStringValue = WelcomeWindowController.headingText("Recent")
        heading.setAccessibilityElement(false)
        recentRows.orientation = .vertical
        recentRows.alignment = .leading
        recentRows.spacing = 0
        recentRows.setAccessibilityElement(true)
        recentRows.setAccessibilityRole(.group)
        recentRows.setAccessibilityLabel("Recent projects")
        browseRow.target = self
        browseRow.action = #selector(browseHome)
        browseRow.toolTip = "Show your home folder’s files here. Desktop, Documents and the other folders macOS protects are read only when you open one."
        newFileRow.target = self
        newFileRow.action = #selector(newFile)
        newFileRow.toolTip = "A new file in the editor. Type first; saving asks for its name, with or without an extension, and its folder."
        let ways = NSStackView(views: [openRow, connectRow, newFileRow, browseRow])
        ways.orientation = .vertical
        ways.alignment = .leading
        ways.spacing = 0
        ways.setAccessibilityElement(true)
        ways.setAccessibilityRole(.group)
        ways.setAccessibilityLabel("Start")
        connectRow.show(key: KeyboardShortcuts.shared.chord(for: SwitcherWayIn.connect.command))
        // Its key, ⌘O, brings the Welcome window here, not the folder panel this row opens: none is shown.
        openRow.show(key: nil)

        let text = NSStackView(views: [title, sentence])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.addArrangedSubview(text)
        stack.setCustomSpacing(18, after: text)
        let headingRow = NSStackView(views: [heading])
        headingRow.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 6, right: 14)
        stack.addArrangedSubview(headingRow)
        stack.addArrangedSubview(recentRows)
        headingRow.isHidden = true // until there is a recent project to list
        recentRows.isHidden = true
        stack.setCustomSpacing(12, after: recentRows)
        stack.addArrangedSubview(ways)
        for row in [text, recentRows, ways] { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        for row in [openRow, connectRow, newFileRow, browseRow] as [NSView] { row.widthAnchor.constraint(equalTo: ways.widthAnchor).isActive = true }
        let document = FlippedView()
        // The sentence wraps at the clip's width, less its insets: the document's, which a scroll bar shown always
        // (System Settings › Show scroll bars) narrows, while this view's width stays the sidebar's.
        document.onWidth = { [weak self] (width: CGFloat) in
            guard let self else { return }
            let wrap: CGFloat = max(0, width - 28)
            if self.sentence.preferredMaxLayoutWidth != wrap { self.sentence.preferredMaxLayoutWidth = wrap }
        }
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let clip: NSClipView = scroll.contentView
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -8),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("No project open")
        NotificationCenter.default.addObserver(self, selector: #selector(shortcutsChanged), name: KeyboardShortcuts.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    @objc private func shortcutsChanged() {
        connectRow.show(key: KeyboardShortcuts.shared.chord(for: SwitcherWayIn.connect.command))
    }

    /// The recent projects, newest first, as Recent Projects keeps them (RecentProjects.existing: one in a protected
    /// place is listed as saved, never looked at). With none, no heading either.
    /// Takes the sidebar's sizes now (SidebarSizing): its words, its rows, and the recent projects made again.
    func applySizes() {
        let sizes = SidebarSizing.current
        title.font = .systemFont(ofSize: sizes.title, weight: .semibold)
        sentence.font = .systemFont(ofSize: sizes.body)
        [browseRow, newFileRow].forEach { $0.applySizes() }
        let shown = listed
        listed = []
        show(recent: shown)
    }

    func show(recent paths: [String], home: String = NSHomeDirectory()) {
        let shown: [String] = Array(paths.prefix(Self.recentLimit))
        guard shown != listed else { return }
        listed = shown
        for row in recentRows.arrangedSubviews {
            recentRows.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        for path in shown {
            let row = RecentProjectRow(path: path, home: home)
            row.target = self
            row.action = #selector(chosen(_:))
            recentRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentRows.widthAnchor).isActive = true
        }
        heading.superview?.isHidden = shown.isEmpty
        recentRows.isHidden = shown.isEmpty
    }

    @objc private func chosen(_ sender: RecentProjectRow) { onOpen?(sender.path) }

    @objc private func browseHome() { onBrowseHome?() }
    @objc private func newFile() { onNewFile?() }

    /// For the self-test: the rows of the recent projects.
    var recentProjectRows: [RecentProjectRow] { recentRows.arrangedSubviews.compactMap { $0 as? RecentProjectRow } }
}

/// The scroll's document: its content from the top down. Its width is the clip's, told before each layout (`onWidth`),
/// so what wraps in it wraps at the width it really has.
private final class FlippedView: NSView {
    var onWidth: ((CGFloat) -> Void)?
    override var isFlipped: Bool { true }

    override func layout() {
        onWidth?(bounds.width)
        super.layout()
    }
}

/// A recent project in a window's empty sidebar: a folder in the gutter, its name where the names start, and at the
/// right the folder it is in ("~/Code"), as the Welcome list shows it. Nothing on disk is read for it.
final class RecentProjectRow: FillButton {
    static var height: CGFloat { SidebarSizing.current.listRow }
    let path: String
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")

    init(path: String, home: String) {
        self.path = path
        let parent: String = RecentProjects.abbreviate((path as NSString).deletingLastPathComponent, home: home)
        super.init(title: ProjectNames.name(of: path) ?? (path as NSString).lastPathComponent)
        icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: SidebarSizing.current.symbol, weight: .regular)
        icon.contentTintColor = Theme.textDim
        name.stringValue = title
        name.font = .systemFont(ofSize: SidebarSizing.current.title)
        name.textColor = Theme.text
        Typography.singleLine(name, truncation: .byTruncatingTail)
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        folder.stringValue = parent
        folder.font = .systemFont(ofSize: SidebarSizing.current.small)
        folder.textColor = Theme.textDim
        folder.alignment = .right
        Typography.singleLine(folder, truncation: .byTruncatingHead)
        folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add([icon, name, folder])
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: SwitcherRowStyle.gutterCenter),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SwitcherRowStyle.nameX),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            folder.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            folder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            folder.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
        ])
        toolTip = "Open \(RecentProjects.abbreviate(path, home: home)) as a project"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The Welcome list's selection shape, as the ways in below it.
    override var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 5, yRadius: 5)
    }

    /// VoiceOver hears the name, then where it is.
    override func accessibilityHelp() -> String? { "In " + folder.stringValue }
}

/// A row that does one thing, in the ways in's geometry: a symbol in the gutter, its title where the names start.
final class SidebarActionRow: FillButton {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private lazy var rowHeight = heightAnchor.constraint(equalToConstant: SidebarSizing.current.bar)

    init(symbol: String, title name: String) {
        super.init(title: name)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = Theme.textDim
        label.stringValue = name
        label.textColor = Theme.text
        Typography.singleLine(label, truncation: .byTruncatingTail)
        add([icon, label])
        NSLayoutConstraint.activate([
            rowHeight,
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: SwitcherRowStyle.gutterCenter),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SwitcherRowStyle.nameX),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
        ])
        applySizes()
    }

    /// Takes the sidebar's sizes now.
    func applySizes() {
        let sizes = SidebarSizing.current
        icon.symbolConfiguration = .init(pointSize: sizes.symbol, weight: .regular)
        label.font = .systemFont(ofSize: sizes.title)
        rowHeight.constant = sizes.bar
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The Welcome list's selection shape, as the ways in beside it.
    override var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 5, yRadius: 5)
    }
}

// MARK: - a folder macOS refused

/// The one row in a folder macOS's privacy protection refused (FileNode.accessDenied): it says so, plainly, with the
/// button that opens the System Settings pane where the user can allow it (PrivacySettings.pane(forDenied:)).
final class DeniedFolderEntry {
    /// The folder it is in.
    weak var folder: FileNode?
    let pane: PrivacySettings.Pane

    init(folder: FileNode, pane: PrivacySettings.Pane) {
        self.folder = folder
        self.pane = pane
    }
}

/// "macOS hasn’t given Next Term access to this folder." and Open Settings, on one line: the words give way first, and
/// the tooltip says it in full, with the pane's name. No alert, and nothing comes back by itself once the row is there.
final class DeniedFolderCellView: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: FolderAccess.deniedLine)
    let button = NSButton(title: "Open Settings", target: nil, action: nil)
    private var pane: PrivacySettings.Pane = .filesAndFolders
    /// The tooltip: the line in full, and where to allow it.
    private(set) var tipText = ""

    init() {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "lock", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: SidebarSizing.current.symbolSmall, weight: .regular)
        icon.contentTintColor = Theme.textDim
        label.font = .systemFont(ofSize: SidebarSizing.current.body)
        label.textColor = Theme.textDim
        Typography.singleLine(label, truncation: .byTruncatingTail)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: SidebarSizing.current.small)
        button.target = self
        button.action = #selector(openSettings)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [icon, label, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ entry: DeniedFolderEntry) {
        pane = entry.pane
        let name: String = entry.folder?.name ?? "this folder"
        tipText = FolderAccess.deniedHelp(folder: name, pane: entry.pane)
        label.setAccessibilityLabel(tipText)
        button.toolTip = "Open System Settings › Privacy & Security › \(entry.pane.title)"
        button.setAccessibilityLabel("Open \(entry.pane.title) in System Settings")
    }

    @objc private func openSettings() {
        NSWorkspace.shared.open(PrivacySettings.url(pane))
    }
}

// MARK: - a window with no project, its tab in one

/// Under the header while a window with no project shows the project its tab is in: Open as Project Window, which opens
/// that folder as Open Project does (Settings › General › Projects, File › Open Projects In), keeping the sidebar on it.
final class ProjectOfferNote: NSView {
    /// Its height at the sidebar's sizes now.
    static var height: CGFloat { SidebarSizing.current.bar }
    let button = NSButton(title: "Open as Project Window", target: nil, action: nil)
    /// The folder it offers, as the tree shows it.
    private(set) var folder: String?
    var onOpen: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        // The symbol in the accent, the words in the text colour: the accent's blue is too dim on the bar for small text.
        button.contentTintColor = Theme.accent
        applySizes()
        button.alignment = .left
        (button.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        button.target = self
        button.action = #selector(pressed)
        addSubview(button)
    }

    /// Takes the sidebar's sizes now.
    func applySizes() {
        let sizes = SidebarSizing.current
        button.image = NSImage(systemSymbolName: "macwindow.badge.plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: sizes.symbolSmall, weight: .medium))
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .font: NSFont.systemFont(ofSize: sizes.detail, weight: .medium), .foregroundColor: Theme.text,
        ])
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(_ folder: String) {
        guard folder != self.folder else { return }
        self.folder = folder
        let name: String = (folder as NSString).lastPathComponent
        button.toolTip = "Open “\(name)” as a project: a window of its own, its sidebar kept on it"
        button.setAccessibilityLabel("Open “\(name)” as Project Window")
    }

    @objc private func pressed() {
        guard let folder else { return }
        onOpen?(folder)
    }

    override func layout() {
        super.layout()
        let h: CGFloat = bounds.height - 1
        let height: CGFloat = 20
        button.frame = NSRect(x: 10, y: (h - height) / 2, width: max(0, bounds.width - 20), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        Theme.tabHover.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}
