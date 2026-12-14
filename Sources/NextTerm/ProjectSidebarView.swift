import AppKit
import CoreServices
import NextTermCore
import Quartz

protocol ProjectSidebarDelegate: AnyObject {
    /// Type text into the active terminal.
    func sidebar(_ sidebar: ProjectSidebarView, insert text: String)
    /// Open a new tab in this folder.
    func sidebar(_ sidebar: ProjectSidebarView, openTabIn directory: String)
    /// Open this folder as a project (window choice is up to the app).
    func sidebar(_ sidebar: ProjectSidebarView, openProject directory: String)
    /// Open a file (double-click, ⌘↓, Open in the right-click menu).
    func sidebar(_ sidebar: ProjectSidebarView, openFile url: URL)
    /// Open a file in the preview tab, the keyboard staying in the tree (a single click, when clicks open files).
    func sidebar(_ sidebar: ProjectSidebarView, previewFile url: URL)
    /// A New File was given its name (Return or ⌘S): open it to write in.
    func sidebar(_ sidebar: ProjectSidebarView, didCreate url: URL)
    /// A file or folder was renamed or moved (open editors follow it).
    func sidebar(_ sidebar: ProjectSidebarView, didMove from: String, to: String)
    /// Hand these files or folders to the agent in a tab.
    func sidebar(_ sidebar: ProjectSidebarView, sendToAgent urls: [(url: URL, isFolder: Bool)])
    /// Show a file's changes side by side.
    func sidebar(_ sidebar: ProjectSidebarView, showChanges url: URL)
    /// Rollback… on files, folders or deleted files: their uncommitted changes back to the last commit.
    func sidebar(_ sidebar: ProjectSidebarView, rollback urls: [URL])
    /// A Databases row's Open or hand-off.
    func sidebar(_ sidebar: ProjectSidebarView, database: DetectedDatabase, perform action: DatabaseAction)
    /// An Agent Sessions row's Resume (Go to Tab when it is open in one) or Fork, an agent's Continue
    /// Latest, or More… (the whole list).
    func sidebar(_ sidebar: ProjectSidebarView, session: AgentSession?, perform action: SessionAction)
    /// A Run row's task: its command typed and run in a new tab in the project's folder.
    func sidebar(_ sidebar: ProjectSidebarView, run task: RunTask)
    /// A Run offer's Install…: the tool's installer typed in a new tab for the user's Return, or its page opened.
    func sidebar(_ sidebar: ProjectSidebarView, install offer: ToolOffer)
    /// A Services row's command (`ollama serve`, `ollama pull llama3.2`) in a new tab in this folder, named after it:
    /// run, or typed for the user's Return.
    func sidebar(_ sidebar: ProjectSidebarView, command: String, in directory: String, submit: Bool)
}

/// What a Databases row can do beyond copying and revealing.
enum DatabaseAction { case open, tablePlus, terminal, vercel }

/// What the Agent Sessions rows can do.
enum SessionAction: Equatable { case resume, fork, continueLatest(AgentKind), showAll }

