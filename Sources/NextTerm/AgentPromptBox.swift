import AppKit
import NextTermCore

/// A native box under a tab's terminal for writing to the agent (or program) in it (plan 039 U2). It grows from one
/// line to eight, then scrolls. Return sends the text as one paste and then Return, so a prompt of many lines arrives
/// whole; ⇧Return and ⌥Return add a line. Esc in an empty box goes to the terminal (an agent stops on it). ↑ in an empty
/// box brings back what was sent last. Files dropped on it, or pasted from Finder, go in as their paths, quoted, as a
/// drop on the terminal types them; on a server they are copied there first. An image pasted alone, or dropped (a file
/// from Finder, a picture from a browser), becomes a chip over the text and goes with it on Return (plan 050 R37): the
/// tab sends it the way its program takes images (TerminalTab.sendComposer). Review comments made in the window's diffs
/// on files under the tab's folder show as an "N comments" chip and go before the next message's words (plan 050 R39);
/// a click on the chip lists them. "/" at the start opens a menu of the agent's commands (SlashMenu): ↑ ↓ choose, Tab
/// completes, Return sends; a command that opens a screen of the agent's own shows the terminal when sent from the chat.
/// View › Prompt Box shows it for a tab; its key moves the keyboard between it and the terminal.
/// For an agent with a voice input of its own (AgentVoice, plan 050 R38), a mic beside Send starts macOS dictation into
/// the box, so the words can be changed before they go; Next Term records nothing. For a terminal Claude Code tab its
/// menu also hands off to Claude Code's own voice mode.
/// While the agent works and the box holds nothing to send, Send becomes Stop: Esc to the tab, as the agent stops on it.
/// A message sent while the agent is busy waits in the tab's queue (ChatQueue, plan 050): its rows show over the box
/// (`queueView`, placed by the box's host), each with Edit, Send now and Delete, and they go one at a time as turns end.
/// Stop pauses the queue; ↑ in an empty box edits the last queued message (Return saves it in its place, Esc leaves it).
/// Send (or Stop) sits at the box's right edge and the mic just left of it, both centred to the box's height in every
/// state (one line or eight, chips over the text, a narrow pane); the text's column ends before them, so it never
/// runs under either (plan 050, Composer buttons).
final class AgentPromptBox: NSView, NSTextViewDelegate {
    let textView = PromptTextView()
    private let scroll = NSScrollView()
    let send = ComposerButton()
    /// The agent works now (the chat says so): an empty box offers Stop in Send's place.
    var working = false {
        didSet { if working != oldValue { textChanged() } }
    }
    /// Send shows Stop now.
    private(set) var showsStop = false
    /// The mic (plan 050 R38): shown only for an agent that takes voice input.
    let mic = ComposerButton()
    private let buttons = NSStackView()
    /// Dictation was started from the mic and has not ended: the mic shows filled.
    private(set) var dictating = false
    /// What the mic offers for the tab's agent now.
    private(set) var voice = AgentPromptBox.Voice()
    /// "Use Claude Code's Voice": the chat shows the terminal first; with none, the terminal takes the keyboard here.
    var onVoiceHandOff: (() -> Void)?
    private var heightConstraint: NSLayoutConstraint?
    /// The chips, the note and the text, top to bottom; a hidden one takes no room.
    private let column = NSStackView()
    private let strip = NSStackView()
    private let stripScroll = NSScrollView()
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private var noteHide: DispatchWorkItem?
    /// The images to send with the text, in the order they came.
    private(set) var attachments: [ChatAttachment] = []
    /// The window's review comments on files under the tab's folder, before the image chips.
    let reviewChip = ReviewCommentsChip()
    /// Return was pressed while an image was still being prepared: the message goes once all are ready.
    private var sendWhenReady = false
    /// A message with images is on its way (kept, copied to a server): Return waits for it.
    private var sending = false
    /// A ⌃V send stopped partway, and what went: the retry types only the text that follows what was typed (the images
    /// that went are gone from the strip already), and Return goes even when nothing else is left. Cleared once a send
    /// goes, or when the user empties the box.
    private var typedPartway: ImagePaste.ControlVProgress?
    private weak var tab: TerminalTab?
    /// What was sent last, for ↑.
    private var last: String?
    /// The "/" menu.
    let slashMenu = SlashMenu()
    /// An agent session's own commands (ACP), given by the chat view; they replace the list kept for the agent.
    var sessionCommands: (() -> [String])?
    /// After a send: the text, and the command it named when it was one of the menu's.
    var onSent: ((String, ChatCommand?) -> Void)?
    /// Tab with no "/" menu open: true when the chat took it (an open card takes the keyboard, plan 050 R17), else the
    /// box types a tab as before.
    var onTab: (() -> Bool)?
    /// Shift-Tab, or ⌘↑ in an empty box: true when the chat moved the keyboard to its conversation (the chat's composer).
    var onBacktab: (() -> Bool)?
    /// Find, Find Next and Find Previous: true when the chat searched its conversation instead of the box.
    var onFind: ((Any?) -> Bool)?
    /// The user's and the project's commands, read off the main thread, and for which agent and folder.
    private var custom: [ChatCommand] = []
    private var customKey = ""
    private var customRead = Date.distantPast
    private var reading = false
    /// The self-test's commands, in place of the agent's (the self-test runs in release builds too).
    static var commandsForTest: [ChatCommand]?
    /// The tab's queued messages, over the box: its host puts it there (the chat's rows, the pane's box area).
    let queueView = MessageQueueView()
    /// The queued message open in the box for Edit: Return saves it in its place, Esc leaves it as it was.
    private(set) var editing: UUID?

