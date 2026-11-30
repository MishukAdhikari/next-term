import Foundation

/// OpenCode: SQLite stores, wherever `OpencodePaths.databases` finds them (`~/.local/share/opencode/opencode.db` by
/// default, since v1.2; `XDG_DATA_HOME`, `OPENCODE_DB` and channel builds move or add one). Its session table is
/// `session`, and `session_v2` from OpenCode 2, which leaves the old one beside it (a 1.x build run again writes there);
/// both are read, the newer table's row winning a tie. It has the folder each session was started in (`directory`),
/// `title` (OpenCode 2 may leave it empty), `time_created` and `time_updated` (ms), `model` (JSON with its `id`),
/// `parent_id` for a sub-agent's and `time_archived` for an archived one, neither listed. Until the agent names a
/// session its title is empty or "New session - <time>", so the first prompt (the first text part of its first user
/// message) stands in; with no prompt either, the session is empty. The newer runner keeps a session's messages in
/// `session_message` instead (`type`, `seq`, and `data` with the `text`). Several stores holding one session give its
/// newest row. Resume with `opencode --session <id>` in the same folder.
struct OpencodeSessions: AgentSessionProvider {
    let home: String
    /// The variables that move OpenCode's store (`OpencodePaths.variables`).
    let environment: [String: String]
    var agent: AgentKind { .opencode }

    /// `environment` nil: the login shell's for the user's own home, none for another (`OpencodePaths.environment`).
    init(home: String, environment: [String: String]? = nil) {
        self.home = home
        self.environment = environment ?? OpencodePaths.environment(home: home)
    }

    /// Every store's sessions, one row per id (the newest written), newest first. A store that can't be read leaves
    /// the others' sessions listed; it throws only when none could be.
    func sessions(in folder: String, subfolders: Bool, since: Date?) throws -> [AgentSession] {
        var newest: [String: AgentSession] = [:]
        var failure: Error?
        var read = false
        for path in OpencodePaths.databases(home: home, environment: environment) {
            do {
                Self.merge(try Self.sessions(path, in: folder, subfolders: subfolders, since: since), into: &newest)
                read = true
            } catch {
                failure = failure ?? error
            }
        }
        if !read, let failure { throw failure }
        return Self.newestFirst(newest)
    }

    /// The most rows one store gives.
    static let rowLimit = 200

    /// One store's sessions, the newest `rowLimit` written: OpenCode 2's table and the old one beside it, or the old
    /// one alone. Throws when the table OpenCode writes (`session_v2` when it is there) lacks a column it needs; an old
    /// table beside it that lacks one is left out.
    static func sessions(_ path: String, in folder: String, subfolders: Bool, since: Date?) throws -> [AgentSession] {
        let db = try AgentStoreDatabase(path)
        let current = db.columns("session_v2").isEmpty ? "session" : "session_v2"
        guard let found = rows(db, table: current, in: folder, subfolders: subfolders, since: since) else {
            throw AgentSessions.ReadError("the session table changed")
        }
        var newest: [String: AgentSession] = [:]
        merge(found, into: &newest)
        if current == "session_v2", let old = rows(db, table: "session", in: folder, subfolders: subfolders, since: since) {
            merge(old, into: &newest)
        }
        return Array(newestFirst(newest).prefix(rowLimit))
    }

    /// `table`'s sessions in `folder`, the newest `rowLimit` written; nil when it lacks `id`, `directory` or
    /// `time_updated` (or is not there).
    static func rows(_ db: AgentStoreDatabase, table: String, in folder: String, subfolders: Bool, since: Date?) -> [AgentSession]? {
        let columns = db.columns(table)
        guard ["id", "directory", "time_updated"].allSatisfy(columns.contains) else { return nil }
        func column(_ name: String) -> String { columns.contains(name) ? name : "NULL" }
        var filters = ["(directory = ?1 OR (?2 = 1 AND substr(directory, 1, length(?1) + 1) = ?1 || '/'))", "time_updated >= ?3"]
        if columns.contains("parent_id") { filters.append("parent_id IS NULL") }
        if columns.contains("time_archived") { filters.append("time_archived IS NULL") }
        let picked = "SELECT id, directory, \(column("title")), \(column("time_created")), time_updated, \(column("model"))"
        let sql = picked + " FROM \(table) WHERE " + filters.joined(separator: " AND ") + " ORDER BY time_updated DESC LIMIT \(rowLimit)"
        let after = since.map { Int($0.timeIntervalSince1970 * 1000) } ?? 0
        return db.rows(sql, [folder, subfolders ? 1 : 0, after]).compactMap { row -> AgentSession? in
            guard let id = row[0], let directory = row[1] else { return nil }
            var title = row[2] ?? ""
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDefaultTitle(title) {
                title = firstPrompt(db, session: id) ?? firstUserMessage(db, session: id) ?? ""
            }
            guard !title.isEmpty else { return nil } // nothing was asked
            let created = AgentStoreFiles.date(milliseconds: row[3])
            let updated = AgentStoreFiles.date(milliseconds: row[4]) ?? created ?? .distantPast
            return AgentSession(agent: .opencode, id: id, cwd: directory, title: AgentSessions.clean(title), named: false,
                                createdAt: created, updatedAt: updated, gitBranch: nil, model: row[5].flatMap(modelName),
                                isRunning: false)
        }
    }

