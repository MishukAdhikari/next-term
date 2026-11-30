import AppKit
import NextTermCore

/// A tab's message queue (plan 050, multi-message queue): what the composer holds back while the agent is busy, and the
/// tick that sends it, one at a time, on evidence (MessageQueue). It belongs to the tab, not to a view: the chat's
/// composer and the prompt box under the terminal show the same queue, it lives through switches between them and moves
/// with the tab to another window, and the session file keeps its words (never the images' bytes).
///
/// It is looked at when the chat refreshes its state (with the transcript's word on the turn and the receipt), when the
/// window refreshes the tab (its state changed), and on its own half-second tick while it holds anything, so it goes on
/// with the chat hidden or the box closed.
@MainActor
final class ChatQueue {
    /// The queue changed: the rows follow. The object is the tab's id.
    static let changed = Notification.Name("NextTermChatQueueChanged")

    private(set) var queue = MessageQueue() {
        didSet { if queue != oldValue { changedNow() } }
    }
    /// The images' bytes, by chip id, while the tab lives: never written anywhere.
    private var images: [UUID: ChatAttachment] = [:]
    private weak var tab: TerminalTab?
    let tabID: UUID
    /// The message open in a composer for Edit: it doesn't go meanwhile.
    var editing: UUID?
    /// The chat's word on the turn and on the receipt of what went last, and when it said it: only a fresh word counts
    /// (a hidden chat says nothing, and the tab's state is read instead).
    private var chatSaid: (turn: TurnStatus?, asks: Bool, accepted: Bool?, at: Date)?
    /// After a send from the queue: the chat registers the words for their receipt.
    var onSent: ((String) -> Void)?
    private var timer: Timer?
    /// The program in front in the tab while the queue holds anything (its process group): another in its place means
    /// the agent the messages were for ended.
    private var program: pid_t?

    private static var queues: [UUID: ChatQueue] = [:]

    private init(tab: TerminalTab) {
        self.tab = tab
        tabID = tab.id
    }

    static func of(_ tab: TerminalTab) -> ChatQueue {
        if let queue = queues[tab.id] { return queue }
        let queue = ChatQueue(tab: tab)
        queues[tab.id] = queue
        return queue
    }

    static func existing(_ tabID: UUID) -> ChatQueue? { queues[tabID] }

    /// The tab closed.
    static func forget(_ tabID: UUID) {
        queues[tabID]?.timer?.invalidate()
        queues[tabID] = nil
    }

    /// A restored tab's queue, paused: nothing goes on its own after a restart.
    static func restore(_ tab: TerminalTab, _ saved: [MessageQueue.Saved]) {
        guard !saved.isEmpty else { return }
        of(tab).queue = MessageQueue.restored(saved)
    }

    /// What the session file keeps, and what tells a save that it changed.
    static func saved(_ tabID: UUID) -> [MessageQueue.Saved]? {
        guard let saved = queues[tabID]?.queue.saved, !saved.isEmpty else { return nil }
        return saved
    }

    static func signature(_ tabID: UUID) -> [String] {
        guard let queue = queues[tabID]?.queue, !queue.isEmpty else { return [] }
        let head: [String] = [String(queue.paused)]
        let rows: [String] = queue.messages.map { (message: MessageQueue.Message) -> String in
            "\(message.id) \(message.text.hashValue) \(message.images.count)"
        }
        return head + rows
    }

    // MARK: What is known

    /// The agent takes a prompt while it works: Claude Code in a terminal queues one on its own line.
    private var midTurn: Bool {
        guard let tab, !tab.runsAgentSession else { return false }
        return tab.localAgent == .claude
    }

    func evidence(now: Date = Date()) -> MessageQueue.Evidence {
        guard let tab else { return MessageQueue.Evidence(canType: false, now: now) }
        var evidence = MessageQueue.Evidence(working: LiveChatView.agentWorks(tab), asks: tab.askedNow != nil,
                                             canType: MCPControl.canType(tab), midTurn: midTurn, now: now)
        #if DEBUG
        if let forced = Self.asksForTest[tab.id] { evidence.asks = forced }
        #endif
        if let said = chatSaid, now.timeIntervalSince(said.at) < Self.fresh {
            evidence.turn = said.turn
            evidence.asks = evidence.asks || said.asks
            evidence.accepted = said.accepted
        }
        return evidence
    }

    /// How long the chat's word counts: it says it twice a second while it can be seen.
    static let fresh: TimeInterval = 1.5

    #if DEBUG
    /// The self-test's open card, in place of the agent's.
    static var asksForTest: [UUID: Bool] = [:]
    #endif

    /// Whether a message sent now waits in the queue.
    func holds() -> Bool { queue.holds(evidence()) }

    // MARK: The composer

