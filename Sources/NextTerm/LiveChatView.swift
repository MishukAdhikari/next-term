import AppKit
import NextTermCore

/// An agent tab's live chat (plan 041 U3): the same session its terminal shows, drawn as a chat from the file the agent
/// writes (LiveChatFeed). The agent and its screen stay the source of truth:
/// - the composer is the prompt box, so a message is typed into the agent's own prompt, as one paste and Return;
/// - a question or permission the screen shows is a card answered with the keys answer_agent sends;
/// - while the agent works, a row says so with its newest tool;
/// - anything the chat can't show (the agent's own menus, /login, a trust question it can't map) is one click away in
///   the terminal.
///
/// Claude Code writes whole messages, so a reply appears when its message ends; tool calls show as they are made.
///
/// Updates cost what changed (plan 050 R26): the feed's reads are gathered and applied once a frame
/// (ChatFrameCoalescer), the blocks are built again only for the items that changed (LiveChat.BlockBuilder,
/// ChatTranscript.SessionBuilder), the presentation pass runs from the changed turn (ChatPresentation.Pass), and the
/// transcript redraws the changed blocks. A chat nobody can see builds nothing: it builds once when it shows again.
///
/// The view goes when the terminal shows and is built again when the chat does (plan 050 KTD9); what the user set in it
/// (unfolded rows, Show all, the reading place, the card already announced) is the tab's ChatViewState, so a switch to
/// the terminal and back loses none of it, and the feed, kept with the tab, reads nothing again.
///
/// An agent session Next Term runs itself (`nxtrm agent`, plan 047) is drawn from its journal instead (AgentChatFeed):
/// its replies stream, its permission is the card from the session's own request, and a choice is the digit (or the
/// arrows and Return) its menu takes in the tab. Its terminal is Next Term's text view of the same session.
final class LiveChatView: NSView {
    /// Where the chat is read from.
    enum Source {
        /// The file a Claude Code, Codex or Command Code in the tab writes (plan 041).
        case live(LiveChatFeed)
        /// The journal of an agent session in the tab (plan 047).
        case session(AgentChatFeed)

        /// The feed, for telling a view of it from a view of another.
        var object: AnyObject {
            switch self {
            case .live(let feed): return feed
            case .session(let feed): return feed
            }
        }
    }

    let tab: TerminalTab
    let source: Source
    let transcript: ChatTranscriptView
    let card = ChatDecisionCard()
    let planRow = ChatPlanRow(labelWithString: "")
    let composer: AgentPromptBox
    /// Which agent this is (plan 050 U31): its mark, name and model, top left.
    let identityRow = ChatIdentityRow()
    /// "Working…" while the agent works, or the call it runs with its time: "Bash · swift build · 2 min 14 s" (plan 050
    /// R25).
    private let working = NSTextField(labelWithString: "")
    /// The running call's last lines of output, where the agent streams them (a session's), under the working row.
    private let workingTail = NSTextField(labelWithString: "")
    /// The working row and its tail, one row under the conversation.
    private lazy var workingRow: NSStackView = {
        let row = NSStackView(views: [working, workingTail])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 2
        row.detachesHiddenViews = true
        row.isHidden = true
        return row
    }()
    /// What the working row shows now, set only when it changes.
    private var shownProgress: ChatProgress?
    private var shownWorking: String?
    /// "The terminal shows something the chat can't" with Open Terminal, when the screen asks what the card can't map.
    private let elsewhere = NSTextField(labelWithString: "")
    private let elsewhereButton = NSButton(title: "Open Terminal", target: nil, action: nil)
    /// The tokens the agent itself recorded for its last request, and how full its context is (ChatUsageLine).
    let usageLine = NSTextField(labelWithString: "")
    private var shownUsage: AgentUsage?
    /// The files the agent changed (plan 050 R40), beside the usage line: "3 files +40 −12" for the last turn that
    /// changed any; a click lists the last turn's and the session's files, each opening the Git Diff tab narrowed to them.
    let changesPill = NSButton(title: "", target: nil, action: nil)
    /// What the pill counts, as the blocks last built say.
    private(set) var changes = ChatChanges.none
    /// The pill and the usage line, one row.
    private lazy var footRow: NSStackView = {
        let row = NSStackView(views: [changesPill, usageLine])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 10
        row.detachesHiddenViews = true
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.isHidden = true
        return row
    }()
    /// The budget's hairline under the usage line, while the user has set one (TokenBudgets).
    let budgetBar = BudgetBar()
    private var shownBudget: (spent: Int?, tokens: Int)?
    /// What the user set, kept with the tab across switches to the terminal.
    let state: ChatViewState
    private var expanded: Set<String> {
        get { state.expanded }
        set { state.expanded = newValue }
    }
    /// The feed's Load earlier count the transcript last showed.
    private var shownEarlierLoads = 0
    /// The builders and the pass kept between updates, so each builds only what changed.
    private let liveBuilder = LiveChat.BlockBuilder()
    private let sessionBuilder = ChatTranscript.SessionBuilder()
    private let pass = ChatPresentation.Pass()
    /// The Changes pill's count, read again from the pass's first changed block.
    private let tally = ChatChanges.Tally()
    /// The feed's changes, applied once a frame.
    private lazy var coalescer = ChatFrameCoalescer(view: self) { [weak self] in self?.applyFeed() }
    /// The feed changed while nobody could see the chat: it builds once when it shows.
    private var stale = false
    private var timer: Timer?
    /// The window and app notifications that change whether the chat can be seen.
    private var visibilityObservers: [NSObjectProtocol] = []
    /// What the open card asks about, as the transcript last marked it: its call's row reads "Waiting for you".
    private struct Waits: Equatable {
        /// The request names its call (a session's), else the last call still open is the one.
        var callID: String?
    }
    private var shownWaits: Waits?
    private var waitingTool: ChatTool?
    /// The question the card last took the keyboard for: once a question.
    private var focusedQuestion: String?
    /// The terminal button: the pane goes back to the agent's own screen.
    var onShowTerminal: (() -> Void)?