    /// `sessions` into `kept` by id: a row replaces the kept one only when written later, so a tie keeps the first read.
    static func merge(_ sessions: [AgentSession], into kept: inout [String: AgentSession]) {
        for session in sessions {
            if let have = kept[session.id], have.updatedAt >= session.updatedAt { continue }
            kept[session.id] = session
        }
    }

    /// Newest written first; a tie by id.
    static func newestFirst(_ kept: [String: AgentSession]) -> [AgentSession] {
        kept.values.sorted { (a: AgentSession, b: AgentSession) -> Bool in
            a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.id < b.id
        }
    }

    /// "New session - 2026-10-01T10:00:00.000Z" (or "Child session - …"): the agent has not named it yet.
    static func isDefaultTitle(_ title: String) -> Bool {
        title.range(of: #"^(New|Child) session - \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$"#, options: .regularExpression) != nil
    }

    static func firstPrompt(_ db: AgentStoreDatabase, session id: String) -> String? {
        let sql = """
            SELECT p.data FROM message m JOIN part p ON p.message_id = m.id
            WHERE m.session_id = ?1 AND json_extract(m.data, '$.role') = 'user' AND json_extract(p.data, '$.type') = 'text'
              AND coalesce(json_extract(p.data, '$.synthetic'), 0) = 0
            ORDER BY m.time_created, m.id, p.id LIMIT 1
            """
        guard let data = db.rows(sql, [id]).first?.first ?? nil,
              let part = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any],
              let text = part["text"] as? String else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The first prompt from the newer runner's `session_message` table, nil when there is no such table.
    static func firstUserMessage(_ db: AgentStoreDatabase, session id: String) -> String? {
        guard !db.columns("session_message").isEmpty else { return nil }
        let sql = "SELECT json_extract(data, '$.text') FROM session_message WHERE session_id = ?1 AND type = 'user' ORDER BY seq LIMIT 1"
        guard let text = db.rows(sql, [id]).first?.first ?? nil else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// `{"id": "claude-sonnet-5", "providerID": "anthropic"}` → "claude-sonnet-5"; a plain string as it is.
    static func modelName(_ value: String) -> String? {
        guard value.hasPrefix("{") else { return value.isEmpty ? nil : value }
        let object = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any]
        return object?["id"] as? String
    }
}

// MARK: - The session OpenCode shows

extension OpencodeSessions {
    /// What OpenCode puts before a session's title in the tab's title: "OC | Fix the login test". Its home screen and a
    /// session with no title yet show "OpenCode", which names none. A plugin's page shows "OC | <plugin>", which names a
    /// session only as any title does: when one session in the folder has it.
    static let titlePrefix = "OC | "

    /// How much of a title over 40 characters OpenCode shows before "…": `title.slice(0, 37)`, in UTF-16 units.
    static let cutLength = 37