    init(tab: TerminalTab) {
        self.tab = tab
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.font = .systemFont(ofSize: CGFloat(LiveChatView.sizes.body)) // the chat's body size, as ⌘+ and ⌘− set it
        textView.textColor = Theme.system(.text)
        textView.delegate = self
        textView.owner = self
        textView.registerForDraggedTypes([.fileURL, .png, .tiff])
        slashMenu.onPick = { [weak self] in self?.send($0) }
        textView.setAccessibilityLabel("Prompt")
        textView.setAccessibilityRoleDescription("prompt box")

        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        strip.orientation = .horizontal
        strip.spacing = 6
        strip.alignment = .centerY
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.detachesHiddenViews = true
        reviewChip.isHidden = true
        reviewChip.target = self
        reviewChip.action = #selector(showReview)
        strip.addArrangedSubview(reviewChip)
        stripScroll.documentView = strip
        stripScroll.drawsBackground = false
        stripScroll.hasHorizontalScroller = true
        stripScroll.hasVerticalScroller = false
        stripScroll.autohidesScrollers = true
        stripScroll.borderType = .noBorder
        stripScroll.isHidden = true
        stripScroll.translatesAutoresizingMaskIntoConstraints = false
        stripScroll.setAccessibilityLabel("Sent with the message")
        noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noteLabel.textColor = Theme.system(.secondaryLabel)
        noteLabel.isHidden = true
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.detachesHiddenViews = true
        column.translatesAutoresizingMaskIntoConstraints = false
        for view in [stripScroll, noteLabel, scroll] as [NSView] { column.addArrangedSubview(view) }
        addSubview(column)

        send.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "Send")?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        send.isBordered = false
        send.imagePosition = .imageOnly
        send.target = self
        send.action = #selector(sendClicked)
        send.toolTip = "Send (Return)"
        send.setAccessibilityLabel("Send")
        send.translatesAutoresizingMaskIntoConstraints = false
        send.refusesFirstResponder = true

        mic.isBordered = false
        mic.imagePosition = .imageOnly
        mic.target = self
        mic.action = #selector(micClicked)
        mic.translatesAutoresizingMaskIntoConstraints = false
        mic.refusesFirstResponder = true
        mic.isHidden = true
        buttons.orientation = .horizontal
        buttons.spacing = Self.buttonGap
        buttons.alignment = .centerY
        buttons.detachesHiddenViews = true
        buttons.translatesAutoresizingMaskIntoConstraints = false
        // As wide as its buttons: the text's column takes the rest, so Send stays at the right edge.
        buttons.setHuggingPriority(.required, for: .horizontal)
        buttons.addArrangedSubview(mic)
        buttons.addArrangedSubview(send)
        addSubview(buttons)

