import Foundation

/// The messages a tab's composer holds back while its agent is busy (plan 050, multi-message queue): a pure state
/// machine, changed only on evidence (the turn's state, the receipt of what went last, an open card), never on a guess.
///
/// - A message sent while the agent works, asks, or has not taken the last one yet waits here, in order.
/// - When the turn ends, the first one goes, and the next waits until that one is accepted (its prompt record came, or
///   the agent was seen working on it) and its own turn ended: one at a time.
/// - An open card (a decision) never lets one go; answering it does not take one either.
/// - Send now puts one first and lets it go as soon as the agent can take input: at once for an agent that takes a
///   prompt while it works (Claude Code queues it on its own line), else when the turn ends.
/// - Stop pauses the queue; Resume lets it go again. A send that fails keeps the message, says why, and pauses.
///
/// The images are named here, never held: the app keeps their bytes with the tab while it lives, and nothing writes them.
public struct MessageQueue: Equatable, Sendable {
    /// One message waiting.
    public struct Message: Identifiable, Equatable, Sendable {
        public let id: UUID
        /// The words the user wrote.
        public var text: String
        /// The review comments' words that go before the text, as the composer wrote them when it was queued; empty for
        /// none.
        public var preamble: String
        /// How many review comments the preamble holds.
        public var comments: Int
        /// The images that go with it, by name, in order.
        public var images: [Image]
        /// Why it did not go, said on its row; nil while nothing went wrong.
        public var failure: String?
        /// Send now: it goes as soon as the agent can take input.
        public var urgent = false
        /// What of `message` a send that stopped partway typed already (a ⌃V send types the text before Return): the
        /// next try types only what follows it, so nothing in the agent's input goes twice. Empty for none.
        public var typed = ""

        public init(id: UUID = UUID(), text: String, preamble: String = "", comments: Int = 0, images: [Image] = [],
                    failure: String? = nil) {
            self.id = id
            self.text = text
            self.preamble = preamble
            self.comments = comments
            self.images = images
            self.failure = failure
        }

        /// What is typed into the agent: the comments first, then the words.
        public var message: String {
            guard !preamble.isEmpty else { return text }
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preamble : preamble + "\n\n" + text
        }

        /// What the next try types: what follows the part already typed, or the whole message when it no longer begins
        /// with that part (Edit changed it).
        public var rest: String { ImagePaste.ControlVProgress(text: typed).remainingText(message) }

        /// Whether a prompt record will come for it: a slash command or a `!` line is the agent's screen's to answer.
        public var expectsRecord: Bool { DeliveryLog.receipts(message) || !images.isEmpty }

        /// Its first line, cut for a row: the words, or what goes with it when it has none.
        public var summary: String {
            let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if !line.isEmpty { return line.count > MessageQueue.summaryLength ? String(line.prefix(MessageQueue.summaryLength - 1)) + "\u{2026}" : line }
            var parts: [String] = []
            if !images.isEmpty { parts.append(images.count == 1 ? "1 image" : "\(images.count) images") }
            if comments > 0 { parts.append(comments == 1 ? "1 comment" : "\(comments) comments") }
            return parts.isEmpty ? "Empty message" : parts.joined(separator: ChatUsageLine.separator)
        }
    }

    /// An image that goes with a message, by its chip's id and name.
    public struct Image: Equatable, Sendable {
        public let id: UUID
        public let name: String

