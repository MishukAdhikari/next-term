import CryptoKit
import Foundation

/// What became of a message the user sent from the chat (plan 050 R41, KTD17), in one quiet word, changed only on
/// evidence: the transcript shows the prompt, a card is open, the turn ended, or nothing came.
public enum DeliveryReceipt: Equatable, Sendable {
    /// The transcript has the prompt.
    case accepted
    /// The agent asks something before it goes on: a card is open.
    case waitingForAnswer
    /// The turn it started ended.
    case done
    /// The tab's agent writes no transcript the chat reads: the terminal is the only place it shows.
    case runsInTerminal
    /// No prompt record came within `DeliveryLog.noResultAfter` of sending.
    case noResultSeen

    public var words: String {
        switch self {
        case .accepted: return "Accepted"
        case .waitingForAnswer: return "Waiting for your answer"
        case .done: return "Done"
        case .runsInTerminal: return "Runs in the terminal"
        case .noResultSeen: return "No result seen"
        }
    }
}

/// A receipt as a prompt block shows it: the newest send's is said plainly; an older one keeps its final word, dimmed.
public struct ChatReceipt: Equatable, Sendable {
    public let receipt: DeliveryReceipt
    public let current: Bool

    public init(_ receipt: DeliveryReceipt, current: Bool) {
        self.receipt = receipt
        self.current = current
    }

    public var words: String { receipt.words }
}

/// The messages sent from a tab's chat and the prompt records they became (plan 050 KTD17): a pure state machine over
/// the blocks the decoder's records build. A send keeps only a digest of its words and when it went, never the words.
///
/// A send becomes a prompt block once one appears after the prompts the chat had when it was sent whose words end with
/// the sent words (the composer may put review comments or an image's marker before them), whitespace aside. A queued
/// prompt that later becomes the agent's own record is matched again under its new id.
public struct DeliveryLog: Equatable, Sendable {
    public struct Send: Equatable, Sendable {
        /// The digest and length of the sent words, whitespace collapsed.
        let digest: String
        let length: Int
        public let at: Date
        /// The newest prompt block when it was sent: its record comes after it.
        let after: String?
        /// The prompt block it became.
        public internal(set) var promptID: String?
        /// The word it keeps once a newer send (or prompt) came after it.
        var final: DeliveryReceipt? = nil
    }

    /// No prompt record this long after sending is said as "No result seen".
    public static let noResultAfter: TimeInterval = 30
    /// Sends kept: only the newest are ever drawn.
    public static let kept = 20

    public private(set) var sends: [Send] = []

    public init() {}

    /// Whether sending `text` gets a receipt: a message does; a slash command or a `!` shell line is the agent's own
    /// screen's to answer and never becomes a prompt record.
    public static func receipts(_ text: String) -> Bool {
        let words = normalized(text)
        guard let first = words.first else { return false }
        return first != "/" && first != "!"
    }

    /// The user sent `text` at `at`, with the chat showing `blocks`.
    public mutating func sent(_ text: String, at: Date, blocks: [ChatBlock]) {
        guard Self.receipts(text) else { return }
        let words = Self.normalized(text)
        let after = blocks.last { Self.isPrompt($0) }?.id
        sends.append(Send(digest: Self.digest(words), length: words.count, at: at, after: after, promptID: nil))
        if sends.count > Self.kept { sends.removeFirst(sends.count - Self.kept) }
    }