        let height = scroll.heightAnchor.constraint(equalToConstant: 18)
        heightConstraint = height
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -8),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            scroll.widthAnchor.constraint(equalTo: column.widthAnchor),
            noteLabel.widthAnchor.constraint(equalTo: column.widthAnchor),
            stripScroll.widthAnchor.constraint(equalTo: column.widthAnchor),
            stripScroll.heightAnchor.constraint(equalToConstant: AttachmentChip.height + 4),
            strip.leadingAnchor.constraint(equalTo: stripScroll.contentView.leadingAnchor),
            strip.topAnchor.constraint(equalTo: stripScroll.contentView.topAnchor),
            strip.heightAnchor.constraint(equalToConstant: AttachmentChip.height),
            height,
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.buttonInset),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            send.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            send.heightAnchor.constraint(equalToConstant: Self.buttonSize),
            mic.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            mic.heightAnchor.constraint(equalToConstant: Self.buttonSize),
        ])
        setAccessibilityElement(false)
        NotificationCenter.default.addObserver(self, selector: #selector(reviewChanged(_:)), name: ReviewDraft.changed, object: nil)
        // An agent's version, once looked for, may bring the mic.
        NotificationCenter.default.addObserver(self, selector: #selector(versionsChanged), name: AgentCLIManager.changed, object: nil)
        queueView.onEdit = { [weak self] in self?.edit($0) }
        queueView.onDelete = { [weak self] id in
            guard let self, let tab = self.tab else { return }
            if self.editing == id { self.leaveEdit(clear: true) }
            ChatQueue.of(tab).remove(id)
        }
        queueView.onSendNow = { [weak self] id in
            guard let self, let tab = self.tab else { return }
            if self.editing == id { self.saveEdit() }
            ChatQueue.of(tab).sendNow(id)
        }
        queueView.onResume = { [weak self] in
            guard let tab = self?.tab else { return }
            ChatQueue.of(tab).resume()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(queueChanged(_:)), name: ChatQueue.changed, object: nil)
        refreshPlaceholder()
        textChanged()
        refreshQueue()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Send's and the mic's side, the gap between them, and Send's from the box's right edge.
    static let buttonSize: CGFloat = 22
    static let buttonGap: CGFloat = 4
    static let buttonInset: CGFloat = 8

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshReview()
    }

    /// "Message Claude Code", or "Type a command" with no agent in the tab.
    func refreshPlaceholder() {
        // An agent session (nxtrm agent) names its own agent, as its chat does (plan 047).
        let session = tab.flatMap { AgentSessionSocket.reports[$0.id]?.agent }.flatMap { $0.isEmpty ? nil : $0 }
        let words = tab?.localAgent.map { "Message \($0.name)" } ?? session.map { "Message \($0)" } ?? "Type to the terminal"
        let placeholder = words + " · Return sends, ⇧Return adds a line"
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
            textView.setAccessibilityHelp(placeholder)
        }
        refreshReview() // the tab may be in another folder now
        refreshVoice() // or run another agent
    }

    // MARK: voice

    /// What the mic offers: shown for an agent that takes voice input, and with the hand-off to its own voice mode.
    struct Voice: Equatable {
        var shown = false
        var handOff = false
    }

    /// The tab's agent and its version: an agent session's as it reports them, else the agent running here and the
    /// version along PATH (as list_agent_clis has it).
    private func currentVoice() -> Voice {
        guard let tab else { return Voice() }
        if tab.runsAgentSession, let report = AgentSessionSocket.reports[tab.id] {
            return Voice(shown: AgentVoice.supports(agent: report.agentID, version: report.version, audio: report.audio), handOff: false)
        }
        guard let agent = tab.localAgent else { return Voice() }
        let id: String = agent.rawValue
        // Only an agent with voice is looked for along PATH.
        guard AgentVoice.minimums[id] != nil else { return Voice() }
        let version: String? = AgentCLIManager.shared.installedVersion(id)
        let ssh: Bool = tab.programsInFront.contains { ($0 as NSString).lastPathComponent == "ssh" }
        return Voice(shown: AgentVoice.supports(agent: id, version: version),
                     handOff: AgentVoice.canHandOff(agent: id, version: version, remote: tab.remote != nil || ssh, session: false))
    }

    @objc private func versionsChanged() { refreshVoice() }

    /// Shows or hides the mic for the tab's agent, and enables it while the box can type into the tab.
    func refreshVoice() {
        let now = currentVoice()
        if now != voice {
            voice = now
            mic.isHidden = !now.shown
            mic.menu = now.handOff ? voiceMenu() : nil
            if !now.shown, dictating { endDictation() }
        }
        let editable: Bool = tab.map { MCPControl.canType($0) } ?? false
        if mic.isEnabled != editable { mic.isEnabled = editable }
        refreshMic(editable: editable)
    }

    /// What the mic last showed: it is set again only when that changes, not on every update of the chat.
    private var shownMic: (dictating: Bool, editable: Bool, handOff: Bool)?

    private func refreshMic(editable: Bool) {
        if let shown = shownMic, shown == (dictating, editable, voice.handOff) { return }
        shownMic = (dictating, editable, voice.handOff)
        let symbol = dictating ? "mic.fill" : "mic"
        let label = dictating ? "Stop dictation" : "Start dictation"
        mic.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        mic.contentTintColor = !editable ? Theme.system(.tertiaryLabel) : (dictating ? Theme.system(.accent) : Theme.system(.secondaryLabel))
        mic.setAccessibilityLabel(label)
        if !editable {
            mic.toolTip = "Dictation is off: the tab can\u{2019}t take typing now"
            mic.setAccessibilityHelp(mic.toolTip)
        } else if voice.handOff {
            mic.toolTip = (dictating ? "Stop dictation" : "Dictate into the message") + " \u{00B7} Control-click to use Claude Code\u{2019}s own voice"
            mic.setAccessibilityHelp("Dictated words go in the message, for you to change before sending. More options in its menu.")
        } else {
            mic.toolTip = dictating ? "Stop dictation" : "Dictate into the message"
            mic.setAccessibilityHelp("Dictated words go in the message, for you to change before sending.")
        }
    }

    private func voiceMenu() -> NSMenu {
        let menu = NSMenu()
        let dictate = NSMenuItem(title: "Dictate into the Message", action: #selector(micClicked), keyEquivalent: "")
        dictate.target = self
        menu.addItem(dictate)
        let handOff = NSMenuItem(title: AgentVoice.handOffTitle, action: #selector(handOffClicked), keyEquivalent: "")
        handOff.target = self
        handOff.toolTip = AgentVoice.handOffHint
        menu.addItem(handOff)
        return menu
    }

    /// The mic: dictation starts in the box, or ends when it runs.
    @objc private func micClicked() {
        guard let tab, MCPControl.canType(tab) else { return NSSound.beep() }
        dictating ? endDictation() : startDictation()
    }

    /// The box takes the keyboard and macOS dictation starts there; the words land in the box.
    func startDictation() {
        guard let window else { return }
        if window.firstResponder !== textView { window.makeFirstResponder(textView) }
        textView.startDictation()
        dictating = true
        refreshMic(editable: true)
    }

    /// Ends dictation started from the mic: a second click, Esc, or the keyboard leaving the box.
    func endDictation(tellSystem: Bool = true) {
        guard dictating else { return }
        dictating = false
        if tellSystem { textView.stopDictation() }
        refreshMic(editable: tab.map { MCPControl.canType($0) } ?? false)
    }

    /// "Use Claude Code's Voice": the terminal takes the keyboard, with the key to hold.
    @objc private func handOffClicked() {
        endDictation()
        if let onVoiceHandOff { return onVoiceHandOff() }
        guard let tab else { return }
        window?.makeFirstResponder(tab.view)
        tab.view.showNote(AgentVoice.handOffHint)
    }

    // MARK: sending

    /// Send, or Stop while the agent works and the box is empty: Esc to the tab, as the agent stops on it.
    @objc private func sendClicked() {
        if showsStop { return escape() }
        submit()
    }

    /// Return: the text as one paste, then Return a moment later (as `send_to_tab` does), and the box empties. With
    /// images, it waits until every chip is ready, then the tab sends them and the text as one prompt; a send that
    /// fails keeps the text and the chips, and says why.
    /// Review comments in the chip go first, as the diff's Send words them, and are cleared only once the message went.
    func submit() {
        endDictation()
        let text = textView.string
        if editing != nil { return saveEdit() }
        // The agent busy, or others waiting: the message waits its turn in the queue (a send that stopped partway goes on).
        if typedPartway == nil, let tab, ChatQueue.of(tab).holds() { return enqueue(text) }
        if !attachments.isEmpty || typedPartway != nil { return submitWithImages(text) }
        guard let tab, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, MCPControl.canType(tab) else { return }
        let review: [ReviewComment] = reviewToSend(with: text)
        let asked: String? = tab.askedNow
        tab.view.onKeyboard?() // the user's own input, as a key in the terminal is
        tab.view.typeText(ReviewComments.message(review, text: text, relativeTo: canonicalPath(tab.directory)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak tab] in
            tab?.returnAfterTyping(asked: asked)
        }
        last = text
        textView.string = ""
        textChanged()
        reviewSent(review)
        ChatQueue.of(tab).wentDirectly(text)
        onSent?(text, command(in: text))
    }

    // MARK: the queue

    /// Puts the message in the tab's queue, with its images and the review comments it carries, and empties the box.
    /// Images still being prepared: it waits for them, as a send does.
    private func enqueue(_ text: String) {
        guard let tab else { return }
        let hasWords: Bool = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasWords || !attachments.isEmpty else { return }
        guard attachments.allSatisfy(\.isReady) else {
            sendWhenReady = true
            return showNote("Queuing once the images are ready\u{2026}")
        }
        sendWhenReady = false
        let review: [ReviewComment] = reviewToSend(with: text)
        let preamble: String = review.isEmpty ? "" : ReviewComments.message(review, text: "", relativeTo: canonicalPath(tab.directory))
        guard ChatQueue.of(tab).enqueue(text: text, preamble: preamble, comments: review.count, attachments: attachments) else {
            return showNote("Up to \(MessageQueue.most) messages wait in the queue. Send or delete one first.")
        }
        last = text
        attachments = []
        rebuildStrip()
        textView.string = ""
        textChanged()
        reviewSent(review)
    }

    /// Edit: the queued message comes into the box, its images as chips; Return saves it in its place. A draft in the
    /// box stays: it is never lost to an edit.
    func edit(_ id: UUID) {
        guard let tab, let message = ChatQueue.of(tab).message(id) else { return }
        if editing == id {
            window?.makeFirstResponder(textView)
            return
        }
        // Being typed into the agent now: it is no longer the queue's to change.
        if ChatQueue.of(tab).queue.sending == id { return showNote("This message is being sent now.") }
        if editing != nil { saveEdit() }
        let draft: Bool = !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        if draft { return showNote("Send or clear the message in the box first, then edit the queued one.") }
        let queue = ChatQueue.of(tab)
        editing = id
        queue.editing = id
        attachments = queue.attachments(of: id)
        rebuildStrip()
        textView.string = message.text
        textView.setSelectedRange(NSRange(location: (message.text as NSString).length, length: 0))
        textChanged()
        refreshQueue()
        let place = queue.queue.place(of: id).map { " \($0.position) of \($0.of)" } ?? ""
        showNote("Editing queued message\(place) \u{00B7} Return saves it, Esc leaves it as it was")
        window?.makeFirstResponder(textView)
    }

    /// Return while editing: the words and chips go back in the message's place; emptied, it is deleted.
    private func saveEdit() {
        guard let tab, let id = editing else { return }
        let queue = ChatQueue.of(tab)
        let empty: Bool = textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
        let text: String = textView.string
        let kept: [ChatAttachment] = attachments.filter(\.isReady)
        leaveEdit(clear: true)
        if empty, queue.message(id)?.comments == 0 { return queue.remove(id) }
        queue.replace(id, text: text, attachments: kept)
    }

    /// Leaves the edit: the box empties (the message keeps what it had unless saved).
    private func leaveEdit(clear: Bool) {
        guard let tab else { return }
        editing = nil
        ChatQueue.of(tab).editing = nil
        if clear {
            attachments = []
            rebuildStrip()
            textView.string = ""
            textChanged()
        }
        hideNote()
        refreshQueue()
        ChatQueue.of(tab).pump()
    }

    /// Esc while editing.
    fileprivate func cancelEdit() -> Bool {
        guard editing != nil else { return false }
        leaveEdit(clear: true)
        return true
    }

    /// ↑ in an empty box: the last queued message, else what was sent last.
    fileprivate func editLastQueued() -> Bool {
        guard let tab, editing == nil, let last = ChatQueue.existing(tab.id)?.queue.last else { return false }
        edit(last.id)
        return true
    }

    @objc private func queueChanged(_ notification: Notification) {
        guard let id = notification.object as? UUID, id == tab?.id else { return }
        // Deleted, or sent, while open for Edit: the box lets it go.
        // Deleted elsewhere (the chat's composer or the box under the terminal) or put back after a failure under a
        // new place: the words stay in the box as a new message, and the box says so.
        if let editing, ChatQueue.existing(id)?.message(editing) == nil {
            self.editing = nil
            if let queue = ChatQueue.existing(id), queue.editing == editing { queue.editing = nil }
            showNote("That queued message is gone from the queue; your words stay here as a new message.")
        }
        refreshQueue()
    }

    /// The rows follow the queue.
    func refreshQueue() {
        guard let tab else { return }
        let queue: MessageQueue = ChatQueue.existing(tab.id)?.queue ?? MessageQueue()
        queueView.show(queue, editing: editing)
        textChanged()
    }

    private func submitWithImages(_ text: String) {
        guard let tab, !sending, MCPControl.canType(tab) else { return }
        guard attachments.allSatisfy(\.isReady) else {
            sendWhenReady = true
            return showNote("Sending once the images are ready\u{2026}")
        }
        sendWhenReady = false
        sending = true
        let sent: [UUID] = attachments.map(\.id)
        let images: [ChatImage] = attachments.compactMap(\.image)
        let names: [String] = attachments.filter(\.isReady).map(\.name)
        let review: [ReviewComment] = reviewToSend(with: text)
        let message: String = ReviewComments.message(review, text: text, relativeTo: canonicalPath(tab.directory))
        // After a send that stopped partway, only what it had not typed yet.
        let before: ImagePaste.ControlVProgress = typedPartway ?? ImagePaste.ControlVProgress()
        let rest: String = before.remainingText(message)
        textChanged()
        tab.sendComposer(text: rest, images: images, names: names, partway: { [weak self] went in
            // The images that went are in the agent's input: their chips go, so a retry sends only the others.
            guard let self else { return }
            let gone: [UUID] = Array(sent.prefix(went.images))
            self.attachments.removeAll { gone.contains($0.id) }
            self.rebuildStrip()
            let all: ImagePaste.ControlVProgress = before.then(went, of: message)
            self.typedPartway = all.isEmpty ? nil : all
        }) { [weak self] note in
            guard let self else { return }
            self.sending = false
            if let note {
                self.textChanged()
                return self.showNote(note)
            }
            self.typedPartway = nil
            self.hideNote()
            self.last = text
            self.attachments.removeAll { sent.contains($0.id) }
            self.rebuildStrip()
            // Only what was sent goes: words typed meanwhile stay.
            if self.textView.string == text { self.textView.string = "" }
            self.textChanged()
            self.reviewSent(review)
            // In flight, as a message typed straight in is: the next one waits for it.
            if let tab = self.tab { ChatQueue.of(tab).wentDirectly(text) }
            self.onSent?(text, self.command(in: text))
        }
    }

    // MARK: images

    /// Image data pasted or dropped (a browser's picture): a chip, prepared off the main thread.
    func attach(data: Data, name: String? = nil) {
        attach(name: name ?? ChatAttachment.pastedName) { data }
    }

    /// Image files dropped from Finder: a chip each, read and prepared off the main thread.
    func attach(files: [String]) {
        for path in files {
            attach(name: (path as NSString).lastPathComponent, file: path) { try? Data(contentsOf: URL(fileURLWithPath: path)) }
        }
    }

    private func attach(name: String, file: String? = nil, load: @escaping @Sendable () -> Data?) {
        if let refusal = ChatAttachment.refusalForMore(holding: attachments.count) { return showNote(refusal) }
        let attachment = ChatAttachment(name: name)
        attachments.append(attachment)
        rebuildStrip()
        textChanged()
        let id = attachment.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let prepared: Result<ChatImage, ChatImagePrep.Refusal> = load().map { ChatImagePrep.prepare($0, name: file ?? name) }
                ?? .failure(ChatImagePrep.Refusal("\u{201C}\(name)\u{201D} could not be read. It was left out."))
            DispatchQueue.main.async { self?.prepared(id, prepared) }
        }
    }

    private func prepared(_ id: UUID, _ result: Result<ChatImage, ChatImagePrep.Refusal>) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return } // removed meanwhile
        switch result {
        case .failure(let refusal):
            attachments.remove(at: index)
            showNote(refusal.note)
        case .success(let image):
            attachments[index].state = .ready(image)
        }
        rebuildStrip()
        textChanged()
        if sendWhenReady, attachments.allSatisfy(\.isReady) {
            sendWhenReady = false
            if !attachments.isEmpty || !textView.string.isEmpty { submit() }
        }
    }

    /// The chip's ✕.
    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        rebuildStrip()
        textChanged()
        if sendWhenReady, attachments.allSatisfy(\.isReady) {
            sendWhenReady = false
            submit()
        }
    }

    private func rebuildStrip() {
        let kept: [UUID: AttachmentChip] = Dictionary(uniqueKeysWithValues: strip.arrangedSubviews.compactMap { $0 as? AttachmentChip }.map { ($0.id, $0) })
        for view in strip.arrangedSubviews where view is AttachmentChip { strip.removeArrangedSubview(view); view.removeFromSuperview() }
        for attachment in attachments {
            let chip = kept[attachment.id] ?? AttachmentChip(attachment.id) { [weak self] in self?.removeAttachment($0) }
            chip.show(attachment)
            strip.addArrangedSubview(chip)
        }
        stripScroll.isHidden = attachments.isEmpty && reviewChip.isHidden
        fitHeight()
    }

    // MARK: review comments

    /// The window's draft review, when it has one.
    private var draft: ReviewDraft? { ReviewDraft.existing(window) }

    /// The comments the chip counts: the draft's on files under the tab's folder.
    var reviewComments: [ReviewComment] {
        guard let tab, let draft else { return [] }
        return ReviewComments.under(canonicalPath(tab.directory), draft.comments)
    }

    /// The comments a message of `text` carries, looked for again in their files: none for a command.
    private func reviewToSend(with text: String) -> [ReviewComment] {
        guard let tab, let draft, ReviewComments.carries(text) else { return [] }
        return draft.comments(under: canonicalPath(tab.directory))
    }

    /// The message went: the comments it carried go from the draft (the chip follows its notification).
    private func reviewSent(_ review: [ReviewComment]) {
        guard !review.isEmpty else { return }
        draft?.sent(review)
    }

    @objc private func reviewChanged(_ notification: Notification) {
        guard let changed = notification.object as? NSWindow, changed === window else { return }
        refreshReview()
    }

    private func refreshReview() {
        let count: Int = reviewComments.count
        reviewChip.show(count: count)
        let hidden: Bool = count == 0
        guard reviewChip.isHidden != hidden || stripScroll.isHidden != (attachments.isEmpty && hidden) else { return }
        reviewChip.isHidden = hidden
        stripScroll.isHidden = attachments.isEmpty && hidden
        fitHeight()
    }

    /// The chip's click: the review's own list, with Edit, Delete, Send and Discard.
    @objc private func showReview() {
        guard let draft, !draft.comments.isEmpty else { return NSSound.beep() }
        draft.reanchor()
        ReviewList.show(draft: draft, anchor: reviewChip)
    }

    /// A line over the text for a few seconds: why an image was left out, or a send did not go.
    func showNote(_ text: String) {
        noteHide?.cancel()
        noteLabel.stringValue = text
        noteLabel.isHidden = false
        NSAccessibility.post(element: noteLabel, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let hide = DispatchWorkItem { [weak self] in self?.hideNote() }
        noteHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: hide)
    }

    private func hideNote() {
        noteHide?.cancel()
        noteHide = nil
        noteLabel.isHidden = true
    }

    /// The note shown now, for the self-test.
    var note: String? { noteLabel.isHidden ? nil : noteLabel.stringValue }

    /// What a drop (or the self-test's board) holds, taken in: image files as chips, other files as their paths, a
    /// browser's picture as a chip. False when it held none of these.
    func takeDrop(from board: NSPasteboard) -> Bool {
        let paths: [String] = ((board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []).map(\.path)
        if !paths.isEmpty {
            let images: [String] = paths.filter(ChatAttachment.isImageFile)
            let others: [String] = paths.filter { !ChatAttachment.isImageFile($0) }
            attach(files: images)
            if !others.isEmpty { _ = insert(files: others) }
            return true
        }
        guard let data = NextTermView.clipboardImage(board) else { return false }
        attach(data: data)
        return true
    }

    // MARK: the "/" menu

    /// The commands the menu offers for this tab now.
    func commands() -> [ChatCommand] {
        if let test = Self.commandsForTest { return test }
        if let names = sessionCommands?(), !names.isEmpty { return ChatCommands.session(names) }
        guard let agent = tab?.localAgent else { return [] }
        readCustom(agent)
        return ChatCommands.builtIn(for: agent) + custom
    }

    /// Reads the user's and the project's commands again, off the main thread, when the agent or folder changed or
    /// half a minute passed; the menu updates once they are in.
    private func readCustom(_ agent: AgentKind) {
        let folder = tab?.directory, home = NSHomeDirectory()
        let key = agent.rawValue + "|" + (folder ?? "")
        guard !reading, key != customKey || Date().timeIntervalSince(customRead) > 30 else { return }
        reading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = ChatCommands.custom(for: agent, folder: folder, home: home)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                self.customRead = Date()
                let changed = self.customKey != key || self.custom != found
                self.customKey = key
                self.custom = found
                if changed { self.updateMenu() }
            }
        }
    }

    /// The command `text` names, when it is one of the menu's: "/compact keep the tests" names compact.
    private func command(in text: String) -> ChatCommand? {
        guard text.hasPrefix("/") else { return nil }
        let name = text.dropFirst().prefix { !$0.isWhitespace }
        return name.isEmpty ? nil : commands().first { $0.name == name }
    }

    private func updateMenu() {
        guard window?.firstResponder === textView, let typed = ChatCommands.typed(textView.string) else { return slashMenu.hide() }
        slashMenu.show(ChatCommands.matches(commands(), typed: typed), above: self)
    }

    /// Return on a chosen command, or a click: it is sent as it is named.
    fileprivate func send(_ command: ChatCommand) {
        slashMenu.hide()
        textView.string = "/" + command.name
        submit()
    }

    /// Tab: the name in full and a space, for what follows it.
    fileprivate func complete(_ command: ChatCommand) {
        textView.string = "/" + command.name + " "
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textChanged()
    }

    /// Esc in an empty box: the terminal gets it.
    fileprivate func escape() {
        guard let tab, MCPControl.canType(tab) else { return }
        // Stop keeps the queue and pauses it: nothing goes on its own after the user stopped the agent.
        ChatQueue.existing(tab.id)?.pause()
        tab.view.send(txt: "\u{1b}")
    }

    fileprivate func recall() -> String? { last }

    /// Moves the keyboard to the terminal.
    func giveKeyboardToTerminal() {
        guard let tab else { return }
        window?.makeFirstResponder(tab.view)
    }

    // MARK: drops and pastes

    /// Files from a drop or from Finder's copy: their paths, quoted, where the cursor is; on a server the files are
    /// copied there first and typed into the terminal (the box can't hold a path that doesn't exist yet).
    fileprivate func insert(files: [String]) -> Bool {
        guard let tab, !files.isEmpty else { return false }
        if let remote = tab.view.onRemoteDrop {
            remote(files.map { URL(fileURLWithPath: $0) })
            return true
        }
        let text = files.map(ShellQuote.quote).joined(separator: " ") + " "
        textView.insertText(text, replacementRange: textView.selectedRange())
        return true
    }

    /// An image pasted alone: a chip, sent with the text (⌃V moves from paste time to send time, plan 050).
    fileprivate func pasteImage(_ board: NSPasteboard) {
        guard let data = NextTermView.clipboardImage(board) else { return }
        attach(data: data)
    }

    // MARK: size

    func textDidChange(_ notification: Notification) {
        // Emptied by the user: a message that stopped partway is given up, and the next one goes whole.
        if textView.string.isEmpty { typedPartway = nil }
        textChanged()
    }

    private func textChanged() {
        fitHeight()
        updateMenu()
        let typed: Bool = !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        let ready: Bool = typed && !sending
        let stop: Bool = working && !typed && !sending
        if stop != showsStop || send.image == nil {
            showsStop = stop
            let label: String = stop ? "Stop" : "Send"
            send.image = NSImage(systemSymbolName: stop ? "stop.circle.fill" : "arrow.up.circle.fill", accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
            send.setAccessibilityLabel(label)
        }
        // A message sent now would wait in the queue: Send says so, and still reads "Send".
        let queues: Bool = !stop && (tab.flatMap { ChatQueue.existing($0.id) }.map { $0.holds() } ?? working)
        let tip: String = stop ? "Stop (Esc)" : (queues ? "Add to the queue (Return): it goes when the agent\u{2019}s turn ends" : "Send (Return)")
        if send.toolTip != tip { send.toolTip = tip }
        send.isEnabled = ready || stop
        send.contentTintColor = stop ? Theme.system(.label) : (ready ? Theme.system(.accent) : Theme.system(.tertiaryLabel))
        textView.needsDisplay = true
    }

    /// ⌘+ and ⌘−: the chat's body size, the box as tall as its lines.
    func applyTextSize(_ size: CGFloat) {
        guard textView.font?.pointSize != size else { return }
        let font = NSFont.systemFont(ofSize: size)
        textView.font = font
        textView.typingAttributes[.font] = font
        fitHeight()
        needsDisplay = true
    }

    /// One to eight lines tall, then the box scrolls.
    private func fitHeight() {
        guard let layout = textView.layoutManager, let container = textView.textContainer, let font = textView.font else { return }
        layout.ensureLayout(for: container)
        let line = layout.defaultLineHeight(for: font)
        let used = max(layout.usedRect(for: container).height, line)
        let height = min(used, line * 8).rounded(.up)
        if heightConstraint?.constant != height { heightConstraint?.constant = height }
        scroll.hasVerticalScroller = used > line * 8
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        Theme.system(.label).withAlphaComponent(0.05).setFill()
        path.fill()
        let focused = window?.firstResponder === textView && window?.isKeyWindow == true
        (focused ? Theme.system(.focusRing).withAlphaComponent(0.6) : Theme.system(.separator)).setStroke()
        path.lineWidth = focused ? 1.5 : 1
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textView)
    }

    /// For the self-test.
    var text: String {
        get { textView.string }
        set { textView.string = newValue; textChanged() }
    }
}

