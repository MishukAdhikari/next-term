import AppKit
import NextTermCore

/// ⌘P: open any file in the project by typing a few letters of its name or path. The list follows each
/// keystroke; ↑ ↓ choose, Return opens, Esc closes. `name:42` opens at line 42. "run" lists the Run group's tasks
/// first (RunTasks.matching): Return runs the chosen one in a new tab.
final class GoToFileController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// Opens a file (absolute path) at a 1-based line and column.
    var onOpen: ((_ path: String, _ line: Int?, _ column: Int) -> Void)?
    /// Runs a Run group's task.
    var onRun: ((RunTask) -> Void)?

    private let panel: GoToFilePanel
    private let field = NSTextField()
    private let table = NSTableView()
    private let footer = NSTextField(labelWithString: "")
    private var root = ""
    private var recent: [String] = []
    /// The project's Run tasks, listed when the search starts with "run".
    private var tasks: [RunTask] = []

    private struct Row {
        let path: String // relative to root
        let positions: [Int]
        /// A Run line instead of a file.
        var task: RunTask?
    }
    private var rows: [Row] = []

    /// One file list per folder, shared by every window, refreshed each time ⌘P opens.
    private final class Catalog: @unchecked Sendable {
        let index: FuzzyIndex
        let complete: Bool
        init(index: FuzzyIndex, complete: Bool) { self.index = index; self.complete = complete }
        /// Its paths as a set, made the first time a search asks (searches run one at a time, on `queue`).
        private var members: Set<String>?
        func contains(_ path: String) -> Bool {
            let set = members ?? Set(index.paths)
            members = set
            return set.contains(path)
        }
    }
    nonisolated(unsafe) private static var catalogs: [String: Catalog] = [:]
    private static let queue = DispatchQueue(label: "nextterm.go-to-file", qos: .userInitiated)
    /// Reads the file lists, apart from `queue`: a search never waits for one.
    private static let lister = DispatchQueue(label: "nextterm.go-to-file.list", qos: .userInitiated)
    private static let git = GitRunner.locateGit()
    private var catalog: Catalog?
    /// Each keystroke's search; a newer one makes older results stale.
    private var generation = 0
    /// The list being read, by its turn, nil when none is; and whether the last keystroke's search is still out.
    private var listing: Int?
    private var listings = 0
    private var searching = false
    /// While at work for longer than a blink, a spinner takes the magnifier's place.
    private let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
    private let spinner = NSProgressIndicator()
    private let message = NSTextField(labelWithString: "")
    #if DEBUG
    /// For the self-test: how long reading a list takes at least.
    nonisolated(unsafe) static var listingDelay: TimeInterval = 0
    #endif
    /// The last search, so a longer query only looks through what the shorter one found.
    private var last: (query: String, catalog: Catalog, matches: [FuzzyIndex.Match])?

    static let rowHeight: CGFloat = 40
    static let width: CGFloat = 640
    static let visibleRows = 10

    override init() {
        panel = GoToFilePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        build()
    }

    // MARK: showing

    /// `query`: text to start with (the selection); it is selected, so typing replaces it.
    func show(root: String, recent: [String], query: String? = nil, tasks: [RunTask] = [], over parent: NSWindow) {
        self.root = canonicalPath(root)
        self.recent = recent
        self.tasks = tasks
        field.stringValue = query ?? ""
        last = nil
        rows = [] // another project's, or an older search's
        table.reloadData()
        catalog = Self.catalogs[self.root]
        position(over: parent)
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        refreshRows()
        reloadCatalog()
    }

    func close() {
        generation += 1
        searching = false
        listing = nil // its list is still kept for the next time
        workingSince = nil
        spin(false)
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    var isVisible: Bool { panel.isVisible }

    private func position(over parent: NSWindow) {
        let height = 52 + Self.rowHeight * CGFloat(Self.visibleRows) + 30
        let frame = parent.frame
        let width = min(Self.width, frame.width - 40)
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: parent.contentTop - 72 - height, width: width, height: height), display: false)
    }

    /// The project's files: git's list (tracked and new, without ignored files), then with the `.env` files git ignores,
    /// which take much longer to find; else a quick walk. Neither goes into a protected place below the root
    /// (ProtectedPlaces), and a repository that is never a project (dotfiles in ~) is walked as a folder.
    private func reloadCatalog() {
        let root = self.root
        let known = Self.catalogs[root]?.index.paths.filter(ProjectSearch.isEnvFile) ?? []
        listings += 1
        let turn = listings
        listing = turn
        showProgress()
        Self.lister.async { [weak self] in
            #if DEBUG
            if Self.listingDelay > 0 { Thread.sleep(forTimeInterval: Self.listingDelay) }
            #endif
            let project: String? = ProjectRoot.project(from: root)
            var last: Catalog?
            func publish(_ paths: [String], complete: Bool = true) {
                let before = last ?? DispatchQueue.main.sync { Self.catalogs[root] }
                let catalog = before.flatMap { $0.index.paths == paths && $0.complete == complete ? $0 : nil }
                    ?? Catalog(index: FuzzyIndex(paths: paths), complete: complete)
                last = catalog
                DispatchQueue.main.async {
                    Self.catalogs[root] = catalog
                    self?.catalogReady(catalog, for: root)
                }
            }
            if Self.git != nil, let project, FileManager.default.fileExists(atPath: (project as NSString).appendingPathComponent(".git")) {
                let files = ProjectSearch.files(in: root, git: Self.git)
                publish(ProjectSearch.adding(known, to: files)) // those known from before stay meanwhile
                publish(ProjectSearch.adding(ProjectSearch.envFiles(in: root, git: Self.git), to: files))
            } else {
                let (paths, complete) = FileWalker.files(in: root)
                publish(paths, complete: complete)
            }
            DispatchQueue.main.async {
                guard let self, self.listing == turn else { return }
                self.listing = nil
                self.showProgress()
            }
        }
    }

    private func catalogReady(_ catalog: Catalog, for root: String) {
        guard root == self.root, panel.isVisible, catalog !== self.catalog else { return }
        self.catalog = catalog
        last = nil
        refreshRows(keeping: rows[safe: table.selectedRow].flatMap { $0.task == nil ? $0.path : nil })
    }

    /// What the list says while it is empty, and the spinner. Work shows only once it takes longer than a blink, so
    /// typing in a small project never flickers; what was there stays until then.
    private func showProgress() {
        let said = emptyMessage
        guard searching || said?.working == true else {
            workingSince = nil
            spin(false)
            return show(said?.text)
        }
        if said == nil || !spinner.isHidden { show(said?.text) }
        guard workingSince == nil else { return }
        let since = Date()
        workingSince = since
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.workingSince == since else { return }
            self.show(self.emptyMessage?.text)
            self.spin(true)
        }
    }

    private var workingSince: Date?

    private var emptyMessage: (text: String, working: Bool)? {
        ProjectSearch.goToFileMessage(query: Typography.shortened(Self.parse(field.stringValue).query, to: 40), rows: rows.count,
                                      listed: catalog != nil, listing: listing != nil, searching: searching)
    }

    private func show(_ text: String?) {
        guard message.stringValue != text ?? "" else { return }
        message.stringValue = text ?? ""
        message.isHidden = text == nil
        if let text {
            NSAccessibility.post(element: message, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func spin(_ on: Bool) {
        guard spinner.isHidden == on else { return }
        spinner.isHidden = !on
        glass.isHidden = on
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    // MARK: searching

    /// "Main.php:42:5" → ("Main.php", 42, 5).
    static func parse(_ text: String) -> (query: String, line: Int?, column: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let range = trimmed.range(of: #":(\d+)(:(\d+))?$"#, options: .regularExpression) else { return (trimmed, nil, 1) }
        let numbers = trimmed[range].split(separator: ":").compactMap { Int($0) }
        return (String(trimmed[..<range.lowerBound]), numbers.first, numbers.count > 1 ? numbers[1] : 1)
    }

    /// `keeping`: the row chosen before, when only the file list changed under it.
    private func refreshRows(keeping chosen: String? = nil) {
        generation += 1
        let token = generation
        let taskRows = RunTasks.matching(tasks, query: field.stringValue).map { (task: RunTask) -> Row in
            Row(path: task.file, positions: [], task: task)
        }
        let hasTasks = !tasks.isEmpty
        guard let catalog else {
            rows = taskRows
            table.reloadData()
            footer.stringValue = ""
            showProgress()
            return
        }
        searching = true
        showProgress()
        let query = Self.parse(field.stringValue).query
        let recent = self.recent
        let root = self.root
        let previous = last
        Self.queue.async { [weak self] in
            let index = catalog.index
            var rows: [Row]
            var matches: [FuzzyIndex.Match] = []
            let opened = RecentFiles(recent, root: root, inCatalog: catalog.contains, isFile: isRegularFile)
            var extraFound = 0
            if FuzzyIndex.normalize(query).isEmpty {
                // Nothing typed: the files you opened lately, newest first.
                rows = opened.listed.map { Row(path: $0, positions: []) }
            } else {
                var among: [Int]?
                if let previous, previous.catalog === catalog, query.hasPrefix(previous.query), !previous.query.isEmpty {
                    among = previous.matches.map(\.index)
                }
                guard let found = index.search(query, among: among, cancelled: { [weak self] in
                    // Stale once another keystroke came in.
                    DispatchQueue.main.sync { self?.generation != token }
                }) else { return }
                matches = found
                // Files you opened lately rank a little higher.
                let boosted = Set(recent.compactMap { $0.hasPrefix(root + "/") ? String($0.dropFirst(root.count + 1)) : nil })
                let ranked = found.map { match in
                    boosted.contains(index.paths[match.index]) ? FuzzyIndex.Match(index: match.index, score: match.score + 12) : match
                }
                let best = index.sorted(ranked, limit: 200)
                rows = best.map { Row(path: index.paths[$0.index], positions: index.positions(of: query, in: $0.index)) }
                // The files you opened that the catalog leaves out, ranked among the rest as recent files.
                let extra = FuzzyIndex(paths: opened.outside)
                let extraBest = extra.sorted(extra.search(query) ?? [], limit: 200)
                extraFound = extraBest.count
                if !extraBest.isEmpty {
                    var merged: [Row] = []
                    var next = 0
                    for match in extraBest {
                        while next < best.count && best[next].score >= match.score + 12 {
                            merged.append(rows[next])
                            next += 1
                        }
                        merged.append(Row(path: extra.paths[match.index], positions: extra.positions(of: query, in: match.index)))
                    }
                    rows = Array((merged + rows[next...]).prefix(200))
                }
            }
            let extraCount = opened.outside.count
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.last = query.isEmpty ? nil : (query, catalog, matches)
                self.rows = taskRows + rows
                self.searching = false
                self.table.reloadData()
                self.showProgress()
                if !self.rows.isEmpty {
                    let row = chosen.flatMap { path in self.rows.firstIndex { $0.task == nil && $0.path == path } } ?? 0
                    self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    self.table.scrollRowToVisible(row)
                }
                let total = NumberFormatter.localizedString(from: NSNumber(value: index.paths.count + extraCount), number: .decimal)
                if query.isEmpty {
                    let files = rows.isEmpty ? "\(total) files" : "Recently opened · \(total) files"
                    self.footer.stringValue = files + (hasTasks ? " · Type “run” for tasks" : "")
                } else {
                    let found = NumberFormatter.localizedString(from: NSNumber(value: matches.count + extraFound), number: .decimal)
                    let listed = NumberFormatter.localizedString(from: NSNumber(value: index.paths.count), number: .decimal)
                    self.footer.stringValue = "\(found) of \(total) files" + (catalog.complete ? "" : " (the first \(listed) found)")
                }
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { refreshRows() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case _ where PaletteListKeys.move(selector, in: table, count: rows.count): break
        case #selector(NSResponder.insertNewline(_:)): openSelected()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    @objc private func openSelected() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard rows.indices.contains(row) else { return NSSound.beep() }
        if let task = rows[row].task {
            close()
            onRun?(task)
            return
        }
        let (_, line, column) = Self.parse(field.stringValue)
        let path = (root as NSString).appendingPathComponent(rows[row].path)
        close()
        guard isRegularFile(path) else { return NSSound.beep() } // deleted since the list was made
        onOpen?(path, line, column)
    }

    /// For the self-test: what the list shows now.
    var shownPaths: [String] { rows.map { $0.task?.paletteTitle ?? $0.path } }
    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue; refreshRows() }
    }
    var footerText: String { footer.stringValue }
    var messageText: String { message.isHidden ? "" : message.stringValue }
    var isSpinning: Bool { !spinner.isHidden }
    /// Forgets the folder's file list, as if it was never opened.
    static func forgetList(of root: String) { catalogs[canonicalPath(root)] = nil }
    var panelWindow: NSWindow { panel }
    var selectedIndex: Int { table.selectedRow }
    func openFirst() {
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        openSelected()
    }

    // MARK: layout

    private func build() {
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.appearance = nil // the app\'s look (Settings › General › Appearance)

        // The app's own dark surface (a system material washes out to grey over the dark theme).
        let background = NSView()
        background.wantsLayer = true
        background.themedBackground(Theme.bar)
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.themedBorder(WorkSplitView.line)
        panel.contentView = background

        glass.contentTintColor = Theme.textDim
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isHidden = true
        spinner.setAccessibilityLabel("Searching")
        message.font = .systemFont(ofSize: 13)
        message.textColor = Theme.textDim
        message.alignment = .center
        message.lineBreakMode = .byTruncatingMiddle
        message.isHidden = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 16)
        field.textColor = Theme.text
        field.placeholderAttributedString = NSAttributedString(string: "Go to file: name, path, or name:line", attributes: [
            .font: NSFont.systemFont(ofSize: 16), .foregroundColor: Theme.system(.placeholder),
        ])
        field.delegate = self
        PaletteListKeys.watch(field)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel("Go to file")

        let rule = NSBox()
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = WorkSplitView.line

        let column = NSTableColumn(identifier: .init("file"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(openSelected)
        table.refusesFirstResponder = true
        table.setAccessibilityLabel("Files")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = Theme.textDim
        footer.lineBreakMode = .byTruncatingTail
        let hints = NSTextField(labelWithString: "↑↓ choose   ↩ open   esc close")
        hints.font = .systemFont(ofSize: 11)
        hints.textColor = Theme.textDim

        for view in [glass, spinner, field, rule, scroll, message, footer, hints] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            glass.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            glass.widthAnchor.constraint(equalToConstant: 16),
            spinner.centerXAnchor.constraint(equalTo: glass.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -48),
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 14),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            rule.topAnchor.constraint(equalTo: background.topAnchor, constant: 51),
            rule.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: rule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -8),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: hints.leadingAnchor, constant: -12),
            hints.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            hints.firstBaselineAnchor.constraint(equalTo: footer.firstBaselineAnchor),
        ])
        column.width = Self.width
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { GoToFileRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: GoToFileCell.identifier, owner: self) as? GoToFileCell ?? GoToFileCell()
        let item = rows[row]
        if let task = item.task {
            cell.show(task: task)
        } else {
            cell.show(path: item.path, positions: item.positions, root: root)
        }
        return cell
    }

    // MARK: window

    func windowDidResignKey(_ notification: Notification) {
        // Clicking elsewhere dismisses it, as a menu would.
        if panel.isVisible { close() }
    }
}

