import Foundation

/// What a tab's status dot shows.
public enum TabState: String, Sendable {
    case idle, working, done, failed, attention
}

/// Something worth a system notification.
public struct TabNotice: Equatable, Sendable {
    public let state: TabState
    public let command: String
    public let program: String
    public let kind: CommandKind
    /// The program is still running (an agent waiting for input), as opposed to finished.
    public let stillRunning: Bool
    /// An agent's question when it is blocked on a decision ("Do you want to make this edit to x?").
    public var question: String? = nil
    /// What the decision would let it do, when the chat knows (plan 050 R20): "Bash: swift build -c release".
    public var action: String? = nil
    /// How long the work took, for a finished command or an agent that stopped; infinite for a bell.
    public var duration: TimeInterval = 0
    /// The attention came from the program itself (a bell, OSC 9 or OSC 777), not from Next Term.
    public var fromProgram = false
    /// A program's own notification's words (OSC 9 or OSC 777), shown as they are. On an agent's finish, the words it
    /// sent as its turn ended.
    public var message: String? = nil

    public init(state: TabState, command: String, program: String, kind: CommandKind, stillRunning: Bool,
                question: String? = nil, duration: TimeInterval = 0, fromProgram: Bool = false, message: String? = nil,
                action: String? = nil) {
        self.state = state
        self.command = command
        self.program = program
        self.kind = kind
        self.stillRunning = stillRunning
        self.question = question
        self.duration = duration
        self.fromProgram = fromProgram
        self.message = message
        self.action = action
    }

    /// A decision notification's title: "claude needs your decision".
    public static func decisionTitle(_ agent: String) -> String {
        "\(agent.isEmpty ? "The agent" : agent) needs your decision"
    }

    /// A decision notification's body (plan 050 R20): the blocked action, then the question, when both are known and say
    /// different things ("Bash: swift build -c release · Allow?"); else whichever is known.
    public static func decisionBody(action: String?, question: String?) -> String {
        let action = action.flatMap { $0.isEmpty ? nil : $0 }
        let question = question.flatMap { $0.isEmpty ? nil : $0 }
        guard let action else { return question ?? "" }
        guard let question, question != action else { return action }
        return action + " \u{00B7} " + question
    }

    /// The state in words wherever one line names it (a tab's tooltip, Go to Agent, the window column): the action when
    /// known, the screen's question only when it is not (plan 050 R20).
    public static func decisionState(action: String?, question: String?) -> String? {
        guard let shown = action.flatMap({ $0.isEmpty ? nil : $0 }) ?? question else { return nil }
        return "Needs your decision: \(shown)"
    }

    /// The body this notice's decision gets.
    public var decisionBody: String { Self.decisionBody(action: action, question: question) }
}

/// The per-tab status state machine. Pure logic, driven by events with explicit timestamps
/// (seconds), so it is fully unit-testable.
public struct TabStatus {
    /// Output this soon after a keystroke or resize is echo or redraw, not work.
    public static let echoWindow: TimeInterval = 0.2
    /// An agent silent for this long has stopped and is waiting for you.
    public static let quietAfter: TimeInterval = 2.5
    /// Only notify for work that took at least this long: the shortest choice in Settings › Notifications,
    /// which can ask for longer (NotificationSettings).
    public static let notifyAfter: TimeInterval = 5
    /// An agent's screen must say it stopped for this long before its notice goes out: one frame without
    /// the working hint (drawn halfway between two chunks, or the hint cut short in a narrow pane) is not a stop.
    public static let stopSettles: TimeInterval = 1
    /// An agent whose screen is read sends its own notice ("Permission needs input", "Session error") as it asks or
    /// stops, before Next Term's next look at its screen (every 0.25 to 0.5 s). Its words wait this long for that look:
    /// a question then posts its decision notice alone, and a stop carries them on its finish notice.
    public static let wordsWait: TimeInterval = 2