/// Send and the mic: their frame is their square, with no alignment insets from the symbol, so the symbol drawn centred
/// in it is centred where the constraints put the button.
final class ComposerButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
}

/// The prompt box's text view: Return, Esc and ↑ as `AgentPromptBox` describes, file drops and Finder pastes as paths,
/// an image pasted alone to the program, and the placeholder drawn while empty.
final class PromptTextView: NSTextView {
    weak var owner: AgentPromptBox?
    var placeholder = "" {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }

    override func becomeFirstResponder() -> Bool {
        let made = super.becomeFirstResponder()
        owner?.needsDisplay = true
        owner?.refreshPlaceholder()
        return made
    }

    #if DEBUG
    /// The self-test's stand-in for macOS dictation: the action it would send, in place of sending it.
    static var dictationForTest: ((Selector) -> Void)?
    #endif

    /// macOS dictation, into this view (it has the keyboard): the action Edit › Start Dictation sends.
    func startDictation() { dictation(Selector(("startDictation:"))) }

    func stopDictation() { dictation(Selector(("stopDictation:"))) }

    private func dictation(_ action: Selector) {
        #if DEBUG
        if let test = Self.dictationForTest { return test(action) }
        #endif
        NSApp.sendAction(action, to: nil, from: self)
    }

    override func resignFirstResponder() -> Bool {
        let made = super.resignFirstResponder()
        // The system ends dictation as the keyboard leaves.
        if made { owner?.endDictation(tellSystem: false) }
        if made { owner?.slashMenu.hide() }
        owner?.needsDisplay = true
        return made
    }