    /// The session OpenCode's title `title` names among `sessions`, those of the folder it runs in. Past 40 characters
    /// OpenCode shows the first 37 UTF-16 units and "…" (an older build "..."), so such a cut title names the sessions
    /// whose titles start with it; a title that ends so after fewer units is whole. Both sides compare as the session list
    /// shows them (`AgentSessions.clean`).
    ///
    /// `named` is the session the agent's line resumed (`opencode -s <id>`): while the title is its own, it is the one
    /// shown, written since the agent started or not. Otherwise the title names the only one of OpenCode's sessions that
    /// has it, and only when that one was written at or after `since` (when the agent showing it started). A title two
    /// sessions have names neither, written since or not: the agent may show the older one, idle, while another tab
    /// writes the newer. Nil for none, and for an id out of OpenCode's shape.
    static func shown(title: String, in sessions: [AgentSession], since: Date, named: String? = nil) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(titlePrefix) else { return nil }
        let words = String(trimmed.dropFirst(titlePrefix.count))
        let mark = ["…", "..."].first { (mark: String) -> Bool in words.hasSuffix(mark) }
        var start = mark.map { (mark: String) -> String in String(words.dropLast(mark.count)) } ?? words
        let cut = start.utf16.count == cutLength
        // JavaScript cuts by UTF-16 unit, so half a character may end the cut: what it leaves reads as U+FFFD.
        while cut, start.hasSuffix("\u{FFFD}") { start.removeLast() }
        let whole = AgentSessions.clean(words)
        let prefix = AgentSessions.clean(start)
        guard !prefix.isEmpty else { return nil }
        let matches = sessions.filter { (session: AgentSession) -> Bool in
            guard session.agent == .opencode else { return false }
            return session.title == whole || (cut && session.title.hasPrefix(prefix))
        }
        let ids = Set(matches.map(\.id))
        // OpenCode's ids hold both cases, and it resumes only the one spelled so.
        if let named, RestoreAgent.opencode.isSessionID(named), ids.contains(named) { return named }
        guard ids.count == 1, let id = ids.first, RestoreAgent.opencode.isSessionID(id) else { return nil }
        let written = matches.contains { (session: AgentSession) -> Bool in session.updatedAt >= since }
        return written ? id : nil
    }

    /// `shown` over every session in `folder` (not its subfolders), read from every store now: never on the main
    /// thread. Those written before `since` count too, as another session with the title makes it name neither. Nil
    /// when no store can be read.
    func shown(title: String, in folder: String, since: Date, named: String? = nil) -> String? {
        guard title.trimmingCharacters(in: .whitespaces).hasPrefix(Self.titlePrefix) else { return nil }
        let found = (try? sessions(in: canonicalPath(folder), subfolders: false, since: nil)) ?? []
        return Self.shown(title: title, in: found, since: since, named: named)
    }
}

/// What a tab keeps of the session OpenCode shows. Matching its title reads OpenCode's store, so the tab looks a title up
/// off the main thread when the title changes, and a few times more while nothing matches, and keeps the id it found.
/// The save, which captures every tab on the main thread, reads the kept id only while the title and the agent's start
/// are the ones it was found for, and so never waits on a store. Only the id is kept: a program's title could hold
/// anything.
public struct OpencodeShownSession: Sendable {
    /// One lookup: the title OpenCode showed, and when the agent showing it started.
    public struct Ask: Equatable, Sendable {
        public var title: String
        public var start: Date

        public init(title: String, start: Date) {
            self.title = title
            self.start = start
        }
    }

    /// How long a title nothing was found for first waits before it is looked up again; each later wait is twice the
    /// one before. After `opencode -c` OpenCode shows the session it continues before writing to it, and only a session
    /// written since the agent started can match without the line naming it.
    public static let retryAfter: TimeInterval = 20
    /// The most lookups one title gets, over about ten minutes: a tab idle on an older session, or showing a title two
    /// sessions share, stops reading the store until its title changes.
    public static let lookupsPerTitle = 6

    private var asked: Ask?
    /// When `asked` was last looked up, on the caller's clock, and how many times it was.
    private var askedAt: TimeInterval = 0
    private var lookups = 0
    private var kept: (ask: Ask, id: String)?

    public init() {}

    /// The lookup to run now for the tab's title `title` (shown by an OpenCode that started at `start`), or nil when
    /// there is none to run: a title that names no session, one already found, one looked up less than `retryDelay`
    /// ago, or one that had its `lookupsPerTitle`. `now` is any steady clock in seconds.
    public mutating func ask(title: String?, start: Date, at now: TimeInterval) -> Ask? {
        guard let title, title.trimmingCharacters(in: .whitespaces).hasPrefix(OpencodeSessions.titlePrefix) else { return nil }
        let ask = Ask(title: title, start: start)
        if ask == asked {
            guard let wait = retryDelay(for: ask), now - askedAt >= wait else { return nil }
        } else {
            lookups = 0
        }
        asked = ask
        askedAt = now
        lookups += 1
        return ask
    }

    /// How long after its last lookup `ask` is due again: `retryAfter`, doubled for each lookup after the first. Nil
    /// when it is not the title the tab shows now, was found, or had its `lookupsPerTitle`.
    public func retryDelay(for ask: Ask) -> TimeInterval? {
        guard ask == asked, kept?.ask != ask, lookups < Self.lookupsPerTitle else { return nil }
        let doublings = max(lookups - 1, 0)
        return Self.retryAfter * Double(1 << doublings)
    }