    init(tab: TerminalTab, source: Source) {
        self.tab = tab
        self.source = source
        transcript = ChatTranscriptView(sizes: Self.sizes)
        composer = AgentPromptBox(tab: tab)
        state = ChatViewState.of(tab.id)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        transcript.showAllIDs = state.showAll
        wantsLayer = true
        // The "/" menu: an agent session's own commands; a command whose screen the chat can't draw shows the terminal.
        if case .session(let feed) = source { composer.sessionCommands = { [weak feed] in feed?.session.commands ?? [] } }
        // A message the tab's queue sent gets its receipt as one sent from the box does (plan 050, multi-message queue).
        ChatQueue.of(tab).onSent = { [weak self] text in
            guard let self else { return }
            self.state.receipts.sent(text, at: Date(), blocks: self.transcript.blocks)
            self.refreshState()
            if case .live(let feed) = self.source { feed.lookSoon() }
        }
        composer.refreshQueue()
        composer.onSent = { [weak self] text, command in
            guard let self else { return }
            // Its receipt (plan 050 R41): the words' digest and when they went, matched to the prompt record they become.
            self.state.receipts.sent(text, at: Date(), blocks: self.transcript.blocks)
            self.refreshState()
            guard case .live(let feed) = self.source else { return }
            // What was sent may move the agent to another session (/clear, a resume): its file is looked for at once.
            feed.lookSoon()
            if command?.opensScreen == true { self.onShowTerminal?() }
        }
        // "Use Claude Code's Voice" (plan 050 KTD4): the agent's own screen, with the keyboard and the key to hold. Its
        // voice mode lives in its line there, so the words land there, not in the composer.
        composer.onVoiceHandOff = { [weak self] in
            guard let self else { return }
            let tab = self.tab
            self.onShowTerminal?()
            tab.view.window?.makeFirstResponder(tab.view)
            tab.view.showNote(AgentVoice.handOffHint)
        }
        setAccessibilityLabel("Chat view of the agent\u{2019}s session")

        // The plan row (plan 048 R4): the latest plan's progress while it has steps left; a click shows the checklist.
        planRow.font = .monospacedDigitSystemFont(ofSize: CGFloat(Self.sizes.secondary), weight: .regular)
        planRow.textColor = Theme.chat(.dim)
        planRow.lineBreakMode = .byTruncatingTail
        planRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        planRow.isHidden = true
        planRow.toolTip = "Show the plan"
        planRow.setAccessibilityRole(.button)
        planRow.setAccessibilityHelp("Shows the plan in the conversation")
        planRow.focusRingType = .default
        planRow.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showPlan)))
        // VoiceOver's press, and Space or Return with the row focused (Tab reaches it with keyboard navigation on).
        planRow.onPress = { [weak self] in self?.showPlan() }
        working.font = .systemFont(ofSize: CGFloat(Self.sizes.secondary))
        working.textColor = Theme.chat(.dim)
        working.lineBreakMode = .byTruncatingTail
        workingTail.font = .monospacedSystemFont(ofSize: CGFloat(Self.sizes.secondary), weight: .regular)
        workingTail.textColor = Theme.chat(.dim)
        workingTail.usesSingleLineMode = false
        workingTail.maximumNumberOfLines = ChatProgress.tailLines
        workingTail.isHidden = true
        workingTail.setAccessibilityLabel("Latest output")
        elsewhere.font = .systemFont(ofSize: CGFloat(Self.sizes.secondary))
        elsewhere.textColor = Theme.chat(.dim)
        elsewhere.lineBreakMode = .byTruncatingTail
        elsewhereButton.controlSize = .small
        elsewhereButton.bezelStyle = .rounded
        elsewhereButton.target = self
        elsewhereButton.action = #selector(showTerminal)
        // The labels give way to the column; they never widen it.
        for label in [working, workingTail, elsewhere] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let elsewhereRow = NSStackView(views: [elsewhere, elsewhereButton])
        elsewhereRow.orientation = .horizontal
        elsewhereRow.spacing = 8
        elsewhereRow.isHidden = true
        card.isHidden = true

        // Under the conversation, in the same column: the working row, the note, the card and the composer. A hidden
        // row takes no room and no gap, so with nothing to say the composer sits right under the conversation.
        usageLine.font = .monospacedDigitSystemFont(ofSize: CGFloat(Self.sizes.secondary), weight: .regular)
        usageLine.textColor = Theme.chat(.dim)
        usageLine.lineBreakMode = .byTruncatingTail
        usageLine.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        usageLine.isHidden = true
        usageLine.setAccessibilityLabel("Token usage")
        budgetBar.isHidden = true
        let usageMenu = NSMenu()
        usageMenu.addItem(withTitle: "Set Token Budget\u{2026}", action: #selector(setBudget), keyEquivalent: "").target = self
        usageMenu.addItem(withTitle: "Clear Token Budget", action: #selector(clearBudget), keyEquivalent: "").target = self
        usageLine.menu = usageMenu
        changesPill.isBordered = false
        changesPill.setButtonType(.momentaryChange)
        changesPill.font = .monospacedDigitSystemFont(ofSize: CGFloat(Self.sizes.secondary), weight: .regular)
        changesPill.contentTintColor = Theme.chat(.dim)
        changesPill.target = self
        changesPill.action = #selector(showChangesMenu)
        changesPill.toolTip = "The files the agent changed: the last turn\u{2019}s and the session\u{2019}s"
        changesPill.setAccessibilityLabel("Changes")
        changesPill.setAccessibilityHelp("Lists the files the agent changed in its last turn and in this session")
        changesPill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        changesPill.setContentHuggingPriority(.required, for: .horizontal)
        changesPill.isHidden = true
        let rows = NSStackView(views: [planRow, workingRow, elsewhereRow, card, composer.queueView, composer, footRow, budgetBar])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = Self.rowGap
        rows.detachesHiddenViews = true
        rows.setClippingResistancePriority(.defaultLow, for: .horizontal)
        rows.setHuggingPriority(.defaultHigh, for: .vertical)
        // The first line starts under the floating terminal and chat buttons, not beside them.
        transcript.scrollView.automaticallyAdjustsContentInsets = false
        transcript.scrollView.contentInsets = NSEdgeInsets(top: Self.toggleRoom, left: 0, bottom: 0, right: 0)
        for view in [transcript, rows, identityRow] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // Room on the right for the floating terminal and chat buttons, and a gap before them.
        let buttons = LiveChatStrip.size.width + LiveChatStrip.inset + LiveChatStrip.scrollerRoom + 8
        // The column (ChatColumn), as constraints that move with the view and so can never make it, its pane or the
        // window wider: from the leading margin, the width less both margins.
        let fill = rows.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * Self.margin)
        fill.priority = .init(999)
        NSLayoutConstraint.activate([
            transcript.topAnchor.constraint(equalTo: topAnchor),
            identityRow.topAnchor.constraint(equalTo: topAnchor, constant: LiveChatStrip.inset),
            identityRow.heightAnchor.constraint(equalToConstant: LiveChatStrip.size.height),
            identityRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin - 2),
            identityRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -buttons),
            transcript.leadingAnchor.constraint(equalTo: leadingAnchor),
            transcript.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: transcript.bottomAnchor, constant: Self.composerGap),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.bottomMargin),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin),
            fill,
            budgetBar.heightAnchor.constraint(equalToConstant: BudgetBar.height),
            working.widthAnchor.constraint(lessThanOrEqualTo: workingRow.widthAnchor),
            workingTail.widthAnchor.constraint(lessThanOrEqualTo: workingRow.widthAnchor),
        ] + [planRow, workingRow, elsewhereRow, card, composer.queueView, composer, footRow, budgetBar].map { $0.widthAnchor.constraint(equalTo: rows.widthAnchor) })
        self.elsewhereRow = elsewhereRow

        transcript.onLink = { [weak self] link in self?.follow(link) }
        card.onChoose = { [weak self] index in self?.answer(index) }
        // Tab moves between a draft in the composer and the card (plan 050 R17); the draft stays.
        card.onTabBack = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.composer.textView)
        }
        composer.onTab = { [weak self] in
            guard let self, !self.card.isHidden else { return false }
            return self.window?.makeFirstResponder(self.card) ?? false
        }
        // Shift-Tab (or ⌘↑ in an empty box) reaches the conversation while no card asks; Escape, Tab or Shift-Tab there comes
        // back. ⌘F from the box searches the conversation (plan mac-keyboard R12).
        composer.onBacktab = { [weak self] in
            guard let self, self.card.isHidden else { return false }
            return self.transcript.takeKeyboard()
        }
        transcript.onLeave = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.composer.textView)
        }
        composer.onFind = { [weak self] sender in
            guard let self, let window = self.window, window.makeFirstResponder(self.transcript.textView) else { return false }
            self.transcript.textView.performFindPanelAction(sender)
            return true
        }
        switch source {
        case .live(let feed): feed.onChange = { [weak self] _ in self?.feedChanged() }
        case .session(let feed): feed.onChange = { [weak self] _ in self?.feedChanged() }
        }
        refresh()
        // Back where the user was reading, once laid out at its width.
        transcript.restorePlace(state.anchor, follows: state.follows)
    }

    /// Keeps where the user reads and what they asked to see whole, for the chat built again (Panes.setChat).
    func saveState() {
        let place = transcript.place()
        state.anchor = place.anchor
        state.follows = place.follows
        state.showAll = transcript.showAllIDs
    }

    private var elsewhereRow: NSStackView?
    /// Between the conversation and the first row under it.
    static let composerGap: CGFloat = 8
    /// Between the rows under the conversation.
    static let rowGap: CGFloat = 6
    /// Under the composer.
    static let bottomMargin: CGFloat = 10
    /// Above the conversation, with its own 16 pt: the first line sits 40 pt down, clear of the floating buttons and of
    /// the agent's header beside them (a prompt's panel, 8 pt above its words, starts below the header's 28 pt).
    static let toggleRoom: CGFloat = 24
    private static var margin: CGFloat { CGFloat(ChatColumn.margin) }

    required init?(coder: NSCoder) { fatalError("not used") }

    static var sizes: ChatTextSizes { ChatTextSizes(base: Double(AppDelegate.shared?.fontSize ?? Theme.defaultFontSize)) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        visibilityObservers.forEach(NotificationCenter.default.removeObserver)
        visibilityObservers = []
        if newWindow == nil {
            if coalescer.pending { stale = true }
            coalescer.stop()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard let window else { return }
        // Its window minimized, covered or on another Space, or the app hidden: the look stops, and starts again when
        // the chat can be seen.
        visibilityObservers = NSWindow.visibilityNotifications.map { name, ofApp in
            NotificationCenter.default.addObserver(forName: name, object: ofApp ? NSApp : window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateLook() }
            }
        }
        // A card that came while the window was behind is said, and takes the keyboard, once the window is key (R18).
        visibilityObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshState() }
        })
        updateLook(catchUp: false)
        refresh()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateLook()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateLook()
    }

    deinit {
        timer?.invalidate()
        visibilityObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Whether anyone can see the chat: not hidden itself or inside a hidden view, and its window can be seen.
    private var canBeSeen: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return window.canBeSeen
    }

    /// The tab's state (working, a question) is read from its screen: looked at twice a second while the chat can be
    /// seen, and not at all while it can't. When it shows again, it is read at once (`catchUp`), so it never shows a
    /// state that is out of date.
    private func updateLook(catchUp: Bool = true) {
        guard canBeSeen else {
            timer?.invalidate()
            timer = nil
            if coalescer.pending {
                coalescer.stop()
                stale = true
            }
            return
        }
        // Shown again after changes nobody saw: one build for all of them.
        if stale { refresh() }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshState() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if catchUp { refreshState() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The transcript draws itself again, once, in the new colours (ChatTranscriptView).
        themedBackground(Theme.background)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        themedBackground(Theme.background)
    }

    /// The feed read something: applied on the next frame while the chat can be seen, else once it shows.
    func feedChanged() {
        guard canBeSeen else {
            stale = true
            return
        }
        coalescer.mark()
    }

    /// A frame's worth of feed changes, applied.
    private func applyFeed() {
        #if DEBUG
        let started = CACurrentMediaTime()
        refresh()
        if let onFrame {
            window?.displayIfNeeded()
            onFrame((CACurrentMediaTime() - started) * 1000)
        }
        #else
        refresh()
        #endif
    }

    #if DEBUG
    /// For the self-test: the main thread's milliseconds for each frame's update, the drawing included. Builds counts
    /// every refresh.
    var onFrame: ((Double) -> Void)?
    private(set) var builds = 0
    #endif

    /// ⌘+, ⌘− or ⌘0 changed the text size: the conversation, the composer and the rows under them take it at once.
    func applyTextSize() {
        let sizes = Self.sizes
        let secondary = CGFloat(sizes.secondary)
        planRow.font = .monospacedDigitSystemFont(ofSize: secondary, weight: .regular)
        working.font = .systemFont(ofSize: secondary)
        workingTail.font = .monospacedSystemFont(ofSize: secondary, weight: .regular)
        elsewhere.font = .systemFont(ofSize: secondary)
        usageLine.font = .monospacedDigitSystemFont(ofSize: secondary, weight: .regular)
        changesPill.font = .monospacedDigitSystemFont(ofSize: secondary, weight: .regular)
        composer.applyTextSize(CGFloat(sizes.body))
        refresh()
    }

    /// The transcript from the feed's items, then the state rows.
    func refresh() {
        stale = false
        #if DEBUG
        builds += 1
        #endif
        let blocks: [ChatBlock]
        var prepended = false
        switch source {
        case .live(let feed):
            // The agent gone: what still ran was stopped with it.
            blocks = liveBuilder.blocks(feed.items, expanded: expanded, earlier: feed.earlierMarker,
                                        exited: tab.localAgent.flatMap(LiveChat.Agent.init) != feed.agent)
            // Load earlier put items first: the block the user reads stays where it is on screen.
            prepended = feed.earlierLoads != shownEarlierLoads
            shownEarlierLoads = feed.earlierLoads
        case .session(let feed):
            blocks = sessionBuilder.blocks(from: feed.session, expanded: expanded, thoughtTimes: feed.thoughtTimes)
        }
        // One pass for both kinds of chat (plan 048): short paths, look-ups grouped, each turn's changes on its line.
        var shown = pass.shown(blocks, folder: tab.directory, home: NSHomeDirectory(), expanded: expanded)
        noteRecords(blocks)
        refreshChanges(blocks)
        // The call the open card asks about reads "Waiting for you" (plan 050 R16): the turn's needs-you state.
        let waits = currentWaits()
        shownWaits = waits
        let needsYou = TurnStatus.of(TurnStatus.Evidence(asks: waits != nil))?.isLoud == true
        waitingTool = needsYou ? waits.flatMap { ChatDecision.waitingTool(in: shown, callID: $0.callID, question: tab.status.question) } : nil
        // The row can be told where the card's preview can't: the one open call that asks before it runs.
        let blocked = waitingTool ?? (needsYou ? waits.flatMap { ChatDecision.blockedTool(in: shown, callID: $0.callID, question: tab.status.question) } : nil)
        if let blocked { shown = ChatDecision.markWaiting(shown, tool: blocked) }
        // Each message sent from here says what became of it, under its prompt (plan 050 R41).
        shown = state.receipts.mark(shown, cardOpen: waits != nil)
        let agent = identity
        transcript.agent = agent
        identityRow.show(agent, model: model, sizes: Self.sizes)
        transcript.show(shown, sizes: Self.sizes, offersTerminal: true, keepsPlace: prepended)
        noteTurnEnd(in: shown)
        let plan = ChatPresentation.planLine(shown)
        if planRow.stringValue != (plan ?? "") { planRow.stringValue = plan ?? "" }
        if planRow.isHidden != (plan == nil) { planRow.isHidden = plan == nil }
        composer.refreshPlaceholder() // a session names its agent once it reports
        refreshState()
    }

    /// Which agent the chat is with (plan 050 U31): a session's own (its catalog id and the name it gave), else the
    /// agent the tab runs, else the program by its name.
    var identity: AgentIdentity {
        if case .session = source, let report = AgentSessionSocket.reports[tab.id] {
            if let id = report.agentID, !id.isEmpty { return .of(id: id, advertised: report.agent) }
            if let named = AgentIdentity.of(name: report.agent) { return named }
        }
        if let kind = tab.localAgent { return AgentIdentity(kind: kind) }
        let name = TerminalWindowController.agentName(of: tab)
        return AgentIdentity.of(name: name) ?? .of(id: "", advertised: name)
    }

    /// The model the header's pill names: what the transcript last recorded, else what the session reported.
    private var model: String? {
        if let model = usage?.model, !model.isEmpty { return model }
        if case .session = source { return AgentSessionSocket.reports[tab.id]?.model }
        return nil
    }

    /// The agent's name as the chat says it: the session's own agent, or the tab's.
    private var agentName: String {
        if case .session = source, let agent = AgentSessionSocket.reports[tab.id]?.agent, !agent.isEmpty { return agent }
        return TerminalWindowController.agentName(of: tab)
    }

    /// Whether a card is open, and the call it names: a session's request, or what the agent's screen asks.
    private func currentWaits() -> Waits? {
        if case .session(let feed) = source { return feed.session.pending.map { Waits(callID: $0.toolCallID) } }
        return tab.status.question == nil ? nil : Waits(callID: nil)
    }

    /// What the session waits on now: its own request (a session), or what the agent's screen asks (a live chat), with
    /// the call it asks about, its risk and preview, and whether it was rejected before (plan 050 R16–R19).
    private func decision() -> (decision: ChatDecision?, asksElsewhere: Bool, question: String?) {
        // The calls before it (whether this one was rejected before), read only while something is asked: this runs
        // every update.
        var earlier: [ChatTool] { ChatTool.tools(in: transcript.blocks) }
        if case .session(let feed) = source {
            guard let pending = feed.session.pending else { return (nil, false, nil) }
            var decision = ChatDecision.from(permission: pending, agent: agentName)
                .about(waitingTool, folder: tab.directory, earlier: earlier, confirming: AgentSessionSocket.confirming.contains(tab.id))
            decision.requestID = Self.requestID(pending)
            return (decision, false, decision.question)
        }
        guard let question = tab.status.question else { return (nil, false, nil) }
        guard let menu = MCPControl.fieldMenu(tab, question: question), !menu.choices.isEmpty else { return (nil, true, question) }
        var diffs: [LiveChat.Diff] = []
        if case .live(let feed) = source, let waitingTool { diffs = LiveChat.proposedDiffs(of: waitingTool.callID, in: feed.items) }
        var decision = ChatDecision.from(question: question, choices: menu.choices, highlighted: menu.highlighted ?? 0, escape: menu.escape)
            .about(waitingTool, diffs: diffs, folder: tab.directory, earlier: earlier, confirming: false)
        decision.requestID = MCPControl.questionID(tab)
        return (decision, false, question)
    }

    /// A session's request as the card keeps it, to tell it from the next.
    private static func requestID(_ pending: ACPSession.Permission) -> String { String(describing: pending.requestID) }

    /// What the agent recorded: its transcript's last request (the context gauge's reader), or a session's usage_update.
    private var usage: AgentUsage? {
        switch source {
        case .live: return tab.contextUsage
        case .session(let feed): return feed.session.contextUsage
        }
    }

    /// The usage line and the budget's hairline, set only when what they show changes: the agent records usage once a
    /// request, not every frame.
    private func refreshUsage() {
        let usage = Self.showsTokenUsage ? self.usage : nil
        let budget = TokenBudgets.budgets[tab.id].map { (spent: TokenBudgets.spent(tab), tokens: $0) }
        guard usage != shownUsage || budget?.spent != shownBudget?.spent || budget?.tokens != shownBudget?.tokens
              || usageLine.isHidden != (usage == nil && budget == nil) else { return }
        shownUsage = usage
        shownBudget = budget
        let font = NSFont.monospacedDigitSystemFont(ofSize: CGFloat(Self.sizes.secondary), weight: .regular)
        let line = NSMutableAttributedString()
        var words: [String] = []
        var tips: [String] = []
        func add(_ text: String, warn: Bool = false) {
            if line.length > 0 { line.append(ChatBlockRenderer.separator([.font: font, .foregroundColor: Theme.chat(.dim)])) }
            line.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: warn ? Theme.chat(.attention) : Theme.chat(.dim)]))
            words.append(text)
        }
        if let usage {
            let parts = ChatUsageLine.parts(usage)
            add(parts.tokens)
            add(parts.percent, warn: parts.nearLimit)
            tips.append(ChatUsageLine.tooltip(usage))
        }
        if let budget {
            if let spent = budget.spent {
                let shown = TokenBudget.words(spent: spent, budget: budget.tokens)
                add(shown.text, warn: shown.fraction >= TokenBudget.warnFraction)
                budgetBar.show(fraction: shown.fraction)
                tips.append("Budget: \(shown.text), the session\u{2019}s tokens as the agent recorded them (cache reads apart). Shown, never enforced.")
            } else {
                add("budget \(AgentUsage.tokens(budget.tokens))")
                budgetBar.show(fraction: 0)
                tips.append("Budget: \(AgentUsage.tokens(budget.tokens)) tokens; counted once the agent records its next request.")
            }
        }
        budgetBar.isHidden = budget == nil
        usageLine.attributedStringValue = line
        usageLine.toolTip = tips.isEmpty ? nil : tips.joined(separator: "\n")
        usageLine.setAccessibilityValue(words.joined(separator: ", "))
        usageLine.isHidden = line.length == 0
        updateFootRow()
    }

    /// The row hides with nothing in it, so it takes no gap.
    private func updateFootRow() {
        let hidden = changesPill.isHidden && usageLine.isHidden
        if footRow.isHidden != hidden { footRow.isHidden = hidden }
    }

    /// The Changes pill from the blocks as built (their paths whole), set only when what it counts changes. After the
    /// pass, whose first changed block the tally reads again from.
    private func refreshChanges(_ blocks: [ChatBlock]) {
        let now = tally.of(blocks, unchanged: pass.unchanged, folder: tab.directory)
        guard now != changes || changesPill.isHidden != (now.session.isEmpty) else { return }
        changes = now
        if let words = ChatChanges.pill(now.lastTurn) {
            let font = NSFont.monospacedDigitSystemFont(ofSize: CGFloat(Self.sizes.secondary), weight: .regular)
            changesPill.attributedTitle = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: Theme.chat(.dim)])
            changesPill.setAccessibilityValue("Last turn: " + words)
            changesPill.isHidden = false
        } else {
            changesPill.isHidden = true
        }
        updateFootRow()
    }

    /// The pill's menu: the last turn's files, then the session's; a scope's row opens all its files, a file's row the
    /// same page scrolled to it.
    @objc private func showChangesMenu() {
        let menu = changesMenu()
        guard !menu.items.isEmpty else { return NSSound.beep() }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: changesPill.bounds.height + 4), in: changesPill)
    }

    /// The menu `showChangesMenu` shows (and the self-test reads).
    func changesMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for scope in ChatChanges.Scope.allCases {
            let files = changes.files(scope)
            guard let words = ChatChanges.pill(files) else { continue }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let head = menu.addItem(withTitle: scope.title + " \u{00B7} " + words, action: #selector(openChanges(_:)), keyEquivalent: "")
            head.target = self
            head.representedObject = ChangesPick(scope: scope, reveal: nil)
            head.toolTip = "Show these files\u{2019} changes not committed yet in the Git Diff tab"
            for file in files {
                let item = menu.addItem(withTitle: ChatChanges.row(file), action: #selector(openChanges(_:)), keyEquivalent: "")
                item.target = self
                item.indentationLevel = 1
                item.representedObject = ChangesPick(scope: scope, reveal: file.path)
                item.toolTip = file.path
            }
        }
        return menu
    }

    /// What a row of the pill's menu opens.
    final class ChangesPick: NSObject {
        let scope: ChatChanges.Scope
        let reveal: String?
        init(scope: ChatChanges.Scope, reveal: String?) {
            self.scope = scope
            self.reveal = reveal
        }
    }

    @objc private func openChanges(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? ChangesPick else { return }
        openChanges(pick.scope, reveal: pick.reveal)
    }

    /// The Git Diff tab's All files page narrowed to `scope`'s files, scrolled to `reveal`.
    func openChanges(_ scope: ChatChanges.Scope, reveal: String? = nil) {
        let files = changes.files(scope)
        guard !files.isEmpty, let controller = window?.windowController as? TerminalWindowController else { return NSSound.beep() }
        controller.showChatChanges(files, scope: scope, reveal: reveal, folder: tab.directory)
    }

    /// The usage line's menu: Set Token Budget…, as an agent's set_token_budget sets it.
    @objc private func setBudget() {
        guard TokenBudgets.source(tab) != nil else {
            let alert = NSAlert()
            alert.messageText = "No budget for this agent"
            alert.informativeText = "Its sessions record no running total of their tokens that Next Term reads. Claude Code and Codex tabs do."
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Token Budget"
        alert.informativeText = "Shown under the chat as the session goes: its tokens as the agent records them, cache reads apart. Never enforced."
        let field = NSTextField(string: TokenBudgets.budgets[tab.id].map { AgentUsage.tokens($0) } ?? "")
        field.placeholderString = "2M"
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Set")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            guard let tokens = TokenBudget.parse(field.stringValue) else { return NSSound.beep() }
            TokenBudgets.set(tokens, for: self.tab)
            self.refreshUsage()
        }
    }

    @objc private func clearBudget() {
        TokenBudgets.set(nil, for: tab)
        refreshUsage()
    }

    /// Whether the chat reads a transcript: a session's journal always; a live tab's once its file is found.
    private var transcriptBound: Bool {
        if case .live(let feed) = source { return feed.path != nil }
        return true
    }

    private var isWorking: Bool {
        if case .session(let feed) = source { return feed.session.working }
        return tab.status.state == .working
    }

    #if DEBUG
    /// The composer buttons self-test: a tab's turn as the test sets it, in place of its agent's.
    static var worksForTest: [UUID: Bool] = [:]
    #endif

    /// Whether `tab`'s agent works now, as its chat would say: an agent session's own turn while its feed reads it,
    /// else the tab's state. The prompt box under the terminal offers Stop on the same signal as the chat's composer.
    static func agentWorks(_ tab: TerminalTab) -> Bool {
        #if DEBUG
        if let forced = worksForTest[tab.id] { return forced }
        #endif
        if AgentChatWatch.offers(tab), let feed = AgentChatWatch.existingFeed(tab.id) { return feed.session.working }
        return tab.status.state == .working
    }

    /// The working row, the card, and the note when the screen asks something the card can't show.
    private func refreshState() {
        // A card opened or closed since the transcript was drawn: drawn again, its waiting row marked (this runs again).
        if currentWaits() != shownWaits { return refresh() }
        sayTurnEnd()
        refreshUsage()
        let agent = agentName
        refreshWorking(agent: agent)
        composer.working = isWorking // Send becomes Stop while it works
        let asked = decision()
        let draft = !composer.textView.string.isEmpty
        if let question = asked.question {
            if let decision = asked.decision {
                if card.decision != decision || card.isHidden {
                    // Shown again after it was hidden: a request of its own, so the guard and the selection start again.
                    card.show(decision, agent: agent, sizes: Self.sizes, draftWaits: draft, fresh: card.isHidden)
                } else {
                    card.setDraftWaits(draft)
                }
                if card.isHidden { card.isHidden = false }
                if elsewhereRow?.isHidden == false { elsewhereRow?.isHidden = true }
                takeKeyboard(for: question, draft: draft)
                // Said once a question, whether it came while the chat showed or while the terminal did; a window
                // behind says it when it next becomes key (R18).
                if state.announcedQuestion != question, card.announceOnce(agent: agent) {
                    state.announcedQuestion = question
                    #if DEBUG
                    Self.announced.append(question)
                    #endif
                }
            } else {
                hideCard()
                let words = "\(agent) asks something in its own screen."
                if elsewhere.stringValue != words { elsewhere.stringValue = words }
                if elsewhereRow?.isHidden == true { elsewhereRow?.isHidden = false }
                state.announcedQuestion = question
            }
        } else {
            hideCard()
            if elsewhereRow?.isHidden == false { elsewhereRow?.isHidden = true }
            state.announcedQuestion = nil
            focusedQuestion = nil
        }
    }

    /// The call running now: the newest row's, a group's last member or a subagent's call among them, while it runs.
    private func runningTool() -> ChatTool? {
        ChatTool.tools(in: Array(transcript.blocks.suffix(1))).last { $0.status == .inProgress }
    }

    /// The working row (plan 050 R25): "Claude Code is working…", or the call it runs, what on and for how long, with
    /// its last lines of output under it where the agent streams them. It ticks with the state's look, twice a second
    /// while the chat can be seen and not at all while it can't; a label is set only when its words change, so the
    /// row lays out once a second while a call runs.
    private func refreshWorking(agent: String) {
        let now = Date()
        var progress: ChatProgress?
        if isWorking, let tool = runningTool() {
            if state.running?.callID != tool.callID { state.running = (tool.callID, now) }
            var reported: Double?
            if case .session(let feed) = source { reported = feed.session.tools[tool.callID]?.elapsed }
            let seconds = ChatProgress.seconds(started: tool.started, reported: reported, firstSeen: state.running?.since, now: now)
            progress = ChatProgress.of(tool, seconds: seconds)
        } else {
            state.running = nil
        }
        // The row says the turn's state while it works (plan 050, Turn status); a decision is the card's to say.
        let asks: Bool = currentWaits() != nil
        let turn = TurnStatus.of(TurnStatus.Evidence(sent: state.receipts.awaitsRecord, working: isWorking, running: progress,
                                                     asks: asks, lastRecord: lastRecord?.at, now: now))
        // The tab's queue hears the turn and the receipt of what went last from here, where the transcript is read.
        let queue = ChatQueue.existing(tab.id)
        queue?.chatSays(turn: turn, asks: asks, accepted: transcriptBound ? !state.receipts.awaitsRecord : nil)
        let queued: String? = queue?.queue.waitingWords
        // A message the queue is typing in, its turn not begun: "Sent" at once, not a blank row until it has gone.
        var working = false
        if case .working = turn { working = true }
        let delivering: Bool = queue?.queue.sending != nil && !working && !asks
        // A message sent that the transcript has not shown yet: "Sent", then what its receipt says when nothing comes
        // (plan 050 R41). Once its record comes, the receipt is under its prompt.
        if turn == .sent || delivering {
            let words: String? = delivering && turn != .sent ? TurnStatus.sent.words(agent: agent)
                : state.receipts.pending(bound: transcriptBound, now: now)?.words ?? turn?.words(agent: agent)
            return setProgress(nil, words: words ?? "", queued: queued)
        }
        guard let turn, case .working(let step, let silent) = turn else {
            if !workingRow.isHidden { workingRow.isHidden = true }
            return
        }
        let quiet = step == nil ? nil : silent.map { "no output for \(max($0, 1))\(ChatUsageLine.unitSpace)min" }
        setProgress(step, words: turn.words(agent: agent), quiet: quiet, queued: queued)
    }

    /// When the transcript last changed, and what it held then: silence while it works is said after a minute.
    private var lastRecord: (count: Int, last: ChatBlock?, at: Date)?

    private func noteRecords(_ blocks: [ChatBlock]) {
        guard lastRecord?.count != blocks.count || lastRecord?.last != blocks.last else { return }
        lastRecord = (blocks.count, blocks.last, Date())
    }

    /// `queued`, the queue's count ("2 queued"), goes last: "Working · 2 queued".
    private func setProgress(_ progress: ChatProgress?, words: String, quiet: String? = nil, queued: String? = nil) {
        if workingRow.isHidden { workingRow.isHidden = false }
        let said: String = queued.map { words + ChatUsageLine.separator + $0 } ?? words
        guard progress != shownProgress || said != shownWorking else { return }
        shownProgress = progress
        shownWorking = said
        let size = CGFloat(Self.sizes.secondary)
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Theme.chat(.dim)]
        let line = NSMutableAttributedString()
        if let progress {
            // The command in mono, the digits tabular, so the time doesn't jiggle as it ticks.
            line.append(NSAttributedString(string: progress.name, attributes: dim))
            if !progress.subject.isEmpty {
                line.append(ChatBlockRenderer.separator(dim))
                line.append(NSAttributedString(string: progress.subject, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: Theme.chat(.dim),
                ]))
            }
            if let seconds = progress.seconds {
                line.append(ChatBlockRenderer.separator(dim))
                line.append(NSAttributedString(string: ChatProgress.duration(seconds), attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular), .foregroundColor: Theme.chat(.dim),
                ]))
            }
            if let quiet {
                line.append(ChatBlockRenderer.separator(dim))
                line.append(NSAttributedString(string: quiet, attributes: dim))
            }
        } else {
            line.append(NSAttributedString(string: words, attributes: dim))
        }
        if let queued {
            line.append(ChatBlockRenderer.separator(dim))
            line.append(NSAttributedString(string: queued, attributes: dim))
        }
        let truncates = NSMutableParagraphStyle()
        truncates.lineBreakMode = .byTruncatingTail
        line.addAttribute(.paragraphStyle, value: truncates, range: NSRange(location: 0, length: line.length))
        working.attributedStringValue = line
        working.setAccessibilityValue(said)
        let tail = progress?.tail ?? []
        if tail.isEmpty {
            if !workingTail.isHidden { workingTail.isHidden = true }
        } else {
            // Each line its own paragraph, cut at the column's edge rather than wrapped: the row stays three lines.
            workingTail.attributedStringValue = NSAttributedString(string: tail.joined(separator: "\n"), attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: Theme.chat(.dim),
                .paragraphStyle: truncates,
            ])
            if workingTail.isHidden { workingTail.isHidden = false }
        }
    }

    /// The card takes the keyboard when it appears, once a question, only while the composer is empty, the window is
    /// key and the keyboard is in this chat (R17): a draft keeps it, and Tab reaches the card.
    private func takeKeyboard(for question: String, draft: Bool) {
        guard focusedQuestion != question, !draft, let window, window.isKeyWindow, !card.hasKeyboard else { return }
        let responder = window.firstResponder
        let inChat = responder == nil || responder === window || (responder as? NSView).map { $0.isDescendant(of: self) } == true
        guard inChat else { return }
        focusedQuestion = question
        window.makeFirstResponder(card)
    }

    /// Where the keyboard goes when this chat is switched to: the question's card while one shows and no draft waits
    /// (as when it appears, R17), else the composer.
    var keyboardView: NSView {
        !card.isHidden && composer.textView.string.isEmpty ? card : composer.textView
    }

    /// The card goes; the keyboard it had goes back to the composer.
    private func hideCard() {
        guard !card.isHidden else { return }
        let had = card.hasKeyboard
        card.isHidden = true
        if had { window?.makeFirstResponder(composer.textView) }
    }

    /// A choice on the card: answered as answer_agent answers, if the question is still the one shown. A request that
    /// took the shown one's place since the card was drawn gets nothing: the choice was made for the other.
    private func answer(_ index: Int) {
        let shown: String? = card.decision?.requestID
        if case .session(let feed) = source {
            // The session's menu, as its keys pick: the digit, or past nine the arrows from the highlight and Return.
            guard let pending = feed.session.pending, shown == Self.requestID(pending), pending.options.indices.contains(index),
                  MCPControl.canType(tab) else {
                refreshState()
                return NSSound.beep()
            }
            tab.view.onKeyboard?()
            if index < 9 {
                tab.view.send(txt: String(index + 1))
            } else {
                let step = index - pending.highlighted
                tab.view.send(txt: String(repeating: step < 0 ? "\u{1b}[A" : "\u{1b}[B", count: abs(step)) + "\r")
            }
            AppDelegate.shared?.statusAccuracy.shouldClear(tab.id.uuidString, at: TerminalTab.now)
            return
        }
        // answer_agent with the id of the question shown: it answers nothing if the screen asks another by now.
        guard let id = shown, id == MCPControl.questionID(tab) else {
            refreshState()
            return NSSound.beep()
        }
        MCPControl.call("answer_agent", ["tab_id": tab.id.uuidString.lowercased(), "question_id": id, "choice": index + 1],
                        caller: nil) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if result.isError {
                        NSSound.beep()
                    } else if let tab = self?.tab {
                        // Answered: its needs-you should go within 2 s (plan 050 R21).
                        AppDelegate.shared?.statusAccuracy.shouldClear(tab.id.uuidString, at: TerminalTab.now)
                    }
                    self?.refreshState()
                }
            }
        }
    }

    /// A turn that ended since the chat last looked (plan 050 R18): said once, at medium priority, when the window is key;
    /// a window behind says it when it next becomes key. The chat's first look says nothing for what had already ended.
    func noteTurnEnd(in blocks: [ChatBlock]) {
        let firstLook = !state.lookedForTurnEnd
        state.lookedForTurnEnd = true
        guard let next = ChatTurnAnnouncement.next(in: blocks, said: state.announcedTurn, firstLook: firstLook, agent: agentName) else { return }
        state.announcedTurn = next.id
        // A newer end replaces one not said yet: only the latest is worth saying.
        state.turnToSay = next.words
        sayTurnEnd()
    }

    private func sayTurnEnd() {
        guard let words = state.turnToSay, let window, window.isKeyWindow else { return }
        state.turnToSay = nil
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        #if DEBUG
        Self.announcedTurns.append(words)
        #endif
    }

    /// The plan row's click: the transcript scrolls to the plan's checklist.
    @objc private func showPlan() {
        guard let id = transcript.blocks.last(where: { if case .plan = $0.content { return true } else { return false } })?.id,
              let range = transcript.range(of: id) else { return }
        transcript.textView.scrollRangeToVisible(range)
        transcript.textView.showFindIndicator(for: range)
    }

    private func follow(_ link: ChatLink) {
        switch link {
        case .toggle(let id):
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
            // The row the user folded or unfolded stays where it is, and raises no Jump to Latest.
            transcript.holdPlace(of: id)
            refresh()
        case .diff(let id):
            // The row's block id names its file: "<item>#change#<n>" live, "change:<call>:<n>" in a session.
            let found: String?
            switch source {
            case .live(let feed):
                found = LiveChat.changePath(id, in: feed.items)
            case .session(let feed):
                found = ChatTranscript.changePath(id, in: feed.session)
            }
            guard let path = found, !path.isEmpty else { return NSSound.beep() }
            let url = URL(fileURLWithPath: path.hasPrefix("/") ? path : (tab.directory as NSString).appendingPathComponent(path))
            (window?.windowController as? TerminalWindowController)?.showChanges(of: url)
        case .showAll(let id):
            transcript.showWhole(id)
            state.showAll = transcript.showAllIDs
        case .openInTerminal:
            showTerminal()
        case .loadEarlier:
            if case .live(let feed) = source { feed.loadEarlier() }
        case .image:
            // The transcript opens its pictures itself.
            break
        }
    }

    @objc private func showTerminal() { onShowTerminal?() }

    #if DEBUG
    /// For the self-test: each question the chat said to VoiceOver (when its window is key), in order.
    static var announced: [String] = []
    /// For the self-test: each turn's end the chat said, in order.
    static var announcedTurns: [String] = []
    #endif

    /// For the self-test: the blocks shown, and whether the card shows.
    var shownBlocks: [ChatBlock] { transcript.blocks }
    var showsCard: Bool { !card.isHidden }
    /// The rows under the conversation that show (working, the note, the card).
    var showsStateRows: Bool { !workingRow.isHidden || elsewhereRow?.isHidden == false || !card.isHidden }

    #if DEBUG
    /// For the self-test: the working row's words and its tail, while it shows.
    var workingWords: String? { workingRow.isHidden ? nil : shownWorking }
    var workingTailLines: [String] {
        workingRow.isHidden || workingTail.isHidden ? [] : workingTail.stringValue.components(separatedBy: "\n")
    }
    #endif
}

