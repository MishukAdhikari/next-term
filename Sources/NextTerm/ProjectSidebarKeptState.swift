import AppKit
import NextTermCore

/// A group of the project tree whose open or closed state is kept per project: Agent Sessions, Run, Services and
/// Databases. Each remembers it project by project (SidebarGroupExpansion), and the person's own opens and closes are
/// kept across windows and quits (SidebarKeptState).
protocol SidebarKeptGroup: AnyObject {
    var keptID: SidebarGroupID { get }
    var expansion: SidebarGroupExpansion { get set }
    var hasRows: Bool { get }
}

extension SessionsGroup: SidebarKeptGroup {
    var keptID: SidebarGroupID { .sessions }
    var hasRows: Bool { !items.isEmpty }
}

extension RunGroup: SidebarKeptGroup {
    var keptID: SidebarGroupID { .run }
    var hasRows: Bool { !items.isEmpty }
}

extension ServicesGroup: SidebarKeptGroup {
    var keptID: SidebarGroupID { .services }
    var hasRows: Bool { !items.isEmpty }
}

extension DatabasesGroup: SidebarKeptGroup {
    var keptID: SidebarGroupID { .databases }
    var hasRows: Bool { !items.isEmpty }
}

/// The project tree as the person left it: which groups they closed and which folders they opened. Next Term's own
/// opens and closes (a restore, a group showing up, a reveal) go through `expandForSidebar` and `collapseForSidebar`,
/// which tell SidebarToggleOrigin first, so only the person's are kept.
extension ProjectSidebarView {
    var keptGroups: [SidebarKeptGroup] { [sessionsGroup, runGroup, servicesGroup, databasesGroup] }

    /// What SidebarToggleOrigin knows an item by.
    static func toggleKey(_ item: Any) -> String? {
        if let node = item as? FileNode { return "file:" + node.path }
        if let group = item as? SidebarKeptGroup { return "group:" + group.keptID.rawValue }
        return nil
    }

    /// Next Term opens `item` itself: not the person's, so not kept.
    func expandForSidebar(_ item: Any) {
        guard !outline.isItemExpanded(item) else { return }
        if let key = Self.toggleKey(item) { toggleOrigin.announce(key) }
        outline.expandItem(item)
    }

    /// Next Term closes `item` itself: not the person's, so not kept.
    func collapseForSidebar(_ item: Any) {
        guard outline.isItemExpanded(item) else { return }
        if let key = Self.toggleKey(item) { toggleOrigin.announce(key) }
        outline.collapseItem(item)
    }

    /// The group's rows appeared in this project's tree: it opens, stays closed if it was closed for the project, or
    /// opens with the project's folder. Closed is set too, as the outline can show the one group object open from
    /// another project.
    func groupAppeared(_ group: SidebarKeptGroup) {
        guard let root else { return }
        switch group.expansion.rowsAppeared(in: root.path, rootIsOpen: outline.isItemExpanded(root)) {
        case .expand: expandForSidebar(group)
        case .collapse: collapseForSidebar(group)
        case .waitForRoot: break
        }
    }

    /// A group opened or closed, or the project's folder opened: true when `item` is a group, so the notification needs
    /// nothing more. A group the person closed stays closed for this project (not one that closed with the project's
    /// folder), and one whose rows came while the folder was closed opens with it.
    func groupToggled(_ item: Any, _ name: Notification.Name) -> Bool {
        guard let root else { return false }
        let opened = name == NSOutlineView.itemDidExpandNotification
        if let group = item as? SidebarKeptGroup {
            if opened, group === servicesGroup { checkServicePorts() }
            let withFolder = !opened && !outline.isItemExpanded(root)
            guard let key = Self.toggleKey(group), toggleOrigin.isPersons(key, closingWithParent: withFolder) else { return true }
            if opened { group.expansion.groupOpened(in: root.path) } else { group.expansion.groupClosed(in: root.path, rootIsOpen: true) }
            keepSoon(root.path)
            return true
        }
        // The wait is this project's own: a switch that opens another project's saved folder leaves the groups alone.
        if item as AnyObject === root, opened {
            for group in keptGroups where group.expansion.rootOpened(root.path) && group.hasRows { expandForSidebar(group) }
        }
        return false
    }