    /// The user is looking at this tab (active tab of the key window).
    public private(set) var visible = false
    /// Shell integration reported in; process polling then only refines what it says.
    public private(set) var integrated = false
    public private(set) var running = false
    /// The command line as typed.
    public private(set) var command = ""
    /// `command` with its aliases expanded (`gl` is `git pull` with oh-my-zsh), from the shell
    /// integration; empty when nothing in it was expanded.
    public private(set) var expandedCommand = ""
    /// Program name of `command`, worked out once when it starts.
    public private(set) var program = ""
    public private(set) var kind: CommandKind = .command
    /// What runs hosts agents and reports their states itself (herdr): it is followed through them, and leaving it is
    /// no finish.
    public private(set) var hostsAgents = false
    public private(set) var exitCode: Int32?
    /// done / failed / attention the user has not seen yet.
    public private(set) var unseen: TabState?
    /// The agent's last turn ended on an error, as it reported: from then until it works again or exits, seen or not, so
    /// whoever waits on the tab is never told a failed turn finished.
    public private(set) var turnFailed = false
    /// The agent's own words for that error, if any.
    public private(set) var turnFailure: String?
    /// The question an agent is waiting on you to answer, read from its screen.
    public private(set) var question: String?
    /// Counts the questions asked in this tab: a new question (even with the same words) gets a new
    /// number, so an answer meant for one never lands on the next (see MCPServer.questionID).
    public private(set) var questionSerial = 0
    /// The agent's own screen has shown its working or question hint during this run, so the screen is
    /// trusted over output timing (an idle agent may keep redrawing a status line). An agent with a footer of its own
    /// (`AgentActivity.ready`) is synced by its question only until its footer shows again, unless its working hint
    /// has shown too.
    public private(set) var screenSynced = false
    /// The agent's own footer (`AgentActivity.ready`, OpenCode's) has been on screen this run.
    private var footerSeen = false
    /// Its working hint has been on screen this run: from then on its footer alone means it stopped.
    private var workingSeen = false
    /// A bell's notice has gone out since the agent's screen last said it stopped (`bell`): one a stop.
    private var stopRang = false
    /// The agent's screen showed nothing at the last look (`AgentActivity.blank`): it is between screens, so output going
    /// quiet is no finish.
    private var screenBlank = false
    /// Jobs the shell holds (suspended or in the background), reported by the zsh integration.
    public private(set) var jobs = 0
    public private(set) var jobSummary = ""
    /// Commands started so far (with or without integration): something ran, however briefly.
    public private(set) var commandsStarted = 0
    /// Of those, the ones polling caught before the shell integration first reported in: a theme's
    /// `mkdir` or subshell while the shell starts, not something the user ran.
    public private(set) var startupCommands = 0
    /// Commands run after the shell started.
    public var commandsRun: Int { commandsStarted - startupCommands }
    /// In a tab whose shell has no integration (every remote tab), how many commands polling caught before it first saw
    /// the shell in front; nil until it has. What runs in front as such a tab starts was not started at its prompt: the
    /// program a server's tmux kept running when the tab reattached, herdr, or what the shell's startup runs.
    public private(set) var startsBeforePrompt: Int?
    /// Commands started at the shell's prompt. With the integration, those after it first reported in (`commandsRun`);
    /// without it, those polling caught once it had seen the shell in front, so a program already in front as the tab
    /// started is none of them.
    public var commandsAtPrompt: Int {
        if everIntegrated { return commandsRun }
        guard let startsBeforePrompt else { return 0 }
        return commandsStarted - startsBeforePrompt
    }

    private var everIntegrated = false
    private var startedAt: TimeInterval = 0
    private var lastInputAt: TimeInterval = -.infinity
    private var lastOutputAt: TimeInterval = -.infinity
    private var busy = false
    private var busySince: TimeInterval = 0
    /// Kernel name of the polled foreground process, to notice when it changes.
    private var polledName = ""
    private var pendingNotice: TabNotice?
    /// The agent's screen said it stopped: when, since when it had worked, and the notice that waits for
    /// `stopSettles` (see tick()). Working again before then is the same turn.
    private var lastStop: (at: TimeInterval, since: TimeInterval, notice: TabNotice?)?
    /// An agent's own words that wait for its screen (`wordsWait`), and when they came.
    private var heldWords: (text: String, at: TimeInterval)?
    /// The words this turn sent, alone or on its finish: a finish that follows carries them, and no more go out until
    /// the tab is seen or the agent works again.
    private var turnWords: String?

    public init() {}