        public init(id: UUID, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// What is known now, read by the app wherever the queue is looked at: the chat (with its transcript) or the tab.
    public struct Evidence: Equatable, Sendable {
        /// The agent's screen or session says it works.
        public var working: Bool
        /// A card is open, or the screen asks something.
        public var asks: Bool
        /// The turn's one state, when a transcript is read; nil for a tab whose chat reads none.
        public var turn: TurnStatus?
        /// Whether the message that went last has its prompt record (its receipt says Accepted, or later); nil when no
        /// transcript tells.
        public var accepted: Bool?
        /// The tab takes typing now.
        public var canType: Bool
        /// The agent takes a prompt while it works (it queues it on its own line).
        public var midTurn: Bool
        public var now: Date

        public init(working: Bool = false, asks: Bool = false, turn: TurnStatus? = nil, accepted: Bool? = nil,
                    canType: Bool = true, midTurn: Bool = false, now: Date = Date()) {
            self.working = working
            self.asks = asks
            self.turn = turn
            self.accepted = accepted
            self.canType = canType
            self.midTurn = midTurn
            self.now = now
        }

        /// The agent is in a turn, or asks: a message typed now would land in a busy agent.
        public var busy: Bool {
            if working || asks { return true }
            switch turn {
            case .sent, .working, .needsYou: return true
            default: return false
            }
        }
    }

    /// The message that went last and is not finished with: it waits for its prompt record, then for its turn to end.
    public struct Flight: Equatable, Sendable {
        public let message: Message
        public let sentAt: Date
        /// Whether the agent worked when it went (Send now, mid-turn): its working then is the old turn's.
        let workingAtSend: Bool
        /// The agent was seen idle since it went.
        var sawIdle = false
        /// The agent was seen working on it.
        public internal(set) var sawWorking = false
        /// When it was accepted; nil until then.
        public internal(set) var acceptedAt: Date?
    }

    /// The most messages held: one more is refused with a note.
    public static let most = 20
    /// The longest text kept across a restart.
    public static let longestSaved = 20_000
    /// A row's summary at most.
    public static let summaryLength = 80
    /// With no transcript to tell, a message is taken as accepted this long after it went; and a turn that starts
    /// this long after acceptance without the screen saying so is taken as over.
    public static let settle: TimeInterval = 2.5

    public private(set) var messages: [Message] = []
    /// Stopped by the user, or a send failed: nothing goes until Resume or Send now.
    public private(set) var paused = false
    /// The message being typed now: nothing else goes meanwhile.
    public private(set) var sending: UUID?
    public private(set) var flight: Flight?

    public init(messages: [Message] = [], paused: Bool = false) {
        self.messages = messages
        self.paused = paused
    }

    public var isEmpty: Bool { messages.isEmpty }
    public var count: Int { messages.count }

    /// Whether the queue has anything to look at on a tick: a message waiting, one going, or one in flight.
    public var active: Bool { !messages.isEmpty || sending != nil || flight != nil }

    // MARK: The composer

    /// Whether a message sent now waits here: the agent is busy, the last one is not finished with, or others wait
    /// (order is kept). Otherwise it goes at once, and the app calls `wentDirectly`.
    public func holds(_ evidence: Evidence) -> Bool {
        !messages.isEmpty || sending != nil || flight != nil || evidence.busy
    }

    /// Queues a message at the end; nil when the queue is full.
    @discardableResult
    public mutating func enqueue(_ message: Message) -> Message? {
        guard messages.count < Self.most else { return nil }
        messages.append(message)
        return message
    }

    /// A message the composer typed straight in (nothing held it): it is in flight, so the next one waits for it.
    public mutating func wentDirectly(_ message: Message, evidence: Evidence) {
        flight = Flight(message: message, sentAt: evidence.now, workingAtSend: evidence.working)
    }

    /// Its words and images changed (Edit); its place stays, and a failure is cleared.
    public mutating func replace(_ id: UUID, text: String, images: [Image]) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text = text
        messages[index].images = images
        messages[index].failure = nil
    }

    /// Delete.
    @discardableResult
    public mutating func remove(_ id: UUID) -> Message? {
        guard let index = messages.firstIndex(where: { $0.id == id }), sending != id else { return nil }
        return messages.remove(at: index)
    }

