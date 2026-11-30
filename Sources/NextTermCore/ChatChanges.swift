import Foundation

/// The files an agent changed, by turn and by session (plan 050 R40): what the chat's Changes pill counts and its menu
/// lists, read from the change rows of the chat's blocks (a subagent's among them). A file changed and changed back is
/// still listed: the chat says what the agent did; the diff then shows it unchanged.
public struct ChatChanges: Equatable, Sendable {
    /// One file of a scope: its lines added and removed over every change to it there.
    public struct File: Equatable, Sendable {
        /// The absolute path: the change's own, or the tab's folder joined to a relative one.
        public let path: String
        /// As the menu lists it: relative to the tab's folder inside it, whole outside it.
        public let shown: String
        public let added: Int
        public let removed: Int

        public init(path: String, shown: String, added: Int, removed: Int) {
            self.path = path
            self.shown = shown
            self.added = added
            self.removed = removed
        }
    }

    /// Which files the pill's menu lists.
    public enum Scope: String, CaseIterable, Sendable {
        case lastTurn, session

        /// "Last turn", "Session": the menu's heading and the diff page's title.
        public var title: String {
            switch self {
            case .lastTurn: return "Last turn"
            case .session: return "Session"
            }
        }
    }

    /// The files of the latest turn that changed any, in the order first changed.
    public let lastTurn: [File]
    /// Every file the session changed, in the order first changed.
    public let session: [File]

    public init(lastTurn: [File] = [], session: [File] = []) {
        self.lastTurn = lastTurn
        self.session = session
    }

    public static let none = ChatChanges()

    public func files(_ scope: Scope) -> [File] {
        switch scope {
        case .lastTurn: return lastTurn
        case .session: return session
        }
    }

    /// The changes in `blocks` as the chat built them (before its paths are made short): a prompt starts a turn, and
    /// the last turn is the latest one with a change, so a new prompt doesn't empty the pill before its turn changes
    /// anything. `folder` is the tab's.
    public static func of(_ blocks: [ChatBlock], folder: String?) -> ChatChanges {
        Tally().of(blocks, unchanged: 0, folder: folder)
    }

    /// The changes of a chat that updates as the agent writes (plan 050 R27): the turns before the last are kept with
    /// their changes summed, and the last turn's with the block each came from, so an update reads the blocks again only
    /// from the first one that changed. It gives what `of` gives.
    public final class Tally {
        /// The turns before the last: each one's first block (the first block, then each prompt) and its changes.
        private var closed: [(start: Int, changes: [ChatChange])] = []
        /// Every change of `closed`, in order, and those of the latest of them with any.
        private var closedAll: [ChatChange] = []
        private var closedLast: [ChatChange] = []
        /// The last turn: its first block, and its changes with the block each came from.
        private var open: (start: Int, changes: [(at: Int, change: ChatChange)]) = (0, [])
        /// How many blocks the last call read, and what it gave, from which folder.
        private var read = 0
        private var result: (folder: String?, changes: ChatChanges)?

        public init() {}

        /// `unchanged`: how many blocks `blocks` starts with that the last call's had, the same (the pass's
        /// `unchanged`); 0 reads them all.
        public func of(_ blocks: [ChatBlock], unchanged: Int, folder: String?) -> ChatChanges {
            let same = min(unchanged, blocks.count, read)
            // The first block to read: the first changed one, or the start of the turn read again.
            var from = same
            var changed = false
            if same <= open.start {
                // A block of a turn before the last changed (or the first): from the turn holding it, whose changes
                // are read again, with the sums of those before it.
                while let last = closed.last, last.start >= same { closed.removeLast() }
                let start = closed.popLast()?.start ?? 0
                open = (start, [])
                closedAll = closed.flatMap { $0.changes }
                closedLast = closed.last { !$0.changes.isEmpty }?.changes ?? []
                from = start
                changed = true
            } else if let first = open.changes.firstIndex(where: { $0.at >= same }) {
                open.changes.removeSubrange(first...)
                changed = true
            }
            for index in from..<blocks.count {
                switch blocks[index].content {
                case .prompt where index > open.start:
                    let changes: [ChatChange] = open.changes.map { $0.change }
                    closed.append((open.start, changes))
                    if !changes.isEmpty {
                        closedAll += changes
                        closedLast = changes
                    }
                    open = (index, [])
                    changed = true
                case .change(let change):
                    open.changes.append((index, change))
                    changed = true
                case .tool(let tool) where !tool.children.isEmpty:
                    let found: [ChatChange] = ChatPresentation.changes(in: tool.children)
                    if !found.isEmpty { changed = true }
                    for change in found { open.changes.append((index, change)) }
                default: break
                }
            }
            read = blocks.count
            if !changed, let result, result.folder == folder { return result.changes }
            let openChanges: [ChatChange] = open.changes.map { $0.change }
            let all: [ChatChange] = closedAll + openChanges
            let changes: ChatChanges
            if all.isEmpty {
                changes = .none
            } else {
                let last: [ChatChange] = openChanges.isEmpty ? closedLast : openChanges
                changes = ChatChanges(lastTurn: ChatChanges.files(last, folder: folder), session: ChatChanges.files(all, folder: folder))
            }
            result = (folder, changes)
            return changes
        }
    }