/// The chosen row: a rounded highlight inside the panel's margins, in the theme's `listSelection`.
final class GoToFileRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.ui(.listSelection).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}

/// A borderless panel that can still take the keyboard.
final class GoToFilePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// One result: the file's icon, its name with the typed letters picked out, and its folder below.
final class GoToFileCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("GoToFileCell")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        name.lineBreakMode = .byTruncatingMiddle
        folder.lineBreakMode = .byTruncatingHead // the end of a folder path says the most
        for view in [icon, name, folder] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            name.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            folder.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            folder.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            folder.topAnchor.constraint(equalTo: centerYAnchor, constant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var shown: (path: String, positions: [Int], root: String)?
    private var shownTask: RunTask?

    /// On the chosen row the picked-out letters turn white: blue on the blue highlight would not read.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            guard backgroundStyle != oldValue else { return }
            if let shownTask { return show(task: shownTask) }
            if let shown { show(path: shown.path, positions: shown.positions, root: shown.root) }
        }
    }

    /// A Run line: "Run: npm run dev", and the file that names the task below it.
    func show(task: RunTask) {
        shownTask = task
        shown = nil
        name.attributedStringValue = NSAttributedString(string: task.paletteTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: backgroundStyle == .emphasized ? Theme.ui(.listChosenText) : Theme.text,
        ])
        folder.attributedStringValue = NSAttributedString(string: task.file, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textDim,
        ])
        icon.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Run")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        icon.contentTintColor = Theme.textDim
        toolTip = task.command
        setAccessibilityLabel(task.paletteTitle)
    }

    func show(path: String, positions: [Int], root: String) {
        shown = (path, positions, root)
        shownTask = nil
        icon.contentTintColor = nil
        let chosen = backgroundStyle == .emphasized
        let utf8 = Array(path.utf8)
        let nameStart = (utf8.lastIndex(of: UInt8(ascii: "/")).map { $0 + 1 }) ?? 0
        let marked = Set(positions)
        name.attributedStringValue = Self.text(utf8[nameStart...], offset: nameStart, marked: marked,
                                               font: .systemFont(ofSize: 13), color: Theme.text,
                                               markFont: .systemFont(ofSize: 13, weight: .semibold),
                                               markColor: chosen ? Theme.ui(.listChosenMark) : Theme.gitModified)
        let folderBytes = nameStart > 0 ? utf8[..<(nameStart - 1)] : []
        folder.attributedStringValue = folderBytes.isEmpty
            ? NSAttributedString(string: "project root", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textDim])
            : Self.text(folderBytes, offset: 0, marked: marked, font: .systemFont(ofSize: 11), color: Theme.textDim,
                        markFont: .systemFont(ofSize: 11, weight: .semibold), markColor: Theme.text)
        icon.image = FileIcons.icon(for: URL(fileURLWithPath: (root as NSString).appendingPathComponent(path)))
        toolTip = path
        setAccessibilityLabel(path)
    }

    /// The bytes as text, with the matched ones in the mark style (a character is marked if any of its bytes is).
    private static func text(_ bytes: ArraySlice<UInt8>, offset: Int, marked: Set<Int>, font: NSFont, color: NSColor,
                             markFont: NSFont, markColor: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var i = bytes.startIndex
        while i < bytes.endIndex {
            // One character: a lead byte and its continuation bytes.
            var j = i + 1
            while j < bytes.endIndex, bytes[j] & 0xC0 == 0x80 { j += 1 }
            let character = String(decoding: bytes[i..<j], as: UTF8.self)
            let isMarked = (i..<j).contains { marked.contains($0) }
            _ = offset
            result.append(NSAttributedString(string: character, attributes: [
                .font: isMarked ? markFont : font, .foregroundColor: isMarked ? markColor : color,
            ]))
            i = j
        }
        return result
    }
}