    /// When the running command started, on the clock the tab passes in as `now`; nil at the prompt.
    public var runningSince: TimeInterval? { running ? startedAt : nil }

    /// The status mark. Only AI agents show "working", in step with what the agent itself shows;
    /// other programs show nothing while they run, then done or failed.
    public var state: TabState {
        if unseen == .attention || question != nil { return .attention }
        if running && kind == .agent && busy { return .working }
        return unseen ?? .idle
    }

    /// Seconds since its terminal last printed (a keystroke's echo aside), on the clock passed as `now`.
    public func sinceOutput(at now: TimeInterval) -> TimeInterval { now - lastOutputAt }

    /// Whether the windows' beat counts this tab as running something (TickerPace.counts): an agent quiet at its prompt
    /// does not.
    public func keepsPace(at now: TimeInterval) -> Bool {
        TickerPace.counts(running: running, agent: kind == .agent, state: state,
                          settling: busy || lastStop != nil || heldWords != nil || pendingNotice != nil, sinceOutput: now - lastOutputAt)
    }

    // MARK: events from the shell integration

    /// `typed` is the line as entered; `expanded` has aliases expanded (zsh's preexec $3), which is how
    /// `claude-auto` (an alias for `claude …`) is recognised as an agent.
    public mutating func commandStarted(_ typed: String, expanded: String? = nil, at now: TimeInterval) {
        if typed.trimmingCharacters(in: .whitespaces).hasPrefix("exec ") {
            // `exec zsh`, `exec ssh …`: this shell, and its integration, is being replaced.
            // Process polling follows whatever runs next. (Execs hidden in functions or aliases,
            // like `omz reload`, are caught by the kernel instead: see shellReplaced().)
            shellReplaced()
            return
        }
        integrationReported()
        start(typed, kind: max(CommandClassifier.kind(of: typed), expanded.map(CommandClassifier.kind(of:)) ?? .command), at: now)
        hostsAgents = CommandClassifier.hostsAgents(typed) || (expanded.map(CommandClassifier.hostsAgents) ?? false)
        if hostsAgents { screenSynced = true } // its agents' states say when it works, never its output
        expandedCommand = expanded ?? ""
        let typedProgram = CommandClassifier.programName(typed)
        if typedProgram.isEmpty, let expanded { program = CommandClassifier.programName(expanded) }
    }

    public mutating func commandFinished(exitCode code: Int32?, at now: TimeInterval) {
        integrationReported()
        guard running else { return } // a bare Enter at the prompt
        finish(exitCode: code, at: now)
    }

    public mutating func jobsChanged(count: Int, summary: String) {
        jobs = max(0, count)
        jobSummary = summary
    }

    /// The kernel saw the shell process exec something else: its integration is gone.
    public mutating func shellReplaced() {
        integrated = false
        running = false
        busy = false
        question = nil // whatever asked it is gone with the shell
        clearFailure()
        screenSynced = false
        lastStop = nil
        jobs = 0
        jobSummary = ""
        polledName = ""
    }

    /// The shell itself ended with a non-zero status; the tab stays open to show why.
    public mutating func shellExited(code: Int32?) {
        running = false
        busy = false
        lastStop = nil
        clearFailure()
        exitCode = code
        mark(.failed, duration: 0)
    }

    // MARK: events from polling the pty's foreground process (twice a second)

    /// `process` nil means the foreground could not be read (for example, a pipeline's first
    /// process already exited): keep the current state rather than guess "idle".
    public mutating func observe(_ process: ForegroundProcess?, at now: TimeInterval) {
        guard let process else { return }
        if integrated {
            // The integration knows when commands start and end. Polling only sees through what the
            // command line hides: a shell function such as `claude-auto-danger` that runs an agent.
            if running, kind == .command, !process.isShell, CommandClassifier.kind(of: process) == .agent {
                kind = .agent
                program = CommandClassifier.programName(of: process)
                busy = now - lastOutputAt < Self.quietAfter
                busySince = now
            }
            return
        }
        if process.isShell {
            if running { finish(exitCode: nil, at: now) }
            if startsBeforePrompt == nil { startsBeforePrompt = commandsStarted }
            polledName = ""
            return
        }
        if !running || process.name != polledName {
            let wasRunning = running
            let started = startedAt
            start(process.commandLine, kind: CommandClassifier.kind(of: process), at: now)
            program = CommandClassifier.programName(of: process)
            hostsAgents = CommandClassifier.hostsAgents(process)
            if hostsAgents { screenSynced = true }
            if wasRunning { startedAt = started } // same job, different process in front
        }
        polledName = process.name
    }