    override func doCommand(by selector: Selector) {
        if let menu = owner?.slashMenu, menu.isShown, let chosen = menu.current {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            switch selector {
            case #selector(moveUp(_:)): return menu.move(-1)
            case #selector(moveDown(_:)): return menu.move(1)
            case #selector(insertTab(_:)): return owner?.complete(chosen) ?? ()
            case #selector(insertNewline(_:)) where !flags.contains(.shift) && !flags.contains(.option): return owner?.send(chosen) ?? ()
            case #selector(cancelOperation(_:)): return menu.hide()
            default: break
            }
        }
        switch selector {
        case #selector(insertTab(_:)) where owner?.onTab?() == true:
            return
        case #selector(insertBacktab(_:)) where owner?.onBacktab?() == true:
            return
        case #selector(insertNewline(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) { return insertNewlineIgnoringFieldEditor(nil) }
            owner?.submit()
        case #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)):
            insertNewlineIgnoringFieldEditor(nil)
        case #selector(cancelOperation(_:)):
            escapePressed()
        case #selector(moveUp(_:)) where string.isEmpty && owner?.editLastQueued() == true:
            return
        case #selector(moveUp(_:)):
            if string.isEmpty, let last = owner?.recall(), !last.isEmpty {
                string = last
                setSelectedRange(NSRange(location: (last as NSString).length, length: 0))
                didChangeText()
            } else {
                super.doCommand(by: selector)
            }
        default:
            super.doCommand(by: selector)
        }
    }

