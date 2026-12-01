import Foundation


/// The project sidebar's groups whose closed state is kept for a project.
public enum SidebarGroupID: String, CaseIterable, Equatable, Hashable, Sendable {
    case sessions
    case run
    case services
    case databases
}

/// Each project's sidebar as the person left it: the groups they closed and the folders they opened, kept under the
/// project's folder across quits and windows. Groups are open unless closed here; the tree shows only its root unless
/// folders are open here. The folder key is the caller's, already canonical: nothing here touches the disk, so a project
/// on a disk that is gone keeps its state and reading it never waits on a stalled share. The least recently set go first
/// past `limit`; each project keeps its `folderLimit` most recently opened folders.
public struct SidebarKeptState: Equatable, Sendable {
    /// Where it is kept.
    public static let key = "sidebarKeptState"
    public static let limit = 50
    public static let folderLimit = 200

    public struct Entry: Equatable, Sendable {
        public var closedGroups: Set<SidebarGroupID>
        /// Paths relative to the project's folder, the most recently opened last.
        public var openFolders: [String]
        /// When it was set, in seconds on any one clock (the caller's): the oldest goes first.
        public var setAt: Double

        public init(closedGroups: Set<SidebarGroupID> = [], openFolders: [String] = [], setAt: Double = 0) {
            self.closedGroups = closedGroups
            self.openFolders = openFolders
            self.setAt = setAt
        }

        var isEmpty: Bool { closedGroups.isEmpty && openFolders.isEmpty }
    }

    public private(set) var entries: [String: Entry]

    public init(_ entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    /// As kept in preferences: a dictionary from folder to `closedGroups`, `openFolders` and `setAt`. What is not state
    /// is left out: an unknown group, a folder that is not a plain relative path, an entry with nothing in it.
    public init(propertyList: Any?) {
        var entries: [String: Entry] = [:]
        for (folder, value) in propertyList as? [String: Any] ?? [:] {
            guard let fields = value as? [String: Any] else { continue }
            let groups: [String] = (fields["closedGroups"] as? [Any] ?? []).compactMap { $0 as? String }
            let folders: [String] = (fields["openFolders"] as? [Any] ?? []).compactMap { $0 as? String }
            let entry = Entry(closedGroups: Set(groups.compactMap(SidebarGroupID.init(rawValue:))),
                              openFolders: Self.kept(folders.filter(Self.isRelativeFolder)),
                              setAt: (fields["setAt"] as? NSNumber)?.doubleValue ?? 0)
            if !entry.isEmpty { entries[folder] = entry }
        }
        self.entries = entries
    }

    /// To keep in preferences.
    public var propertyList: [String: Any] {
        var list: [String: Any] = [:]
        for (folder, entry) in entries {
            let groups: [String] = entry.closedGroups.map(\.rawValue).sorted()
            let fields: [String: Any] = ["closedGroups": groups, "openFolders": entry.openFolders, "setAt": entry.setAt]
            list[folder] = fields
        }
        return list
    }

    public func entry(for folder: String) -> Entry? { entries[folder] }

    /// With `folder`'s entry changed by `change` at `now`. An entry left empty goes; past `limit`, the least recently
    /// set go, ties by folder name.
    public func updating(_ folder: String, now: Double, _ change: (inout Entry) -> Void) -> SidebarKeptState {
        var kept = entries
        var entry = kept[folder] ?? Entry()
        change(&entry)
        entry.openFolders = Self.kept(entry.openFolders.filter(Self.isRelativeFolder))
        entry.setAt = now
        kept[folder] = entry.isEmpty ? nil : entry
        guard kept.count > Self.limit else { return SidebarKeptState(kept) }
        let oldestFirst: [String] = kept.keys.sorted { (first: String, second: String) -> Bool in
            let a: Double = kept[first]?.setAt ?? 0
            let b: Double = kept[second]?.setAt ?? 0
            return a == b ? first < second : a < b
        }
        for gone in oldestFirst.prefix(kept.count - Self.limit) { kept[gone] = nil }
        return SidebarKeptState(kept)
    }

    /// A path inside the project: not empty, not absolute, never up a level.
    static func isRelativeFolder(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    /// The most recent `folderLimit` of `folders`.
    static func kept(_ folders: [String]) -> [String] {
        folders.count > folderLimit ? Array(folders.suffix(folderLimit)) : folders
    }
}