    /// A folder opened or closed: the person's own is kept for the project, the most recent last.
    func folderToggled(_ item: Any, _ name: Notification.Name) {
        guard let root, let node = item as? FileNode, node !== root, node.path.hasPrefix(root.path + "/"),
              let key = Self.toggleKey(node), toggleOrigin.isPersons(key) else { return }
        let relative = String(node.path.dropFirst(root.path.count + 1))
        var folders: [String] = keptFolders[root.path] ?? []
        folders.removeAll { $0 == relative }
        if name == NSOutlineView.itemDidExpandNotification { folders.append(relative) }
        keptFolders[root.path] = folders
        keepSoon(root.path)
    }

    /// `project` as the person left it, in any window or an earlier launch: its groups closed or open as kept, and the
    /// folders to open again. Nil while nothing is kept (a self-test whose part keeps nothing): the window's own memory
    /// stands.
    func seedKeptState(_ project: String) -> [String]? {
        guard SidebarKeptStateStore.isOn else { return nil }
        let entry = SidebarKeptStateStore.entry(for: project)
        for group in keptGroups { group.expansion.seed(project, closed: entry?.closedGroups.contains(group.keptID) ?? false) }
        let folders: [String] = entry?.openFolders ?? []
        keptFolders[project] = folders
        return folders
    }

    /// Opens the kept folders under `root`, each once the folder above it is read and open, as a reveal walks down. A
    /// folder whose parent is not kept open stays closed, and one that is gone is passed over.
    func restoreKeptFolders(_ root: FileNode, _ folders: [String]) {
        let open = Set(folders)
        let wanted: Set<String> = open.filter { (path: String) -> Bool in
            let parts = path.split(separator: "/")
            return (1..<max(parts.count, 1)).allSatisfy { open.contains(parts.prefix($0).joined(separator: "/")) }
        }
        guard !wanted.isEmpty else { return }
        restoreStep(root, relative: "", open: wanted, in: root)
    }

    private func restoreStep(_ node: FileNode, relative: String, open: Set<String>, in tree: FileNode) {
        loadFolder(node) { [weak self] in
            guard let self, self.root === tree else { return }
            for child in node.children ?? [] where child.isDirectory {
                let path = relative.isEmpty ? child.name : relative + "/" + child.name
                guard open.contains(path) else { continue }
                self.loadFolder(child) { [weak self] in
                    guard let self, self.root === tree else { return }
                    self.expandForSidebar(child)
                    self.restoreStep(child, relative: path, open: open, in: tree)
                }
            }
        }
    }

    /// Writes `project`'s state a moment after the person's last open or close, so a burst is one write.
    func keepSoon(_ project: String) {
        guard !browsingOnly else { return } // a folder only looked through is no project
        if let pending = keepPending, pending != project { writeKeptState(pending) }
        keepPending = project
        keepWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushKeptState() }
        keepWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Writes what waits now: as the window closes and at the quit.
    func flushKeptState() {
        keepWrite?.cancel()
        keepWrite = nil
        guard let project = keepPending else { return }
        keepPending = nil
        writeKeptState(project)
    }

    private func writeKeptState(_ project: String) {
        let closed: Set<SidebarGroupID> = Set(keptGroups.filter { $0.expansion.isCollapsed(in: project) }.map(\.keptID))
        let folders: [String] = keptFolders[project] ?? []
        SidebarKeptStateStore.update(project) { (entry: inout SidebarKeptState.Entry) in
            entry.closedGroups = closed
            entry.openFolders = folders
        }
    }
}