    /// `blocks` with each sent prompt's receipt under it, matching first each send not yet in the transcript to the
    /// prompt block it became, oldest first. Only the newest send's prompt, while it is the newest prompt, is current:
    /// it reads "Waiting for your answer" while a card is open, then Done once its turn ends. An older one keeps the
    /// word it had when it stopped being current, worked out once. One pass over the blocks finds the prompts, and one
    /// over the current turn finds its end, so a long session costs little a frame.
    public mutating func mark(_ blocks: [ChatBlock], cardOpen: Bool) -> [ChatBlock] {
        guard !sends.isEmpty else { return blocks }
        var prompts: [Int] = []
        var at: [String: Int] = [:]
        for index in blocks.indices where Self.isPrompt(blocks[index]) {
            prompts.append(index)
            at[blocks[index].id] = index
        }
        match(blocks, prompts: prompts, at: at)
        guard let newest = prompts.last else { return blocks }
        var out = blocks
        let last = sends.count - 1
        for position in sends.indices {
            guard let id = sends[position].promptID, let index = at[id] else { continue }
            let current = position == last && index == newest
            let receipt: DeliveryReceipt
            if current {
                receipt = cardOpen ? .waitingForAnswer : (Self.turnDone(blocks, after: index, before: blocks.count) ? .done : .accepted)
                sends[position].final = nil
            } else if let final = sends[position].final {
                receipt = final
            } else {
                let end = prompts.first { $0 > index } ?? blocks.count
                receipt = Self.turnDone(blocks, after: index, before: end) ? .done : .accepted
                sends[position].final = receipt
            }
            let shown = ChatReceipt(receipt, current: current)
            if out[index].receipt != shown { out[index] = out[index].with(receipt: shown) }
        }
        return out
    }

    /// Matches the sends not in the transcript, and those whose prompt went (a queued prompt that became the agent's
    /// own record), to the prompts after the ones the chat had when each was sent.
    mutating func match(_ blocks: [ChatBlock], prompts: [Int], at: [String: Int]) {
        guard sends.contains(where: { send in send.promptID.map { at[$0] == nil } ?? true }) else { return }
        var claimed = Set<String>()
        for index in sends.indices {
            if let id = sends[index].promptID, at[id] != nil {
                claimed.insert(id)
            } else {
                sends[index].promptID = nil
                sends[index].final = nil
            }
        }
        for index in sends.indices where sends[index].promptID == nil {
            let send = sends[index]
            let start = send.after.flatMap { at[$0] } ?? -1
            for prompt in prompts where prompt > start {
                let id = blocks[prompt].id
                guard !claimed.contains(id), case .prompt(let text) = blocks[prompt].content, Self.ends(text, with: send) else { continue }
                sends[index].promptID = id
                claimed.insert(id)
                break
            }
        }
    }

    /// Whether the turn of the prompt at `after` ended as done: its last end, before `before`, is a closing line that
    /// is not a cancel (a Stopped line or an error is not done).
    static func turnDone(_ blocks: [ChatBlock], after: Int, before: Int) -> Bool {
        var index = before - 1
        while index > after {
            switch blocks[index].content {
            case .turnEnded(_, _, let reason): return reason != .cancelled
            case .quiet(let quiet) where quiet.kind == .stopped: return false
            case .note(_, let tone) where tone == .error: return false
            default: break
            }
            index -= 1
        }
        return false
    }

    /// Whether the newest send has no prompt record yet: the turn's state is "Sent".
    public var awaitsRecord: Bool { sends.last.map { $0.promptID == nil } ?? false }

    /// The newest send's word while the transcript has no record of it: "Runs in the terminal" when no transcript is
    /// bound, "No result seen" once `noResultAfter` has passed; nil while one may still come (or there is a record).
    public func pending(bound: Bool, now: Date) -> DeliveryReceipt? {
        guard let last = sends.last, last.promptID == nil else { return nil }
        if !bound { return .runsInTerminal }
        return now.timeIntervalSince(last.at) >= Self.noResultAfter ? .noResultSeen : nil
    }

    // MARK: Words

    static func isPrompt(_ block: ChatBlock) -> Bool {
        if case .prompt = block.content { return true }
        return false
    }

    /// The words with every run of whitespace one space, trimmed.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    static func digest(_ words: String) -> String {
        SHA256.hash(data: Data(words.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a recorded prompt's words end with the sent words.
    static func ends(_ recorded: String, with send: Send) -> Bool {
        let words = normalized(recorded)
        guard words.count >= send.length, send.length > 0 else { return false }
        return digest(String(words.suffix(send.length))) == send.digest
    }
}