    /// One file per path, its counts summed, in the order first changed.
    static func files(_ changes: [ChatChange], folder: String?) -> [File] {
        var order: [String] = []
        var counts: [String: (added: Int, removed: Int)] = [:]
        for change in changes where !change.path.isEmpty {
            let path = absolute(change.path, folder: folder)
            if let known = counts[path] {
                counts[path] = (known.added + change.added, known.removed + change.removed)
            } else {
                order.append(path)
                counts[path] = (change.added, change.removed)
            }
        }
        return order.map { (path: String) -> File in
            let count = counts[path] ?? (0, 0)
            return File(path: path, shown: shown(path, folder: folder), added: count.added, removed: count.removed)
        }
    }

    /// `path` whole: as it is when absolute, else under `folder`.
    static func absolute(_ path: String, folder: String?) -> String {
        guard !path.hasPrefix("/"), let folder, !folder.isEmpty else { return path }
        let joined = (folder as NSString).appendingPathComponent(path)
        return (joined as NSString).standardizingPath
    }

    /// `path` relative to `folder` when it is inside it (a leading path component only), else whole. macOS spells some
    /// folders two ways (`/var` is `/private/var`): an agent may record either, so the folder is tried both ways.
    static func shown(_ path: String, folder: String?) -> String {
        guard let folder, folder.count > 1 else { return path }
        let base = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        for spelling in spellings(of: base) where path.hasPrefix(spelling + "/") {
            return String(path.dropFirst(spelling.count + 1))
        }
        return path
    }

    /// `folder` as written, and with or without the `/private` macOS puts before /var, /tmp and /etc.
    static func spellings(of folder: String) -> [String] {
        let linked = ["/var", "/tmp", "/etc"]
        if folder.hasPrefix("/private/"), linked.contains(where: { folder.dropFirst(8) == $0 || folder.dropFirst(8).hasPrefix($0 + "/") }) {
            return [folder, String(folder.dropFirst(8))]
        }
        if linked.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) { return [folder, "/private" + folder] }
        return [folder]
    }

    /// The pill's words: "3 files +40 −12", "1 file +2 −0"; nil with no files.
    public static func pill(_ files: [File]) -> String? {
        guard !files.isEmpty else { return nil }
        let added = files.reduce(0) { $0 + $1.added }
        let removed = files.reduce(0) { $0 + $1.removed }
        return "\(files.count) file" + (files.count == 1 ? "" : "s") + " +\(added) \u{2212}\(removed)"
    }

    /// A menu row's words: "Sources/a.swift  +3 −1".
    public static func row(_ file: File) -> String {
        "\(file.shown)  +\(file.added) \u{2212}\(file.removed)"
    }

    /// The files' paths relative to the repository at `root` (both spelled the same way), for the Git Diff tab's page:
    /// a file outside the repository has no diff there and is left out.
    public static func repositoryPaths(_ files: [File], root: String) -> [String] {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        return files.compactMap { (file: File) -> String? in
            file.path.hasPrefix(base + "/") ? String(file.path.dropFirst(base.count + 1)) : nil
        }
    }
}
