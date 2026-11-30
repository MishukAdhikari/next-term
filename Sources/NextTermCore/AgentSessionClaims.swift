import Foundation

/// The session each local agent tab's agent writes, as last found, by tab: its chat's feed records the one it follows,
/// and the once-a-second look at every agent tab (AgentPlaces) records the others' without reading them. Command Code
/// and OpenCode are found by their folder (the newest session there since the agent started), and a second agent in
/// the same folder writes a session there too: finding one tab's skips the sessions the other tabs claimed, whether or
/// not their chat was ever opened. A claim holds for one run of the agent (its process).
public final class AgentSessionClaims: @unchecked Sendable {
    public enum Session: Hashable, Sendable {
        /// A session file (Command Code's).
        case file(String)
        /// A session in OpenCode's store.
        case opencode(LiveChat.Opencode.Source)
    }

    /// The sessions the other tabs claimed, as each finder takes them.
    public struct Taken: Equatable, Sendable {
        public var files: Set<String> = []
        public var opencode: Set<LiveChat.Opencode.Source> = []

        public init(files: Set<String> = [], opencode: Set<LiveChat.Opencode.Source> = []) {
            self.files = files
            self.opencode = opencode
        }
    }

    public static let shared = AgentSessionClaims()

    private struct Claim {
        let pid: Int32
        let session: Session
    }

    /// Guards `claims`; held only to read or write them.
    private let lock = NSLock()
    /// Held while a session is found and claimed, so two tabs looking at once never find the same one. Never on the
    /// main thread's way: it only releases, keeps and reads.
    private let finding = NSLock()
    private var claims: [String: Claim] = [:]

    public init() {}

    /// The session `key`'s agent (`pid`) claimed, if it claimed one in this run.
    public func session(of key: String, pid: Int32) -> Session? {
        lock.withLock { claims[key].flatMap { $0.pid == pid ? $0.session : nil } }
    }

    /// The sessions the tabs other than `key` claimed.
    public func taken(except key: String) -> Taken {
        lock.withLock {
            var taken = Taken()
            for (other, claim) in claims where other != key {
                switch claim.session {
                case .file(let path): taken.files.insert(path)
                case .opencode(let source): taken.opencode.insert(source)
                }
            }
            return taken
        }
    }

    /// `key`'s agent (`pid`) writes `session`: other tabs never find it as theirs.
    public func claim(_ key: String, pid: Int32, _ session: Session) {
        lock.withLock { claims[key] = Claim(pid: pid, session: session) }
    }

    /// Finds `key`'s session with `find`, given the sessions the other tabs claimed, and claims what it finds (nothing
    /// found keeps the claim there was). The chat's feed: it follows the newest, as a /clear moves the agent to another.
    @discardableResult
    public func find(_ key: String, pid: Int32, _ find: (Taken) -> Session?) -> Session? {
        finding.withLock {
            guard let found = find(taken(except: key)) else { return nil }
            claim(key, pid: pid, found)
            return found
        }
    }

    /// `key`'s session, kept: the one its agent (`pid`) claimed while `holds` says it still is, else what `find` finds
    /// (as `find(_:pid:_:)`); nil `find` only reads the claim. The look at tabs no chat shows: a session claimed stays
    /// the tab's, so a second agent's newer one in the same folder is never taken for it.
    @discardableResult
    public func settle(_ key: String, pid: Int32, holds: (Session) -> Bool, find: ((Taken) -> Session?)?) -> Session? {
        if let kept = session(of: key, pid: pid), holds(kept) { return kept }
        guard let find else { return nil }
        return finding.withLock {
            // Another look may have claimed it meanwhile.
            if let kept = session(of: key, pid: pid), holds(kept) { return kept }
            guard let found = find(taken(except: key)) else { return nil }
            claim(key, pid: pid, found)
            return found
        }
    }

    /// `key`'s tab closed, or its agent ended: its session is free.
    public func release(_ key: String) {
        lock.withLock { _ = claims.removeValue(forKey: key) }
    }

    /// Only the tabs in `keys` still run an agent.
    public func keep(only keys: Set<String>) {
        lock.withLock { claims = claims.filter { keys.contains($0.key) } }
    }
}