    /// ⌘↑ in an empty box: the chat's conversation, as ⇧⇥ (a ⌘ key comes here before the menus and the text system).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, string.isEmpty, event.keyCode == 126,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, owner?.onBacktab?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// In the chat, Find (⌘F), Find Next and Find Previous search the conversation, not the message being typed.
    override func performFindPanelAction(_ sender: Any?) {
        if Self.searchesConversation(sender), owner?.onFind?(sender) == true { return }
        super.performFindPanelAction(sender)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performFindPanelAction(_:)), Self.searchesConversation(item), owner?.onFind != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    /// Find, Find Next or Find Previous (not Use Selection for Find, which takes the box's own selection).
    private static func searchesConversation(_ sender: Any?) -> Bool {
        let tag: Int = (sender as? NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag ?? 0
        return [NSFindPanelAction.showFindPanel, .next, .previous].map { Int($0.rawValue) }.contains(tag)
    }

    override func cancelOperation(_ sender: Any?) {
        if let menu = owner?.slashMenu, menu.isShown { return menu.hide() }
        escapePressed()
    }

    /// Esc: an empty box sends it to the terminal (an agent stops on it); else the text's selection goes, as Esc does.
    private func escapePressed() {
        if owner?.dictating == true { return owner?.endDictation() ?? () }
        if owner?.cancelEdit() == true { return }
        if string.isEmpty { owner?.escape() } else { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
    }

    // A drop of files: their paths.
    private func files(_ board: NSPasteboard) -> [String] {
        ((board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []).map(\.path)
    }

    /// Files, or a picture (a browser's drag gives TIFF or PNG data): the box takes them itself.
    private func takes(_ board: NSPasteboard) -> Bool {
        !files(board).isEmpty || board.availableType(from: [.png, .tiff]) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        takes(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        takes(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard takes(sender.draggingPasteboard) else { return super.performDragOperation(sender) }
        window?.makeFirstResponder(self)
        return owner?.takeDrop(from: sender.draggingPasteboard) ?? false
    }

    /// ⌘V: Finder's files as paths, an image alone as a chip, text as text.
    override func paste(_ sender: Any?) {
        let board: NSPasteboard = NextTermView.pasteboard
        let paths = files(board)
        let text = board.string(forType: .string)
        switch PasteContent.choose(files: paths, text: text, image: board.availableType(from: [.png, .tiff]) != nil) {
        case .files: _ = owner?.insert(files: paths)
        case .image: owner?.pasteImage(board)
        case .text: pasteAsPlainText(sender)
        case .nothing: return
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty, let font else { return }
        let text = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: Theme.system(.placeholder)])
        let origin = textContainerOrigin
        text.draw(with: NSRect(x: origin.x, y: origin.y, width: bounds.width - origin.x, height: bounds.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The composer's "N comments" chip (plan 050 R39): the review comments that go with the next message.
final class ReviewCommentsChip: NSButton {
    private(set) var count = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        imagePosition = .imageLeading
        contentTintColor = Theme.system(.secondaryLabel)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: AttachmentChip.height).isActive = true
        toolTip = "Review comments on files in this folder. They go before your next message; click to see or change them."
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 110, height: AttachmentChip.height)) }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// "1 comment", "2 comments".
    var words: String { count == 1 ? "1 comment" : "\(count) comments" }

    func show(count: Int) {
        guard count != self.count || attributedTitle.length == 0 else { return }
        self.count = count
        attributedTitle = NSAttributedString(string: " " + words, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium), .foregroundColor: Theme.system(.text),
        ])
        setAccessibilityLabel(count == 1 ? "1 review comment to send" : "\(count) review comments to send")
        setAccessibilityHelp("Shows the comments")
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 16, height: AttachmentChip.height)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.system(.label).withAlphaComponent(0.05).setFill()
        path.fill()
        Theme.system(.separator).setStroke()
        path.lineWidth = 1
        path.stroke()
        super.draw(dirtyRect)
    }
}

/// One image in the composer's strip: its thumbnail (a spinner until it is ready), name, size and a remove button.
final class AttachmentChip: NSView {
    static let height: CGFloat = 32
    let id: UUID
    private let thumbnail = NSImageView()
    private let spinner = NSProgressIndicator()
    private let name = NSTextField(labelWithString: "")
    private let size = NSTextField(labelWithString: "")
    private let remove = NSButton()
    private let onRemove: (UUID) -> Void
    private var shownReady = false