    /// The lookup `ask` found `id` (nil: none). An answer to a lookup the title has moved on from is dropped.
    public mutating func found(_ id: String?, for ask: Ask) {
        guard ask == asked else { return }
        if let id {
            kept = (ask, id)
        } else {
            kept = nil
        }
    }

    /// The id kept for `title` shown by the agent that started at `start`, or nil: none found, or found for another.
    public func id(title: String?, start: Date) -> String? {
        guard let title, let kept, kept.ask == Ask(title: title, start: start) else { return nil }
        return kept.id
    }

    /// Looks `ask` up in the folder the agent runs in, in the OpenCode stores of `home`: never on the main thread.
    /// `named` is the session the agent's line resumed (`opencode -s <id>`), the one shown while the title is its own.
    public static func lookUp(_ ask: Ask, named: String?, in folder: String, home: String) -> String? {
        OpencodeSessions(home: home).shown(title: ask.title, in: folder, since: ask.start, named: named)
    }
}

// MARK: - A session's parts, for its live chat

extension OpencodeSessions {
    /// One part of a session's message as its store keeps it, for the live chat (LiveChat.Opencode): its id, its
    /// message's id, role and start (which order the messages), when the part was last written (ms, or the file's
    /// date for the older storage), and its data as JSON.
    public struct PartRow: Equatable, Sendable {
        public var id: String
        public var messageID: String
        public var role: String?
        public var messageTime: Int
        public var updated: Int
        public var data: String

        public init(id: String, messageID: String, role: String?, messageTime: Int, updated: Int, data: String) {
            self.id = id
            self.messageID = messageID
            self.role = role
            self.messageTime = messageTime
            self.updated = updated
            self.data = data
        }
    }

    /// The most rows one read gives: a session read for the first time comes over a few reads.
    static let partLimit = 2000

    /// The parts of session `id` in the store at `path` written at or after `since` (ms), oldest written first: from
    /// `message`/`part`, or from the newer runner's `session_message` (one text part per message). Empty when the store
    /// can't be read or has neither.
    public static func parts(_ path: String, session id: String, since: Int) -> [PartRow] {
        guard let db = try? AgentStoreDatabase(path) else { return [] }
        var found: [PartRow] = []
        let part = db.columns("part"), message = db.columns("message")
        if ["id", "message_id", "time_updated", "data"].allSatisfy(part.contains),
           ["id", "session_id", "data"].allSatisfy(message.contains) {
            let created = message.contains("time_created") ? "m.time_created" : "0"
            let sql = """
                SELECT p.id, p.message_id, json_extract(m.data, '$.role'), \(created), p.time_updated, p.data
                FROM part p JOIN message m ON m.id = p.message_id
                WHERE m.session_id = ?1 AND p.time_updated >= ?2 ORDER BY p.time_updated, p.id LIMIT \(partLimit)
                """
            found += db.rows(sql, [id, since]).compactMap(partRow)
        }
        let newer = db.columns("session_message")
        if ["id", "session_id", "type", "seq", "time_updated", "data"].allSatisfy(newer.contains) {
            let sql = """
                SELECT id, id, type, seq, time_updated, json_object('type', 'text', 'text', json_extract(data, '$.text'))
                FROM session_message WHERE session_id = ?1 AND type IN ('user', 'assistant') AND time_updated >= ?2
                ORDER BY time_updated, id LIMIT \(partLimit)
                """
            found += db.rows(sql, [id, since]).compactMap(partRow)
        }
        return found
    }

    private static func partRow(_ row: [String?]) -> PartRow? {
        guard row.count == 6, let id = row[0], let message = row[1], let data = row[5] else { return nil }
        return PartRow(id: id, messageID: message, role: row[2], messageTime: Int(row[3] ?? "") ?? 0,
                       updated: Int(row[4] ?? "") ?? 0, data: data)
    }

    /// Whether the store at `path` holds session `id`.
    static func holds(_ path: String, session id: String) -> Bool {
        guard let db = try? AgentStoreDatabase(path) else { return false }
        for table in ["session_v2", "session"] where db.columns(table).contains("id") {
            if !db.rows("SELECT 1 FROM \(table) WHERE id = ?1 LIMIT 1", [id]).isEmpty { return true }
        }
        return false
    }