    /// Queues a message; false (the composer keeps it) when the queue is full.
    func enqueue(text: String, preamble: String, comments: Int, attachments: [ChatAttachment]) -> Bool {
        let message = MessageQueue.Message(text: text, preamble: preamble, comments: comments,
                                           images: attachments.map { MessageQueue.Image(id: $0.id, name: $0.name) })
        guard queue.enqueue(message) != nil else { return false }
        for attachment in attachments { images[attachment.id] = attachment }
        pump()
        return true
    }

    /// The composer typed a message straight in: the next one waits for it.
    func wentDirectly(_ text: String) {
        if program == nil, let tab { program = foreground(tab) }
        queue.wentDirectly(MessageQueue.Message(text: text), evidence: evidence())
        startTicking()
    }

    func message(_ id: UUID) -> MessageQueue.Message? { queue.messages.first { $0.id == id } }

    /// The images a message holds, for Edit.
    func attachments(of id: UUID) -> [ChatAttachment] {
        message(id)?.images.compactMap { images[$0.id] } ?? []
    }

    func replace(_ id: UUID, text: String, attachments: [ChatAttachment]) {
        let before: [UUID] = message(id)?.images.map(\.id) ?? []
        for attachment in attachments { images[attachment.id] = attachment }
        queue.replace(id, text: text, images: attachments.map { MessageQueue.Image(id: $0.id, name: $0.name) })
        for gone in before where !attachments.contains(where: { $0.id == gone }) { images[gone] = nil }
        pump()
    }

    func remove(_ id: UUID) {
        guard let message = queue.remove(id) else { return }
        for image in message.images { images[image.id] = nil }
        if editing == id { editing = nil }
        pump()
    }

    func sendNow(_ id: UUID) {
        queue.sendNow(id)
        pump()
    }

    /// Stop (Esc): the queue keeps its messages and waits.
    func pause() { queue.pause() }

    func resume() {
        queue.resume()
        pump()
    }

    // MARK: The tick

    /// The chat's word, then a look.
    func chatSays(turn: TurnStatus?, asks: Bool, accepted: Bool?) {
        chatSaid = (turn, asks, accepted, Date())
        pump()
    }

    /// Lets the next message go when the evidence says it may, and types it.
    func pump() {
        defer { queue.active ? startTicking() : stopTicking() }
        guard let tab, queue.active else {
            program = nil
            return
        }
        if let now = foreground(tab) {
            if let was = program, was != now { queue.agentEnded() }
            program = now
        }
        // The message open for Edit stays until it is saved.
        if let editing, queue.messages.first?.id == editing { return }
        let now = evidence()
        guard let message = queue.next(now) else { return }
        deliver(message, to: tab)
    }

    /// The process group in front in a terminal tab; nil for an agent session, or when it can't be read.
    private func foreground(_ tab: TerminalTab) -> pid_t? {
        guard !tab.runsAgentSession else { return nil }
        let pid: pid_t = tcgetpgrp(tab.view.process.childfd)
        return pid > 0 ? pid : nil
    }

    private func deliver(_ message: MessageQueue.Message, to tab: TerminalTab) {
        // After a send that stopped partway, only what it had not typed yet: nothing in the agent's input goes twice.
        let text: String = message.rest
        let ready: [ChatAttachment] = message.images.compactMap { images[$0.id] }
        guard ready.count == message.images.count else {
            return queue.failed(message.id, reason: "Its images are no longer here. Edit it to add them again, or send it without them.")
        }
        // The chat's last word was about the message before: this one's receipt is not known yet.
        chatSaid?.accepted = message.expectsRecord ? false : nil
        if ready.isEmpty {
            let asked: String? = tab.askedNow
            tab.view.onKeyboard?()
            tab.view.typeText(text)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak tab] in
                guard let self else { return }
                guard let tab, tab.returnAfterTyping(asked: asked) else {
                    return self.queue.failed(message.id, reason: "Typed, not sent: the tab stopped taking input, or the agent asked something first.")
                }
                self.went(message)
            }
        } else {
            let sent: [UUID] = message.images.map(\.id)
            tab.sendComposer(text: text, images: ready.compactMap(\.image), names: ready.map(\.name), partway: { [weak self] went in
                self?.queue.partlySent(message.id, images: went.images, text: went.text)
                for id in sent.prefix(went.images) { self?.images[id] = nil }
            }) { [weak self] note in
                guard let self else { return }
                if let note { return self.queue.failed(message.id, reason: note) }
                for id in sent { self.images[id] = nil }
                self.went(message)
            }
        }
    }

    private func went(_ message: MessageQueue.Message) {
        queue.typed(message.id, evidence: evidence())
        if !message.text.isEmpty { onSent?(message.text) }
        startTicking()
    }

    private func startTicking() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pump() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTicking() {
        timer?.invalidate()
        timer = nil
    }

    private func changedNow() {
        NotificationCenter.default.post(name: Self.changed, object: tabID)
    }
}