    init(_ id: UUID, onRemove: @escaping (UUID) -> Void) {
        self.id = id
        self.onRemove = onRemove
        super.init(frame: NSRect(x: 0, y: 0, width: 160, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 7
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.masksToBounds = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        name.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        name.textColor = Theme.system(.text)
        name.lineBreakMode = .byTruncatingMiddle
        size.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
        size.textColor = Theme.system(.secondaryLabel)
        remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")
        remove.isBordered = false
        remove.imagePosition = .imageOnly
        remove.contentTintColor = Theme.system(.secondaryLabel)
        remove.target = self
        remove.action = #selector(removeClicked)
        remove.refusesFirstResponder = true
        for view in [thumbnail, spinner, name, size, remove] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: 24),
            thumbnail.heightAnchor.constraint(equalToConstant: 24),
            spinner.centerXAnchor.constraint(equalTo: thumbnail.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: thumbnail.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 6),
            name.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 140),
            size.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            size.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            remove.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 4),
            remove.leadingAnchor.constraint(greaterThanOrEqualTo: size.trailingAnchor, constant: 4),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            remove.centerYAnchor.constraint(equalTo: centerYAnchor),
            remove.widthAnchor.constraint(equalToConstant: 16),
            remove.heightAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Whether the chip shows a ready image (its thumbnail), for the self-test.
    var isReady: Bool { shownReady }