/// The plan row under the conversation (plan 048 R4): a click, VoiceOver's press, or Space or Return while it has the
/// keyboard shows the plan (plan 050 R34). It takes the keyboard only through the key view loop, never by a click.
final class ChatPlanRow: NSTextField {
    var onPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onPress, !isHidden else { return false }
        onPress()
        return true
    }

    override var acceptsFirstResponder: Bool { !isHidden && onPress != nil }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill() }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.isEmpty, event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76 {
            onPress?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Which agent the chat is with, at a glance (plan 050 U31): its mark in its own colour, its name, and the model in a
/// small pill beside it, top left over the conversation, opposite the terminal and chat buttons. It says only who; the
/// turn's state is said under the newest prompt. On the chat's own paper, so text scrolled under it never shows through.
final class ChatIdentityRow: NSView {
    private let mark = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let model = NSTextField(labelWithString: "")
    private let pill = NSView()
    private(set) var shown: (agent: AgentIdentity, model: String?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        mark.imageScaling = .scaleProportionallyDown
        mark.setContentHuggingPriority(.required, for: .horizontal)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        model.lineBreakMode = .byTruncatingMiddle
        model.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 4
        pill.layer?.borderWidth = 0.5
        model.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(model)
        NSLayoutConstraint.activate([
            model.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 5),
            model.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -5),
            model.topAnchor.constraint(equalTo: pill.topAnchor, constant: 1),
            model.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -1),
        ])
        let row = NSStackView(views: [mark, name, pill])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.detachesHiddenViews = true
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        for view in [mark, name, model] as [NSView] { view.setAccessibilityElement(false) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        themedBackground(Theme.background)
        pill.themedBorder(Theme.chat(.faint))
    }

    /// Shows `agent` and `model` at `sizes`, set only when either changes.
    func show(_ agent: AgentIdentity, model words: String?, sizes: ChatTextSizes) {
        let words = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        if let shown, shown.agent == agent, shown.model == words, name.font?.pointSize == CGFloat(sizes.secondary) { return }
        shown = (agent, words)
        let size = CGFloat(sizes.secondary)
        mark.image = Theme.agentSymbol(agent, size: size)
        name.font = .systemFont(ofSize: size, weight: .semibold)
        name.textColor = Theme.chat(.text)
        name.stringValue = agent.name
        model.font = .monospacedSystemFont(ofSize: max(size - 1, 9), weight: .regular)
        model.textColor = Theme.chat(.dim)
        model.stringValue = words ?? ""
        pill.isHidden = words == nil
        toolTip = words.map { "\(agent.name) \u{00B7} \($0)" } ?? agent.name
        setAccessibilityLabel(words.map { "\(agent.name), model \($0)" } ?? agent.name)
    }

    #if DEBUG
    /// For the self-test: the name and the model as shown.
    var words: (name: String, model: String?) { (name.stringValue, pill.isHidden ? nil : model.stringValue) }
    #endif
}