    /// The parts of session `id` in the older storage at `folder` whose file changed since it was last read (`seen`,
    /// a part's file date in ms by its id): read keyed by message id and the file's date.
    public static func storageParts(_ folder: String, session id: String, seen: [String: Int]) -> [PartRow] {
        guard plainName(id) else { return [] }
        let fm = FileManager.default
        let messages = (folder as NSString).appendingPathComponent("message/" + id)
        var found: [PartRow] = []
        for file in ((try? fm.contentsOfDirectory(atPath: messages)) ?? []).sorted() where file.hasSuffix(".json") {
            let messageID = String(file.dropLast(5))
            guard plainName(messageID), let message = json(messages + "/" + file) else { continue }
            let started = AgentRecordDecoder.int((message["time"] as? [String: Any])?["created"]) ?? 0
            let parts = (folder as NSString).appendingPathComponent("part/" + messageID)
            for name in ((try? fm.contentsOfDirectory(atPath: parts)) ?? []).sorted() where name.hasSuffix(".json") {
                let path = parts + "/" + name, partID = String(name.dropLast(5))
                let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                let written = Int((date?.timeIntervalSince1970 ?? 0) * 1000)
                guard seen[partID] != written, let data = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
                found.append(PartRow(id: partID, messageID: messageID, role: message["role"] as? String, messageTime: started,
                                     updated: written, data: data))
            }
        }
        return found
    }

    /// The newest session in `folder` in the older storage written at or after `since`, with when it was; or `named`'s
    /// when the storage has it.
    static func storageSession(_ folder: String, in directory: String, since: Date, named: String?,
                               skipping: Set<String> = []) -> (id: String, updated: Date)? {
        let fm = FileManager.default
        let sessions = (folder as NSString).appendingPathComponent("session")
        var best: (id: String, updated: Date)?
        for project in (try? fm.contentsOfDirectory(atPath: sessions)) ?? [] where !project.hasPrefix(".") {
            let projectFolder = sessions + "/" + project
            for file in (try? fm.contentsOfDirectory(atPath: projectFolder)) ?? [] where file.hasSuffix(".json") {
                let id = String(file.dropLast(5))
                if let named, id != named { continue }
                if skipping.contains(id) { continue }
                guard let session = json(projectFolder + "/" + file), session["parentID"] == nil,
                      let cwd = session["directory"] as? String, canonicalPath(cwd) == directory else { continue }
                let ms = AgentRecordDecoder.int((session["time"] as? [String: Any])?["updated"]) ?? 0
                let updated = Date(timeIntervalSince1970: Double(ms) / 1000)
                if named == nil, updated < since { continue }
                if updated > (best?.updated ?? .distantPast) { best = (id, updated) }
            }
        }
        return best
    }

    /// Where the live chat of an OpenCode tab in `folder` reads its session, as the session list finds it: `named`'s
    /// (the session the agent's line resumed, or the one its title names) in the first store that holds it, else the
    /// newest session in the folder written since `since`, when the agent started, across the stores and the older
    /// storage. A session in `taken` is another tab's (a second agent in the same folder): never this one's newest.
    /// Never on the main thread.
    public static func chatSource(folder: String, since: Date, named: String?, taken: Set<LiveChat.Opencode.Source> = [],
                                  home: String, environment: [String: String]? = nil) -> LiveChat.Opencode.Source? {
        let environment = environment ?? OpencodePaths.environment(home: home)
        let directory = canonicalPath(folder)
        let stores = OpencodePaths.databases(home: home, environment: environment)
        let storage = OpencodePaths.storageFolder(home: home, environment: environment)
        if let named, RestoreAgent.opencode.isSessionID(named) {
            if let path = stores.first(where: { holds($0, session: named) }) { return .database(path: path, session: named) }
            if storageSession(storage, in: directory, since: since, named: named) != nil { return .storage(folder: storage, session: named) }
        }
        var best: (source: LiveChat.Opencode.Source, updated: Date)?
        for path in stores {
            let found: [AgentSession] = (try? sessions(path, in: directory, subfolders: false, since: since)) ?? []
            guard let newest = found.first(where: { !taken.contains(.database(path: path, session: $0.id)) }) else { continue }
            if newest.updatedAt > (best?.updated ?? .distantPast) { best = (.database(path: path, session: newest.id), newest.updatedAt) }
        }
        let takenStored: Set<String> = Set(taken.compactMap { (source: LiveChat.Opencode.Source) -> String? in
            if case .storage(let folder, let session) = source, folder == storage { return session }
            return nil
        })
        if let old = storageSession(storage, in: directory, since: since, named: nil, skipping: takenStored),
           old.updated > (best?.updated ?? .distantPast) {
            best = (.storage(folder: storage, session: old.id), old.updated)
        }
        return best?.source
    }

    private static func plainName(_ name: String) -> Bool {
        !name.isEmpty && name.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    private static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