    // MARK: a remote tab whose agents a host reports (herdr)

    /// The tab shows a program that hosts agents and reports their state itself (herdr on a server):
    /// treat it as one agent, so `observe(agentScreen:)` takes the states the host reports.
    public mutating func observeAgentHost(_ name: String, at now: TimeInterval) {
        if running && kind == .agent && program == name {
            hostsAgents = true
            screenSynced = true
            return
        }
        start(name, kind: .agent, at: now)
        program = name
        hostsAgents = true
        screenSynced = true // the host's report is the truth; its UI redrawing is not work
    }

    // MARK: what an agent's screen shows

    /// Call a few times a second for a running agent with what its screen shows.
    public mutating func observe(agentScreen activity: AgentActivity, at now: TimeInterval) {
        guard running, kind == .agent else { return }
        settleStop(at: now)
        screenBlank = activity == .blank
        switch activity {
        case .working:
            screenSynced = true
            workingSeen = true
            answered()
            if !busy {
                busy = true
                if lastStop == nil { turnWords = nil } // a new turn
                stopRang = false
                // Within a second of a stop: one frame without the hint, and the same turn goes on.
                busySince = lastStop?.since ?? now
                if unseen == .done || unseen == .failed { unseen = nil }
                clearFailure()
            }
            lastStop = nil
        case .asking(let asked):
            screenSynced = true
            if busy { busy = false }
            lastStop = nil // a decision, not a finish
            heldWords = nil // its notice says it
            guard question != asked else { return }
            // Other words are another question with another number, so an id held for one never answers the next. When
            // only the request's own selection moved (OpenCode 2.x, AgentScreen.selectionMoved), no second notification.
            let moved = question.map { (shown: String) -> Bool in AgentScreen.selectionMoved(from: shown, to: asked) } ?? false
            question = asked
            questionSerial += 1
            askedAt = now
            if !moved { markQuestion(asked) }
        case .ready:
            // The agent's own footer, without its working hint.
            let first = !footerSeen
            footerSeen = true
            answered()
            guard workingSeen else {
                // Its working hint has not shown this run, so the footer may be there while it works (a release whose
                // hint the table lacks): output timing says when it works, and nothing it times ends a turn (tick()).
                // Its first frame ends what output timing called work so far: that was the agent drawing itself.
                screenSynced = false
                if first {
                    busy = false
                    lastStop = nil
                }
                return
            }
            screenSynced = true
            stopped(at: now)
        case .waiting:
            // Its own prompt, from an agent whose working hint is known to show: the screen says it waits.
            screenSynced = true
            answered()
            guard workingSeen else {
                // Its startup drawing (or a screen before its prompt), not a turn: no done, no notice.
                busy = false
                lastStop = nil
                return
            }
            stopped(at: now)
        case .failed(let words):
            screenSynced = true
            let asked = question != nil // a turn that failed while its question was open says no working in between
            answered()
            failed(words, turn: workingSeen || asked, at: now)
        case .blank:
            // Nothing on screen: it stays as it was (`screenBlank` keeps output timing from ending a turn).
            break
        case .idle:
            // An agent with a footer of its own that shows none of its shapes (OpenCode in a sub-agent's session,
            // which draws a footer of its own): no sign either way, so it stays as it was. Its question has gone.
            if footerSeen {
                answered()
                return
            }
            // Before the screen has shown its hints this run, the output timing decides (see tick()).
            guard screenSynced else { return }
            answered()
            stopped(at: now)
        }
    }

    /// The screen says the agent stopped: a finish, whose notice waits for `stopSettles`.
    private mutating func stopped(at now: TimeInterval) {
        guard busy else { return }
        busy = false
        lastStop = (now, busySince, marked(.done, duration: now - busySince))
    }

