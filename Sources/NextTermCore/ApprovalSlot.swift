import Foundation

/// One agent request waits for the user on the Mac at a time, across the write tools (MCPWriteControl), the import and
/// setup requests (MCPImportControl, MCPSetupControl) and skill requests (SkillsMCP). This is what that slot knows,
/// apart from AppKit, so it can be tested: who holds it, how a request asked meanwhile is refused, and when a request
/// whose agent stopped waiting is given up.
///
/// A request asked while another waits is refused at once, naming the one waiting, rather than queued: a queue keeps
/// the second agent's call open with nothing on the screen for it, which is the silent hang this replaces, while a
/// named refusal lets the agent tell the user exactly which window to answer.
public enum ApprovalSlot {
    /// What holds the slot, as a refusal names it.
    public struct Holder: Equatable, Sendable {
        /// The window's title, such as “An agent asks to set up Next Term”.
        public var title: String
        /// Who asked, as the window names it.
        public var requester: String
        public var since: Date
        /// Whether it closes by itself once its agent stops waiting (a write, import, undo or setup ask); a skill request
        /// waits for the user.
        public var closesByItself: Bool

        public init(title: String, requester: String, since: Date, closesByItself: Bool = true) {
            self.title = title
            self.requester = requester
            self.since = since
            self.closesByItself = closesByItself
        }
    }

    /// How long a request may stay open with no call waiting on it, after its last call was answered `pending`, before
    /// its window closes as given up. An agent that keeps waiting calls again with the request id after its next model
    /// turn, which can take a while with a long context or when it first tells the user; two minutes covers that, and is
    /// still far under the ten minutes a forgotten window used to stay. A window the user is working in is kept longer.
    public static let unwatchedGrace: TimeInterval = 120
    /// The same after the agent cancelled its call (Esc in Claude Code) or its MCP connection closed.
    public static let cancelledGrace: TimeInterval = 5

    /// The refusal for a request asked while `holder` waits: quick, and naming what waits on the Mac.
    public static func busyText(_ holder: Holder, now: Date) -> String {
        let title = holder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Another approval is waiting for the user on the Mac: “\(title)”, asked by \(holder.requester) \(ago(holder.since, now: now)). "
            + "Nothing was asked or changed. Ask the user to answer that window, then ask again"
            + (holder.closesByItself ? "; it also closes by itself once its agent stops waiting." : ".")
    }

    /// “just now”, “40 seconds ago”, “3 minutes ago”.
    public static func ago(_ since: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        if seconds < 5 { return "just now" }
        if seconds < 60 { return "\(seconds) seconds ago" }
        let minutes = (seconds + 30) / 60
        return minutes == 1 ? "a minute ago" : "\(minutes) minutes ago"
    }

    /// The answer an agent's call gets when its request closed because nobody waited on it any more.
    public static let abandonedNote = "The agent stopped waiting for this request, so its window closed on the Mac and nothing changed. Ask again if it is still wanted."
}

/// The calls waiting on one request, and since when none has: a request whose agent stopped waiting is given up after
/// ApprovalSlot's grace, so its window closes and the slot is free for the next agent.
public struct ApprovalWatch: Sendable {
    private var waiting: Set<UUID> = []
    /// When the last waiting call left, and how long the request then has.
    private var unwatched: (since: Date, grace: TimeInterval)?

    /// How a call stopped waiting.
    public enum Leaving: Sendable {
        /// It was answered `pending`; the agent may call again with the request id.
        case answeredPending
        /// The agent cancelled the call, or its connection closed.
        case cancelled
    }

    private let unwatchedGrace: TimeInterval
    private let cancelledGrace: TimeInterval

    /// The graces are ApprovalSlot's; the self-test shortens them.
    public init(unwatchedGrace: TimeInterval = ApprovalSlot.unwatchedGrace, cancelledGrace: TimeInterval = ApprovalSlot.cancelledGrace) {
        self.unwatchedGrace = unwatchedGrace
        self.cancelledGrace = cancelledGrace
    }

    public var isWatched: Bool { !waiting.isEmpty }

    public mutating func attach(_ call: UUID) {
        waiting.insert(call)
        unwatched = nil
    }

    /// The call stopped waiting. A call that never attached, or left already, changes nothing.
    public mutating func leave(_ call: UUID, _ how: Leaving, now: Date) {
        guard waiting.remove(call) != nil, waiting.isEmpty else { return }
        unwatched = (now, how == .cancelled ? cancelledGrace : unwatchedGrace)
    }

    /// The user is working in its window: the grace starts again from `now`, so the window does not close under them.
    public mutating func postpone(now: Date) {
        guard let current = unwatched, waiting.isEmpty else { return }
        unwatched = (now, current.grace)
    }

    /// When to look again whether it was given up; nil while a call waits.
    public var checkAt: Date? { unwatched.map { $0.since.addingTimeInterval($0.grace) } }

    /// Whether no call has waited on it for its grace.
    public func abandoned(now: Date) -> Bool {
        guard waiting.isEmpty, let checkAt else { return false }
        return now >= checkAt
    }
}