/// Outline view with the keys a file tree needs: Return renames (as in Finder), ⌘⌫ moves to the Trash,
/// ⌘↓ opens, ⌘↑ selects the enclosing folder, and the right-click menu's other commands have theirs (by default: Settings
/// can change them). It notes how each click began, for "Open files and folders with a single click".
final class SidebarOutlineView: NSOutlineView {
    var onRename: (() -> Void)?
    var onTrash: (() -> Void)?
    var onOpen: (() -> Void)?
    /// ⌘↑, and whether it is the key held down repeating (only a fresh press steps out of the tree).
    var onEnclosingFolder: ((_ isRepeat: Bool) -> Void)?
    /// The right-click menu's other commands (Copy Path, New File…), by their ids in KeyBindings.partCommands.
    var onCommand: ((String) -> Void)?
    /// Space: Quick Look (SidebarKeyboard.swift).
    var onQuickLook: (() -> Void)?
    /// Escape: the keyboard back where it came from.
    var onLeave: (() -> Void)?
    /// Tab or Shift-Tab (`backwards`): back where it came from, or on along the window's key-view loop.
    var onTab: ((_ backwards: Bool) -> Void)?
    /// The tree whose files the Edit menu's Cut, Copy and Paste act on while this has the keyboard.
    weak var files: ProjectSidebarView?
    /// The row the last click went down on (a click released over another row dragged across rows).
    private(set) var mouseDownRow = -1
    /// Clicks gone down on the tree so far: the second click of a double-click is the one after its first.
    private(set) var presses = 0
    /// A rename was going on when the last click went down: that click only ends it.
    private(set) var mouseDownWhileRenaming = false
    /// The event that ended the last rename. The window can end one, taking the keyboard back, before
    /// the click that did it reaches the outline.
    var renameEndedBy: NSEvent?
    /// A file drag began from the last click.
    var dragBegan = false
    /// For the self-test: runs while a click is down, before AppKit tracks it (a drag beginning mid-click).
    var whilePressed: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        mouseDownRow = row(at: convert(event.locationInWindow, from: nil))
        presses &+= 1
        files?.keyboardCameFrom.byLoop = false // clicked into: Tab gives the keyboard back, as before
        let responder = window?.firstResponder as? NSView
        let renaming = responder is NSTextView && responder?.isDescendant(of: self) == true
        let endedRename = renameEndedBy.map { $0.type == .leftMouseDown && $0.timestamp == event.timestamp } ?? false
        mouseDownWhileRenaming = renaming || endedRename
        renameEndedBy = nil
        dragBegan = false
        whilePressed?()
        super.mouseDown(with: event) // sends the action on mouse-up, and the double action on a double-click
    }

    // Quick Look's panel asks the key window's responder chain who controls it: the tree that opened it (SidebarQuickLook).
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { SidebarQuickLook.shared.controls(self) }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { if let panel { SidebarQuickLook.shared.attach(panel) } }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { if let panel { SidebarQuickLook.shared.detach(panel) } }

    // The Edit menu's Cut, Copy and Paste: the selected files, as in Finder.
    @objc func cut(_ sender: Any?) { files?.cutSelectedFiles() }
    @objc func copy(_ sender: Any?) { files?.copySelectedFiles() }
    @objc func paste(_ sender: Any?) { files?.pasteSelectedFiles() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)): return files?.hasFilesToCopy == true
        case #selector(paste(_:)): return files?.canPasteFiles == true
        default: return super.validateUserInterfaceItem(item)
        }
    }

    override func keyDown(with event: NSEvent) {
        if perform(event) { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Space (no modifier): Quick Look, as in Finder. Escape, or Tab and Shift-Tab (the next key view, as Full Keyboard
        // Access has it): the keyboard back to the editor or terminal it came from.
        if flags.isEmpty, event.charactersIgnoringModifiers == " ", let onQuickLook { return onQuickLook() }
        if flags.isEmpty, event.keyCode == 53, let onLeave { return onLeave() }
        if flags.subtracting(.shift).isEmpty, event.keyCode == 48, let onTab { return onTab(flags.contains(.shift)) }
        super.keyDown(with: event)
    }

    /// A key with ⌘ comes here before the menus, so a terminal command on the same key gives way while the tree has
    /// the keyboard (KeyBindings.canShareKey).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, perform(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Rename, Move to Trash, Open and Select Enclosing Folder on their keys: ↩ (or Enter), ⌘⌫, ⌘↓ and ⌘↑, or what
    /// Settings › Keyboard Shortcuts says; the menu's other commands on theirs (⌥⌘C Copy Path, ⌥⌘N New File…).
    private func perform(_ event: NSEvent) -> Bool {
        guard let id = KeyboardShortcuts.shared.partCommand(for: event, in: .sidebar) else { return false }
        switch id {
        case "sidebar.rename": onRename?()
        case "sidebar.trash": onTrash?()
        case "sidebar.open": onOpen?()
        case "sidebar.enclosingFolder": onEnclosingFolder?(event.isARepeat)
        default: onCommand?(id)
        }
        return true
    }
}

/// The "Project" panel: a live file tree with git status, file operations and drag and drop.
final class ProjectSidebarView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    static let defaultWidth: CGFloat = 280
    /// The narrowest it is dragged to.
    static let minimumWidth: CGFloat = 160

    weak var delegate: ProjectSidebarDelegate?
    /// Space reserved on the left of the header for the traffic-light buttons.
    var headerInset: CGFloat = 70 { didSet { needsLayout = true } }

    private(set) var root: FileNode?
    /// The main checkout of the linked worktree the tree shows, as the kernel spells it (WorktreeWindow): a link into it
    /// has the link mark and says where it leads (`linkedTarget`). Nil for any other folder.
    private var linkedMain: String?
    let header = SidebarHeaderView()
    /// "Files on this Mac", while the active tab runs on a server.
    let remoteNote = RemoteFilesNote()
    /// "No project open", in place of the files, while a window with no project has its tab in none (`showNoProject`).
    let noProject = NoProjectView()
    /// Open as Project Window, while a window with no project shows the project its tab is in (`offerProjectWindow`).
    let projectOffer = ProjectOfferNote()
    /// "No project open"'s Browse Home Folder was clicked: the window shows the home folder's tree (`setRoot(browsing:)`).
    var onBrowseHome: (() -> Void)?
    /// "No project open"'s New File was clicked: an Untitled tab in this window's editor.
    var onNewFile: (() -> Void)?
    /// Over the home folder's tree, while a window with no project browses it (`setRoot(breadcrumbs:)`): Back, and the path
    /// to the selected row's folder (SidebarBreadcrumbs.swift).
    let breadcrumbs = BreadcrumbBar()
    /// The bar's Back, or ⌘↑ from the home folder's row: the window shows "No project open" again.
    var onLeaveBrowsing: (() -> Void)?
    /// The tree shows a folder that is no project (the home folder, after Browse Home Folder): its files only, each folder
    /// read as the user opens it, with no git, Databases, Services or Agent Sessions, so nothing reads the protected
    /// places in it until the user opens one.
    private(set) var browsingOnly = false
    /// The line in each folder macOS refused, by folder.
    private var deniedEntries: [ObjectIdentifier: DeniedFolderEntry] = [:]
    /// Links into a protected place whose look macOS refused (`settleKind`): they go on as their names suggest until the
    /// window comes to the front again (`retryDenied`), the place perhaps allowed since.
    private let kindRefused = NSHashTable<FileNode>.weakObjects()
    private let scrollView = NSScrollView()
    let outline = SidebarOutlineView()
    /// Where the keyboard was before View › Focus Project Sidebar gave it to the tree (SidebarKeyboard.swift).
    let keyboardCameFrom = KeyboardOrigin()
    private var watcher: DirectoryWatcher?
    /// Watches the repository's .git when the tree shows a folder inside it (commits, checkouts).
    private var gitDirWatcher: DirectoryWatcher?
    let git = GitMonitor()
    /// Which file changes can change git's status, from the last refresh; nil before one, or outside a repository.
    private var gitEvents: GitEventFilter?
    /// Folders known to be (or not be) nested repositories, until the next refresh.
    private var nestedRepositories: [String: Bool] = [:]
    /// The window closed: nothing is watched any more.
    private var closed = false
    /// HEAD moved (a commit, a checkout): open files compare against the new commit.
    var onHeadChange: (() -> Void)?
    private var lastHead: String?
    private var hiddenRows: [ObjectIdentifier: HiddenEntries] = [:]
    private var loading: Set<ObjectIdentifier> = []
    /// What else waits for a folder being read: it runs once the folder is in.
    private var waitingForLoad: [ObjectIdentifier: [() -> Void]] = [:]
    /// Each folder's rows (its entries on disk, the deleted ones in their place, "… N more"), built once
    /// per change. The folder is kept with them, so its identifier cannot be reused while cached.
    private var rowCache: [ObjectIdentifier: (owner: AnyObject, rows: [AnyObject])] = [:]
    /// Deleted entries by path from the work tree's root: the same object each time, so the outline keeps
    /// a deleted folder open across refreshes.
    private var deletedCache: [String: DeletedEntry] = [:]
    private var lastDeleted: Set<String> = []

    /// "Databases" at the top of the tree: what the project's own files name (see Databases.scan).
    let databasesGroup = DatabasesGroup()
    private(set) var databaseScan = DatabaseScan()
    private var databaseItems: [String: DatabaseItem] = [:]
    /// Bumped by every scan, so one that finishes after a newer one started is dropped.
    private(set) var databaseScanToken = 0
    /// Scans set off by file changes: a second after the first change, then one every 5 s at most, and none while
    /// nobody can see the window (one when it shows again, if something changed meanwhile).
    private let databaseScans = GatedRefresh(interval: 5, settle: 1)
    #if DEBUG
    /// For the self-test, when the Databases group is late: how this tree's scans went.
    private(set) var databaseScanStats = DatabaseScanStats()
    #endif
    /// Whether an open or close in the tree was the person's, so only theirs is kept for the project.
    var toggleOrigin = SidebarToggleOrigin()
    /// The folders the person opened, relative to each project's folder, the most recent last (SidebarKeptState).
    var keptFolders: [String: [String]] = [:]
    /// The project whose kept state waits to be written, a moment after the person's last open or close.
    var keepPending: String?
    var keepWrite: DispatchWorkItem?

    /// "Services" under Databases: what else the project's files say it uses, each opening its page (ProjectServices).
    let servicesGroup = ServicesGroup()

    /// "Run" under Agent Sessions: the project's own tasks, each run in a new tab (RunTasks), and the tools they need.
    let runGroup = RunGroup()

    /// "Agent Sessions" under Services: the newest sessions any agent kept for this folder.
    let sessionsGroup = SessionsGroup()

    /// Trees of recently shown roots, so switching between tabs in different projects keeps
    /// what was expanded and where you had scrolled.
    private struct SavedTree {
        let node: FileNode
        let expanded: [String]
        let scroll: NSPoint
    }
    private var savedTrees: [String: SavedTree] = [:]
    private var savedOrder: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        themedBackground(Theme.bar)

        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.backgroundColor = Theme.bar
        outline.rowHeight = SidebarSizing.current.row
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.allowsMultipleSelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy], forLocal: false)
        outline.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outline.setAccessibilityLabel("Project files")
        outline.onRename = { [weak self] in self?.renameSelected() }
        outline.onTrash = { [weak self] in self?.trashSelected() }
        outline.onOpen = { [weak self] in self?.openSelected() }
        outline.onEnclosingFolder = { [weak self] isRepeat in self?.selectEnclosingFolder(isRepeat: isRepeat) }
        outline.onCommand = { [weak self] id in self?.perform(command: id) }
        outline.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        outline.onLeave = { [weak self] in self?.giveKeyboardBack() }
        outline.onTab = { [weak self] backwards in self?.tabOut(backwards: backwards) }
        outline.files = self
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false

        addSubview(header)
        remoteNote.isHidden = true
        addSubview(remoteNote)
        projectOffer.isHidden = true
        projectOffer.onOpen = { [weak self] folder in
            guard let self else { return }
            self.delegate?.sidebar(self, openProject: folder)
        }
        addSubview(projectOffer)
        breadcrumbs.isHidden = true
        breadcrumbs.onBack = { [weak self] in self?.onLeaveBrowsing?() }
        breadcrumbs.onSelect = { [weak self] path in self?.selectFolder(path) }
        addSubview(breadcrumbs)
        addSubview(scrollView)
        noProject.isHidden = true
        noProject.onOpen = { [weak self] folder in
            guard let self else { return }
            self.delegate?.sidebar(self, openProject: folder)
        }
        noProject.onBrowseHome = { [weak self] in self?.onBrowseHome?() }
        noProject.onNewFile = { [weak self] in self?.onNewFile?() }
        addSubview(noProject)
        // Row tooltips through one area over the visible rows. Tooltips set on the row views themselves
        // stay live for rows scrolled out of sight, so hovering the header showed some hidden row's path.
        rowToolTips = RowToolTips(outline, in: scrollView, textAt: { [weak self] row, point in self?.toolTip(ofRow: row, at: point) ?? "" })
        NotificationCenter.default.addObserver(self, selector: #selector(gitActivityChanged), name: GitWriter.activityChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applyTextSize), name: SidebarSizing.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(fetchedInBackground(_:)), name: BackgroundFetcher.fetched, object: nil)

        git.onChange = { [weak self] snapshot in self?.gitChanged(snapshot) }
        databaseScans.run = { [weak self] in self?.scanDatabases() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            git.window = window
            databaseScans.window = window
        }
    }

    /// Its window closed: stop watching files and git now, not when the sidebar is freed, so an app left running
    /// with no windows (or a sidebar something still holds) never refreshes git again.
    func stopWatching() {
        flushKeptState()
        closed = true
        watcher = nil
        gitDirWatcher = nil
        git.stop()
        databaseScans.cancel()
    }

    override func layout() {
        super.layout()
        header.inset = headerInset
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: TabBarView.height)
        var top = TabBarView.height
        remoteNote.frame = NSRect(x: 0, y: top, width: bounds.width, height: RemoteFilesNote.height)
        if !remoteNote.isHidden { top += RemoteFilesNote.height }
        projectOffer.frame = NSRect(x: 0, y: top, width: bounds.width, height: ProjectOfferNote.height)
        if !projectOffer.isHidden { top += ProjectOfferNote.height }
        breadcrumbs.frame = NSRect(x: 0, y: top, width: bounds.width, height: BreadcrumbBar.height)
        if !breadcrumbs.isHidden { top += BreadcrumbBar.height }
        scrollView.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        noProject.frame = scrollView.frame
        refreshToolTips()
    }

    /// Open as Project Window under the header, for `folder`; nil takes it away. A window with no project offers it for
    /// the project its tab is in.
    func offerProjectWindow(_ folder: String?) {
        if let folder { projectOffer.show(folder) }
        guard projectOffer.isHidden != (folder == nil) else { return }
        projectOffer.isHidden = folder == nil
        needsLayout = true
    }

    /// The active tab's server, if it runs on one: the tree then says its files are this Mac's.
    func showRemote(_ mark: RemoteMark?) {
        if let mark { remoteNote.show(mark) }
        guard remoteNote.isHidden != (mark == nil) else { return }
        remoteNote.isHidden = mark == nil
        needsLayout = true
    }

    /// Forgets the rows built for `item`, so the outline asks for them again.
    func invalidateRows(of item: AnyObject) { rowCache[ObjectIdentifier(item)] = nil }

    /// After the rows changed. Replaced on the next turn of the run loop (RowToolTips): doing it at once, while AppKit's
    /// display pass or the mouse's tracking read the one before, crashed the app.
    func refreshToolTips() { rowToolTips?.update() }

    private var rowToolTips: RowToolTips?

    /// The tooltip for the row under the pointer.
    func toolTip(ofRow row: Int, at point: NSPoint) -> String {
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? DatabaseCellView {
            return cell.tip(at: cell.convert(point, from: outline))
        }
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ServiceCellView {
            return cell.tip(at: cell.convert(point, from: outline))
        }
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? RunCellView { return cell.tipText }
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SessionRowCellView { return cell.tipText }
        if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? DeniedFolderCellView { return cell.tipText }
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCellView else { return "" }
        return cell.tipText
    }

    // MARK: root

    /// Whether it shows "No project open" in place of the files.
    var showsNoProject: Bool { !noProject.isHidden }

    /// "No project open" in place of the files, with `recent` (Recent Projects) to open: the tree is put away, and
    /// nothing is listed, watched or scanned until `setRoot` shows a project again (the tree it showed comes back as it
    /// was). A window with no project shows it while its tab is in no project (ProjectRoot.project).
    func showNoProject(recent: [String]) {
        noProject.show(recent: recent)
        offerProjectWindow(nil)
        showBreadcrumbs(false)
        guard !closed, root != nil || noProject.isHidden else { return }
        if isRenaming { window?.makeFirstResponder(outline) }
        runHeld()
        saveCurrentTree()
        rowCache.removeAll()
        servicesGroup.clear()
        runGroup.clear()
        root = nil
        linkedMain = nil
        browsingOnly = false
        outline.reloadData()
        watcher = nil
        gitDirWatcher = nil
        gitEvents = nil
        git.stop()
        gitChanged(nil)
        databaseScanToken += 1 // a scan still reading is dropped
        databaseScans.cancel()
        showDatabases(DatabaseScan())
        sessionsGroup.token += 1
        showSessions([], tabs: SessionTabs())
        scrollView.isHidden = true
        noProject.isHidden = false
        refreshToolTips()
    }

    /// Shows `path`'s tree (a no-op if it is already the root). Folders are read in the background. `browsing`: a folder
    /// that is no project (`browsingOnly`), its files and nothing more. `breadcrumbs`: with the bar over it (a window with
    /// no project browsing the home folder); any other tree has none.
    func setRoot(_ path: String, browsing: Bool = false, breadcrumbs showsBar: Bool = false) {
        let canonical = canonicalPath(path)
        noProject.isHidden = true
        scrollView.isHidden = false
        showBreadcrumbs(browsing && showsBar)
        defer { refreshBreadcrumbs() } // the same root's selection, or the new one's
        guard canonical != root?.path, !closed else { return }
        browsingOnly = browsing
        // git's own files, read without running git.
        linkedMain = browsing ? nil : WorktreeWindow.repository(ofLinkedWorktree: canonical)?.mainCheckout
        // A name being edited is done, as a click elsewhere would end it, while its row is still there.
        if isRenaming { window?.makeFirstResponder(outline) }
        runHeld()
        saveCurrentTree()
        rowCache.removeAll()
        servicesGroup.clear()
        runGroup.clear()
        toggleOrigin.reset()
        if let saved = savedTrees[canonical] {
            root = saved.node
            if keptFolders[canonical] == nil { _ = seedKeptState(canonical) }
            outline.reloadData()
            for path in saved.expanded {
                if let node = saved.node.node(at: path) { expandForSidebar(node) }
            }
            outline.scroll(saved.scroll)
            refreshLoadedFolders(of: saved.node) // catch up on what changed while it was hidden
        } else {
            let node = FileNode(url: URL(fileURLWithPath: canonical))
            root = node
            // The project as the person left it, in any window or before a quit.
            let kept: [String] = browsing ? [] : (seedKeptState(canonical) ?? [])
            outline.reloadData()
            load(node) { [weak self] in
                self?.outline.expandItem(node)
                self?.outline.scrollRowToVisible(0)
                self?.restoreKeptFolders(node, kept)
            }
        }
        watcher = DirectoryWatcher(path: canonical) { [weak self] paths in self?.filesChanged(paths) }
        gitDirWatcher = nil
        gitEvents = nil
        if browsing {
            git.stop()
            gitChanged(nil)
        } else {
            git.watch(canonical)
        }
        showDatabases(DatabaseScan())
        databaseScans.cancel() // the old folder's
        scanDatabases()
        showSessions([], tabs: SessionTabs())
        loadSessions()
    }

    // MARK: databases

    /// Reads the project's files for databases and services, off the main thread: one read for both groups, shown
    /// together, each redrawn only if what it shows changed (ProjectScan).
    func scanDatabases() {
        guard let root, !browsingOnly else { return }
        let path = root.path
        databaseScanToken += 1
        let token = databaseScanToken
        let queued = Date()
        noteDatabaseScan(.started(queued))
        databaseScans.started()
        DispatchQueue.global(qos: .utility).async {
            let began = Date()
            let scan = ProjectScan.scan(root: path)
            let run = RunTasks.scan(root: path)
            let read = DatabaseScanStats.Event.read(waited: began.timeIntervalSince(queued), took: Date().timeIntervalSince(began))
            DispatchQueue.main.async { [weak self] in
                self?.databaseScans.finished()
                self?.noteDatabaseScan(read)
                guard let self, token == self.databaseScanToken, self.root?.path == path else {
                    self?.noteDatabaseScan(.dropped)
                    return
                }
                if self.isRenaming { self.noteDatabaseScan(.held) }
                self.whenNotRenaming("databases") { [weak self] in
                    guard let self, self.root?.path == path else { return }
                    self.showDatabases(scan.databases)
                    self.showServices(scan.services)
                    self.showRun(run)
                }
            }
        }
    }

    /// How a tree's Databases scans went, for the self-test when the group is late (noted in debug builds only): a
    /// starved background queue shows as a long wait for a thread, a slow disk as a long read, a scan a newer one
    /// replaced as dropped, and a result kept back while a name is edited as held.
    struct DatabaseScanStats: CustomStringConvertible {
        enum Event {
            case started(Date)
            case read(waited: TimeInterval, took: TimeInterval)
            case dropped
            case held
        }

        var started = 0, read = 0, dropped = 0, held = 0
        var lastStart: Date?
        var longestWait: TimeInterval = 0, longestRead: TimeInterval = 0

        mutating func note(_ event: Event) {
            switch event {
            case .started(let at):
                started += 1
                lastStart = at
            case let .read(waited, took):
                read += 1
                longestWait = max(longestWait, waited)
                longestRead = max(longestRead, took)
            case .dropped:
                dropped += 1
            case .held:
                held += 1
            }
        }

        var description: String {
            let last = lastStart.map { String(format: "the last %.1f s ago", Date().timeIntervalSince($0)) } ?? "none"
            let wait = String(format: "%.2f s", longestWait)
            let took = String(format: "%.2f s", longestRead)
            let reads = "\(read) read (longest wait for a thread \(wait), longest read \(took))"
            return "\(started) started (\(last)), \(reads), \(dropped) dropped, \(held) held for a name being edited"
        }
    }

    private func noteDatabaseScan(_ event: DatabaseScanStats.Event) {
        #if DEBUG
        databaseScanStats.note(event)
        #endif
    }

    /// Something changed where the scan looks (an env file, a config, a folder that can hold a SQLite file):
    /// scan again when the gate says. Dependency, build and deep folders, and hidden ones other than those the
    /// readers look in (.vercel, .ddev, supabase/.temp), set off nothing (Databases.scanMayChange).
    private func scheduleDatabaseScan(for paths: [String]) {
        guard let root, !browsingOnly, paths.contains(where: { Databases.scanMayChange(after: $0, root: root.path) }) else { return }
        databaseScans.changed()
    }

    private func showDatabases(_ scan: DatabaseScan) {
        guard scan != databaseScan else { return }
        let hadRows = !databasesGroup.items.isEmpty
        databaseScan = scan
        databasesGroup.vercelProject = scan.vercelProject
        databasesGroup.items = scan.databases.map { db in
            let item = databaseItems[db.id] ?? DatabaseItem(db)
            item.database = db
            return item
        }
        databaseItems = Dictionary(databasesGroup.items.map { ($0.database.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let root else { return }
        rowCache[ObjectIdentifier(root)] = nil
        rowCache[ObjectIdentifier(databasesGroup)] = nil
        let hasRows = !databasesGroup.items.isEmpty
        if hadRows != hasRows {
            outline.reloadItem(root, reloadChildren: true)
        } else if hasRows {
            outline.reloadItem(databasesGroup, reloadChildren: true)
        }
        // The scan can finish before the project's own folder is listed and opened: the group opens with it then.
        if !hadRows, hasRows { groupAppeared(databasesGroup) }
        refreshToolTips()
    }

    /// The Services rows of a scan (ProjectServices.scan), shown as the Databases rows are: each row keeps its place,
    /// and the group opens the first time it appears unless you closed it for this project.
    func showServices(_ scan: ServiceScan) {
        let group = servicesGroup
        let hadRows = !group.items.isEmpty
        guard group.update(scan), let root else { return }
        rowCache[ObjectIdentifier(root)] = nil
        rowCache[ObjectIdentifier(group)] = nil
        let hasRows = !group.items.isEmpty
        if hadRows != hasRows {
            outline.reloadItem(root, reloadChildren: true)
        } else if hasRows {
            outline.reloadItem(group, reloadChildren: true)
        }
        if !hadRows, hasRows { groupAppeared(servicesGroup) }
        refreshToolTips()
        lookForServiceTools()
        checkServicePorts()
    }

    // MARK: agent sessions

    /// Reads the folder's agent sessions, and the tabs any are open in, off the main thread.
    func loadSessions() {
        guard let root, !browsingOnly else { return }
        let path = root.path
        sessionsGroup.token += 1
        let token = sessionsGroup.token
        SessionStore.load(path) { [weak self] listing, tabs in
            guard let self, token == self.sessionsGroup.token, self.root?.path == path else { return }
            self.whenNotRenaming("sessions") { [weak self] in
                guard let self, token == self.sessionsGroup.token, self.root?.path == path else { return }
                self.showSessions(listing.sessions, tabs: tabs)
            }
        }
    }

    /// Reads them again soon: an agent started or stopped, or the window came to the front. While the
    /// sidebar is hidden, once it shows again instead.
    func scheduleSessionsReload() {
        guard root != nil else { return }
        if isHiddenOrHasHiddenAncestor {
            sessionsGroup.reloadWhenShown = true
            return
        }
        guard !sessionsGroup.reloadQueued else { return }
        sessionsGroup.reloadQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.sessionsGroup.reloadQueued = false
            if self.isHiddenOrHasHiddenAncestor {
                self.sessionsGroup.reloadWhenShown = true // hidden meanwhile
            } else {
                self.loadSessions()
            }
        }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard sessionsGroup.reloadWhenShown else { return }
        sessionsGroup.reloadWhenShown = false
        loadSessions()
    }

    func showSessions(_ sessions: [AgentSession], tabs: SessionTabs) {
        let group = sessionsGroup
        let hadRows = !group.items.isEmpty
        let before = group.children.map(ObjectIdentifier.init)
        let old = Dictionary(group.items.map { ($0.session.identity, $0) }, uniquingKeysWith: { a, _ in a })
        group.all = sessions
        group.tabs = tabs
        group.items = sessions.prefix(SessionsGroup.shown).map { session in
            let inTab = tabs.tab(of: session) != nil
            guard let item = old[session.identity] else { return SessionItem(session, inTab: inTab) }
            item.session = session
            item.inTab = inTab
            return item
        }
        guard let root else { return }
        rowCache[ObjectIdentifier(root)] = nil
        rowCache[ObjectIdentifier(group)] = nil
        let hasRows = !group.items.isEmpty
        if hadRows != hasRows {
            outline.reloadItem(root, reloadChildren: true)
        } else if hasRows {
            // The same rows in the same order: only their text changed, and the outline keeps its selection.
            if before == group.children.map(ObjectIdentifier.init) {
                outline.reloadItem(group, reloadChildren: false)
                for item in group.children { outline.reloadItem(item) }
            } else {
                outline.reloadItem(group, reloadChildren: true)
            }
        }
        if !hadRows, hasRows { groupAppeared(group) }
        refreshToolTips()
    }

    /// The row of a session, for the self-test.
    func sessionRow(_ identity: String) -> Int? {
        guard let item = sessionsGroup.items.first(where: { $0.session.identity == identity }) else { return nil }
        let row = outline.row(forItem: item)
        return row >= 0 ? row : nil
    }

    /// The row of a database, for the self-test.
    func databaseRow(_ id: String) -> Int? {
        guard let item = databaseItems[id] else { return nil }
        let row = outline.row(forItem: item)
        return row >= 0 ? row : nil
    }

    private func saveCurrentTree() {
        guard let root else { return }
        var expanded: [String] = []
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? FileNode, outline.isItemExpanded(node) { expanded.append(node.path) }
        }
        savedTrees[root.path] = SavedTree(node: root, expanded: expanded, scroll: scrollView.contentView.bounds.origin)
        savedOrder.removeAll { $0 == root.path }
        savedOrder.append(root.path)
        while savedOrder.count > 8 { savedTrees[savedOrder.removeFirst()] = nil }
    }

    /// Opens the folders down to a file (reading them as needed), selects it and scrolls it into view,
    /// leaving the keyboard where it is. Files outside the tree are left alone. `expanding`: a folder is opened too.
    func reveal(_ path: String, expanding: Bool = false) {
        let target = canonicalPath(path)
        guard let root, target.hasPrefix(root.path + "/") else { return }
        let names = target.dropFirst(root.path.count + 1).split(separator: "/").map(String.init)
        reveals += 1
        // Selecting another row would take the selection from a name being edited.
        whenNotRenaming("reveal") { [weak self] in
            guard let self, self.root === root else { return }
            self.revealStep(root, names[...], expanding: expanding)
        }
    }

    /// Reveals asked for so far: one that had to read a folder again gives way to a later one.
    private var reveals = 0

    private func revealStep(_ node: FileNode, _ rest: ArraySlice<String>, expanding: Bool = false, readAgain: Bool = true) {
        load(node) { [weak self] in
            guard let self, let name = rest.first else { return }
            guard let child = node.children?.first(where: { $0.name == name }) else {
                // Made since the folder was read (a file just saved, or an agent's): read it again, once.
                guard readAgain, FileManager.default.fileExists(atPath: node.path + "/" + name) else { return }
                let asked = self.reveals
                return self.reread(node) { [weak self] in
                    guard let self, self.reveals == asked else { return }
                    self.revealStep(node, rest, expanding: expanding, readAgain: false)
                }
            }
            self.expandForSidebar(node)
            if rest.count == 1 {
                let row = self.outline.row(forItem: child)
                guard row >= 0 else { return }
                self.outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self.outline.scrollRowToVisible(row)
                if expanding, child.isDirectory { self.load(child) { self.expandForSidebar(child) } }
            } else if child.isDirectory {
                self.revealStep(child, rest.dropFirst(), expanding: expanding)
            }
        }
    }

    /// Reads a folder already listed again, off the main thread, then goes on once its rows are up to date.
    private func reread(_ node: FileNode, then next: @escaping () -> Void) {
        let url = node.url, hiding = fileHiding, renamesAtRead = renames
        DispatchQueue.global(qos: .userInitiated).async {
            let listing = FileNode.read(url, hiding: hiding)
            DispatchQueue.main.async { [weak self] in
                self?.whenNotRenaming("reread") { [weak self] in
                    guard let self, self.isShowing(node) else { return }
                    if self.renames == renamesAtRead, node.install(listing) {
                        self.syncHiddenRow(for: node)
                        self.rowCache[ObjectIdentifier(node)] = nil
                        self.outline.reloadItem(node, reloadChildren: true)
                    }
                    next()
                }
            }
        }
    }

    /// The sidebar at the text size now (SidebarSizing): its rows drawn again at the new sizes, every group and folder left
    /// open or closed as it was.
    @objc func applyTextSize() {
        let expanded: [Any] = (0..<outline.numberOfRows).compactMap { (row: Int) -> Any? in
            guard let item = outline.item(atRow: row), outline.isItemExpanded(item) else { return nil }
            return item
        }
        let scroll = scrollView.contentView.bounds.origin
        outline.rowHeight = SidebarSizing.current.row
        rowCache.removeAll()
        outline.reloadData()
        expanded.forEach { expandForSidebar($0) }
        outline.scroll(scroll)
        remoteNote.applySizes()
        projectOffer.applySizes()
        breadcrumbs.applySizes()
        noProject.applySizes()
        needsLayout = true
    }

    /// Reads a folder off the main thread, then installs it and updates the outline. A second call while
    /// it is being read waits for the same read (a reveal right after the tree changed root).
    func load(_ node: FileNode, then completion: (() -> Void)? = nil) {
        if node.isLoaded {
            completion?()
            return
        }
        let id = ObjectIdentifier(node)
        guard !loading.contains(id) else {
            if let completion { waitingForLoad[id, default: []].append(completion) }
            return
        }
        loading.insert(id)
        let url = node.url, hiding = fileHiding
        DispatchQueue.global(qos: .userInitiated).async {
            let listing = FileNode.read(url, hiding: hiding)
            DispatchQueue.main.async { [weak self] in
                self?.whenNotRenaming("load \(id)") { [weak self] in
                    guard let self else { return }
                    self.loading.remove(id)
                    let waiting = self.waitingForLoad.removeValue(forKey: id) ?? []
                    node.install(listing)
                    self.syncHiddenRow(for: node)
                    self.rowCache[id] = nil
                    guard self.isShowing(node) else { return }
                    self.outline.reloadItem(node, reloadChildren: true)
                    completion?()
                    waiting.forEach { $0() }
                }
            }
        }
    }

    /// Folders being read in the background, and those that changed again meanwhile.
    private var reading: Set<ObjectIdentifier> = []
    private var readAgain: Set<ObjectIdentifier> = []
    /// Names given in the tree so far: a listing read before one is out of date when it arrives after it.
    private var renames = 0

    /// Re-reads one loaded folder in the background; updates the outline if it changed. One read of a folder at a
    /// time, then one more if it changed meanwhile: a busy folder (a home folder while agents run, /tmp) reports
    /// changes faster than it can be read, and a read for each would take every background thread the app has.
    private func refresh(_ node: FileNode) {
        guard node.isLoaded else { return }
        let id = ObjectIdentifier(node)
        guard !reading.contains(id) else {
            readAgain.insert(id)
            return
        }
        reading.insert(id)
        let url = node.url, hiding = fileHiding, renamesAtRead = renames
        DispatchQueue.global(qos: .utility).async {
            let listing = FileNode.read(url, hiding: hiding)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading.remove(id)
                if self.readAgain.remove(id) != nil { self.refresh(node) } // after this listing, the change since
                // While a name is edited the folder waits, keeping its row there, and is read again once the name
                // is done: a listing read meanwhile is out of date by then (it has the name before), and put in
                // place it would show that name again and lose the row's selection.
                if self.isRenaming { return self.whenNotRenaming("refresh \(ObjectIdentifier(node))") { [weak self] in self?.refresh(node) } }
                if self.renames != renamesAtRead { return self.refresh(node) } // read before a name given since
                self.whenNotRenaming("refresh \(ObjectIdentifier(node))") { [weak self] in
                    guard let self else { return }
                    let wasDenied: Bool = node.accessDenied
                    guard node.install(listing) else { return }
                    if wasDenied, !node.accessDenied, self.isShowing(node), !self.browsingOnly {
                        // Allowed in System Settings since: git and the Databases scan were refused with it.
                        self.git.refresh()
                        self.scanDatabases()
                    }
                    self.syncHiddenRow(for: node)
                    self.rowCache[ObjectIdentifier(node)] = nil
                    if self.isShowing(node) { self.outline.reloadItem(node, reloadChildren: true) }
                }
            }
        }
    }

    private func refreshLoadedFolders(of node: FileNode) {
        refresh(node)
        node.children?.filter { $0.isDirectory && $0.isLoaded }.forEach(refreshLoadedFolders(of:))
    }

    /// The folders macOS refused, read again: the user may have allowed them in System Settings since. As the window comes
    /// to the front; a read macOS refused once is refused again without a prompt, so nothing asks twice.
    func retryDenied() {
        guard let root else { return }
        kindRefused.removeAllObjects() // their next open looks again
        func visit(_ node: FileNode) {
            if node.accessDenied, node.kindSettled {
                refresh(node)
            } else if node.accessDenied {
                // A link refused while its kind was its name's guess: what it is comes first (a file has nothing to
                // read), and only a folder is read again.
                settleKind(of: node) { [weak self] in if node.isDirectory { self?.refresh(node) } }
            }
            node.children?.filter { $0.isDirectory && $0.isLoaded }.forEach(visit)
        }
        visit(root)
    }

    /// Whether the node belongs to the tree on screen (the root may have changed while it loaded).
    private func isShowing(_ node: FileNode) -> Bool {
        var current: FileNode? = node
        while let c = current {
            if c === root { return true }
            current = c.parent
        }
        return false
    }

    private func syncHiddenRow(for node: FileNode) {
        hiddenRows[ObjectIdentifier(node)] = node.hiddenCount > 0 ? HiddenEntries(count: node.hiddenCount) : nil
    }

    /// FSEvents reports changed folders: re-read the ones the tree has loaded (ignored ones too), and refresh
    /// git if any of them can change what it says.
    private func filesChanged(_ paths: [String]) {
        guard let root else { return }
        for raw in Set(paths) {
            let path = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            if let node = root.node(at: path), node.isLoaded { refresh(node) }
        }
        gitFilesChanged(paths)
        scheduleDatabaseScan(for: paths)
    }

    /// Changes in the work tree or its .git: a refresh soon, unless none can change git's status (a writer in
    /// `.next/` or `node_modules/`, git's own objects, a nested worktree).
    private func gitFilesChanged(_ paths: [String]) {
        guard !browsingOnly else { return }
        if let filter = gitEvents {
            let matters = paths.contains { filter.matters($0, isRepository: isNestedRepository) }
            guard matters else { return }
        }
        git.refreshSoon()
    }

    private func isNestedRepository(_ folder: String) -> Bool {
        if let known = nestedRepositories[folder] { return known }
        let found = GitEventFilter.isNestedRepository(folder)
        nestedRepositories[folder] = found
        return found
    }

    func reloadAll() {
        guard let root else { return }
        refreshLoadedFolders(of: root)
        git.refresh()
        scanDatabases()
    }

    // MARK: git

    /// A fetch, pull or push started or ended somewhere: the header spins while one runs here.
    @objc private func gitActivityChanged() {
        guard let root = git.snapshot?.root else { return header.show(activity: nil) }
        header.show(activity: GitWriter.shared.activity(in: root), fetchingInBackground: GitWriter.shared.isFetchingInBackground(in: root))
    }

    /// A background fetch of this repository worked: read git again, so "Pull 3" shows by itself.
    @objc private func fetchedInBackground(_ notification: Notification) {
        guard let root = git.snapshot?.root, notification.object as? String == GitWriter.repository(of: root) else { return }
        git.refresh()
    }

    private func gitChanged(_ snapshot: GitSnapshot?) {
        gitEvents = snapshot.map { GitEventFilter(snapshot: $0, workTree: canonicalPath($0.root)) }
        nestedRepositories.removeAll()
        header.show(snapshot)
        gitActivityChanged()
        if let head = snapshot?.head, head != lastHead {
            if lastHead != nil { onHeadChange?() }
            lastHead = head
        }
        // A folder inside a repository: its watcher cannot see .git, so watch that too.
        if let snapshot, let root, canonicalPath(snapshot.root) != root.path {
            let dotGit = canonicalPath(snapshot.root) + "/.git"
            if gitDirWatcher == nil, FileManager.default.fileExists(atPath: dotGit) {
                gitDirWatcher = DirectoryWatcher(path: dotGit) { [weak self] paths in self?.gitFilesChanged(paths) }
            }
        } else {
            gitDirWatcher = nil
        }
        whenNotRenaming("git") { [weak self] in self?.showGitState(snapshot) }
    }

    /// The rows' colours and counts, and the deleted files in their folders.
    private func showGitState(_ snapshot: GitSnapshot?) {
        let deleted = snapshot?.deletedPaths ?? []
        if deleted != lastDeleted {
            reloadFolders(around: deleted.symmetricDifference(lastDeleted), gitRoot: snapshot.map { canonicalPath($0.root) })
            lastDeleted = deleted
            deletedCache = deletedCache.filter { path, _ in deleted.contains { $0 == path || $0.hasPrefix(path + "/") } }
        }
        let rows = IndexSet(integersIn: 0..<outline.numberOfRows)
        outline.reloadData(forRowIndexes: rows, columnIndexes: [0])
    }

    /// Files were deleted or came back: rebuild the rows of the nearest folder on screen above each.
    private func reloadFolders(around paths: Set<String>, gitRoot: String?) {
        rowCache.removeAll()
        guard let root else { return }
        var folders: [FileNode] = []
        for path in paths {
            var folder = (path as NSString).deletingLastPathComponent
            while true {
                let absolute = gitRoot.map { folder.isEmpty ? $0 : $0 + "/" + folder }
                if let absolute, let node = root.node(at: absolute), node.isLoaded {
                    if !folders.contains(where: { $0 === node }) { folders.append(node) }
                    break
                }
                if folder.isEmpty { break }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        // Outer folders first: reloading one reloads everything below it.
        for node in folders.sorted(by: { $0.path.count < $1.path.count }) where isShowing(node) {
            if folders.contains(where: { $0 !== node && node.path.hasPrefix($0.path + "/") }) { continue }
            outline.reloadItem(node, reloadChildren: true)
        }
    }

    /// A folder's rows: its entries on disk with the deleted ones in their place (folders first, in
    /// Finder order), then "… N more" if it is too big to list in full.
    private func rows(of item: AnyObject) -> [AnyObject] {
        let id = ObjectIdentifier(item)
        if let cached = rowCache[id], cached.owner === item { return cached.rows }
        var rows: [AnyObject] = []
        if let node = item as? FileNode {
            let children = node.children ?? []
            let gone = node.isLoaded ? deleted(in: node) : []
            if node.accessDenied {
                rows = [deniedEntry(for: node)] // macOS refused it: one line saying so, with the way to change that
            } else if gone.isEmpty {
                rows = children
            } else {
                let all: [(name: String, folder: Bool, item: AnyObject)] = children.map { ($0.name, $0.isDirectory, $0) } + gone.map { ($0.name, $0.isDirectory, $0) }
                rows = all.sorted { a, b in
                    a.folder != b.folder ? a.folder : a.name.localizedStandardCompare(b.name) == .orderedAscending
                }.map(\.item)
            }
            if let hidden = hiddenRows[id] { rows.append(hidden) }
            // At the top of the project: Databases, Services, Agent Sessions, Run, then the files.
            if node === root, !runGroup.items.isEmpty { rows.insert(runGroup, at: 0) }
            if node === root, !sessionsGroup.items.isEmpty { rows.insert(sessionsGroup, at: 0) }
            if node === root, !servicesGroup.items.isEmpty { rows.insert(servicesGroup, at: 0) }
            if node === root, !databasesGroup.items.isEmpty { rows.insert(databasesGroup, at: 0) }
        } else if item === databasesGroup {
            rows = databasesGroup.items
        } else if item === servicesGroup {
            rows = servicesGroup.rows
        } else if item === runGroup {
            rows = runGroup.items
        } else if item === sessionsGroup {
            rows = sessionsGroup.children
        } else if let entry = item as? DeletedEntry, entry.isDirectory, let snapshot = git.snapshot {
            rows = snapshot.deletedEntries(in: entry.relative, existing: []).map {
                deletedEntry(in: entry.relative, $0.name, isDirectory: $0.isDirectory, gitRoot: snapshot.root, realFolder: entry.realFolder)
            }
        }
        rowCache[id] = (item, rows)
        return rows
    }

    /// The line in a folder macOS refused, the same object each time, so the outline keeps its row.
    private func deniedEntry(for node: FileNode) -> DeniedFolderEntry {
        let id = ObjectIdentifier(node)
        if let entry = deniedEntries[id], entry.folder === node { return entry }
        // A link's pane is the one of the place it leads to (~/mail to ~/Library/Mail is Full Disk Access's), and so is
        // a folder's below a link (~/lib/Mail, ~/lib a link to ~/Library).
        let entry = DeniedFolderEntry(folder: node, pane: PrivacySettings.pane(forDenied: node.refusedPlace))
        deniedEntries[id] = entry
        return entry
    }

    private func deleted(in node: FileNode) -> [DeletedEntry] {
        guard let snapshot = git.snapshot, !snapshot.files.isEmpty, let relative = node.relativePath(to: canonicalPath(snapshot.root)) else { return [] }
        let existing = Set((node.children ?? []).map(\.name))
        return snapshot.deletedEntries(in: relative, existing: existing).map {
            deletedEntry(in: relative, $0.name, isDirectory: $0.isDirectory, gitRoot: snapshot.root, realFolder: node)
        }
    }

    private func deletedEntry(in folder: String, _ name: String, isDirectory: Bool, gitRoot: String, realFolder: FileNode?) -> DeletedEntry {
        let relative = folder.isEmpty ? name : folder + "/" + name
        if let cached = deletedCache[relative], cached.isDirectory == isDirectory { return cached }
        let entry = DeletedEntry(url: URL(fileURLWithPath: canonicalPath(gitRoot)).appendingPathComponent(relative), relative: relative,
                                 isDirectory: isDirectory, realFolder: realFolder)
        deletedCache[relative] = entry
        return entry
    }

    private func gitState(for node: FileNode) -> (GitChange?, LineStats?) {
        guard let snapshot = git.snapshot, let relative = node.relativePath(to: canonicalPath(snapshot.root)) else { return (nil, nil) }
        return (snapshot.change(at: relative, isDirectory: node.isDirectory), snapshot.stats(at: relative, isDirectory: node.isDirectory))
    }

    // MARK: data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return root == nil ? 0 : 1 }
        return rows(of: item as AnyObject).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item else { return root! }
        return rows(of: item as AnyObject)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if item is DatabasesGroup || item is SessionsGroup || item is ServicesGroup || item is RunGroup { return true }
        return (item as? FileNode)?.isDirectory ?? (item as? DeletedEntry)?.isDirectory ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        if item is DeletedEntry || item is DatabasesGroup || item is SessionsGroup || item is ServicesGroup || item is RunGroup {
            return true
        }
        guard let node = item as? FileNode else { return false }
        if needsKind(node) {
            // A link into a protected place, a folder by its name's guess: the expand looks, and expands what is one.
            settleKind(of: node) { [weak self] in if node.isDirectory { self?.outline.expandItem(node) } }
            return false
        }
        if node.isLoaded {
            if node.accessDenied { refresh(node) } // opened again: allowed in System Settings since, perhaps
            return true
        }
        load(node) { [weak self] in self?.outline.expandItem(node) }
        return false
    }

    /// `node` is a link into a protected place the user had not opened, its kind its name's guess (FileNode.kindSettled),
    /// and no look at what it is was refused since the window last came to the front.
    private func needsKind(_ node: FileNode) -> Bool {
        !node.kindSettled && !kindRefused.contains(node)
    }

    /// The user opened a link whose kind is its name's guess: what it is, read past it off the main thread (macOS may ask
    /// for the place, holding the look until the user answers), takes the guess's place in its row, and `then` acts on
    /// the node as it now is. A look macOS refused keeps the guess (`kindRefused`), and `then` acts on that.
    private func settleKind(of node: FileNode, then: @escaping () -> Void) {
        let url = node.url
        DispatchQueue.global(qos: .userInitiated).async {
            let folder: Bool? = FileNode.isFolder(followingLinkAt: url)
            DispatchQueue.main.async { [weak self] in
                self?.whenNotRenaming("kind \(ObjectIdentifier(node))") { [weak self] in
                    guard let self, self.isShowing(node) else { return }
                    if folder == nil { self.kindRefused.add(node) }
                    if node.settleKind(folder) {
                        let parent: FileNode = node.parent ?? node
                        self.rowCache[ObjectIdentifier(parent)] = nil
                        self.rowCache[ObjectIdentifier(node)] = nil
                        self.outline.reloadItem(parent, reloadChildren: true)
                    }
                    then()
                }
            }
        }
    }

    // MARK: delegate

    /// The breadcrumb bar follows the selection.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        refreshBreadcrumbs()
        quickLookFollowSelection()
    }

    // Folder icons open and close with the folder.
    func outlineViewItemDidExpand(_ notification: Notification) { refreshIcon(of: notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { refreshIcon(of: notification) }

    private func refreshIcon(of notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] else { return }
        if groupToggled(item, notification.name) { return }
        folderToggled(item, notification.name)
        let row = outline.row(forItem: item)
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCellView else { return }
        if let node = item as? FileNode {
            cell.setIcon(FileIcons.image(for: node, expanded: outline.isItemExpanded(node)))
        } else if let entry = item as? DeletedEntry {
            cell.configureDeleted(entry, expanded: outline.isItemExpanded(entry), lines: git.snapshot?.stats(at: entry.relative, isDirectory: true))
        }
    }

    /// Typing a name selects its row. AppKit would read the cell's `textField`, which file rows leave unset.
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        if let node = item as? FileNode { return node === root ? nil : node.name }
        if let entry = item as? DeletedEntry { return entry.name }
        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if item is DatabasesGroup || item is DatabaseItem {
            let id = SidebarSizing.cellID("database")
            let cell = outlineView.makeView(withIdentifier: id, owner: self) as? DatabaseCellView ?? DatabaseCellView()
            cell.identifier = id
            if let database = item as? DatabaseItem {
                cell.configure(database)
                cell.onMenu = { [weak self, weak database] in
                    guard let self, let database else { return NSMenu() }
                    return self.databaseMenu(for: database.database)
                }
            } else {
                cell.configureGroup(databasesGroup)
                cell.onMenu = nil
            }
            return cell
        }
        if item is SessionsGroup || item is SessionItem || item is MoreSessionsItem {
            return sessionCell(for: item)
        }
        if ServicesGroup.holds(item) { return serviceCell(for: item) }
        if RunGroup.holds(item) { return runCell(for: item) }
        if let entry = item as? DeniedFolderEntry {
            let id = SidebarSizing.cellID("denied")
            let cell = outlineView.makeView(withIdentifier: id, owner: self) as? DeniedFolderCellView ?? DeniedFolderCellView()
            cell.identifier = id
            cell.configure(entry)
            return cell
        }
        let id = SidebarSizing.cellID("cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? FileCellView ?? FileCellView()
        cell.identifier = id
        if let hidden = item as? HiddenEntries {
            cell.configureHidden(hidden)
        } else if let entry = item as? DeletedEntry {
            cell.configureDeleted(entry, expanded: outlineView.isItemExpanded(entry),
                                  lines: git.snapshot?.stats(at: entry.relative, isDirectory: entry.isDirectory))
        } else if let node = item as? FileNode {
            let (change, lines) = gitState(for: node)
            cell.configure(node: node, isRoot: node === root, expanded: outlineView.isItemExpanded(node), change: change, lines: lines,
                           linkedTo: linkedTarget(of: node))
        }
        return cell
    }

    /// Where a link in the tree leads, when that is in the main checkout of the linked worktree the tree shows (Open in New
    /// Worktree's Link): the row says so, with a mark.
    private func linkedTarget(of node: FileNode) -> String? {
        guard node.isSymlink, let linkedMain, let target = node.linkTarget, target.hasPrefix(linkedMain + "/") else { return nil }
        // A worktree nested in its main checkout (.claude/worktrees/x): a link within the worktree itself is no link into
        // the main checkout. Both spelled from real folders (setRoot's canonical path, `linkTarget`).
        if let root, target == root.path || target.hasPrefix(root.path + "/") { return nil }
        return target
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { SidebarSizing.current.row }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is FileNode || item is DeletedEntry || item is DatabaseItem || item is SessionItem || item is MoreSessionsItem
            || item is ServiceItem || item is RunItem
    }

    /// A click, sent on mouse-up (the first click of a double-click too). With "Open files and folders with a single
    /// click" on, a plain click on one file the editor can show cheaply opens it in the preview tab, and one on a
    /// folder (a deleted one too) opens or closes it, at once, as its arrow does; the keyboard stays in the tree.
    /// Every other click only selects, as every click does with the setting off (SidebarClick.outcome).
    @objc private func clicked() {
        let event = NSApp.currentEvent
        let isMouseUp = event?.type == .leftMouseUp
        let clickCount = isMouseUp ? event?.clickCount ?? 0 : 0
        // The second click of a double-click leaves its first click's toggle for the double action to see.
        if clickCount < 2 { clickToggled = nil }
        // "More…" is a link: one click shows the whole list, whatever the setting.
        if outline.clickedRow >= 0, outline.item(atRow: outline.clickedRow) is MoreSessionsItem {
            return delegate?.sidebar(self, session: nil, perform: .showAll) ?? ()
        }
        guard AppDelegate.shared.sidebarSingleClickOpens, let event else { return }
        let row = outline.clickedRow
        let item = row >= 0 ? outline.item(atRow: row) : nil
        let flags = event.modifierFlags
        let click = SidebarClick.Click(isMouseUp: isMouseUp, clickCount: clickCount,
                                       command: flags.contains(.command), shift: flags.contains(.shift),
                                       option: flags.contains(.option), control: flags.contains(.control),
                                       row: row, mouseDownRow: outline.mouseDownRow, selection: outline.selectedRowIndexes,
                                       dragBegan: outline.dragBegan, wasRenaming: outline.mouseDownWhileRenaming, kind: kind(of: item))
        guard SidebarClick.outcome(of: click) != .selectOnly else { return }
        if let entry = item as? DeletedEntry {
            clickToggled = (entry, outline.presses)
            return toggle(entry)
        }
        guard let node = item as? FileNode else { return }
        if needsKind(node) {
            // A link into a protected place, its kind its name's guess: the click looks first, off the main thread, then
            // opens or closes a folder and previews a file. macOS has its answer by then, so the single-click check
            // after asks nothing again. Noted now, as the double-click can come before the answer.
            clickToggled = (node, outline.presses)
            return settleKind(of: node) { [weak self] in
                guard let self else { return }
                if node.isDirectory { return self.toggle(node) }
                guard SidebarClick.opensOnSingleClick(node.url.path) else { return }
                self.delegate?.sidebar(self, previewFile: node.url)
            }
        }
        if node.isDirectory {
            clickToggled = (node, outline.presses)
            return toggle(node)
        }
        guard SidebarClick.opensOnSingleClick(node.url.path) else { return }
        delegate?.sidebar(self, previewFile: node.url)
    }

    /// The folder (or deleted folder) the last click opened or closed, and the press it was (`outline.presses`):
    /// the double-click it began must not undo it.
    private var clickToggled: (item: AnyObject, press: Int)?

    /// Whether this double-click's first click already opened or closed `item`. Forgets that click either way.
    private func takeClickToggle(of item: AnyObject) -> Bool {
        defer { clickToggled = nil }
        guard let toggled = clickToggled, toggled.item === item else { return false }
        return outline.presses == toggled.press + 1
    }

    /// Opens or closes a folder, a deleted folder or a group, through the same path as its arrow (`shouldExpandItem`
    /// reads a folder not read yet in the background, then opens it) and with the same animation.
    func toggle(_ item: Any) {
        if outline.isItemExpanded(item) { outline.animator().collapseItem(item) } else { outline.animator().expandItem(item) }
    }

    private func kind(of item: Any?) -> SidebarClick.Row {
        if let node = item as? FileNode { return node === root ? .root : node.isDirectory ? .folder : .file }
        if let entry = item as? DeletedEntry { return entry.isDirectory ? .deletedFolder : .deleted }
        if item is DatabaseItem || item is DatabasesGroup { return .database }
        if ServicesGroup.holds(item) { return .service }
        return .other
    }

    /// A double-click. On a folder (a deleted one too) it opens or closes it, unless its first click already did
    /// (single clicks on): a second toggle would undo the first, and nothing would seem to happen.
    @objc private func doubleClicked() {
        // Its first click opened or closed a folder (single clicks on), and the rows moved under the pointer as it did
        // (a folder closing at the end of a scrolled tree): the second press is on another row, which it must not open.
        // The double-click is done; the folder keeps the selection.
        if let toggled = clickToggled, outline.presses == toggled.press + 1,
           (toggled.item as? FileNode)?.isDirectory == true || (toggled.item as? DeletedEntry)?.isDirectory == true,
           outline.item(atRow: outline.clickedRow) as AnyObject? !== toggled.item {
            clickToggled = nil
            let row = outline.row(forItem: toggled.item)
            if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            return
        }
        if let entry = outline.item(atRow: outline.clickedRow) as? DeletedEntry {
            return openDeleted(entry, clickToggled: takeClickToggle(of: entry))
        }
        if let item = outline.item(atRow: outline.clickedRow) as? DatabaseItem { return openDatabase(item.database) }
        if outline.item(atRow: outline.clickedRow) is DatabasesGroup { return toggle(databasesGroup) }
        if doubleClickedService(outline.item(atRow: outline.clickedRow)) { return }
        if doubleClickedRun(outline.item(atRow: outline.clickedRow)) { return }
        if let item = outline.item(atRow: outline.clickedRow) as? SessionItem {
            return delegate?.sidebar(self, session: item.session, perform: .resume) ?? ()
        }
        if outline.item(atRow: outline.clickedRow) is MoreSessionsItem { return } // its click showed the list
        if outline.item(atRow: outline.clickedRow) is SessionsGroup { return toggle(sessionsGroup) }
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        let toggled = takeClickToggle(of: node) // now: the click's own press, not one made while the kind is looked at
        // A link whose kind is its name's guess: the double-click looks first, then opens a file or a folder.
        if needsKind(node) { return settleKind(of: node) { [weak self] in self?.openOrToggle(node, clickToggled: toggled) } }
        openOrToggle(node, clickToggled: toggled)
    }

    /// A double-click's: a file opens in the editor as an ordinary tab (keeping its preview), with the keyboard. A
    /// folder opens or closes, unless the double-click's first click did that already (`clickToggled`, single clicks
    /// on): it stays as that click left it.
    private func openOrToggle(_ node: FileNode, clickToggled: Bool) {
        if node.isDirectory {
            if !clickToggled { toggle(node) }
        } else {
            delegate?.sidebar(self, openFile: node.url)
        }
    }

    /// ⌘↓: every selected file, deleted file and database, and each selected service's page. The selection is read
    /// first: opening a file shows it in the tree, which selects its row alone.
    private func openSelected() {
        let items = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) }
        for case let node as FileNode in items {
            if needsKind(node) {
                settleKind(of: node) { [weak self] in
                    guard let self, !node.isDirectory else { return }
                    self.delegate?.sidebar(self, openFile: node.url)
                }
            } else if !node.isDirectory {
                delegate?.sidebar(self, openFile: node.url)
            }
        }
        for case let entry as DeletedEntry in items where !entry.isDirectory { openDeleted(entry) }
        for case let item as DatabaseItem in items { openDatabase(item.database) }
        for case let item as ServiceItem in items { openService(item.row) }
        for case let item as RunItem in items { run(item.task) }
        for case let item as SessionItem in items { delegate?.sidebar(self, session: item.session, perform: .resume) }
        if items.contains(where: { $0 is MoreSessionsItem }) { delegate?.sidebar(self, session: nil, perform: .showAll) }
    }

    /// A deleted file opens as what was removed; a deleted folder opens and closes, unless a double-click's first click
    /// did that already (`clickToggled`).
    func openDeleted(_ entry: DeletedEntry, clickToggled: Bool = false) {
        if entry.isDirectory {
            if !clickToggled { toggle(entry) }
        } else {
            delegate?.sidebar(self, showChanges: entry.url)
        }
    }

    /// Selected deleted files and folders (Show Changes, Return).
    var selectedDeleted: [DeletedEntry] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? DeletedEntry }
    }

    // MARK: selection helpers

    var selectedNodes: [FileNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? FileNode }
    }

    /// The row in place of the right-clicked one while a menu is built for it (`fill`), and while a command's key runs
    /// (the selection's first).
    private var menuRow: Int?
    /// What the menu was opened on. Its commands act on these, not on the row clicked: rows move and go while a menu is
    /// open (an agent's new file, a git status), and a New File then landed beside whatever was selected.
    private var menuTargets: [FileNode] = []

    /// Right-click acts on the clicked row, or on the whole selection if the clicked row is part of it.
    private var menuNodes: [FileNode] {
        // A folder listed again since has new nodes for the same files.
        guard menuRow != nil else {
            return menuTargets.map { node in
                let folder = root?.node(at: (node.path as NSString).deletingLastPathComponent)
                return folder?.children?.first { $0.path == node.path } ?? node
            }
        }
        let clicked = menuRow ?? outline.clickedRow
        if clicked >= 0, !outline.selectedRowIndexes.contains(clicked) {
            return (outline.item(atRow: clicked) as? FileNode).map { [$0] } ?? []
        }
        return selectedNodes
    }

    /// The folder new items go into: the clicked/selected folder, or the folder of the selected file.
    private var targetFolder: FileNode? {
        guard let node = menuNodes.first ?? selectedNodes.first ?? root else { return nil }
        return node.isDirectory ? node : node.parent ?? root
    }

    // MARK: context menu

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu, forRow: outline.clickedRow) }

    /// The menu shows its keys only while it is open: the menu bar's Send to Agent, Rename Tab and Show Changes take
    /// theirs again whenever the shortcuts change, and on macOS 26 an item doesn't take a key another item still holds.
    /// No item's action reads its key.
    func menuDidClose(_ menu: NSMenu) {
        guard menu === outline.menu else { return }
        for item in menu.items { KeyboardShortcuts.set(nil, on: item) }
    }

    /// The right-click menu of `row` (of the selection, when `row` is part of it), each item showing the key its command
    /// has in Settings › Keyboard Shortcuts (KeyboardShortcuts.show). Built as it opens, so a key changed there shows
    /// the next time.
    func fill(_ menu: NSMenu, forRow row: Int) {
        menuRow = row
        defer { menuRow = nil }
        menuTargets = menuNodes
        menu.removeAllItems()
        let clicked = row >= 0 ? outline.item(atRow: row) : nil
        if let item = clicked as? DatabaseItem {
            let built = databaseMenu(for: item.database)
            for entry in built.items {
                built.removeItem(entry)
                menu.addItem(entry)
            }
            return
        }
        if let group = clicked as? DatabasesGroup {
            // Its Vercel badge's page first, as on a database row (KTD1).
            addServicePages(DatabaseLinks.groupBadges(vercelProject: group.vercelProject).compactMap(\.link), to: menu)
            add(menu, "Refresh Databases", #selector(refreshDatabasesFromMenu), "sidebar.refresh")
            return
        }
        if let built = servicesMenu(forRow: row) ?? runMenu(forRow: row) ?? sessionsMenu(forRow: row) {
            for entry in built.items {
                built.removeItem(entry)
                menu.addItem(entry)
            }
            return
        }
        if let entry = clicked as? DeletedEntry {
            // Not on disk: nothing to open, rename or move; what it was is still in git.
            if !entry.isDirectory {
                add(menu, "Show What Was Deleted", #selector(showDeletedFromMenu), "showChanges:").representedObject = entry
            }
            add(menu, "Rollback…", #selector(rollbackFromMenu(_:)), "gitRollback:").representedObject = entry
            add(menu, "Copy Path", #selector(copyDeletedPath(_:)), "sidebar.copyPath").representedObject = entry
            add(menu, "Copy Relative Path", #selector(copyDeletedPath(_:)), "sidebar.copyRelativePath").representedObject = entry
            return
        }
        let nodes = menuNodes
        guard let node = nodes.first else { return }
        let single = nodes.count == 1
        if single && !node.isDirectory { add(menu, "Open", #selector(openNode), "sidebar.open") }
        if single && !node.isDirectory, change(of: node) != nil { add(menu, "Show Changes", #selector(showChangesFromMenu), "showChanges:") }
        if nodes.contains(where: hasChanges) { add(menu, "Rollback…", #selector(rollbackFromMenu(_:)), "gitRollback:") }
        if single {
            let folder = node.isDirectory ? node.path : node.url.deletingLastPathComponent().path
            let title = node.isDirectory ? "Open in New Tab" : "Open Folder in New Tab"
            add(menu, title, #selector(openTab), "sidebar.openTab").representedObject = folder
            if node.isDirectory && node !== root {
                add(menu, "Open as Project", #selector(openAsProject), "sidebar.openProject").representedObject = node.path
            }
        }
        add(menu, "Reveal in Finder", #selector(revealNode), "sidebar.reveal")
        menu.addItem(.separator())
        add(menu, "New File", #selector(newFile), "sidebar.newFile")
        add(menu, "New Folder", #selector(newFolder), "sidebar.newFolder")
        if single && node !== root { add(menu, "Rename…", #selector(renameFromMenu), "sidebar.rename") }
        if single && node === root && !browsingOnly { add(menu, "Rename Project…", #selector(renameProjectFromMenu), "sidebar.rename") }
        if !nodes.contains(where: { $0 === root }) { add(menu, "Move to Trash", #selector(trashFromMenu), "sidebar.trash") }
        menu.addItem(.separator())
        // The files themselves, as Finder's Edit menu has them: Paste in Finder takes them too, and files copied there
        // paste here.
        let files = !nodes.contains(where: { $0 === root })
        if files {
            add(menu, "Cut", #selector(cutFilesFromMenu), "cut:")
            add(menu, "Copy", #selector(copyFilesFromMenu), "copy:")
        }
        if canPasteFiles { add(menu, pasteTitle, #selector(pasteFilesFromMenu), "paste:") }
        if files { add(menu, "Duplicate", #selector(duplicateFromMenu), "sidebar.duplicate") }
        menu.addItem(.separator())
        // The menu bar's Send to Agent, which sends the sidebar's selection while it has the keyboard.
        add(menu, nodes.count == 1 ? "Send to Agent" : "Send \(nodes.count) Items to Agent", #selector(sendToAgentFromMenu), "sendToAgent:")
        add(menu, "Insert Path in Terminal", #selector(insertPath), "sidebar.insertPath")
        add(menu, "Copy Path", #selector(copyPath), "sidebar.copyPath")
        add(menu, "Copy Relative Path", #selector(copyRelativePath), "sidebar.copyRelativePath")
        menu.addItem(.separator())
        add(menu, "Refresh", #selector(refreshFromMenu), "sidebar.refresh")
    }

    /// An item of the menu, as `command` (a sidebar command, or the menu bar's that acts on the sidebar's selection).
    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ command: String) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        KeyboardShortcuts.show(command, on: item)
        return item
    }

    /// A sidebar command's key, pressed while the tree has the keyboard: the item for it in the menu a right-click on
    /// the selection shows, so the key does what that item says, to the same rows. A Databases, Services or Agent Sessions row
    /// offers its group's items too (Refresh, Continue Latest): the group's own row can't be selected. A command neither
    /// menu offers (Open as Project on a file) does nothing. Rename, Move to Trash and Open have handlers of their own.
    func perform(command id: String) {
        guard let first = outline.selectedRowIndexes.first else { return }
        var rows = [first]
        let selected = outline.item(atRow: first)
        if selected is DatabaseItem || selected is SessionItem || selected is ServiceItem || selected is RunItem, let group = outline.parent(forItem: selected) {
            rows.append(outline.row(forItem: group))
        }
        for row in rows {
            let menu = NSMenu()
            fill(menu, forRow: row)
            guard let item = menu.items.first(where: { $0.identifier?.rawValue == id }), let action = item.action else { continue }
            menuRow = row
            defer { menuRow = nil }
            NSApp.sendAction(action, to: item.target, from: item)
            return
        }
    }

    @objc private func showDeletedFromMenu(_ sender: NSMenuItem) {
        if let entry = sender.representedObject as? DeletedEntry { openDeleted(entry) }
    }

    @objc private func copyDeletedPath(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? DeletedEntry else { return }
        let relative = root.flatMap { root in entry.url.path.hasPrefix(root.path + "/") ? String(entry.url.path.dropFirst(root.path.count + 1)) : nil }
        copy(sender.title == "Copy Path" ? entry.url.path : relative ?? entry.url.path)
    }

    /// Rollback… on the deleted file it was opened on, or on the rows the menu is for.
    @objc private func rollbackFromMenu(_ sender: NSMenuItem) {
        if let entry = sender.representedObject as? DeletedEntry { return delegate?.sidebar(self, rollback: [entry.url]) ?? () }
        delegate?.sidebar(self, rollback: menuNodes.map(\.url))
    }

    /// A file with an uncommitted change (not one git ignores), or a folder with one under it, new folders and the
    /// files in them included. A link is read by its own name, not what it points to.
    private func hasChanges(_ node: FileNode) -> Bool {
        guard let snapshot = git.snapshot else { return false }
        let own = node.url.standardizedFileURL.path
        let root = canonicalPath(snapshot.root)
        let path = node.isDirectory ? canonicalPath(own)
            : (canonicalPath((own as NSString).deletingLastPathComponent) as NSString).appendingPathComponent((own as NSString).lastPathComponent)
        guard path == root || path.hasPrefix(root + "/") else { return false }
        let relative = path == root ? "" : String(path.dropFirst(root.count + 1))
        return snapshot.change(at: relative, isDirectory: node.isDirectory).map { $0 != .ignored } ?? false
    }

    @objc private func showChangesFromMenu() {
        if let node = menuNodes.first { delegate?.sidebar(self, showChanges: node.url) }
    }

    /// The git change of a file, if any (for the context menu).
    private func change(of node: FileNode) -> GitChange? {
        guard let snapshot = git.snapshot else { return nil }
        let root = canonicalPath(snapshot.root), path = canonicalPath(node.url.path)
        guard path.hasPrefix(root + "/") else { return nil }
        return snapshot.files[String(path.dropFirst(root.count + 1))]
    }

    @objc private func sendToAgentFromMenu() {
        delegate?.sidebar(self, sendToAgent: menuNodes.map { ($0.url, $0.isDirectory) })
    }

    /// The selected files and folders (⌥⌘K with the sidebar focused).
    var selection: [(url: URL, isFolder: Bool)] { selectedNodes.map { ($0.url, $0.isDirectory) } }

    @objc private func openNode() {
        // The node is taken now: the menu's row is gone by the time a look past a link comes back.
        guard let node = menuNodes.first else { return }
        guard needsKind(node) else { return delegate?.sidebar(self, openFile: node.url) ?? () }
        // A link whose kind is its name's guess: Open looks first, off the main thread, and opens only a file.
        settleKind(of: node) { [weak self] in
            guard let self, !node.isDirectory else { return }
            self.delegate?.sidebar(self, openFile: node.url)
        }
    }

    @objc private func revealNode() {
        NSWorkspace.shared.activateFileViewerSelecting(menuNodes.map(\.url))
    }

    @objc private func refreshFromMenu() { reloadAll() }
    @objc private func refreshDatabasesFromMenu() { scanDatabases() }

    @objc private func openTab(_ sender: NSMenuItem) {
        if let folder = sender.representedObject as? String { delegate?.sidebar(self, openTabIn: folder) }
    }

    @objc private func openAsProject(_ sender: NSMenuItem) {
        if let folder = sender.representedObject as? String { delegate?.sidebar(self, openProject: folder) }
    }

    @objc private func insertPath() {
        let text = menuNodes.map { ShellQuote.quote($0.path) }.joined(separator: " ")
        if !text.isEmpty { delegate?.sidebar(self, insert: text + " ") }
    }

    @objc private func copyPath() { copy(menuNodes.map(\.path).joined(separator: "\n")) }

    @objc private func copyRelativePath() {
        guard let root else { return }
        copy(menuNodes.map { $0.relativePath(to: root.path) ?? $0.path }.joined(separator: "\n"))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: new, rename, trash (all undoable with ⌘Z)

    @objc private func newFile() { create(folder: false) }
    @objc private func newFolder() { create(folder: true) }

    private func create(folder isFolder: Bool) {
        guard let parent = targetFolder else { return }
        // A name being edited is done first, as a click elsewhere would end it, while its row is still there.
        if isRenaming { window?.makeFirstResponder(outline) }
        let name = FileOps.availableName(isFolder ? "untitled folder" : "untitled", in: parent.url)
        let url = parent.url.appendingPathComponent(name)
        do {
            if isFolder {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } else if !FileManager.default.createFile(atPath: url.path, contents: Data()) {
                throw NSError(domain: "NextTerm", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create “\(name)”."])
            }
        } catch {
            return report(error)
        }
        registerUndo("New \(isFolder ? "Folder" : "File")") { [weak self] in self?.trash([url], confirm: false) }
        // Show it, select it, and start renaming it. The folder's rows are built again from the listing just
        // read: those kept from before lack the new item, and without its row there is nothing to rename.
        parent.reload(hiding: fileHiding)
        syncHiddenRow(for: parent)
        rowCache[ObjectIdentifier(parent)] = nil
        outline.reloadItem(parent, reloadChildren: true)
        expandForSidebar(parent)
        // By name: a folder's URL read back from the disk ends in "/", the one it was made with does not.
        if let node = parent.children?.first(where: { $0.name == name }) {
            beginRename(node)
            if !isFolder, isRenaming { created = node.path }
        }
    }

    /// The New File whose first name is being edited: once named, it opens.
    private var created: String?

    @objc private func renameFromMenu() {
        if let node = menuNodes.first { beginRename(node) }
    }

    private func renameSelected() {
        guard selectedNodes.count == 1, let node = selectedNodes.first else { return }
        guard node !== root else { return browsingOnly ? () : renameProject() }
        beginRename(node)
    }

    // MARK: the project's own name

    @objc private func renameProjectFromMenu() { renameProject() }

    /// Rename Project…: the name the project goes by in its window's title, its tab, the window column, the Welcome
    /// window and Open Recent. The folder keeps its name on disk (ProjectNames says why); empty goes back to it.
    func renameProject() {
        guard let root, !browsingOnly, let window else { return }
        let folder = root.name
        let alert = NSAlert()
        alert.messageText = "Rename Project"
        alert.informativeText = "The name it shows in Next Term. The folder “\(folder)” keeps its name on disk, so terminals, agents’ sessions and git keep working. Leave it empty to use the folder’s name."
        let field = NSTextField(string: ProjectNames.name(of: root.path) ?? folder)
        field.placeholderString = folder
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 22)
        field.setAccessibilityLabel("Project name")
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let path = root.path
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let before = ProjectNames.name(of: path)
            let after = ProjectNames.set(field.stringValue, for: path)
            guard after != before else { return }
            AppDelegate.shared.projectNameChanged(path)
            self?.registerUndo("Rename Project") {
                ProjectNames.set(before, for: path)
                AppDelegate.shared.projectNameChanged(path)
            }
        }
    }

    /// The project's name changed: the tree's top row shows it.
    func showProjectName() {
        guard let root else { return }
        outline.reloadItem(root)
    }

    // MARK: cut, copy, paste and duplicate the files

    /// The pasteboard's mark that its files were cut here: Paste moves them. Finder knows nothing of it and copies.
    static let cutMark = NSPasteboard.PasteboardType("com.nextterm.cut-files")

    @objc private func cutFilesFromMenu() { putFiles(menuNodes, cut: true) }
    @objc private func copyFilesFromMenu() { putFiles(menuNodes, cut: false) }
    @objc private func pasteFilesFromMenu() { pasteFiles(into: targetFolder) }
    @objc private func duplicateFromMenu() { duplicate(menuNodes) }

    /// The Edit menu's Cut, Copy and Paste while the tree has the keyboard (SidebarOutlineView).
    func cutSelectedFiles() { putFiles(selectedNodes, cut: true) }
    func copySelectedFiles() { putFiles(selectedNodes, cut: false) }
    func pasteSelectedFiles() { pasteFiles(into: selectedNodes.first.map { $0.isDirectory ? $0 : $0.parent ?? root } ?? root) }
    var hasFilesToCopy: Bool { selectedNodes.contains { $0 !== root } }

    /// Puts the files on the pasteboard as Finder does, so its Paste takes them; `cut` marks them for Paste to move.
    private func putFiles(_ nodes: [FileNode], cut: Bool) {
        let urls: [URL] = nodes.filter { $0 !== root }.map(\.url)
        guard !urls.isEmpty else { return NSSound.beep() }
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(urls.map { $0 as NSURL })
        board.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        if cut { board.setString(urls.map(\.path).joined(separator: "\n"), forType: Self.cutMark) }
    }

    /// The files on the pasteboard, and whether they were cut here.
    private var pastedFiles: (urls: [URL], cut: Bool) {
        let board = NSPasteboard.general
        let urls: [URL] = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let marked: [String] = board.string(forType: Self.cutMark)?.components(separatedBy: "\n") ?? []
        return (urls, !urls.isEmpty && marked == urls.map(\.path))
    }

    var canPasteFiles: Bool { root != nil && !pastedFiles.urls.isEmpty }

    /// "Paste Item" or "Paste 3 Items", as Finder says what it pastes.
    private var pasteTitle: String {
        let count = pastedFiles.urls.count
        return count == 1 ? "Paste Item" : "Paste \(count) Items"
    }

    /// Copies the pasteboard's files into `folder`, or moves them when they were cut here (once: the pasteboard then
    /// holds where they went, to paste copies of). A copy beside its original is "name copy.ext".
    private func pasteFiles(into folder: FileNode?) {
        let (urls, cut) = pastedFiles
        guard let folder, folder.isDirectory, !folder.accessDenied, !urls.isEmpty else { return NSSound.beep() }
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return NSSound.beep() }
        guard transfer(existing, into: folder.url, copy: !cut) else { return }
        if cut {
            let moved = existing.map { folder.url.appendingPathComponent($0.lastPathComponent) }
            let board = NSPasteboard.general
            board.clearContents()
            board.writeObjects(moved.map { $0 as NSURL })
        }
        reveal(folder)
    }

    /// Duplicate: a copy of each beside it, "name copy.ext"; one alone has its name edited at once, as a new file's is.
    private func duplicate(_ nodes: [FileNode]) {
        let items = nodes.filter { $0 !== root }
        guard !items.isEmpty else { return NSSound.beep() }
        if isRenaming { window?.makeFirstResponder(outline) }
        var made: [(parent: FileNode, name: String)] = []
        for node in items {
            guard let parent = node.parent ?? root else { continue }
            let name = FileOps.duplicateName(node.name, in: parent.url)
            do {
                try FileManager.default.copyItem(at: node.url, to: parent.url.appendingPathComponent(name))
                made.append((parent, name))
            } catch {
                report(error)
            }
        }
        guard !made.isEmpty else { return }
        let urls: [URL] = made.map { $0.parent.url.appendingPathComponent($0.name) }
        registerUndo("Duplicate") { [weak self] in self?.trash(urls, confirm: false) }
        for parent in Set(made.map { ObjectIdentifier($0.parent) }).compactMap({ id in made.first { ObjectIdentifier($0.parent) == id }?.parent }) {
            parent.reload(hiding: fileHiding)
            syncHiddenRow(for: parent)
            rowCache[ObjectIdentifier(parent)] = nil
            outline.reloadItem(parent, reloadChildren: true)
        }
        let rows = IndexSet(made.compactMap { item in item.parent.children?.first { $0.name == item.name } }.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        if !rows.isEmpty { outline.selectRowIndexes(rows, byExtendingSelection: false) }
        if made.count == 1, let node = made[0].parent.children?.first(where: { $0.name == made[0].name }) { beginRename(node) }
    }

    /// Opens `folder` in the tree so what was pasted shows.
    private func reveal(_ folder: FileNode) {
        if folder !== root { expandForSidebar(folder) }
    }

    func beginRename(_ node: FileNode) {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCellView)?.beginRename(delegate: self)
    }

    private var renameCancelled = false
    /// ⌘S ended the name: it counts as Return.
    private var renameSaved = false

    /// ⌘S while a name is edited in the tree: the name is done, as with Return. False when none is.
    func saveName() -> Bool {
        guard isRenaming else { return false }
        renameSaved = true
        window?.makeFirstResponder(outline)
        renameSaved = false
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            renameCancelled = true
            window?.makeFirstResponder(outline)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              let cell = field.superview as? FileCellView, cell.isRenaming, let node = cell.node else { return }
        let newName = cell.renameText
        outline.renameEndedBy = NSApp.currentEvent
        cell.endRename()
        defer {
            renameCancelled = false
            outline.reloadItem(node)
            // What waited for the name: after this, not inside the field giving up the keyboard.
            DispatchQueue.main.async { [weak self] in self?.runHeld() }
        }
        // Return, as the field says it ended (not a click on another row): however the key came, which the
        // event being handled need not say.
        let byKey = renameSaved || (notification.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.return.rawValue
        let isNew = created == node.path
        created = nil
        guard !renameCancelled else { return }
        guard newName != node.name else {
            if isNew, byKey { openCreated(node.url) } // named "untitled", as offered
            return
        }
        guard let renamed = rename(node.url, to: newName) else { return }
        renames += 1
        // Named with Return, it stays selected, as in Finder: the folder's new listing makes it a new node,
        // which the outline would otherwise drop from the selection.
        if byKey, let parent = node.parent {
            DispatchQueue.main.async { [weak self, weak parent] in
                guard let self, let parent, !self.isRenaming else { return }
                parent.reload(hiding: self.fileHiding)
                self.syncHiddenRow(for: parent)
                self.rowCache[ObjectIdentifier(parent)] = nil
                self.outline.reloadItem(parent, reloadChildren: true)
                if let named = parent.children?.first(where: { $0.name == newName }) {
                    let row = self.outline.row(forItem: named)
                    if row >= 0 { self.outline.selectRowIndexes([row], byExtendingSelection: false) }
                }
            }
        }
        if isNew, byKey { openCreated(renamed) }
    }

    /// After the field has given the keyboard up and the row is in its place, so the editor can take it.
    private func openCreated(_ url: URL) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isRenaming else { return }
            self.delegate?.sidebar(self, didCreate: url)
        }
    }

    // MARK: the rows hold still while a name is edited

    /// Whether a file or folder's name is being edited in the tree: its field has the keyboard.
    var isRenaming: Bool {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSTextField, let cell = field.superview as? FileCellView else { return false }
        return cell.isRenaming && cell.isDescendant(of: outline)
    }

    /// Updates of the rows that wait for a name being edited, the newest of each kind.
    private var held: [(key: String, work: () -> Void)] = []

    /// Runs `work` now, or once the name being edited is done (Return, Escape, a click elsewhere). Reloading
    /// the rows takes the field away, which ends the rename with what was typed so far (and with its row
    /// gone, AppKit throws), and they reload all the time: the new file's own git status, a folder's new
    /// listing, the Databases scan, the agent sessions. So the tree holds still while you type, as Finder's
    /// does, and catches up after.
    private func whenNotRenaming(_ key: String, _ work: @escaping () -> Void) {
        guard isRenaming else {
            runHeld() // left by a rename that ended without saying so
            return work()
        }
        held.removeAll { $0.key == key }
        held.append((key, work))
    }

    private func runHeld() {
        guard !held.isEmpty, !isRenaming else { return }
        let work = held
        held.removeAll()
        // Rows rebuilt lose their selection: the item just named (or kept as "untitled") stays selected.
        let selected = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? }
        work.forEach { $0.work() }
        let rows = IndexSet(selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        if outline.selectedRowIndexes.isEmpty, !rows.isEmpty { outline.selectRowIndexes(rows, byExtendingSelection: false) }
    }

    @discardableResult
    func rename(_ url: URL, to newName: String) -> URL? {
        do {
            let renamed = try FileOps.rename(url, to: newName)
            registerUndo("Rename") { [weak self] in self?.rename(renamed, to: url.lastPathComponent) }
            refreshParent(of: url)
            delegate?.sidebar(self, didMove: canonicalPath(url.deletingLastPathComponent().path) + "/" + url.lastPathComponent,
                              to: canonicalPath(renamed.path))
            return renamed
        } catch {
            report(error)
            return nil
        }
    }

    @objc private func trashFromMenu() { trash(menuNodes.filter { $0 !== root }.map(\.url), confirm: true) }

    private func trashSelected() { trash(selectedNodes.filter { $0 !== root }.map(\.url), confirm: true) }

    func trash(_ urls: [URL], confirm: Bool) {
        guard !urls.isEmpty else { return }
        if confirm {
            let alert = NSAlert()
            alert.messageText = urls.count == 1 ? "Move “\(urls[0].lastPathComponent)” to the Trash?" : "Move \(urls.count) items to the Trash?"
            alert.informativeText = "You can undo this with ⌘Z, or put it back from the Trash."
            alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.returnCancels()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        var restored: [(from: URL, to: URL)] = []
        for url in urls {
            var result: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let inTrash = result as URL? { restored.append((inTrash, url)) }
            } catch {
                report(error)
            }
            refreshParent(of: url)
        }
        registerUndo("Move to Trash") { [weak self] in
            for item in restored {
                try? FileManager.default.moveItem(at: item.from, to: item.to)
                self?.refreshParent(of: item.to)
            }
        }
    }

    private func refreshParent(of url: URL) {
        if let parent = root?.node(at: canonicalPath(url.deletingLastPathComponent().path)) { refresh(parent) }
        git.refreshSoon()
    }

    private func registerUndo(_ name: String, _ action: @escaping () -> Void) {
        guard let undo = window?.undoManager else { return }
        undo.registerUndo(withTarget: self) { _ in action() }
        undo.setActionName(name)
    }

    private func report(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: drag and drop: move within the project, copy in from Finder

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FileNode, node !== root else { return nil }
        return node.url as NSURL
    }

    /// The click that starts a drag opens nothing, even with single clicks opening files.
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                     forItems draggedItems: [Any]) {
        outline.dragBegan = true
    }

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private func isCopy(_ info: NSDraggingInfo) -> Bool {
        // From another app: copy. Within the tree: move, or copy with Option held.
        (info.draggingSource as? NSOutlineView) !== outline || NSEvent.modifierFlags.contains(.option)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        // The line in a folder macOS refused is no place to drop: not the tree's root, and macOS would refuse the folder.
        if item is DeniedFolderEntry { return [] }
        guard let target = item as? FileNode ?? (item as? DeletedEntry)?.realFolder ?? root, let root else { return [] }
        // Dropping on or between files means their folder.
        let folder = target.isDirectory ? target : (target.parent ?? root)
        if folder.accessDenied { return [] }
        if folder !== target || index != NSOutlineViewDropOnItemIndex {
            outlineView.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
        let urls = droppedURLs(info)
        guard !urls.isEmpty else { return [] }
        if isCopy(info) { return .copy }
        return urls.allSatisfy { FileOps.canMove($0, into: folder.url) } ? .move : []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let folder = (item as? FileNode) ?? (item as? DeletedEntry)?.realFolder ?? root, folder.isDirectory else { return false }
        return transfer(droppedURLs(info), into: folder.url, copy: isCopy(info))
    }

    /// Moves or copies items into a folder, undoably. Also used by the self-test.
    @discardableResult
    func transfer(_ urls: [URL], into folder: URL, copy: Bool) -> Bool {
        do {
            let done = try FileOps.transfer(urls, into: folder, copy: copy)
            guard !done.isEmpty else { return false }
            registerUndo(copy ? "Copy" : "Move") { [weak self] in
                if copy {
                    self?.trash(done.map(\.to), confirm: false)
                } else {
                    for item in done.reversed() {
                        try? FileManager.default.moveItem(at: item.to, to: item.from)
                        self?.refreshParent(of: item.from)
                        if let self { self.delegate?.sidebar(self, didMove: canonicalPath(item.to.path), to: canonicalPath(item.from.path)) }
                    }
                }
                done.forEach { self?.refreshParent(of: $0.to) }
            }
            for item in done {
                refreshParent(of: item.from)
                refreshParent(of: item.to)
                if !copy {
                    delegate?.sidebar(self, didMove: canonicalPath(item.from.deletingLastPathComponent().path) + "/" + item.from.lastPathComponent,
                                      to: canonicalPath(item.to.path))
                }
            }
            return true
        } catch {
            report(error)
            return false
        }
    }
}

// MARK: - FSEvents

/// Calls back on the main queue with the folders that changed under `path`.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void

    init(path: String, onChange: @escaping ([String]) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.onChange(changed)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