    /// The agent says its turn ended on an error: a stop marked failed, also when it asked or said it stopped just
    /// before. `turn`: this run has had one; an error it starts with is on its screen.
    private mutating func failed(_ words: String?, turn: Bool, at now: TimeInterval) {
        if turnFailed {
            turnFailure = words ?? turnFailure
            return
        }
        guard turn else { return }
        let since = lastStop?.since ?? (workingSeen ? busySince : now)
        if unseen == .attention { unseen = nil } // a bell before it: the failure is the news
        busy = false
        turnFailed = true
        turnFailure = words
        lastStop = (now, since, marked(.failed, duration: now - since))
    }

    private mutating func clearFailure() {
        turnFailed = false
        turnFailure = nil
    }

    /// When the question now shown was asked (0: none yet): how long a needs-you has been set (StatusAccuracy).
    public private(set) var askedAt: TimeInterval = 0
    /// The amber mark came from a question, so answering it clears the mark.
    private var markedForQuestion = false

    /// The question went away (answered, or the agent moved on).
    private mutating func answered() {
        guard question != nil else { return }
        question = nil
        if markedForQuestion && unseen == .attention { unseen = nil }
        markedForQuestion = false
    }

    /// A decision is needed: amber mark and a notification, even if the agent only just started.
    private mutating func markQuestion(_ asked: String) {
        guard !visible else { return }
        unseen = .attention
        markedForQuestion = true
        pendingNotice = TabNotice(state: .attention, command: command, program: program, kind: kind, stillRunning: true, question: asked)
    }

    // MARK: activity

    public mutating func input(at now: TimeInterval) { lastInputAt = now }
    public mutating func resized(at now: TimeInterval) { lastInputAt = now }

    public mutating func output(at now: TimeInterval) {
        if now - lastInputAt < Self.echoWindow { return }
        lastOutputAt = now
        if screenSynced { return } // the agent's screen says when it works
        if running && kind != .command && !busy {
            busy = true
            busySince = now
            if unseen == .done || unseen == .failed { unseen = nil }
            clearFailure()
        }
    }

    /// BEL, or an OSC 9 / OSC 777 notification from the program, with its words when it gave some. An agent whose screen
    /// is read says with its words what its screen will show: they wait for it (`wordsWait`) and give no amber mark.
    public mutating func bell(notice words: ProgramNotice? = nil, at now: TimeInterval) {
        if let words, running, kind == .agent, screenSynced {
            // While it asks, its decision notice says more; one notice of its words until seen or it works again.
            guard !visible, question == nil, heldWords == nil, turnWords == nil else { return }
            heldWords = (words.body, now)
            return
        }
        if words == nil, running, kind == .agent, screenSynced, !busy, question == nil {
            // An agent whose screen says it stopped and asks nothing rings as it finishes (Codex's turn-complete bell,
            // Claude Code's terminal_bell): its notice goes, once a stop, but the finish is the mark, not an amber one.
            guard !visible, !stopRang else { return }
            stopRang = true
            pendingNotice = TabNotice(state: .attention, command: command, program: program, kind: kind, stillRunning: running,
                                      duration: .infinity, fromProgram: true)
            return
        }
        guard var notice = marked(.attention, duration: .infinity, fromProgram: true) else { return }
        notice.message = words?.body
        pendingNotice = notice
    }

    /// Held words go out on their own once their wait is over, unless a stop is settling (they ride on its notice) or
    /// another notice waits to be taken (they go on the next tick).
    private mutating func releaseWords(at now: TimeInterval) {
        guard let held = heldWords, now - held.at >= Self.wordsWait, lastStop == nil, pendingNotice == nil else { return }
        sendWords()
    }

    /// The held words as a notice of their own: the program's, with no mark (its screen gives the mark).
    private mutating func sendWords() {
        guard let held = heldWords else { return }
        heldWords = nil
        turnWords = held.text
        pendingNotice = TabNotice(state: .attention, command: command, program: program, kind: kind, stillRunning: running,
                                  duration: .infinity, fromProgram: true, message: held.text)
    }

    /// Next Term's own call to the tab, such as ssh asking for a password: attention like a bell, but not
    /// the program's, so the setting for programs' bells leaves it alone.
    public mutating func needsAttention() {
        mark(.attention, duration: .infinity)
    }