    func show(_ attachment: ChatAttachment) {
        name.stringValue = attachment.name
        remove.setAccessibilityLabel("Remove \(attachment.name)")
        remove.toolTip = "Remove"
        if let image = attachment.image {
            if !shownReady { thumbnail.image = NSImage(data: image.data) }
            shownReady = true
            spinner.stopAnimation(nil)
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(image.data.count), countStyle: .file)
            size.stringValue = bytes
            toolTip = "\(attachment.name) · \(image.width)×\(image.height) · \(bytes)"
            setAccessibilityLabel("Image \(attachment.name), \(bytes)")
        } else {
            shownReady = false
            thumbnail.image = nil
            spinner.startAnimation(nil)
            size.stringValue = "Preparing\u{2026}"
            toolTip = attachment.name
            setAccessibilityLabel("Image \(attachment.name), preparing")
        }
        needsDisplay = true
    }

    @objc private func removeClicked() { onRemove(id) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.system(.label).withAlphaComponent(0.05).setFill()
        path.fill()
        Theme.system(.separator).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

extension TerminalWindowController {
    /// The pane of the tab with the keyboard.
    private var activePane: PaneView? {
        guard let tab = activeTab, let group = groups.first(where: { $0.contains(tab) }) else { return nil }
        return group.paneView(tab)
    }

    /// View › Prompt Box (⇧⌘I): shows the box under the terminal and gives it the keyboard; with the box shown, the
    /// keyboard moves to it; from the box, it hides and the terminal takes the keyboard back.
    @objc func togglePromptBox(_ sender: Any?) {
        guard let pane = activePane else { return }
        // Over the chat, the chat's own composer is the prompt box: it takes the keyboard.
        if pane.showsChat, let chat = pane.liveChat {
            window?.makeFirstResponder(chat.composer.textView)
            return
        }
        guard let box = pane.promptBox, pane.showsPromptBox else { return pane.setPromptBox(shown: true) }
        if window?.firstResponder === box.textView { pane.setPromptBox(shown: false) } else { window?.makeFirstResponder(box.textView) }
    }

    /// Checked while the tab with the keyboard shows its prompt box.
    func promptBoxShown() -> Bool { activePane?.showsPromptBox == true }
}