    /// Send now: first, and it goes as soon as the agent can take input; the queue goes again if it was paused.
    public mutating func sendNow(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }), sending != id else { return }
        var message = messages.remove(at: index)
        message.urgent = true
        message.failure = nil
        messages.insert(message, at: 0)
        paused = false
    }

    /// Stop: the queue keeps its messages and waits for Resume.
    public mutating func pause() {
        guard !messages.isEmpty else { return }
        paused = true
    }

    /// Resume: a failed message is tried again, and a note a restart left on another (its images were not kept) is
    /// read: the user said go.
    public mutating func resume() {
        paused = false
        for index in messages.indices { messages[index].failure = nil }
    }

    /// The last message, for ↑ in an empty composer.
    public var last: Message? { messages.last }

    // MARK: The tick

    /// What goes now, given the evidence; nil when nothing may. The app types it, then calls `typed` or `failed`.
    /// It also moves the message in flight on: accepted on its record (or, with no transcript to tell, on the agent seen
    /// working, or once `settle` passed), finished with once its turn ended; "No result seen" puts it back first,
    /// paused, when its record never came.
    public mutating func next(_ evidence: Evidence) -> Message? {
        advanceFlight(evidence)
        guard sending == nil, !paused, let first = messages.first else { return nil }
        // A message that says why it did not go waits for the user: the queue shows it paused, with Resume.
        if first.failure != nil {
            paused = true
            return nil
        }
        // Send now, for an agent that takes a prompt while it works: it goes in the turn, and waits there; even in the
        // turn of the one that went before, once that one was accepted.
        let inTurn: Bool = first.urgent && evidence.midTurn
        if let flight, !(inTurn && flight.acceptedAt != nil) { return nil }
        guard evidence.canType, !evidence.asks else { return nil }
        if evidence.busy && !inTurn { return nil }
        sending = first.id
        return first
    }

    /// The message was typed in: it is in flight.
    public mutating func typed(_ id: UUID, evidence: Evidence) {
        guard sending == id, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        sending = nil
        let message = messages.remove(at: index)
        flight = Flight(message: message, sentAt: evidence.now, workingAtSend: evidence.working)
    }

    /// Typing it failed: it stays first, says why, and the queue pauses.
    public mutating func failed(_ id: UUID, reason: String) {
        if sending == id { sending = nil }
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var message = messages.remove(at: index)
        message.failure = reason
        message.urgent = false
        messages.insert(message, at: 0)
        paused = true
    }

    /// Part of it went before typing stopped (images that are in the agent's input now, the text typed before Return):
    /// the images go from the message, and the text typed is kept so the next try types only the rest. `text` is what
    /// that send typed (the rest, on a try after an earlier stop).
    public mutating func partlySent(_ id: UUID, images gone: Int, text: String = "") {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        if gone > 0 { messages[index].images.removeFirst(min(gone, messages[index].images.count)) }
        if !text.isEmpty {
            let before = ImagePaste.ControlVProgress(text: messages[index].typed)
            messages[index].typed = before.then(ImagePaste.ControlVProgress(text: text), of: messages[index].message).text
        }
    }

    /// The program the queue was for ended (the agent quit, a shell took its place): no turn is left to wait for, so
    /// the message in flight is finished with; and what waits is paused, never typed into whatever runs there now.
    public mutating func agentEnded() {
        flight = nil
        if !messages.isEmpty { paused = true }
    }

    /// Words of the "No result seen" failure.
    public static let noResult = "No result seen: the agent did not show this message. It was kept."

    mutating func advanceFlight(_ evidence: Evidence) {
        guard var flight else { return }
        let now = evidence.now
        if !evidence.working { flight.sawIdle = true }
        if evidence.working && (!flight.workingAtSend || flight.sawIdle) { flight.sawWorking = true }
        if flight.acceptedAt == nil {
            let waited = now.timeIntervalSince(flight.sentAt)
            let byRecord = evidence.accepted == true
            // With no transcript (or none expected), the agent working on it, or the settle passing, is the receipt.
            let unseen = evidence.accepted == nil || !flight.message.expectsRecord
            if byRecord || (unseen && (flight.sawWorking || waited >= Self.settle)) {
                flight.acceptedAt = now
            } else if !unseen && waited >= DeliveryLog.noResultAfter && !flight.sawWorking {
                var message = flight.message
                message.failure = Self.noResult
                message.urgent = false
                messages.insert(message, at: 0)
                paused = true
                self.flight = nil
                return
            }
        }
        // Accepted, and its turn over: finished with. A turn the screen never showed is over after the settle.
        if let accepted = flight.acceptedAt, !evidence.busy,
           flight.sawWorking || now.timeIntervalSince(accepted) >= Self.settle {
            self.flight = nil
            return
        }
        self.flight = flight
    }

    // MARK: Words

    /// Its place, from 1, and the count: nil for a message not here.
    public func place(of id: UUID) -> (position: Int, of: Int)? {
        messages.firstIndex { $0.id == id }.map { ($0 + 1, messages.count) }
    }

    /// A row's word: "Queued · 2 of 3", "Sending…", "Next", or "Not sent".
    public func rowWords(_ id: UUID) -> String {
        guard let place = place(of: id), let message = messages.first(where: { $0.id == id }) else { return "" }
        if sending == id { return "Sending\u{2026}" }
        if message.failure != nil { return "Not sent" }
        if message.urgent { return "Sends next" }
        return "Queued" + ChatUsageLine.separator + "\(place.position) of \(place.of)"
    }

    /// What VoiceOver says for a row: "Queued message 2 of 3: the words".
    public func spoken(_ id: UUID) -> String {
        guard let place = place(of: id), let message = messages.first(where: { $0.id == id }) else { return "" }
        var words = "Queued message \(place.position) of \(place.of): \(message.summary)"
        if let failure = message.failure { words += ". Not sent: " + failure }
        return words
    }

    /// The turn row's addition: "2 queued", "2 queued, paused"; nil with none.
    public var countWords: String? {
        guard !messages.isEmpty else { return nil }
        return "\(messages.count) queued" + (paused ? ", paused" : "")
    }

    /// The turn row's count while one is being typed in: the others, "1 queued"; nil when that one is all there is.
    /// The row says "Sent" for the one going, so it is not counted as waiting too.
    public var waitingWords: String? {
        let waiting: Int = messages.filter { $0.id != sending }.count
        guard waiting > 0 else { return nil }
        return "\(waiting) queued" + (paused ? ", paused" : "")
    }

    /// The turn row's words with the count after them: "Working · 2 queued".
    public func withCount(_ words: String) -> String {
        guard let count = countWords else { return words }
        return words.isEmpty ? count : words + ChatUsageLine.separator + count
    }

    // MARK: Kept with the tab

    /// A message as the session file keeps it: its words and comments, and how many images it had (never their bytes).
    public struct Saved: Equatable, Sendable, Codable {
        public var text: String
        public var preamble: String
        public var comments: Int
        public var images: Int

        public init(text: String, preamble: String = "", comments: Int = 0, images: Int = 0) {
            self.text = text
            self.preamble = preamble
            self.comments = comments
            self.images = images
        }
    }

    /// What the session file keeps: each message that holds no secret (as a typed line's check finds one), cut to
    /// `longestSaved`, at most `most`.
    public var saved: [Saved] {
        var out: [Saved] = []
        for message in messages.prefix(Self.most) {
            let words = message.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if ScrollbackText.holdsSecret(typed: words) { continue }
            out.append(Saved(text: String(message.text.prefix(Self.longestSaved)), preamble: String(message.preamble.prefix(Self.longestSaved)),
                             comments: max(0, message.comments), images: max(0, message.images.count)))
        }
        return out
    }

    /// The queue the session file kept, paused: nothing goes on its own after a restart. A message whose images were
    /// not kept says so.
    public static func restored(_ saved: [Saved]) -> MessageQueue {
        let messages: [Message] = saved.prefix(most).map { kept in
            var message = Message(text: String(kept.text.prefix(longestSaved)), preamble: String(kept.preamble.prefix(longestSaved)),
                                  comments: max(0, kept.comments))
            if kept.images > 0 {
                message.failure = kept.images == 1 ? "Its image was not kept across the restart." : "Its \(kept.images) images were not kept across the restart."
            }
            return message
        }
        return MessageQueue(messages: messages, paused: !messages.isEmpty)
    }
}

/// Every tab's queue, by tab id: each its own, made when first used and dropped when the tab closes.
public struct MessageQueueBook: Sendable {
    private var queues: [UUID: MessageQueue] = [:]

    public init() {}

    public subscript(tab: UUID) -> MessageQueue {
        get { queues[tab] ?? MessageQueue() }
        set { queues[tab] = newValue }
    }

    public mutating func forget(_ tab: UUID) { queues[tab] = nil }

    public var tabs: [UUID] { Array(queues.keys) }
}