    /// Call a few times a second.
    public mutating func tick(at now: TimeInterval) {
        settleStop(at: now)
        releaseWords(at: now)
        guard busy, !screenSynced, !screenBlank, now - lastOutputAt >= Self.quietAfter else { return }
        busy = false
        // An agent whose own footer has shown this run, and not yet its working hint: what output timing saw was no
        // turn of its own (its startup, a redraw), or one whose end its screen cannot tell. No done, no notice.
        let ownTurn = workingSeen || !footerSeen
        if running && kind == .agent && ownTurn { mark(.done, duration: lastOutputAt - busySince) }
    }

    /// The screen has said the agent stopped for `stopSettles`: the stop is real, and its notice goes out
    /// (unless you have looked at the tab since).
    private mutating func settleStop(at now: TimeInterval) {
        guard let stop = lastStop, now - stop.at >= Self.stopSettles else { return }
        lastStop = nil
        guard !visible else { return }
        guard var notice = stop.notice else {
            // Too short a turn for a notice: its words go alone (releaseWords, if another notice waits).
            if pendingNotice == nil { sendWords() }
            return
        }
        // The agent's words of this turn (held for this stop, or sent while its screen was late) are the finish's.
        if let held = heldWords {
            heldWords = nil
            turnWords = held.text
        }
        notice.message = turnWords
        pendingNotice = notice
    }

    public mutating func setVisible(_ isVisible: Bool) {
        visible = isVisible
        guard isVisible else { return }
        unseen = nil
        heldWords = nil // seen, with what it says on screen
        turnWords = nil
    }

    /// The tab's own notices are off: a herdr tab whose agents are followed one by one posts theirs instead, so none
    /// comes twice. Its marks are as before.
    public var suppressesNotices = false

    public mutating func takeNotice() -> TabNotice? {
        defer { pendingNotice = nil }
        return suppressesNotices ? nil : pendingNotice
    }

    // MARK: internals

    private mutating func integrationReported() {
        if !everIntegrated { startupCommands = commandsStarted }
        everIntegrated = true
        integrated = true
    }

    private mutating func start(_ commandLine: String, kind newKind: CommandKind, at now: TimeInterval) {
        commandsStarted += 1
        running = true
        command = commandLine
        expandedCommand = ""
        program = CommandClassifier.programName(commandLine)
        kind = newKind
        hostsAgents = false
        startedAt = now
        busy = false
        lastStop = nil
        heldWords = nil
        turnWords = nil
        question = nil
        screenSynced = false
        footerSeen = false
        workingSeen = false
        screenBlank = false
        stopRang = false
        exitCode = nil
        clearFailure()
        if unseen == .done || unseen == .failed { unseen = nil }
    }

    private mutating func finish(exitCode code: Int32?, at now: TimeInterval) {
        let finishedKind = kind
        running = false
        busy = false
        lastStop = nil // the agent exited: that is the news, not its last stop
        clearFailure()
        question = nil
        exitCode = code
        // Leaving vim or ssh is not news, nor leaving herdr (its agents' news is their own).
        if finishedKind == .interactive || hostsAgents { return }
        mark(code == nil || code == 0 ? .done : .failed, duration: now - startedAt)
    }

    /// Something happened the user should know about. Ignored while they are looking at the tab.
    private mutating func mark(_ newState: TabState, duration: TimeInterval, fromProgram: Bool = false) {
        if let notice = marked(newState, duration: duration, fromProgram: fromProgram) { pendingNotice = notice }
    }

    /// Marks the tab, and returns the notice it is worth (nil: none), for the caller to post or hold.
    private mutating func marked(_ newState: TabState, duration: TimeInterval, fromProgram: Bool = false) -> TabNotice? {
        guard !visible else { return nil }
        let wasAttention = unseen == .attention
        if !wasAttention || newState == .attention { unseen = newState }
        // Attention notifies once until seen: a program ringing the bell in a loop is one notice, not 500.
        let notify = newState == .attention ? !wasAttention : duration >= Self.notifyAfter
        guard notify else { return nil }
        return TabNotice(state: newState, command: command, program: program, kind: kind, stillRunning: running,
                         duration: duration, fromProgram: fromProgram)
    }
}
