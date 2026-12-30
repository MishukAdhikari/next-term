import AppKit
import NextTermCore
import NextTermScreen
import SwiftTerm

/// SwiftTerm's local-process view, with hooks for the activity the status machine needs.
final class NextTermView: LocalProcessTerminalView {
    static let scrollbackLines = 10_000

    var onOutput: (() -> Void)?
    var onInput: (() -> Void)?
    /// A key you pressed in the view (TerminalWindow.sendEvent) or a paste: you, not Next Term or an agent
    /// over MCP, which send text without either.
    var onKeyboard: (() -> Void)?
    var onBell: (() -> Void)?
    /// Only beep for the tab the user is looking at; background tabs show a dot instead.
    var beepAllowed = true
    /// False once the shell has ended: there is nothing left to send keystrokes to.
    var acceptsInput = true
    /// An agent opened this tab over MCP and the user hasn't chosen it yet: it takes no keyboard (TerminalWindow refuses
    /// it) until they click it, pick its tab, move to its pane, or paste or drop into it, so nothing meant for the tab
    /// they were typing in lands in an agent's prompt (AgentArrival). A hint at its top says so.
    var awaitsChoice = false {
        didSet { if awaitsChoice != oldValue { showChoiceHint() } }
    }
    /// What the hint says.
    var choiceHint = "An agent opened this tab. Click to type here." {
        didSet { hintView?.stringValue = choiceHint }
    }
    private var hintView: NSTextField?
    /// The prompt ⌘↑ / ⌘↓ last jumped to (TerminalPromptKeys), in scroll-invariant rows, with where the view was then:
    /// the next jump goes on from it while the view stays there.
    var promptJump: (row: Int, top: Int)?
    /// The rows ⇧⌘↑ / ⇧⌘↓ selected so far, in scroll-invariant rows: each press grows it by one prompt.
    var promptSelection: (from: Int, to: Int)?

    /// Its look changed (Settings › General › Appearance, the Mac's under Match System): its palette follows, as it sees
    /// the look itself, in a window in front or behind (a merged window's other tab). ThemeWatch's pass covers the rest.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        Theme.applyColours(to: self)
    }

    private func showChoiceHint() {
        hintView?.removeFromSuperview()
        hintView = nil
        guard awaitsChoice else { return }
        let hint = NSTextField(labelWithString: choiceHint)
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        hint.textColor = Theme.ui(.onToast)
        hint.drawsBackground = true
        hint.backgroundColor = Theme.ui(.toastFill).withAlphaComponent(0.72)
        hint.alignment = .center
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 5
        hint.layer?.masksToBounds = true
        hint.setAccessibilityLabel(choiceHint)
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hint)
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16),
        ])
        hintView = hint
    }

    /// A line over the terminal's top for a few seconds, in the hint's style: what Next Term could not do in a program
    /// that draws the whole screen (herdr), where nothing may be written into the terminal itself.
    /// `at`: beside that point instead (a click), fading away after.
    func showNote(_ text: String, at point: NSPoint? = nil) {
        noteView?.removeFromSuperview()
        let note = NSTextField(labelWithString: SecretMask.current.mask(text))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        note.textColor = Theme.ui(.onToast)
        note.drawsBackground = true
        note.backgroundColor = Theme.ui(.toastFill).withAlphaComponent(0.72)
        note.lineBreakMode = .byTruncatingTail
        note.wantsLayer = true
        note.layer?.cornerRadius = 5
        note.layer?.masksToBounds = true
        if let point {
            note.lineBreakMode = .byTruncatingMiddle // a path says the most at its ends
            note.sizeToFit()
            let size = NSSize(width: min(note.frame.width, bounds.width - 16), height: note.frame.height)
            let above = point.y + 12
            note.frame = NSRect(x: max(8, min(point.x - size.width / 2, bounds.width - size.width - 8)),
                                y: above + size.height <= bounds.height - 4 ? above : point.y - size.height - 12,
                                width: size.width, height: size.height)
            addSubview(note)
        } else {
            note.translatesAutoresizingMaskIntoConstraints = false
            addSubview(note)
            NSLayoutConstraint.activate([
                note.topAnchor.constraint(equalTo: topAnchor, constant: awaitsChoice ? 30 : 6),
                note.centerXAnchor.constraint(equalTo: centerXAnchor),
                note.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16),
            ])
        }
        noteView = note
        NSAccessibility.post(element: note, notification: .announcementRequested,
                             userInfo: [.announcement: note.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak note] in
            guard let note, self?.noteView === note else { return }
            self?.noteView = nil
            guard point != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return note.removeFromSuperview() }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                note.animator().alphaValue = 0
            }, completionHandler: { note.removeFromSuperview() })
        }
    }

    private(set) var noteView: NSTextField?

    /// Suggestions while typing hide on these (GhostSession): a paste, a scroll, a selection, marked text (an input method),
    /// and the screen switched.
    var onPaste: (() -> Void)?
    var onScrolled: (() -> Void)?
    var onSelection: (() -> Void)?
    var onMarkedText: (() -> Void)?
    var onScreenSwitched: (() -> Void)?

    /// The alternate screen on or off (DECSET or DECRST 1049, 1047, 47), or a full reset: SwiftTerm says so as it parses
    /// them, whatever fed the bytes, the shell's output (`dataReceived`) or text Next Term feeds in itself (`feed`), which
    /// never reaches `onOutput`.
    override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        onScreenSwitched?()
    }

    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)
        runButton?.hide()
        onScrolled?()
    }

    // MARK: the Run button on a `! command` line (RunLineButton)

    var runButton: RunLineButton?
    var runPointer: RunLinePointer?
    /// Whether `! command` lines get a Run button here: while an agent runs in the tab.
    var runsPrintedCommands: () -> Bool = { false }
    /// Runs a `! command` line's command, in a new pane below the tab.
    var runPrinted: ((String) -> Void)?

    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        onSelection?()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onMarkedText?()
    }

    /// No inline predictions from macOS beside or in place of the suggestion while typing.
    @available(macOS 14.0, *)
    @objc var inlinePredictionType: NSTextInputTraitType {
        get { .no }
        set {}
    }

    /// Takes keystrokes before the program would (a remote tab waiting to reconnect); true: handled.
    var interceptInput: ((ArraySlice<UInt8>) -> Bool)?
    /// Tab completion's ordered writer (CompletionSession): true, the write waits and goes out later.
    var completionGate: ((ArraySlice<UInt8>) -> Bool)?
    /// Each write `inputWrites` counts, as it comes, before that gate: a line it ends is one Next Term can no longer name
    /// for zsh's history (TerminalTab.history).
    var onWrite: ((ArraySlice<UInt8>) -> Void)?
    /// Writes into the shell other than the terminal's own answers: every key, paste and drop, and all text anything types
    /// into the tab (Insert Path, a suggested command, Send to Agent, MCP, the restore itself). A restored action types
    /// only onto a line nothing else wrote to (`RestoreLayout.LineWatch`), whether or not what wrote said it was the user.
    private(set) var inputWrites = 0
    /// The terminal is answering a program's question (where the cursor is, its colours, focus), which is not input.
    private var answering = false
    /// The shell has printed something.
    private var hasOutput = false
    /// What the shell printed, watched from its first byte while a restore may feed a note into the tab
    /// (`watchSequences`), the notes waiting for it to be between sequences, and whether the watch ends once they are fed.
    private var sequences: TerminalText.SequenceWatch?
    private var waitingNotes: [String] = []
    private var watchEnds = false

    /// Undo and Redo follow TerminalUndo: never the window's undo manager from here.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        validateUndo(item) ?? validatePromptKeys(item) ?? super.validateUserInterfaceItem(item)
    }

    /// A key Clear Buffer shares with a command for everywhere (⌘K, Commit… under the JetBrains set) is Clear
    /// Buffer's here, before the menus, while this terminal has the keyboard (KeyboardShortcuts.terminalKeys).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let item = KeyboardShortcuts.shared.terminalItem(for: event),
              let action = item.action else { return super.performKeyEquivalent(with: event) }
        NSApp.sendAction(action, to: item.target, from: item)
        return true
    }

    /// Bytes of output parsed so far: what is new since a poll last looked (the served-URL scan).
    private(set) var outputBytes = 0

    override func dataReceived(slice: ArraySlice<UInt8>) {
        hasOutput = true
        super.dataReceived(slice: slice) // parse first: OSC marks in this chunk update the status
        outputBytes &+= slice.count
        WindowTicker.shared.noteOutput() // while idle, a command may have started: the beat looks again
        if sequences != nil { watched(slice) }
        onOutput?()
    }

    /// Starts watching what the shell prints, so a note can be fed between sequences (`feedBetweenSequences`). Only
    /// before the shell has printed anything: a watch started later could not tell where its output stands.
    func watchSequences() {
        guard !hasOutput, sequences == nil else { return }
        sequences = TerminalText.SequenceWatch()
        watchEnds = false
    }

    /// No more notes will be fed: the watch stops once those waiting are fed.
    func endSequenceWatch() {
        watchEnds = true
        if waitingNotes.isEmpty { sequences = nil }
    }

    /// Feeds `text`, ready to feed (no sequence of its own left open), once what the shell printed is between sequences
    /// (TerminalText.SequenceWatch): now, or after the first read that leaves it there. Text fed inside one would join
    /// it. Unwatched, now.
    func feedBetweenSequences(_ text: String) {
        guard let sequences, !sequences.isBetweenSequences else { return feed(text: text) }
        waitingNotes.append(text)
    }

    /// A read the terminal parsed, followed by the watch; the notes waiting are fed once it ends between sequences.
    private func watched(_ slice: ArraySlice<UInt8>) {
        sequences?.read(slice)
        guard sequences?.isBetweenSequences == true, !waitingNotes.isEmpty || watchEnds else { return }
        let notes = waitingNotes
        waitingNotes = []
        for note in notes { feed(text: note) }
        if watchEnds { sequences = nil }
    }

    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        answering = true
        defer { answering = false }
        // A right or middle release being reported: SwiftTerm 1.20 sends every SGR release as the left button's.
        super.send(source: source, data: releasing.map { MouseReport.sgrRelease(data, button: $0) } ?? data)
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if let interceptInput, interceptInput(data) { return }
        guard acceptsInput else { return }
        if !answering {
            inputWrites += 1
            onWrite?(data)
        }
        if let completionGate, completionGate(data) { return }
        onInput?()
        super.send(source: source, data: Self.withoutScreenChecksum(data))
    }

    /// Tab completion's own keys, and the writes it held, past its gate.
    func sendPastGate(_ data: ArraySlice<UInt8>) {
        guard acceptsInput else { return }
        onInput?()
        super.send(source: self, data: Self.withoutScreenChecksum(data))
    }

    /// DECRQCRA asks the terminal for a checksum of a screen rectangle; for one cell, the checksum is the
    /// character itself, so anything that can print to the terminal (a remote host over ssh) could read
    /// the whole screen back cell by cell. SwiftTerm always answers, so answer "0000" for every request.
    static func withoutScreenChecksum(_ data: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        // DCS Pid ! ~ xxxx ST, with DCS as ESC P (or 8-bit 0x90) and ST as ESC \ (or 0x9C).
        guard data.count >= 8, data.count <= 32,
              data.first == 0x90 || (data.first == 0x1B && data.dropFirst().first == UInt8(ascii: "P")),
              let text = String(bytes: data, encoding: .isoLatin1),
              let range = text.range(of: #"!~[0-9A-Fa-f]+"#, options: .regularExpression) else { return data }
        let neutral = text.replacingCharacters(in: range, with: "!~0000")
        return ArraySlice(neutral.data(using: .isoLatin1) ?? Data(data))
    }

    /// The clipboard ⌘V reads: the system's, or the self-test's own, so a run never touches what the user copied.
    static var pasteboard: NSPasteboard = .general

    /// ⌘V (and the terminal's Paste). Files Finder copied paste as their full paths, as a drop gives them; text pastes
    /// as text; an image alone goes to the program as it takes images (TerminalTab.pasteImage). Pasted text loses every
    /// control character except tab and newline: an escape sequence on the clipboard (from OSC 52, a web page or a file
    /// name) could otherwise end bracketed paste early and run the rest as typed input.
    override func paste(_ sender: Any) {
        guard acceptsInput else { return }
        let board: NSPasteboard = Self.pasteboard
        let files: [String] = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.map(\.path) ?? []
        let text: String? = board.string(forType: .string)
        switch PasteContent.choose(files: files, text: text, image: board.availableType(from: [.png, .tiff]) != nil) {
        case .files:
            onKeyboard?()
            onPaste?()
            // On a server, or logged in to one by hand, this Mac's paths mean nothing, and a paste never copies a file
            // there (a clipboard can be hours old): the names, quoted.
            if onRemoteDrop != nil || loggedInElsewhere?() == true { return typePaths(files.map { ($0 as NSString).lastPathComponent }) }
            typePaths(files)
        case .text:
            pasteText(text ?? "")
        case .image:
            onKeyboard?()
            onImagePaste?()
        case .nothing:
            return
        }
    }

    /// Edit › Paste and Match Style (⌥⇧⌘V): a terminal pastes plain text anyway, so it pastes as ⌘V does.
    @objc func pasteAsPlainText(_ sender: Any?) { paste(sender as Any) }

    private func pasteText(_ text: String) {
        guard !text.isEmpty else { return }
        onKeyboard?()
        onPaste?()
        let kept = String(text.unicodeScalars.filter { $0 == "\t" || $0 == "\n" || $0 == "\r" || !ShellQuote.isControl($0) })
        let lines = kept.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        send(txt: getTerminal().bracketedPasteMode ? "\u{1b}[200~" + lines + "\u{1b}[201~" : lines)
    }

    /// Paths typed in as a drop types them: each quoted, a space between and after.
    func typePaths(_ paths: [String]) {
        typeIn(paths.map(ShellQuote.quote).joined(separator: " ") + " ")
    }

    /// ⌃V as the keyboard sends it, down and up, encoded by the terminal as a real one would be (with the keyboard
    /// protocol a program asked for): what an agent reads an image from the clipboard on.
    func pressControlV() {
        guard let window else { return }
        let time: TimeInterval = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .control, timestamp: time,
                                               windowNumber: window.windowNumber, context: nil, characters: "\u{16}",
                                               charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) else { return }
            if type == .keyDown { keyDown(with: event) } else { keyUp(with: event) }
        }
    }

    // MARK: drawing only what can be seen

    /// SwiftTerm marks what its output changed through setNeedsDisplay(_:) (its own override of it is `#if false`).
    /// While nobody can see the window (NSWindow.canBeSeen), or before the view is in one, the gate drops those marks
    /// and remembers them; the whole terminal is drawn once when it can be seen again. The output is still parsed
    /// meanwhile: only the drawing waits. Not `needsDisplay`, which SwiftTerm sets only on a resize, a selection or a
    /// font change: overriding it cost an idle window with 10 tabs 4 M instructions a second (30% more), and those
    /// rare marks would draw once while hidden at most.
    private var drawGate = DrawGate(visible: false)
    private var visibilityObservers: [NSObjectProtocol] = []

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        guard mayDraw() else { return }
        // A tab behind another in its window draws nothing now; the whole of it is drawn when it shows (viewDidUnhide).
        if isHiddenOrHasHiddenAncestor {
            drawnWhenShown = true
            return
        }
        guard paced else { return super.setNeedsDisplay(invalidRect) }
        // A window you aren't typing in, or Next Term not the app in use: its changes are gathered and drawn at most
        // 30 times a second. What shows in the end is the same; an agent printing 60 times a second costs half.
        pacedRect = pacedRect.isEmpty ? invalidRect : pacedRect.union(invalidRect)
        guard !paceQueued else { return }
        paceQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pacedFrame) { [weak self] in self?.drawPaced() }
    }

    /// The paced frame is due: what gathered since the last is drawn, if the terminal can still be seen.
    private func drawPaced() {
        paceQueued = false
        let rect = pacedRect
        pacedRect = .zero
        guard !rect.isEmpty, mayDraw() else { return }
        if isHiddenOrHasHiddenAncestor { drawnWhenShown = true } else { super.setNeedsDisplay(rect) }
    }

    /// The longest a paced window waits to draw its terminal's changes: 30 frames a second.
    private static let pacedFrame: TimeInterval = 1.0 / 30
    private var pacedRect = NSRect.zero
    private var paceQueued = false
    /// Changes came while this tab was behind another: it is drawn whole when it shows.
    private var drawnWhenShown = false

    /// Drawing waits for a paced frame: the window isn't the key window of the app in use.
    private var paced: Bool { !(NSApp.isActive && window?.isKeyWindow == true) }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard drawnWhenShown else { return }
        drawnWhenShown = false
        needsDisplay = true
    }

    /// Asked at each mark, so a window seen again draws its next change even before its notification comes.
    private func mayDraw() -> Bool {
        drawIfSeenAgain()
        return drawGate.invalidate()
    }

    /// Draws all of the terminal if it can be seen again after changes it did not draw. On every visibility
    /// notification, and from the window's ticker in case one never comes (a self-test run's window ordered in).
    func drawIfSeenAgain() {
        let seen = window?.canBeSeen ?? false
        guard seen != drawGate.visible else { return }
        if drawGate.setVisible(seen) { needsDisplay = true }
    }

    /// Changes dropped while the terminal could not be seen, for the self-test.
    var undrawnChanges: Int { drawGate.dropped }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        visibilityObservers.forEach(NotificationCenter.default.removeObserver)
        visibilityObservers = []
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { installRunButton() }
        if let window {
            visibilityObservers = NSWindow.visibilityNotifications.map { name, ofApp in
                NotificationCenter.default.addObserver(forName: name, object: ofApp ? NSApp : window, queue: .main) { [weak self] _ in
                    self?.drawIfSeenAgain()
                }
            }
        }
        drawIfSeenAgain()
    }

    deinit {
        visibilityObservers.forEach(NotificationCenter.default.removeObserver)
    }

    override func bell(source: Terminal) {
        onBell?()
        if beepAllowed { super.bell(source: source) }
    }

    /// A program putting the cursor back (DECSCUSR 0 or 1, which arrive as a blinking block) gets the one chosen
    /// in Settings › Terminal.
    override func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
        let chosen = Preferences.terminalCursorStyle
        if newStyle == .blinkBlock && chosen != .blinkBlock { return source.setCursorStyle(chosen) }
        super.cursorStyleChanged(source: source, newStyle: newStyle)
    }

    // MARK: drop files (from Finder or the project tree) to type their paths, like Terminal.app

    override init(frame: CGRect) {
        super.init(frame: frame, font: nil, options: Self.startingOptions)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func droppedPaths(_ sender: NSDraggingInfo) -> [String] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map(\.path)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedPaths(sender).isEmpty ? [] : .copy
    }

    /// A drop on a tab on a server: its files are copied there first (RemoteDrop), and their paths there pasted.
    var onRemoteDrop: (([URL]) -> Void)?
    /// ⌘V of an image alone: the tab hands it on as its program takes images.
    var onImagePaste: (() -> Void)?
    /// Whether the program in front logs in to another machine (ssh): a file copied in Finder pastes as its name there.
    var loggedInElsewhere: (() -> Bool)?

    /// The clipboard's image as it is there (PNG, or TIFF, as a screenshot puts it), read on the main thread.
    static func clipboardImage(_ pasteboard: NSPasteboard) -> Data? {
        pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    }

    /// `data` as PNG: as it is when it is PNG already, else converted (off the main thread: a screenshot is large).
    nonisolated static func png(_ data: Data) -> Data? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = droppedPaths(sender)
        guard !paths.isEmpty else { return false }
        onKeyboard?() // a drop is the user's input, as a key or a paste is
        if let onRemoteDrop {
            onRemoteDrop(paths.map { URL(fileURLWithPath: $0) })
            window?.makeFirstResponder(self)
            return true
        }
        typePaths(paths)
        window?.makeFirstResponder(self)
        return true
    }

    /// Types text at the prompt as a paste: with bracketed paste on (zsh's default), the line editor
    /// inserts it literally and never runs it, even if it contained a newline. Returns the text as typed.
    @discardableResult
    func typeIn(_ text: String) -> String {
        let clean = String(text.unicodeScalars.filter { !ShellQuote.isControl($0) })
        send(txt: getTerminal().bracketedPasteMode ? "\u{1b}[200~" + clean + "\u{1b}[201~" : clean)
        return clean
    }

    /// Types text as `typeText` does, after a line `marker` that keeps its own control characters (an agent session's
    /// attachment marker, plan 050 U23), all in one paste. Returns the text as typed, the marker line not counted.
    @discardableResult
    func typeText(_ text: String, marker: String) -> String {
        let kept = String(text.unicodeScalars.filter { $0 == "\t" || $0 == "\n" || $0 == "\r" || !ShellQuote.isControl($0) })
        let lines = kept.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        let line = String(marker.unicodeScalars.filter { $0 == "\u{1F}" || !ShellQuote.isControl($0) })
        send(txt: "\u{1b}[200~" + line + "\r" + lines + "\u{1b}[201~")
        return lines
    }

    /// Types text as a paste that keeps its line breaks (a prompt for an agent): other control
    /// characters are dropped, so the text cannot end the paste early or press keys. Returns the text as typed.
    @discardableResult
    func typeText(_ text: String) -> String {
        let kept = String(text.unicodeScalars.filter { $0 == "\t" || $0 == "\n" || $0 == "\r" || !ShellQuote.isControl($0) })
        let lines = kept.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        send(txt: getTerminal().bracketedPasteMode ? "\u{1b}[200~" + lines + "\u{1b}[201~" : lines)
        return lines
    }

    // MARK: links (⌘-click): web and mail links open; files open safely; other schemes are refused

    /// The folders a relative path in the output is looked for in, in order: the tab's, its agent's, the project's.
    var linkFolders: [() -> String?] = []
    /// False for a tab on a server: paths in its output name the server's files, not this Mac's.
    var opensFiles = true
    /// Opens a file in the editor, at a line and column when the link has them (`src/a.ts:42:7`).
    var openFile: ((URL, _ line: Int?, _ column: Int) -> Void)?

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let target = target(of: link) else {
            NSSound.beep()
            if let note = notFoundNote(for: link) { showNote(note, at: lastClickPoint) }
            return
        }
        open(target)
    }

    /// Why a ⌘-click on `link` opened nothing, when it is a path: nil for another app's scheme, refused as before.
    func notFoundNote(for link: String) -> String? {
        if let url = URL(string: link), let scheme = url.scheme, scheme.count > 1 {
            return scheme.lowercased() == "file" ? FileReference.notFoundNote(link: url.path, onServer: true) : nil
        }
        return FileReference.notFoundNote(link: link, onServer: !opensFiles || loggedInElsewhere?() == true)
    }

    /// What a link in the output opens: a web or mail address, or a file on this Mac at a line.
    enum LinkTarget: Equatable {
        case web(URL)
        case file(URL, line: Int?, column: Int)
    }

    /// What ⌘-click (or the right-click menu) does with `link`; nil when it opens nothing: another scheme
    /// (custom app schemes can trigger actions in other apps), a path that is not there, or any path in a
    /// tab on a server.
    func target(of link: String) -> LinkTarget? {
        if let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme.count > 1 {
            switch scheme {
            case "http", "https", "mailto": return .web(url)
            // ls/fd/rg hyperlinks name this Mac: file://my-mac.local/path
            case "file" where opensFiles && LocalHost.contains(url.host): return .file(url, line: nil, column: 1)
            default: return nil
            }
        }
        // A plain path, relative to the tab's folder, its agent's or the project's: "src/main.swift:12:4", a Python
        // traceback's `File "…/graph.py", line 42`, pytest's "tests/x.py:42:", or a graph's "graph.py:graph".
        guard opensFiles else { return nil }
        guard let reference = FileReference.resolve(
            link: link, row: clickedLine(containing: link), folders: linkFolders,
            exists: { FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        let url = URL(fileURLWithPath: reference.path)
        var line = reference.line
        if let symbol = reference.symbol {
            // Where the name is defined, read from a file of a sensible size; else the top.
            if let size = (try? FileManager.default.attributesOfItem(atPath: reference.path)[.size] as? Int) ?? nil, size < 5_000_000,
               let text = try? String(contentsOf: url, encoding: .utf8) {
                line = FileReference.definitionLine(of: symbol, in: text)
            }
        }
        return .file(url, line: line, column: reference.column ?? 1)
    }

    /// Opens a link's target: a web page in the browser, a file in the editor (or safely in its app).
    func open(_ target: LinkTarget) {
        switch target {
        case .web(let url):
            WebLinks.open(url, from: window)
        case let .file(url, line, column):
            if let openFile { openFile(url, line, column) } else { SafeOpen.open(url, from: window) }
        }
    }

    /// Where the mouse button went up last, in the view: which row a ⌘-click was on.
    var lastClickPoint: NSPoint?

    override func mouseUp(with event: NSEvent) {
        lastClickPoint = convert(event.locationInWindow, from: nil)
        super.mouseUp(with: event)
    }

    /// SwiftTerm 1.20 snaps its cell width to the pixel grid only when the font (or the line spacing) is set, at the
    /// scale of the window then, or of the main screen before there is one: on a screen of another scale it drew and
    /// hit-tested cells snapped for the old one, and a table's box lines drifted from its text a little more each column.
    /// Setting the font again snaps them for this screen. AppKit calls this also when the view first goes into a window
    /// of another scale (a tab's font is set before it has one); SelfTestCellSnap checks both.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let scale = window?.backingScaleFactor else { return }
        let advance = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let snapped = max(1, (advance * scale).rounded() / scale)
        // Only when it differs: setting the font clears the selection.
        if abs(snapped - cellSize.width) > 0.001 { font = font }
    }

    // MARK: right and middle buttons, for a program that reads the mouse (TerminalMouse.swift)

    /// False for a tab Next Term's own tmux keeps: its `mouse on` is there for the wheel, and tmux's menu (splits,
    /// kills) has no place in a tab, so a right-click there stays Next Term's menu.
    var passesOtherButtons: () -> Bool = { true }
    /// The buttons (xterm's numbers) whose press went to the program: only their drags and release follow it.
    var pressedForProgram: Set<Int> = []
    /// The button a release is being sent for: send(source: Terminal) puts it back into the SGR release.
    var releasing: Int?

    // super: Next Term's menu (through menu(for:)) for a right-click, nothing for a middle one.
    override func rightMouseDown(with event: NSEvent) {
        if !reportOther(event, .press) { super.rightMouseDown(with: event) }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if !reportOther(event, .drag) { super.rightMouseDragged(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !reportOther(event, .release) { super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if !reportOther(event, .press) { super.otherMouseDown(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if !reportOther(event, .drag) { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if !reportOther(event, .release) { super.otherMouseUp(with: event) }
    }

    // MARK: right-click

    /// The window's right-click menu for this terminal, with the link or path under the pointer if there is
    /// one (SwiftTerm has no menu of its own).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller = window?.windowController as? TerminalWindowController,
              let tab = controller.tabs.first(where: { $0.view === self }) else { return super.menu(for: event) }
        var link: String?
        var row: Int?
        if event.type == .rightMouseDown || event.type == .leftMouseDown { // a right-click, or a Control-click
            let point = convert(event.locationInWindow, from: nil)
            lastClickPoint = point // the row a traceback's line number is read from
            link = self.link(at: point)
            row = invariantRow(at: point) // the command there, for Copy Output and the rest
        }
        return controller.terminalMenu(for: tab, link: link, row: row)
    }

    /// The link or path at `point` (in the view), as ⌘-click finds it: an OSC 8 hyperlink, or a URL or
    /// path in the text.
    func link(at point: NSPoint) -> String? {
        let terminal = getTerminal()
        guard terminal.rows > 0, terminal.cols > 0 else { return nil }
        let cell = cellSize
        let row = Int((frame.height - point.y) / cell.height)
        let col = Int(point.x / cell.width)
        guard row >= 0, row < terminal.rows, col >= 0, col < terminal.cols else { return nil }
        return terminal.link(at: .screen(Position(col: col, row: row)), mode: .explicitAndImplicit)
    }

    /// The text of the line a link was clicked in, its wrapped rows joined: where a traceback says
    /// `line 42`. SwiftTerm gives only the link, so this finds the logical lines on screen that contain
    /// it and takes the one nearest the click (its row, estimated from the view's height).
    func clickedLine(containing link: String) -> String? {
        let terminal = getTerminal()
        let rows = terminal.rows
        guard rows > 0 else { return nil }
        let estimate = lastClickPoint.map { point -> Int in
            Int((frame.height - point.y) / (frame.height / CGFloat(rows)))
        }
        var best: (distance: Int, text: String)?
        var row = 0
        while row < rows {
            guard let first = terminal.getLine(row: row) else { row += 1; continue }
            var end = row
            var text = first.screenText(in: terminal, trimRight: false)
            while let next = terminal.getLine(row: end + 1), next.isWrapped {
                text += next.screenText(in: terminal, trimRight: false)
                end += 1
            }
            if text.contains(link) {
                let distance = estimate.map { $0 < row ? row - $0 : $0 > end ? $0 - end : 0 } ?? row
                if best == nil || distance < best!.distance { best = (distance, text) }
            }
            row = end + 1
        }
        return best.map { $0.text.trimmingCharacters(in: .whitespaces) }
    }
}

protocol TerminalTabDelegate: AnyObject {
    func tabDidChange(_ tab: TerminalTab)
    func tabDidExit(_ tab: TerminalTab)
    /// Only the spinner frame at the start of the program's title turned (AgentTitle.withoutSpinnerFrame).
    func tabSpinnerTurned(_ tab: TerminalTab)
}

/// One tab: a shell in a pty, its terminal view and its status. A remote tab runs ssh in the pty instead,
/// to a shell, a tmux session or herdr on a server (see RemoteConnection).
final class TerminalTab: NSObject, LocalProcessTerminalViewDelegate {
    /// What MCP clients know the tab by: a restored tab keeps the one it had (SessionRestore).
    let id: UUID
    /// Set for a tab on a server.
    let remote: RemoteTab?
    /// The tab whose agent started this one over MCP (new_tab): list_tabs says opened_by, the tooltip "Started by".
    var openedBy: UUID?
    /// The connection to the host dropped; the tab waits to reconnect.
    private(set) var disconnected = false
    /// The tab's script runs on the host: ssh got past its login (password, host key). Until then
    /// nothing may be typed into the tab but by the user, who sees what ssh asks.
    private(set) var remoteConnected = false
    /// The host reported this tab's shell at its prompt at least once: commands can be typed into it.
    private(set) var remoteReady = false
    /// tmux or herdr was missing on the host, so this tab is a plain shell that nothing keeps.
    private(set) var fellBack = false
    /// Why, when a copy was on the host but did not run ("herdr at … did not run (…)"); nil when none was found.
    private(set) var fellBackReason: String?
    /// The last status report said this tab's tmux pane is in one of tmux's modes (copy mode): keys go to tmux.
    private(set) var paneInMode = false
    /// The folder asked for was not on the host (the tab opened in the home folder).
    private(set) var remoteFolderMissing = false
    /// The tmux session this tab came back to was gone, so this connection made a new one: the title and list_tabs say
    /// so until the next connection.
    private(set) var sessionCreated = false
    /// Something on the host keeps this tab's session when the connection drops.
    var isKept: Bool { (remote?.keep ?? .off) != .off && !fellBack }
    private var waitingForConnection = false
    /// New for each connection: the tab's script writes it on the host, and only a poll that reports it
    /// back proves that this tab's own login got through (not another tab's, nor an old connection's).
    private var connectionToken = ""
    /// This tab's ssh got through at least once since it opened.
    private(set) var everConnected = false
    /// The last connection ended at the login (a refused password or key, a host key that did not verify).
    private var loginRefused = false
    /// What ssh's last words said about the last attempt that never got through; nil once it got through.
    private var lastFailure: SSHFailure?
    /// ssh is asking for something in this tab right now (a password, a passphrase, a host key).
    private(set) var loginPrompt = false
    /// Which of the host's master connections this tab uses (see RemoteConnection.tabsPerMaster).
    private(set) var controlSlot: Int?
    var controlPath: String? { remote.flatMap { remote in controlSlot.map { RemoteConnection.controlPath(remote.host, slot: $0) } } }
    /// Lost its connection when the master went too: reconnect as soon as a master is up again (once).
    private(set) var wakesWithMaster = false
    /// What herdr's lists said (a herdr tab): its agents, and a note when it doesn't answer.
    private(set) var herdrWatch = HerdrWatch()
    /// herdr's agents, last reported (a herdr tab); none while herdr doesn't answer.
    var herdrAgents: [HerdrAgent] { herdrWatch.agents ?? [] }
    /// The same agents followed one by one: their decisions and finishes, what is on screen, what needs you, their rows.
    private(set) var herdrTracker = HerdrAgents()
    /// herdr's client in front of this tab on this Mac (its own screen, HerdrClient), whose agents the tab follows as a
    /// server's (LocalHerdrWatch); nil otherwise. The tab is not kept, nor rerun on restore.
    private(set) var localHerdr: LocalHerdrClient?
    /// This tab shows herdr and follows its agents one by one: herdr answers its checks.
    var followsHerdr: Bool {
        let shows = remote.map { $0.keep == .herdr && !fellBack } ?? (localHerdr != nil)
        return shows && herdrWatch.agents != nil
    }
    /// herdr's agents as the tab list shows them, while this tab follows them.
    var herdrRows: [TabListRows.Agent] { followsHerdr ? herdrTracker.rows : [] }
    /// Where its herdr is, for the Dock badge, Go to Agent and the notices, which take an agent once however many tabs
    /// show its session (herdrPeers): the host and the herdr session.
    var herdrPlace: String {
        remote.map { "\($0.host.id) \($0.herdrSession ?? "")" } ?? "mac \(localHerdr?.server ?? "")"
    }
    /// The herdr session it shows, when it is not herdr's default.
    var herdrSessionName: String? { remote?.herdrSession ?? localHerdr?.session }
    /// Its folded idle agents show in the tab list (HerdrAgents.fold), until the tab closes.
    var herdrIdleOpen = false
    /// When the tab began to need the user as it does now (its agent asks, or it finished and is not seen), for Go to
    /// Agent's oldest-first order; nil while it needs nothing. The window's tick keeps it (noteNeed).
    private(set) var needsSince: TimeInterval?
    private var needState: TabState = .idle
    private var connectedAt: TimeInterval = 0
    private var reconnectAttempts = 0
    private var reconnectWork: DispatchWorkItem?
    /// This tab's name in the files Next Term keeps on the host.
    var remoteKey: String { RemoteShell.safeName(id.uuidString.lowercased()) }
    /// Shared secret with this tab's shell; see ShellIntegration.
    private let nonce = ShellIntegration.makeNonce()
    let view: NextTermView
    let shellPath: String
    var status = TabStatus()
    /// Set by the user (double-click a tab). Wins over everything else.
    var userTitle: String?
    /// Set by the running program via OSC 0/2. Cleared at each command boundary.
    private(set) var programTitle: String?
    /// The session OpenCode's title names, looked up when the title changes (matchShownSession).
    var shownSession = OpencodeShownSession()
    private(set) var directory: String {
        didSet { if !leftStartFolder, remote == nil, canonicalPath(directory) != canonicalPath(oldValue) { leftStartFolder = true } }
    }
    /// The shell has been in another folder than the one it started in. Without an integration (another shell, or
    /// one whose startup replaced it) a `cd` is not a command anyone sees, so this is what says the tab was used.
    private(set) var leftStartFolder = false
    private(set) var exited = false
    /// The shell ended by itself (`exit`, Ctrl-D), so the tab goes. A shell that failed or was killed has
    /// `exited` too, but its tab stays to show why.
    private(set) var endedByItself = false
    weak var delegate: TerminalTabDelegate?
    /// Fires when the shell process execs something else (`exec zsh`, `omz reload`).
    private var execWatcher: DispatchSourceProcess?
    /// Tab completion in this tab.
    private(set) lazy var completion = CompletionSession(tab: self)
    /// Suggestions while typing in this tab.
    private(set) lazy var ghost = GhostSession(tab: self)
    /// A notice of the suggestions shows in the terminal (their question about a plugin, or their first-use hint).
    var ghostNoticeShowing: Bool { ghost.notice != nil || ghost.hint != nil }
    /// Whether this tab's zsh can take history's key now, so a line Next Term submits by itself stays out of its history
    /// (ShellHistory, submitOwnLine).
    private(set) var history = ShellHistory.Readiness()
    private var shellName: String { (shellPath as NSString).lastPathComponent }

    init(directory: String?, fontSize: CGFloat, remote: RemoteTab? = nil, id: UUID = UUID()) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        self.id = id
        self.remote = remote
        self.directory = remote?.directory ?? (Self.isDirectory(directory) ? directory! : home)
        self.shellPath = remote == nil ? Self.loginShell() : RemoteConnection.sshPath
        self.view = NextTermView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()

        Theme.apply(to: view, fontSize: fontSize)
        view.processDelegate = self
        // Off by default: on most non-US layouts Option types # @ | [ ] { } ~ \. Toggle in the File menu.
        view.optionAsMetaKey = Preferences.optionAsMeta
        // ⌥-click on the line being typed moves the shell's cursor there (the prompt marks' cl=line, ShellIntegration), as
        // in Terminal.app; a plain click selects, as always.
        view.getTerminal().semanticPromptClickBehavior = .requireModifier([.option])

        view.onOutput = { [weak self] in
            self?.status.output(at: Self.now)
            self?.completion.output()
            self?.ghost.output()
        }
        view.onPaste = { [weak self] in self?.ghost.hide() }
        view.onScrolled = { [weak self] in self?.ghost.scrolled() }
        view.onSelection = { [weak self] in
            if self?.view.selection?.active == true { self?.ghost.hide() }
        }
        view.onMarkedText = { [weak self] in self?.ghost.hide() }
        view.onScreenSwitched = { [weak self] in self?.ghost.hide() }
        view.onInput = { [weak self] in self?.status.input(at: Self.now) }
        view.onKeyboard = { [weak self] in self?.userInput() }
        view.onBell = { [weak self] in self?.attention() }
        view.completionGate = { [weak self] data in self?.completion.gate(data) ?? false }
        view.onWrite = { [weak self] data in
            self?.history.input(data)
            self?.ghost.written(data)
            self.map { AgentReadiness.shared.written(data, tab: $0) }
        }
        // Never another worktree: it could open the wrong copy of a file.
        view.linkFolders = [
            { [weak self] in self?.liveDirectory ?? NSHomeDirectory() },
            { [weak self] in self.map { AgentPlaces.shared.agentFolder(of: $0) } },
            { [weak self] in self.flatMap { MCPControl.controller(of: $0)?.project } },
        ]
        view.opensFiles = remote == nil
        view.runsPrintedCommands = { [weak self] in self.map { $0.status.running && $0.status.kind == .agent } ?? false }
        view.runPrinted = { [weak self] command in
            guard let self else { return }
            MainActor.assumeIsolated { MCPWriteControl.runPrinted(command, beside: self) }
        }
        // On a server, a drop or a pasted image is copied there first: this Mac's paths mean nothing to it.
        if remote != nil {
            view.onRemoteDrop = { [weak self] urls in
                guard let self else { return }
                RemoteDrop.drop(urls, into: self)
            }
        }
        view.onImagePaste = { [weak self] in self?.pasteImage() }
        view.loggedInElsewhere = { [weak self] in self.map { ImagePaste.loggedInElsewhere($0.programsInFront) } ?? false }
        // Next Term's own tmux turns the mouse on for the wheel: right and middle clicks there stay Next Term's.
        view.passesOtherButtons = { [weak self] in !(self?.remote?.keep == .tmux && self?.isKept == true) }

        let terminal = view.getTerminal()
        terminal.registerOscHandler(code: ShellIntegration.oscCode) { [weak self] payload in
            guard let self, let event = ShellIntegration.parse(payload, nonce: self.nonce) ?? self.serverCompletionMark(payload) else { return }
            self.handle(event)
        }
        // OSC 52 clipboard. Reading is refused: any program, or a remote host over ssh, could harvest the
        // clipboard silently. Writing (vim, tmux, agents copying text) is allowed from the tab you are
        // looking at, so a background tab cannot swap what you are about to paste.
        terminal.registerOscHandler(code: 52) { [weak self] payload in
            guard let self, let sep = payload.firstIndex(of: UInt8(ascii: ";")) else { return }
            let data = payload[payload.index(after: sep)...]
            guard !data.elementsEqual([UInt8(ascii: "?")]), self.status.visible, data.count <= 1_400_000,
                  let decoded = Data(base64Encoded: Data(data), options: .ignoreUnknownCharacters),
                  let text = String(data: decoded, encoding: .utf8) else { return }
            // No escape sequences onto the clipboard: copied text is for pasting, not for steering.
            let clean = String(text.unicodeScalars.filter { $0 == "\t" || $0 == "\n" || !ShellQuote.isControl($0) })
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(clean, forType: .string)
        }
        // OSC 7501, program status: answered when a program asks whether it is taken, and its reports followed.
        terminal.registerOscHandler(code: ProgramStatus.oscCode) { [weak self, weak terminal] payload in
            guard let self, let parsed = ProgramStatus.parse(payload) else { return }
            switch parsed {
            case .query: terminal?.sendResponse(text: ProgramStatus.reply)
            case .report(let report): self.programReported(report)
            }
        }
        // OSC 9 (iTerm2 / ConEmu) and OSC 777 (rxvt) desktop notifications mean "look at me", in the program's own
        // words when it gives some. OSC 9;4 is a progress report, not a notification.
        for code in [9, 777] {
            terminal.registerOscHandler(code: code) { [weak self] payload in
                guard ProgramNotice.isNotification(code: code, payload: payload) else { return }
                self?.attention(ProgramNotice.parse(code: code, payload: payload))
            }
        }
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The agent's run here may have ended: its "Allow for this session" grants end with it (SecretRequests).
    private func sessionsMayHaveEnded() { SecretRequests.tabRunChanged(id, tab: exited ? nil : self) }

    #if DEBUG
    /// For the self-test: the terminal's size as its shell started (a restored pane's is its real one).
    private(set) var sizeAtStart: NSSize?
    #endif

    func start() {
        #if DEBUG
        sizeAtStart = view.frame.size
        #endif
        showRestoredScrollback()
        started = true
        if let remote {
            if controlSlot == nil { controlSlot = RemoteConnection.slot(for: self, host: remote.host) }
            let path = RemoteConnection.controlPath(remote.host, slot: controlSlot ?? 0)
            // Another tab is logging in on this master: wait for its connection rather than ask twice.
            guard RemoteConnection.mayConnect(self, to: remote.host, path: path) else {
                disconnected = false
                wakesWithMaster = false
                if !waitingForConnection {
                    waitingForConnection = true
                    let other = RemoteConnection.loginTab(path: path).map { " (the tab “\($0.title)”)" } ?? ""
                    view.feed(text: "\u{1b}[2m[Waiting for another tab's login to \(remote.host.name)\(other)…]\u{1b}[0m\r\n")
                    delegate?.tabDidChange(self)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, !self.exited, !self.view.process.running else { return }
                    self.start()
                }
                return
            }
            waitingForConnection = false
            connectedAt = Self.now
            disconnected = false
            remoteConnected = false
            remoteReady = false
            // The tab script tries tmux or herdr again: whether this connection fell back, or its pane is in copy mode,
            // is for its own reports to say (a .plain file comes back if the tool is still missing). A tab that only ever
            // had a plain shell had no session to come back to, so it expects none (no false "made anew" note).
            let wasPlain: Bool = fellBack
            fellBack = false
            fellBackReason = nil
            sessionCreated = false
            // herdr's rows wait for its first list on this connection. Its agents are followed on from before the drop:
            // one still blocked is not news again, and one that finished or moved on meanwhile says so.
            herdrWatch = HerdrWatch()
            status.suppressesNotices = false
            paneInMode = false
            loginPrompt = false
            connectionToken = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
            view.interceptInput = nil
            view.acceptsInput = true
            DescriptorSweep.markCloseOnExec() // ssh inherits nothing of ours (see below)
            let args: [String] = RemoteConnection.tabArguments(remote, path: path, tabKey: remoteKey, token: connectionToken,
                                                               reattach: everConnected && !wasPlain)
            view.startProcess(executable: shellPath, args: args,
                              environment: RemoteConnection.environment(), execName: nil, currentDirectory: NSHomeDirectory())
            return
        }
        // SwiftTerm's forkpty and execve close nothing: without this the shell would hold every earlier tab's pty
        // master (and the MCP socket), and after a crash or Force Quit the kernel could hang none of those tabs up.
        DescriptorSweep.markCloseOnExec()
        var args: [String] = []
        var execName = "-" + shellName // leading dash: a login shell, like Terminal.app
        let env = environment(shellName: shellName, args: &args, execName: &execName)
        view.startProcess(executable: shellPath, args: args, environment: env, execName: execName, currentDirectory: directory)
        // The kernel tells us when the shell process becomes something else. Text cannot: `omz reload`
        // and `alias reload='exec zsh'` hide the exec, and the new shell has no integration.
        let pid = view.process.shellPid
        guard pid > 0 else { return }
        let watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exec, queue: .main)
        watcher.setEventHandler { [weak self] in
            guard let self, !self.exited else { return }
            self.programTitle = nil
            self.status.shellReplaced()
            self.completion.shellReplaced()
            self.history.shellReplaced()
            self.ghost.shellReplaced()
            self.lastBuffer = nil
            self.runEnded(exit: nil)
            self.ownLine = nil
            self.delegate?.tabDidChange(self)
        }
        watcher.resume()
        execWatcher = watcher
    }

    /// Ends the shell and what runs in front of it: the program and what it started outside its group or the
    /// terminal (an agent's dev server), as TabProcessTree decides from `snapshot` (taken here if nil). Those
    /// that outlive the hangup get SIGTERM after a second: here off the main thread, or, with `finishLater`
    /// false, by the caller, who gets them back (Quit waits once for all its tabs).
    @discardableResult
    func terminate(snapshot: [ProcessRecord]? = nil, finishLater: Bool = true) -> [ProcessRecord] {
        execWatcher?.cancel()
        execWatcher = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        runEnded(exit: nil)
        SecretRequests.tabRunChanged(id, tab: nil) // the tab goes: its agent's session grants end
        MCPControl.forget(self)
        MainActor.assumeIsolated {
            AgentChatWatch.closed(id) // plan 047: its session's journal goes with it
            // Plan 050 R24: the chat's feed and what the user set in it lived as long as the tab.
            LiveChatWatch.closed(id)
            ChatViewState.forget(id)
            ChatQueue.forget(id) // its queued messages go with it
            AppDelegate.shared?.statusAccuracy.forget(id.uuidString)
            let key = id.uuidString
            AttentionMetrics.shared.record { $0.forget(key, at: Date()) }
        }
        AppDelegate.shared?.withdrawHerdrNotices(of: self)
        if localHerdr != nil { LocalHerdrWatch.shared.follow(self, false) }
        guard !exited else { return [] }
        // A disconnected remote tab's ssh has exited and was reaped: its pid may be another process's now,
        // so neither SwiftTerm (SIGTERM) nor we (SIGHUP) signal it, as for a shell that already exited.
        let gone = disconnected || waitingForConnection
        let pid = gone ? 0 : view.process.shellPid
        // Before any signal: closing the pty hangs the shell up, and then its terminal is gone.
        let plan = gone ? HangupPlan.none : hangupPlan(snapshot)
        exited = true
        RemoteConnection.doneConnecting(self)
        if !gone { view.terminate() }
        // Interactive shells ignore SIGTERM; SIGHUP makes them exit and hang up their jobs.
        if pid > 0 {
            kill(pid, SIGHUP)
            Self.reap(pid)
        }
        TabHangup.send(plan)
        guard finishLater else { return plan.stoppable }
        TabHangup.finishLater(plan.stoppable)
        return []
    }

    /// Closes these tabs (a window's, or every tab at Quit) from one snapshot of the processes, taken before any
    /// signal and only if a program runs in front of one of them. Returns what is left to wait for.
    static func terminate(_ tabs: [TerminalTab], finishLater: Bool) -> [ProcessRecord] {
        let snapshot = tabs.contains(where: \.hasProgramInFront) ? ProcessSnapshot.take() : nil
        return tabs.flatMap { $0.terminate(snapshot: snapshot, finishLater: finishLater) }
    }

    /// The pty's foreground process group (tcgetpgrp), 0 if unknown.
    private var foregroundGroup: pid_t {
        let fd = view.process.childfd
        guard fd >= 0 else { return 0 }
        return max(0, tcgetpgrp(fd))
    }

    /// A program, not the shell, is in front of this tab on this Mac.
    private var hasProgramInFront: Bool {
        guard remote == nil, !exited else { return false }
        let group = foregroundGroup
        return group > 0 && group != view.process.shellPid
    }

    /// What closing this tab hangs up besides the shell (none for a tab on a server, or at the prompt).
    func hangupPlan(_ snapshot: [ProcessRecord]? = nil) -> HangupPlan {
        guard hasProgramInFront, let snapshot = snapshot ?? ProcessSnapshot.take() else { return .none }
        let group = foregroundGroup
        // An interactive shell in front (`bash`, `nix develop`) is at its own prompt: its jobs are its business.
        let shells = snapshot.filter { record in
            guard record.group == group, ProcessInspector.shells.contains(record.name) else { return false }
            let arguments = ProcessInspector.commandLine(of: record.pid)?.arguments ?? []
            return TabProcessTree.isInteractiveShell(name: record.name, arguments: arguments)
        }
        return TabProcessTree.plan(snapshot: snapshot, shell: view.process.shellPid, foregroundGroup: group,
                                   remote: remote != nil, interactiveShells: Set(shells.map(\.pid)))
    }

    /// A process as the close alerts name it: from its command line ("next-server", "claude"), not the kernel's
    /// short name ("node").
    static func displayName(_ record: ProcessRecord) -> String {
        TabProcessTree.displayName(command: record.name, arguments: ProcessInspector.commandLine(of: record.pid)?.arguments ?? [])
    }

    /// SwiftTerm stops watching the shell once we terminate it, so collect its exit status here;
    /// otherwise every closed tab leaves a zombie until the app quits.
    private static func reap(_ pid: pid_t) {
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            for _ in 0..<20 { // up to 2 s to hang up its jobs and exit
                if waitpid(pid, &status, WNOHANG) != 0 { return } // reaped, or not ours any more
                usleep(100_000)
            }
            kill(pid, SIGKILL)
            waitpid(pid, &status, 0)
        }
    }

    /// Live working directory of the shell, for opening a new tab in the same place.
    func currentDirectory() -> String {
        if remote != nil { return directory } // a folder on the host, as the host reports it
        return ProcessInspector.currentDirectory(of: view.process.shellPid) ?? directory
    }

    /// The folder relative paths mean right now: the integration reports it; otherwise ask the kernel.
    var liveDirectory: String { status.integrated || remote != nil ? directory : currentDirectory() }

    /// Types a command at the prompt and runs it, once the shell is at its first prompt (its integration
    /// reports in) or after 3 seconds.
    func runWhenReady(_ command: String, waited: TimeInterval = 0) {
        guard !exited else { return }
        if !status.integrated && waited < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.runWhenReady(command, waited: waited + 0.1) }
            return
        }
        let typed = view.typeText(command)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.exited else { return }
            self.submitOwnLine(typed)
        }
    }

    /// Types a line at the prompt once the shell is ready (as `runWhenReady` waits), and leaves it there for the user to
    /// read and run themselves.
    func typeWhenReady(_ line: String, waited: TimeInterval = 0) {
        guard !exited else { return }
        if !status.integrated && waited < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.typeWhenReady(line, waited: waited + 0.1) }
            return
        }
        _ = view.typeText(line)
    }

    /// Return for a line Next Term or an agent typed into this tab by itself (`typed`, as typeText or typeIn returned
    /// it), never for the user's: every such Return comes here (MCP's send_to_tab, new_tab and press_keys, run_with_secrets,
    /// runWhenReady's resumes and clients, a restore's resume). Where the tab's zsh can take history's key now, the key
    /// names the line first, in the same write, so zsh keeps the line out of its history, ↑ and autosuggestions
    /// (ShellHistory). Anywhere else (bash, fish, a server, a program in front, a zsh without the hook) a plain Return, as
    /// before; and zsh keeps out only that line to the byte, so one the user typed on too goes in as theirs.
    ///
    /// Typed as a new prompt comes (a new tab's first, or just after a command ended), the line gets its Return once the
    /// hook has marked it, a moment later at most. zsh's line editor turns bracketed paste on just after that mark: on,
    /// the mark has come or never will. `then` runs once the Return went, or once the tab can no longer take it.
    func submitOwnLine(_ typed: String, then: (() -> Void)? = nil) {
        if history.awaitsMark(at: Self.now), !view.getTerminal().bracketedPasteMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, !self.exited, self.view.acceptsInput else {
                    then?()
                    return
                }
                self.submitOwnLine(typed, then: then)
            }
            return
        }
        // zle names the line only while it has the tty to itself: not under a program a widget started (^X^E's editor,
        // fzf's or atuin's ^R), which would read the name as typed keys.
        let pid = view.process.shellPid
        let foreground = ProcessInspector.foreground(ptyFileDescriptor: view.process.childfd, shellPid: pid, shellName: shellName)
        let inFront = foreground?.isShell == true
        // A widget's $(...) (fzf, atuin) runs in the shell's own group: a child there means a program reads the tty.
        let substituting = ProcessInspector.children(of: pid).contains { getpgid($0) == pid }
        let bytes = ShellHistory.submit(typed: typed, armed: history.armed && inFront && !substituting)
        // Never recorded as yours (CommandAuthor), with the history hook's word or without it.
        ownLine = ShellHistory.heldLine(typed)
        view.send(data: bytes[...])
        then?()
    }

    /// What a program in this tab that asked to hear about focus (DECSET 1004) was last told of it.
    private var focusReport = FocusReport()

    /// One look at whether the user sees this tab with the keyboard in it (TerminalWindowController.refreshVisibility):
    /// a program that asked is told when that changes, not only when the view gains or loses the keyboard, so herdr
    /// keeps a turn that ends while Next Term is behind another app as not seen yet. SwiftTerm writes it only to a
    /// program that asked.
    func reportFocus(seen: Bool) {
        guard !exited, view.acceptsInput else { return }
        let keyboard = view.window?.firstResponder === view
        guard let focused = focusReport.look(keyboard: keyboard, seen: seen) else { return }
        view.getTerminal().setTerminalFocus(focused)
    }

    // MARK: ⌘V with an image

    /// The agent running in this tab on this Mac, by its kind: none on a server, at the prompt, or for another program.
    var localAgent: AgentKind? {
        guard remote == nil, status.running, status.kind == .agent else { return nil }
        return AgentKind(program: status.program) ?? AgentKind(program: CommandClassifier.programName(status.expandedCommand))
    }

    /// ⌘V of an image alone, handed on as the program here takes images (ImagePaste): an agent that reads the clipboard on
    /// ⌃V gets ⌃V; anything else on this Mac its path, kept 0600 in a new private folder for a day; a tab on a server a
    /// copy there; a tab logged in elsewhere by hand nothing, and a note why.
    /// The program in front as typed and as it runs (an alias's own name, and ssh behind it); none at the prompt.
    var programsInFront: [String] {
        guard status.running else { return [] }
        return [status.program, CommandClassifier.programName(status.expandedCommand)].filter { !$0.isEmpty }
    }

    func pasteImage() {
        switch ImagePaste.way(remote: remote != nil, agent: localAgent, programs: programsInFront) {
        case .controlV:
            view.pressControlV()
        case .elsewhere:
            view.showNote("Nothing pasted: the image is on this Mac, and this tab is logged in elsewhere (ssh).")
        case .path, .copyToServer:
            guard let data = NextTermView.clipboardImage(NextTermView.pasteboard) else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let kept: Result<URL, Error> = Result {
                    guard let png = NextTermView.png(data) else { throw CocoaError(.fileReadCorruptFile) }
                    return try Self.keepImage(png, fileExtension: "png")
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        if case .success(let file) = kept { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                        return
                    }
                    self.sendKept(kept)
                }
            }
        }
    }

    /// Prepares an image to hand on: kept 0600 in a new private folder of its own for a day (older ones go first). Off
    /// the main thread.
    static func keepImage(_ data: Data, fileExtension: String) throws -> URL {
        ImagePaste.removeOld(in: ImagePaste.parent, now: Date())
        return try ImagePaste.keep(data, in: ImagePaste.parent, at: Date(), fileExtension: fileExtension)
    }

    /// Sends a kept image as ⌘V hands it on: its path typed here, or on a server a copy there and its path there.
    private func sendKept(_ kept: Result<URL, Error>) {
        let gone: () -> Void = { if case .success(let file) = kept { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }
        switch kept {
        case .failure(let error):
            view.showNote("Next Term could not keep the pasted image: \(error.localizedDescription)")
        case .success(let file):
            guard !exited, view.acceptsInput else { return gone() }
            if remote != nil {
                // The copy here goes once it is on the server, sent or not.
                RemoteDrop.drop([file], into: self) { gone() }
            } else {
                view.typePaths([file.path])
            }
        }
    }

    #if DEBUG
    /// The self-test's way for the composer's images, in place of the tab's (a server tab without a server).
    static var composerWayForTest: ImagePaste?
    #endif

    /// The composer's message with images (plan 050 R37, KTD10), sent the way the program here takes images: an agent
    /// that reads the clipboard gets one ⌃V per image, the clipboard set to each just before and given back after, then
    /// the text and Return; anything else on this Mac the images' paths (kept 0600) before the text; a tab on a server
    /// a copy there first, and nothing at all when the copy fails. `done` gets nil once sent, or the note saying why
    /// nothing was, on the main thread. A ⌃V send that stops partway hands `partway` what went first (the images whose
    /// ⌃V was pressed, the text if typed), so the composer's retry sends only the rest.
    func sendComposer(text: String, images: [ChatImage], names: [String] = [],
                      partway: ((ImagePaste.ControlVProgress) -> Void)? = nil, done: @escaping (String?) -> Void) {
        if runsAgentSession { return sendToSession(text: text, images: images, names: names, done: done) }
        var way: ImagePaste = ImagePaste.sendWay(remote: remote != nil, agent: localAgent, programs: programsInFront)
        #if DEBUG
        if let test = Self.composerWayForTest { way = test }
        #endif
        let hasText: Bool = !text.isEmpty
        let asked: String? = askedNow
        switch way {
        case .elsewhere:
            // The rest of a send that stopped partway may hold no images: its text goes as typed.
            if images.isEmpty { return typeMessage(text, done: done) }
            done("Nothing was sent: the images are on this Mac, and this tab is logged in elsewhere (ssh).")
        case .controlV:
            view.onKeyboard?()
            let board: NSPasteboard = NextTermView.pasteboard
            let saved: [NSPasteboardItem] = Self.copyItems(board)
            // Agents read a PNG off the clipboard: an image made JPEG to fit the limit goes as PNG here.
            let pngs: [Data] = images.map { $0.format == .png ? $0.data : (NextTermView.png($0.data) ?? $0.data) }
            // `done` once the last step ran: nil when every step went, a note when the tab stopped taking input partway,
            // after `partway` has what went.
            var stopped = false
            var went = ImagePaste.ControlVProgress()
            for (step, at) in ImagePaste.sendPlan(images: images.count, text: hasText) {
                DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak self] in
                    let isLast: Bool = { if case .enter = step { return true } else { return false } }()
                    guard !stopped, let self, MCPControl.canType(self) else {
                        stopped = true
                        if isLast {
                            partway?(went)
                            done(went.note(total: images.count))
                        }
                        return
                    }
                    went.record(step, message: text)
                    switch step {
                    case .image(let index):
                        board.clearContents()
                        board.setData(pngs[index], forType: .png)
                        self.view.pressControlV()
                    case .text:
                        self.view.typeText(text)
                    case .enter:
                        self.returnAfterTyping(asked: asked)
                        done(nil)
                    }
                }
            }
            // The clipboard as it was, once the agent has read the last image.
            let last: TimeInterval = (ImagePaste.sendPlan(images: images.count, text: hasText).last?.at ?? 0) + 0.5
            DispatchQueue.main.asyncAfter(deadline: .now() + last) {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        case .path, .copyToServer:
            DispatchQueue.global(qos: .userInitiated).async {
                var files: [URL] = []
                var failure: Error?
                for image in images {
                    do { files.append(try Self.keepImage(image.data, fileExtension: image.format.fileExtension)) } catch {
                        failure = error
                        break
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    let gone: () -> Void = { for file in files { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }
                    if let failure {
                        gone()
                        return done("Next Term could not keep the images: \(failure.localizedDescription). Nothing was sent.")
                    }
                    guard let self, !self.exited, self.view.acceptsInput, MCPControl.canType(self) else {
                        gone()
                        return done("This tab no longer takes input. Nothing was sent.")
                    }
                    if way == .path { return self.typeMessage(ImagePaste.textWithPaths(files.map(\.path), text), done: done) }
                    RemoteDrop.upload(files, into: self) { [weak self] result in
                        gone() // the copies here, sent or not
                        switch result {
                        case .failure(let error):
                            done(error.text.replacingOccurrences(of: "Nothing was pasted.", with: "Nothing was sent."))
                        case .success(let copied):
                            guard let self, !self.exited, self.view.acceptsInput, MCPControl.canType(self) else {
                                return done("This tab no longer takes input. Nothing was sent.")
                            }
                            self.typeMessage(copied.pasted + text, done: done)
                        }
                    }
                }
            }
        }
    }

    /// Whether `nxtrm agent` runs here and has reported: its runner takes the composer's images as the protocol's own.
    var runsAgentSession: Bool {
        status.running && status.program == CommandClassifier.agentSessionProgram && AgentSessionSocket.reports[id] != nil
    }

    /// The composer's message with images for an agent session (plan 050 U23, KTD10): the images written 0600 to a
    /// private folder of their own, then the text sent after a marker line naming it, which only the session's runner
    /// reads (it hands the images to the agent as image input and never sends the line).
    private func sendToSession(text: String, images: [ChatImage], names: [String], done: @escaping (String?) -> Void) {
        let named: [(name: String, image: ChatImage)] = images.enumerated().map { index, image in
            (index < names.count ? names[index] : ChatAttachment.pastedName, image)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            ImagePaste.removeOld(in: ImagePaste.parent, now: Date())
            let kept: Result<URL, Error> = Result { try SessionAttachments.write(named, in: ImagePaste.parent) }
            DispatchQueue.main.async { [weak self] in
                switch kept {
                case .failure(let error):
                    done("Next Term could not keep the images: \(error.localizedDescription). Nothing was sent.")
                case .success(let folder):
                    guard let self, !self.exited, self.view.acceptsInput, MCPControl.canType(self), self.runsAgentSession else {
                        try? FileManager.default.removeItem(at: folder)
                        return done("This tab no longer takes input. Nothing was sent.")
                    }
                    let asked: String? = self.askedNow
                    self.view.onKeyboard?()
                    self.view.typeText(text, marker: SessionAttachments.markerLine(folder: folder.path))
                    DispatchQueue.main.asyncAfter(deadline: .now() + ImagePaste.settle) { [weak self] in
                        self?.returnAfterTyping(asked: asked)
                    }
                    done(nil)
                }
            }
        }
    }

    /// The composer's text as one paste, then Return a moment later.
    private func typeMessage(_ message: String, done: (String?) -> Void) {
        let asked: String? = askedNow
        view.onKeyboard?()
        view.typeText(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + ImagePaste.settle) { [weak self] in
            self?.returnAfterTyping(asked: asked)
        }
        done(nil)
    }

    /// What the agent asks now (the question's id, or only that it waits on a decision), for telling a question that
    /// opened while a message was being typed from one already open when it began.
    var askedNow: String? {
        if let id = MCPControl.questionID(self) { return id }
        return status.state == .attention ? "attention" : nil
    }

    /// Return after a typed message, unless the agent began to ask something since `asked` (askedNow before typing):
    /// that Return would answer the question with its highlighted choice. Skipped, the terminal says so, and the text
    /// waits in the agent's input. True when Return was sent.
    @discardableResult
    func returnAfterTyping(asked: String?) -> Bool {
        guard MCPControl.canType(self) else { return false }
        if let now = askedNow, now != asked {
            view.showNote("Typed, not sent: the agent asked something first. Answer it, then press Return to send.")
            return false
        }
        view.send(txt: "\r")
        return true
    }

    /// A copy of what `board` holds, every type of every item, to put back after the composer's ⌃V.
    private static func copyItems(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
    }

    // MARK: the record of your commands (CommandHistoryStore)

    /// The line Next Term last pressed Return for by itself (submitOwnLine), as zsh holds it, until the next command or prompt.
    private var ownLine: String?
    /// Your command running now, recorded when it ends, with its exit: its line, its folder, when it started, and your
    /// command before it here (what it follows).
    private var pendingRun: (line: String, folder: String, at: Date, after: String?)?
    /// Your last command here, until another command (an agent's) came after it.
    private var lastYours: String?

    /// Commands run here are recorded: a tab on this Mac, suggestions on and Private Mode off, and no agent driving it.
    private var recordsCommands: Bool { remote == nil && GhostPreferences.records && !MCPControl.isDriven(self) }

    /// A command started (its `cmd` mark): kept to record at its end when it is yours.
    private func runStarted(_ typed: String, flags: CommandMarkFlags) {
        let own = ownLine
        ownLine = nil
        runEnded(exit: nil)
        guard recordsCommands, CommandAuthor.decide(flags: flags, ownLine: own, typed: typed) == .you else {
            lastYours = nil
            return
        }
        pendingRun = (typed, directory, Date(), lastYours)
    }

    /// The command ended (`exit`), or can no longer say how (nil: the shell was replaced, the tab closed): recorded, unless
    /// suggestions went off or Private Mode on meanwhile. Its line, when it was yours and recorded.
    @discardableResult
    private func runEnded(exit: Int32?) -> String? {
        guard let run = pendingRun else { return nil }
        pendingRun = nil
        guard GhostPreferences.records else { return nil }
        CommandHistoryStore.shared.record(run.line, folder: run.folder, at: run.at, exit: exit, after: run.after)
        lastYours = run.line
        return run.line
    }

    /// Twice a second. For shells without integration this is how the tab knows what runs and where it
    /// is; with integration it only looks behind commands that look plain, for agents run by functions.
    func pollForeground() {
        guard !exited else { return }
        guard remote == nil else { return watchLogin() } // a remote tab's foreground comes from its host (applyRemote)
        watchLocalHerdr()
        if status.integrated && !(status.running && status.kind == .command) { return }
        let before = (status.running, status.command)
        let run = status.commandsStarted
        let wasAgent = status.running && status.kind == .agent
        let foreground = ProcessInspector.foreground(ptyFileDescriptor: view.process.childfd,
                                                     shellPid: view.process.shellPid, shellName: shellName)
        status.observe(foreground, at: Self.now)
        var changed = (status.running, status.command) != before
        if changed || status.commandsStarted != run { sessionsMayHaveEnded() }
        if !status.integrated {
            // A prompt title ("user@host: ~/dir") is stale once a command runs, and vice versa.
            if changed { programTitle = nil }
            // Follow `cd` without integration: the shell's own working directory, read at the prompt.
            if foreground?.isShell == true, let dir = ProcessInspector.currentDirectory(of: view.process.shellPid), dir != directory {
                directory = dir
                changed = true
            }
        }
        // OpenCode found behind a plain-looking command (a function that runs it) may have titled the tab already.
        if !wasAgent, status.kind == .agent {
            matchShownSession()
            MCPRegistration.refresh() // an agent installed since the last look is added for its next start
        }
        if changed { delegate?.tabDidChange(self) }
    }

    /// The live end of the terminal, whatever the user has scrolled back to: the last `count` lines of
    /// the active buffer that end at the last line with text. Agents draw inline where the cursor is,
    /// so after a screen clear their UI sits at the top with blank rows below it.
    func screenTail(_ count: Int = AgentScreen.scannedLines) -> [String] {
        tailRows(count).rows
    }

    /// `screenTail`, with stored keys masked over whole lines (`SecretMask.mask(window:rows:text:)`): the rows above the
    /// window are masked with it, wrapped by the terminal or not (agent UIs wrap with a newline or cursor moves), so the
    /// tail of a key whose start is above the window never shows. `excludingGhost`: cells left out of their rows (a
    /// plugin's ghost, `typedInput`).
    func screenTail(_ count: Int, masked mask: SecretMask, excludingGhost ghost: [GhostScreen.Span] = []) -> [String] {
        let terminal = view.getTerminal()
        guard let last = lastTextRow() else { return [] }
        let top = terminal.buffer.totalLinesTrimmed
        let first = max(top, last - count + 1)
        return mask.mask(window: first...last, rows: top...last) { row in rowText(row, excluding: ghost) }
    }

    /// `screenTail` without masks, with `ghost`'s cells left out of their rows.
    func screenTail(_ count: Int, excludingGhost ghost: [GhostScreen.Span]) -> [String] {
        guard !ghost.isEmpty else { return screenTail(count) }
        let terminal = view.getTerminal()
        guard let last = lastTextRow() else { return [] }
        let first = max(terminal.buffer.totalLinesTrimmed, last - count + 1)
        return (first...last).map { rowText($0, excluding: ghost) }
    }

    /// A scroll-invariant row's text, trimmed at its right, without the cells of `ghost` on it: what is left of them and
    /// right of them, the right part trimmed, then the whole.
    private func rowText(_ row: Int, excluding ghost: [GhostScreen.Span]) -> String {
        let terminal = view.getTerminal()
        guard let line = terminal.getScrollInvariantLine(row: row) else { return "" }
        guard let cut = ghost.first(where: { $0.row == row }) else { return line.screenText(in: terminal) }
        let end = min(cut.columns.upperBound, line.count)
        let left = line.screenText(in: terminal, trimRight: false, endCol: min(cut.columns.lowerBound, line.count))
        let right = end < line.count ? line.screenText(in: terminal, startCol: end) : ""
        return ScreenText.trimmedLine(left + right)
    }

    /// `screenTail`, with the scroll-invariant row of its first line.
    private func tailRows(_ count: Int) -> (first: Int, rows: [String]) {
        let terminal = view.getTerminal()
        guard let last = lastTextRow() else { return (0, []) }
        let first = max(terminal.buffer.totalLinesTrimmed, last - count + 1)
        return (first, (first...last).map { terminal.getScrollInvariantLine(row: $0)?.screenText(in: terminal) ?? "" })
    }

    /// The last line that exists, in scroll-invariant rows, found by bisection (SwiftTerm keeps the line count internal).
    private func lastRow() -> Int? {
        let terminal = view.getTerminal()
        var low = terminal.buffer.totalLinesTrimmed, high = low + 1_000_000
        guard terminal.getScrollInvariantLine(row: low) != nil else { return nil }
        while low < high {
            let mid = (low + high + 1) / 2
            if terminal.getScrollInvariantLine(row: mid) != nil { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The cursor's row, in scroll-invariant rows, wherever the view is scrolled: the screen is the buffer's last `rows`
    /// lines. At the bottom, the line the view shows under the cursor must be that one.
    func cursorRow() -> Int? {
        let terminal = view.getTerminal()
        guard let last = lastRow() else { return nil }
        let y = terminal.getCursorLocation().y
        let row = last - terminal.rows + 1 + y
        if !view.canScroll || view.scrollPosition >= 1 {
            guard let shown = terminal.getLine(row: y), shown === terminal.getScrollInvariantLine(row: row) else { return nil }
        }
        return row
    }

    /// The last line with text, in scroll-invariant rows (as getScrollInvariantLine counts them).
    func lastTextRow() -> Int? {
        let terminal = view.getTerminal()
        let top = terminal.buffer.totalLinesTrimmed
        guard let low = lastRow() else { return nil }
        // Skip blank rows at the bottom (at most one screen of them).
        var last = low
        while last > top, low - last < terminal.rows,
              terminal.getScrollInvariantLine(row: last)?.screenText(in: terminal).isEmpty ?? true {
            last -= 1
        }
        return last
    }

    // MARK: what is typed (the ghost hook's reports)

    /// The ghost hook's last report of the line (GhostProtocol), with the tab's write count when it was read and when: it
    /// says what is typed only while nothing was written to the shell since (GhostScreen.isCurrent).
    private(set) var lastBuffer: (report: GhostProtocol.BufferReport, writes: Int, at: TimeInterval)?

    /// The line as zsh has it at this tab's prompt, for MCP (read_tab, wait_for_tab): `input`, and the cells of a plugin's
    /// ghost to leave out of the screen. Only for a tab on this Mac whose shell is alone in front with no command running,
    /// on the normal screen, from a report nothing was written after; nil otherwise.
    func typedInput(mask: (String) -> String) -> (input: [String: Any], ghost: [GhostScreen.Span])? {
        guard let last = lastBuffer, atReportedPrompt,
              GhostScreen.isCurrent(reportWrites: last.writes, currentWrites: view.inputWrites) else { return nil }
        let ghost = pluginGhost(last.report)
        let suggestion = ghost.isEmpty ? nil : last.report.postdisplay
        guard let input = InputReport.make(from: last.report, suggestion: suggestion, mask: mask) else { return nil }
        return (input, ghost)
    }

    /// Something was written to the shell at its prompt since the hook last reported the line: a report is on its way, if
    /// the write changed the line.
    var awaitsLineReport: Bool {
        guard let last = lastBuffer else { return false }
        return atReportedPrompt && !GhostScreen.isCurrent(reportWrites: last.writes, currentWrites: view.inputWrites)
    }

    /// The hook's last report is the line as it is now, and the shell has the terminal: a frame for its line editor reaches
    /// nothing else, and nothing typed ahead is waiting.
    var lineReportIsCurrent: Bool {
        guard let last = lastBuffer else { return false }
        return atReportedPrompt && GhostScreen.isCurrent(reportWrites: last.writes, currentWrites: view.inputWrites)
    }

    /// The hook reports this tab's line, and the shell has the terminal: on this Mac, alone in front with nothing running,
    /// on the normal screen.
    private var atReportedPrompt: Bool {
        guard remote == nil, !exited, lastBuffer != nil, !status.running else { return false }
        return !view.getTerminal().isCurrentBufferAlternate && shellAlone
    }

    /// The cells of a plugin's ghost (POSTDISPLAY) as zsh drew them, after the whole line and wrapping, once they are read
    /// to show it (an async suggestion newer than the report doesn't); none otherwise. Rows past the last there is are cut
    /// off.
    private func pluginGhost(_ report: GhostProtocol.BufferReport) -> [GhostScreen.Span] {
        guard let post = report.postdisplay, !post.isEmpty, let buffer = report.buffer, let ghostCells = GhostScreen.cells(post),
              report.cursor <= buffer.unicodeScalars.count,
              let rightCells = GhostScreen.cells(scalars: buffer.unicodeScalars.dropFirst(report.cursor)),
              let caretRow = cursorRow() else { return [] }
        let terminal = view.getTerminal()
        let spans = GhostScreen.span(caretRow: caretRow, caretColumn: terminal.getCursorLocation().x, columns: terminal.cols,
                                     rightCells: rightCells, ghostCells: ghostCells)
        var shown: [GhostScreen.Span] = []
        var read = ""
        for span in spans {
            guard let line = terminal.getScrollInvariantLine(row: span.row) else { break }
            let end = min(span.columns.upperBound, line.count)
            guard span.columns.lowerBound < end else { break }
            read += line.screenText(in: terminal, trimRight: false, startCol: span.columns.lowerBound, endCol: end)
            shown.append(GhostScreen.Span(row: span.row, columns: span.columns.lowerBound..<end))
        }
        let width = shown.reduce(0) { $0 + $1.columns.count }
        return GhostScreen.matches(cells: read, postdisplay: post, width: width) ? shown : []
    }

    // MARK: scrollback on the update and quit paths (SessionScrollback)

    /// Where each command whose line held a secret showed (`ScrollbackText.holdsSecret`), the latest: the scrollback a
    /// quit saves has those lines blanked.
    private(set) var droppedEchoes: [ScrollbackText.Echo] = []
    /// Where the running command showed: an agent's pane saves only what came before it.
    private(set) var runningEcho: ScrollbackText.Echo?
    /// The scrollback saved at the quit restored, read back at the launch after, and the quit it was saved at. The first
    /// `start()` shows it once, before the shell starts, above a dim divider; set once the tab has started, it is never
    /// shown.
    var restoredScrollback: (text: String, savedAt: ScrollbackText.SavedAt)?
    /// The divider under it, once shown, with its last row and the width it was shown at: what is read as live (agent
    /// questions, ssh refusing a login) is read only below it (`liveTail`).
    private(set) var restoreDivider: (text: String, row: Int?, columns: Int)?
    /// `start()` has run: anything fed now would land among what the shell printed.
    private var started = false
    /// The record this tab was restored from, at launch. While its action waits, every save writes it as it was
    /// (SessionCapture), so a restore that stops part-way loses nothing (KTD3).
    var restoredRecord: SessionSnapshot.Pane?
    /// The restore's note for this tab (RestoreNote), shown once, under the restored scrollback, before the shell starts.
    var restoreNote: String?
    /// The user put something in this tab (`userInput`): an action the restore has not applied yet is theirs to drop (KTD6).
    private(set) var touchedByUser = false
    /// When the user last put something in this tab (`userInput`), as `TerminalTab.now`: the worktree strip waits until
    /// that is HintRules' quiet interval old, so it never appears under their typing.
    private(set) var lastUserInputAt: TimeInterval = -.infinity
    /// The integration's command marks, a command starting or ending, each as it is read and before the status takes it:
    /// the screen then holds what came before the mark and nothing after it. The restore's start watch reads them
    /// (StartWatcher, KTD6). Nothing may be fed into the terminal from here, as its parser is still reading.
    var onCommandMark: ((ShellIntegration.Event) -> Void)?

    /// The user put something in this tab: a key, a paste or a drop (`NextTermView.onKeyboard`), or text Next Term types
    /// at their word, such as Insert Path or a suggested command. A restored action not applied yet is dropped, and one
    /// typed that waits for its Return does not run; an agent over MCP no longer drives the tab.
    func userInput() {
        touchedByUser = true
        lastUserInputAt = Self.now
        ghost.userKey()
        view.awaitsChoice = false // a paste or a drop into it is the user's choice
        MCPControl.typedByUser(self)
    }

    /// Nothing has happened in this tab that a caller could lose by reusing it (`nxtrm`, ⌥⌘O, MCP `new_tab`): nothing ran
    /// in it, and it holds nothing restored, such as a put-back line (KTD10).
    var isUntouched: Bool { restoredRecord == nil && status.command.isEmpty && !status.running }

    /// The restore brought this tab back, and the user has not put anything in it since: its put-back line, note and
    /// scrollback may be unseen, so Open Project does not replace it (TerminalWindowController.holdsRestore).
    var holdsRestore: Bool { restoredRecord != nil && !touchedByUser }

    /// Notes where the command now starting showed, as the integration reports it.
    private func noteEcho(_ typed: String, expanded: String?) {
        runningEcho = SessionScrollback.echo(in: self, typed: typed)
        guard let echo = runningEcho, ScrollbackText.holdsSecret(typed: typed, expanded: expanded) else { return }
        droppedEchoes.append(echo)
        if droppedEchoes.count > SessionScrollback.droppedKept {
            droppedEchoes.removeFirst(droppedEchoes.count - SessionScrollback.droppedKept)
        }
    }

    /// Feeds the restored scrollback and its divider, once, before the shell has printed anything: nothing it prints can
    /// be inside them, and they are sanitized again, as their file was read as untrusted. Notes the divider's last row.
    /// The restore's note follows, below the divider, just before the prompt.
    func showRestoredScrollback() {
        let restored = restoredScrollback
        let note = restoreNote
        restoredScrollback = nil
        restoreNote = nil
        guard !started else { return }
        if let restored {
            view.feed(text: ScrollbackText.preface(restored.text, savedAt: restored.savedAt,
                                                   light: !Theme.isDark(MainActor.assumeIsolated { Theme.appearance(of: view) })))
            restoreDivider = (restored.savedAt.divider, lastTextRow(), view.getTerminal().cols)
        }
        if let note { view.feed(text: RestoreLayout.noteLine(note)) }
    }

    /// The screen's last `count` lines that are live: below a restore's divider, so a question or a refusal replayed above
    /// it is not read as one now. The divider is known by its row until the width changes (`sizeChanged`), which wraps
    /// the rows above it again; then by its text.
    func liveTail(_ count: Int = AgentScreen.scannedLines) -> [String] {
        let tail = tailRows(count)
        guard let divider = restoreDivider else { return tail.rows }
        return ScrollbackText.below(divider: divider.text, row: divider.row, in: tail.rows, first: tail.first)
    }

    // MARK: a branch another worktree holds

    /// The row a git command's output starts on, while one runs in this (local) tab: if it fails because another
    /// worktree has the branch, the window offers to free it (TerminalWindowController.noticeHeldBranch). Only the
    /// command's own output is read, once, when it ends; nothing is typed in the shell.
    private var gitOutputStart: Int?

    /// The commands the integration's marks told of, newest last (TerminalCommandOutput): what the rows can't say of one,
    /// its line as typed, its exit status and its folder.
    var commandRuns: [CommandRun] = []
    /// The recent commands as last read, and what the rows were then (TerminalCommandOutput.recentCommands).
    var recentCommandsCache: (key: CommandRowsKey, value: RecentCommands?)?

    private func gitCommandEnded(_ code: Int32) {
        guard let start = gitOutputStart else { return }
        gitOutputStart = nil
        guard code != 0, remote == nil, let last = lastTextRow(), last >= start else { return }
        let terminal = view.getTerminal()
        // A line the terminal wrapped is one line again: git's message names a long path.
        var lines: [String] = []
        for row in max(start, last - 60)...last {
            guard let line = terminal.getScrollInvariantLine(row: row) else { continue }
            let text = line.screenText(in: terminal)
            if line.isWrapped, !lines.isEmpty { lines[lines.count - 1] += text } else { lines.append(text) }
        }
        guard let held = GitOutput.heldBranch(lines.joined(separator: "\n")) else { return }
        AppDelegate.shared.controllers.first { $0.tabs.contains { $0 === self } }?.noticeHeldBranch(held.branch, at: held.path, from: directory)
    }

    // MARK: serving

    /// The local address a running server printed (`npm run dev`, `langgraph dev`, `uvicorn`): shown as
    /// " · :5173" after the title, opened by File › Open Served URL, given to agents in list_tabs.
    private(set) var servedURL: URL?
    /// The first row of the running command's output; set when the shell integration reports the start.
    private var pendingServingStart: Int?
    private var servingStart: Int?
    private var servingScanned: Int?
    private var servingCommand = -1
    /// The tab's output count (NextTermView.outputBytes) at the last scan: no new output, nothing new to scan.
    private var servingOutput = -1

    /// Twice a second: look at what the running command printed since it started for a loopback URL.
    /// Not for agents, editors or ssh (an address there is the agent's business, or the other host's).
    func pollServing() {
        guard remote == nil, !exited, status.running, status.kind == .command else {
            servingCommand = -1
            if servedURL != nil {
                servedURL = nil
                delegate?.tabDidChange(self)
            }
            return
        }
        if status.commandsStarted != servingCommand {
            servingCommand = status.commandsStarted
            servedURL = nil
            servingScanned = nil
            // Without the integration the start is seen late: look back a little (the command line
            // itself is skipped below).
            servingStart = pendingServingStart ?? max(0, (lastTextRow() ?? 0) - 50)
            pendingServingStart = nil
            servingOutput = -1
        }
        // A tab with nothing new printed since the last look has nothing new to scan (the last line, which may
        // have been mid-write then, is as it was).
        guard servedURL == nil, view.outputBytes != servingOutput else { return }
        servingOutput = view.outputBytes
        guard let start = servingStart, let last = lastTextRow() else { return }
        let first = max(start, (servingScanned ?? start - 1) + 1, last - 400)
        guard first <= last else { return }
        let terminal = view.getTerminal()
        let command = status.command.trimmingCharacters(in: .whitespaces)
        for row in first...last {
            guard let text = terminal.getScrollInvariantLine(row: row)?.screenText(in: terminal), !text.isEmpty else { continue }
            if command.count >= 6 && text.contains(command) { continue } // a URL typed in the command line is not served
            if let url = ServedURL.find(in: text) {
                servedURL = url
                delegate?.tabDidChange(self)
                return
            }
        }
        servingScanned = last - 1 // the last line may still be being written
    }

    /// herdr's client in front of this local tab, or no longer: the tab follows its agents while it is (LocalHerdrWatch),
    /// with the client's own executable, session and socket. Looked at only while herdr runs in front.
    private func watchLocalHerdr() {
        var client: LocalHerdrClient?
        if status.running, status.program == "herdr" {
            let group = foregroundGroup
            if let known = localHerdr, known.pid == group { return } // the same client as at the last look
            let pid = view.process.shellPid
            let found = ProcessInspector.foreground(ptyFileDescriptor: view.process.childfd, shellPid: pid, shellName: shellName)
            if group > 0, let found, let match = HerdrClient.match(found) {
                let environment = ProcessInspector.arguments(of: group, keeping: HerdrClient.variables)?.environment ?? [:]
                client = LocalHerdrClient(pid: group, executable: match.executable, session: match.session, environment: environment)
            }
        }
        guard client != localHerdr else { return }
        localHerdr = client
        herdrWatch = HerdrWatch()
        herdrTracker = HerdrAgents()
        decisionsToPost = []
        status.suppressesNotices = false
        AppDelegate.shared.withdrawHerdrNotices(of: self)
        LocalHerdrWatch.shared.follow(self, client != nil)
        delegate?.tabDidChange(self)
    }

    /// For a running AI agent: read its screen (working, asking a question, or idle) so the tab's status follows the
    /// agent itself, or, once it has reported over OSC 7501 this run, its reports. Not herdr's own screen, here or on a
    /// server: its agents report their states.
    func pollAgentScreen() {
        guard !exited, status.running, status.kind == .agent, remote?.keep != .herdr || fellBack else { return } // herdr reports its own
        guard status.program != "herdr" else { return }
        let before = (status.state, status.question)
        if programReports {
            // Its records cleared (`clear`) say nothing either way: the status stays as it was.
            guard let activity = reportedActivity() else { return }
            status.observe(agentScreen: activity, at: Self.now)
        } else {
            status.observe(agentScreen: agentActivity(liveTail(agentScreenLines)), at: Self.now)
        }
        if before.0 != status.state || before.1 != status.question { delegate?.tabDidChange(self) }
    }

    /// The OSC 7501 records the program in front reported (ProgramStatus), and the run they belong to: a new command
    /// starts with none.
    private var programRecords = ProgramStatus.Records()
    private var programRecordsRun = -1

    /// The program in front has reported its status this run, so its reports, not its screen's hints, say what it does.
    var programReports: Bool { programRecordsRun == status.commandsStarted }

    private func programReported(_ report: ProgramStatus.Report) {
        if !programReports {
            programRecords = ProgramStatus.Records()
            programRecordsRun = status.commandsStarted
        }
        programRecords.apply(report)
        pollAgentScreen() // at once, not at the next look
    }

    /// The records as the screen's activity would be. A question's words come from the screen when it shows one (its
    /// menu is what answer_agent answers), else from the report.
    private func reportedActivity() -> AgentActivity? {
        switch programRecords.activity {
        case nil: return nil
        case .working: return .working
        case .stopped: return .ready
        case .failed(let message): return .failed(message.map(Self.reportWords))
        case .asking(let kind, let message):
            if case .asking(let shown) = agentActivity(liveTail(agentScreenLines)) { return .asking(shown) }
            return .asking(message.map(Self.reportWords) ?? ProgramStatus.words(for: kind))
        }
    }

    /// A report's words as shown: stored keys masked before the cut, so a key the cut goes through shows none of itself.
    private static func reportWords(_ message: String) -> String {
        let message = SecretMask.current.mask(message)
        return message.count > ProgramNotice.maxLength ? String(message.prefix(ProgramNotice.maxLength - 1)) + "\u{2026}" : message
    }

    /// What the program says it waits for (permission, question or sign-in), while it reports being blocked.
    var reportedKind: ProgramStatus.Kind? {
        guard programReports, case .asking(let kind, _)? = programRecords.activity else { return nil }
        return kind
    }

    /// The last screen read and what it says, with the masks it was read with: an agent that drew nothing new since
    /// (most of them, most of the time) is not parsed again 4 times a second. AgentScreen.activity is a function of the
    /// lines and the masks alone (and the agent whose shapes it reads), and TabStatus takes the same activity again as it did.
    private var lastAgentRead: (lines: [String], mask: ObjectIdentifier, agent: AgentKind?, activity: AgentActivity)?

    private func agentActivity(_ lines: [String]) -> AgentActivity {
        let mask = ObjectIdentifier(SecretMask.current)
        let agent = screenAgent
        if let last = lastAgentRead, last.mask == mask, last.agent == agent, last.lines == lines { return last.activity }
        let activity = AgentScreen.activity(screenLines: lines, agent: agent)
        lastAgentRead = (lines, mask, agent, activity)
        return activity
    }

    /// What the program in front started outside the terminal that its hangup stops, as the close alerts name it
    /// ("“next-server” (started by “claude”)"), or nil: the update sheet's word for it. `snapshot`: one for every tab.
    func startedStops(_ snapshot: [ProcessRecord]?) -> String? {
        guard remote == nil, !exited, status.running else { return nil }
        let stops = TabProcessTree.startedNote(hangupPlan(snapshot).named(Self.displayName)).stops
        return stops.isEmpty ? nil : stops.joined(separator: ", ")
    }

    /// What closing this tab would stop, and what it would leave running, or nil: nothing to say. The program in
    /// front and what it started outside the terminal (an agent's dev server), from the same TabProcessTree plan
    /// the hangup follows; jobs left in the background or suspended with Ctrl-Z (a stopped vim with unsaved changes).
    var closeNote: CloseNote? {
        guard !exited else { return nil }
        if let remote {
            // tmux and herdr keep the session on the host: closing the tab only detaches (keptNote says so).
            guard !disconnected, remoteConnected, !isKept else { return nil }
            var items: [String] = []
            if status.running { items.append("“\(status.program.isEmpty ? "a running process" : status.program)”") }
            items += status.jobSummary.split(separator: "\n").map { line -> String in
                if line.hasSuffix(")"), let open = line.range(of: " (", options: .backwards) { return "“\(line[..<open.lowerBound])”" + line[open.lowerBound...] }
                return "“\(line)”"
            }
            return items.isEmpty ? nil : CloseNote(stops: [items.joined(separator: ", ") + " on \(remote.host.name)"])
        }
        var note = CloseNote()
        if status.running {
            let program = status.program.isEmpty ? nil : "“\(runningName)”"
            note = TabProcessTree.closeNote(hangupPlan().named(Self.displayName), running: true, program: program)
        }
        if status.integrated {
            if status.jobs > 0 {
                // "vim notes.md (suspended)" -> “vim notes.md” (suspended): the state is not part of the command.
                let jobs = status.jobSummary.split(separator: "\n").map { line -> String in
                    if line.hasSuffix(")"), let open = line.range(of: " (", options: .backwards) {
                        return "“\(line[..<open.lowerBound])”" + line[open.lowerBound...]
                    }
                    return "“\(line)”"
                }
                note.stops += jobs
                if note.isEmpty { note.stops.append("\(status.jobs) background job\(status.jobs == 1 ? "" : "s")") }
            }
        } else if !status.running {
            note.stops += ProcessInspector.childProcessNames(of: view.process.shellPid).map { "“\($0)”" }
        }
        return note.isEmpty ? nil : note
    }

    /// What closing this tab stops, as a phrase ("“claude” (running), “next-server” (started by “claude”)"), or
    /// nil if it stops nothing.
    var closeWarning: String? {
        guard let stops = closeNote?.stops, !stops.isEmpty else { return nil }
        return stops.joined(separator: ", ")
    }

    /// What runs in front, as the close alerts name it: the program with its arguments as they were typed ("npm run
    /// dev", as a suspended job is named), shortened; its name alone when nothing was typed (one the polling found).
    private var runningName: String {
        let typed = status.integrated ? CommandClassifier.programLine(status.command) : ""
        return typed.isEmpty ? status.program : Typography.shortened(typed, to: 60)
    }

    /// What closing a kept tmux tab leaves running on its host, said in the close alert (nil: nothing).
    var keptNote: String? {
        guard let remote, isKept, remote.keep == .tmux, remoteConnected, !disconnected, status.running else { return nil }
        let program = status.program.isEmpty ? "What runs in it" : "“\(status.program)”"
        return "\(program) keeps running on \(remote.host.name), in tmux session \(remote.session). Reopen it from File › New Remote Tab… (Sessions on this host)."
    }

    /// Where a remote tab's connection stands (nil: a tab on this Mac).
    var remoteLink: RemoteLink? {
        guard remote != nil else { return nil }
        return RemoteLink(exited: exited, disconnected: disconnected, waiting: waitingForConnection, loginPrompt: loginPrompt,
                          connected: remoteConnected)
    }

    /// The server mark its tab shows (nil: a tab on this Mac).
    var remoteMark: RemoteMark? {
        guard let remote, let remoteLink else { return nil }
        return RemoteMark(host: remote.host.name, destination: remote.host.destination, link: remoteLink)
    }

    /// Where a remote tab's connection stands, when it is not simply up, or that its tmux session was made anew: for the
    /// title and list_tabs.
    var connectionNote: String? { remoteLink?.titleNote ?? (sessionCreated ? Self.newSessionNote : nil) }
    static let newSessionNote = "new session: the old one was gone"

    /// A folder or program name keeps both ends, like Finder; a title a program sets is prose and gives
    /// way at the end.
    var titleTruncation: NSLineBreakMode {
        if let userTitle, !userTitle.isEmpty { return .byTruncatingMiddle }
        if status.running, let programTitle, !programTitle.trimmingCharacters(in: .whitespaces).isEmpty { return .byTruncatingTail }
        return .byTruncatingMiddle
    }

    /// The tab's name, and " · :5173" while it serves (state, so also after a name the user gave it).
    var title: String {
        baseTitle + servedSuffix
    }

    /// Shorter forms of the title, for a tab too narrow for "web-1: app (connecting)": without the host
    /// ("app (connecting)": the server mark says it is on one), then without the note ("app": the mark's
    /// dot says it). Only a remote tab named after its folder has them.
    var shorterTitles: [String] {
        guard let remoteName else { return [] }
        let folder = remoteName.folder
        let shorter = remoteName.note.map { [folder + " (\($0))", folder] } ?? [folder]
        return shorter.map { $0 + servedSuffix }
    }

    /// What the rename field starts with: the name alone. Not a remote tab's connection note, which would
    /// stay in the name ("(connecting)" long after it connected), nor the served port, which the title adds
    /// to any name.
    var editableTitle: String {
        guard let remoteName else { return baseTitle }
        return remoteName.host + ": " + remoteName.folder
    }

    private var servedSuffix: String { servedURL.map(ServedURL.suffix) ?? "" }

    private var baseTitle: String {
        if let userTitle, !userTitle.isEmpty { return userTitle }
        // While a program runs, its own title (Claude Code names the task) or its name.
        // At the prompt, the folder: shell themes set titles like "user@host: ~/dir" there, which say less.
        if let programName { return programName }
        if let remoteName {
            let name = remoteName.host + ": " + remoteName.folder
            return remoteName.note.map { name + " (\($0))" } ?? name
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if directory == home { return "~" }
        let last = (directory as NSString).lastPathComponent
        return last.isEmpty ? directory : last
    }

    private var programName: String? {
        guard status.running else { return nil }
        if let programTitle, !programTitle.trimmingCharacters(in: .whitespaces).isEmpty { return String(programTitle.prefix(200)) }
        return status.program.isEmpty ? nil : status.program
    }

    /// A remote tab at its prompt is named after its host and folder, with the connection's note: "web-1",
    /// "app", "connecting". nil while a name of its own shows (the user's, a program's).
    private var remoteName: (host: String, folder: String, note: String?)? {
        guard let remote, userTitle?.isEmpty != false, programName == nil else { return nil }
        let last = (directory as NSString).lastPathComponent
        return (remote.host.name, directory == "~" || last.isEmpty ? directory : last, connectionNote)
    }

    var stateDescription: String {
        if disconnected { return "Disconnected" }
        if loginPrompt { return "Waiting for you to log in (ssh is asking in this tab)" }
        if remote != nil && !exited && !remoteConnected { return "Connecting" }
        switch status.state {
        case .idle: return status.running ? "Running \(status.program)" : "Idle"
        case .working: return "Working"
        case .done: return "Done"
        case .failed: return status.exitCode.map { "Failed (exit \($0))" } ?? status.turnFailure.map { "Failed: \($0)" } ?? "Failed"
        case .attention: return TabNotice.decisionState(action: blockedAction, question: status.question) ?? "Needs attention"
        }
    }

    /// What the decision the agent waits on would let it do, from its chat's records (plan 050 R20): a live chat's
    /// newest call still open, a session's request. nil while it asks nothing, or for a tab whose chat has not shown:
    /// its screen's question then says it, as before.
    var blockedAction: String? {
        guard status.question != nil else { return nil }
        let id = id
        return MainActor.assumeIsolated {
            if let feed = AgentChatWatch.existingFeed(id) { return BlockedAction.session(feed.session) }
            if let feed = LiveChatWatch.existingFeed(id) { return BlockedAction.live(feed.items)?.action }
            return nil
        }
    }

    /// The needs-you check (plan 050 R21): when this tab's question was set, the call its chat had open and how many of
    /// its records there were; whether a session's request was seen while it asked; and how many records were looked at
    /// for subagents' questions.
    private var accuracyWatch: (callID: String?, from: Int, sawRequest: Bool)?
    private var accuracyLooked = -1

    /// Tells StatusAccuracy what the tab shows and what its chat's records say, once a beat: a needs-you set or gone, and
    /// a record that should end it (the call answered, the turn's end, a stop, a new prompt; a session's request gone).
    @MainActor func checkStatus(at now: TimeInterval) {
        guard let app = AppDelegate.shared else { return }
        let key = id.uuidString
        let live = LiveChatWatch.existingFeed(id)
        let session = AgentChatWatch.existingFeed(id)
        let kind: StatusAccuracy.Kind = session != nil ? .session : (live != nil ? .liveChat : .terminal)
        if status.question != nil, status.running, !exited {
            if !app.statusAccuracy.isSet(key) {
                app.statusAccuracy.set(key, kind: kind, at: now)
                accuracyWatch = (live.flatMap { BlockedAction.live($0.items)?.callID }, live?.items.count ?? 0, false)
            }
            if let live, let watch = accuracyWatch, BlockedAction.liveMovedOn(live.items, from: watch.from, callID: watch.callID) {
                app.statusAccuracy.shouldClear(key, at: now)
            }
            if let session {
                if session.session.pending != nil {
                    accuracyWatch?.sawRequest = true
                } else if accuracyWatch?.sawRequest == true {
                    app.statusAccuracy.shouldClear(key, at: now)
                }
            }
        } else if app.statusAccuracy.isSet(key) {
            app.statusAccuracy.clear(key, at: now)
            accuracyWatch = nil
        }
        // A subagent's question: only the records added since the last look are read (all of them again when the feed
        // was read anew or loaded earlier ones).
        if let live, live.items.count != accuracyLooked {
            let items = live.items
            let fresh = accuracyLooked < 0 || items.count < accuracyLooked || live.earlierLoads != accuracyEarlier
            let added = fresh ? items[...] : items[accuracyLooked...]
            accuracyLooked = items.count
            accuracyEarlier = live.earlierLoads
            let open = Set(BlockedAction.subagentQuestions(Array(added)))
            let answered = Set(BlockedAction.answeredCalls(Array(added)))
            let before = accuracySubagents
            accuracySubagents = (fresh ? open : accuracySubagents.union(open)).subtracting(answered)
            for question in accuracySubagents.subtracting(before) {
                app.statusAccuracy.subagentAsked(key + "#" + question, owner: key, kind: kind, at: now)
            }
            before.subtracting(accuracySubagents).forEach { app.statusAccuracy.subagentDone(key + "#" + $0) }
        }
        app.statusAccuracy.tick(at: now)
        noteAttention(at: now)
        checkPullRequest(at: now)
    }
    private var accuracySubagents: Set<String> = []

    // MARK: the branch's pull request

    /// The pull request of the branch this tab's agent works on (plan 050 R42): read with gh at each turn's end, then
    /// every 5 minutes while its checks run (PRWatch).
    private(set) var pullRequestWatch = PRWatch()
    /// When its pull request became ready or its checks failed, while the user has not looked at the tab since.
    private(set) var pullRequestNewsAt: TimeInterval?
    private var pullRequestTurn = TabState.idle
    #if DEBUG
    /// The self-test's stand-in for gh, so no process runs.
    nonisolated(unsafe) static var pullRequestRunnerStandIn: PRReadiness.Runner?
    #endif

    /// Its pull request's news for the queue: ready or checks failed, until the user looks at the tab.
    var pullRequestNews: PRReadiness { pullRequestNewsAt == nil ? .none : pullRequestWatch.state }

    @MainActor private func checkPullRequest(at now: TimeInterval) {
        let state = status.state
        let agent = status.kind == .agent && status.running && !exited && remote == nil && !followsHerdr
        let turnEnded = pullRequestTurn == .working && state != .working && state != .attention
        pullRequestTurn = state
        if status.visible { pullRequestNewsAt = nil }
        guard agent, pullRequestWatch.isDue(now: now, turnEnded: turnEnded) else { return }
        pullRequestWatch.began(at: now)
        let folder = currentDirectory()
        var runner: PRReadiness.Runner?
        #if DEBUG
        runner = Self.pullRequestRunnerStandIn
        #endif
        let standIn = runner
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let path = LoginShell.path
            let gh = standIn != nil ? "gh" : PRReadiness.locateGH(path: path) { FileManager.default.isExecutableFile(atPath: $0) }
            let git = standIn != nil ? "git" : GitRunner.locateGit()
            let found = PRReadiness.check(folder: folder, gh: gh, git: git, run: standIn ?? PRReadiness.runner(path: path))
            DispatchQueue.main.async {
                guard let self, !self.exited, let told = self.pullRequestWatch.found(found) else { return }
                self.pullRequestNewsAt = self.status.visible ? nil : Self.now
                AppDelegate.shared?.post(pullRequest: told, tab: self)
            }
        }
    }

    /// The attention metrics' taps (plan 050 R23): this tab's question shown and answered, the user's glances at it
    /// and what they did there, its turns' ends, and its time blocked or working. Kinds and times only.
    private var attention = (asked: false, seen: false, input: -TimeInterval.infinity, state: TabState.idle,
                             beat: TimeInterval(0), blocked: TimeInterval(0), working: TimeInterval(0))

    @MainActor private func noteAttention(at now: TimeInterval) {
        let metrics = AttentionMetrics.shared
        guard metrics.enabled, !followsHerdr else { return }
        let key = id.uuidString
        let date = Date()
        let agent = status.kind == .agent && status.running && !exited
        let asked = agent && status.question != nil
        let state = status.state
        let seen = status.visible
        let typed = lastUserInputAt > attention.input
        attention.input = lastUserInputAt
        var changes: [(inout AttentionLog) -> Void] = []
        if asked, !attention.asked {
            changes.append { $0.cardShown(key, front: seen, at: date) }
        } else if !asked, attention.asked {
            // Gone while the agent runs is an answer (in the chat, the terminal, a notice); with it, no answer came.
            let answered = status.running && !exited
            changes.append { answered ? $0.cardAnswered(key, at: date) : $0.cardGone(key, at: date) }
        }
        attention.asked = asked
        if seen, !attention.seen {
            let working = agent && state == .working
            changes.append { $0.focused(key, working: working, at: date) }
        }
        if typed, seen { changes.append { $0.acted(key, at: date) } }
        if !seen, attention.seen { changes.append { $0.left(key, at: date) } }
        attention.seen = seen
        if status.kind == .agent, attention.state == .working, state == .done || state == .failed {
            changes.append { $0.turnEnded(key, at: date) }
        }
        attention.state = state
        // Time blocked or working, a beat at a time (a beat after a sleep counts no more than 5 s), told every 30 s.
        let beat = attention.beat > 0 ? min(5, max(0, now - attention.beat)) : 0
        attention.beat = now
        if asked { attention.blocked += beat } else if agent, state == .working { attention.working += beat }
        if attention.blocked + attention.working >= 30 || (!agent && attention.blocked + attention.working > 0) {
            let blocked = attention.blocked, working = attention.working
            attention.blocked = 0
            attention.working = 0
            changes.append { log in
                log.spent(blocked, blocked: true, at: date)
                log.spent(working, blocked: false, at: date)
            }
        }
        guard !changes.isEmpty else { return }
        metrics.record { log in for change in changes { change(&log) } }
    }
    private var accuracyEarlier = 0

    /// The state in words, unless it is only the connection's ("Connecting", "Disconnected"): a remote tab's
    /// mark says that, and the tooltip and VoiceOver say it once, in its words.
    var ownStateDescription: String? {
        guard let remoteLink, remoteLink != .connected, remoteLink != .ended else { return stateDescription }
        return nil
    }

    /// This pane in a split tab's tooltip and VoiceOver label: "zsh: Idle", or for a pane on a server whose
    /// connection is not up, its connection once: "web-1: app (connecting)" (the note says it), "claude:
    /// disconnected".
    var paneSummary: String {
        if let ownStateDescription { return "\(title): \(ownStateDescription)" }
        if remoteName?.note != nil { return title }
        return remoteLink.map { "\(title): \($0.phrase)" } ?? title
    }

    /// A remote tab says where it runs right under its name.
    var tooltip: String {
        var lines = [title]
        if let remoteMark { lines.append(remoteMark.summary) }
        if let ownStateDescription { lines.append(ownStateDescription) }
        if let contextUsage { lines += contextUsage.lines }
        if let pullRequest = pullRequestWatch.state.words { lines.append(pullRequest) }
        if status.running && !status.command.isEmpty { lines.append(String(status.command.prefix(300))) }
        lines.append(remote == nil ? directory : "Folder on the host: \(directory)")
        if let servedURL { lines.append("Serving \(ServedURL.shared(servedURL))") } // its token, if any, stays out of sight
        if let openedBy, let opener = AppDelegate.shared?.controllers.flatMap(\.tabs).first(where: { $0.id == openedBy }) {
            lines.append("Started by “\(opener.title)”")
        }
        if MCPRegistration.needsRestart(self) { lines.append(MCPRegistration.restartLine) }
        if let remote {
            lines.append(remote.keep.keptLine(fellBack: fellBack))
            if fellBack, let fellBackReason { lines.append(fellBackReason) }
            if let note = herdrWatch.note { lines.append(note) }
        }
        if followsHerdr { lines += HerdrAgents.tooltipLines(herdrTracker.rows, now: Self.now) }
        lines.append(completion.engineLabel)
        if let label = ghost.label { lines.append(label) }
        return lines.joined(separator: "\n")
    }

    // MARK: events

    private func handle(_ event: ShellIntegration.Event) {
        switch event {
        case .completion(let message):
            return completion.handle(message)
        case .history(let version):
            return history.marked(version: version)
        case .ghost(let message):
            if case .buffer(let report) = message { lastBuffer = (report, view.inputWrites, Self.now) }
            return ghost.handle(message)
        case .commandStarted(let line, let expanded, let flags):
            onCommandMark?(event)
            runStarted(line, flags: flags)
            ghost.lineEnded()
            completion.disarm()
            history.disarm()
            programTitle = nil
            // Its output starts below the line the command was typed on.
            pendingServingStart = (lastTextRow() ?? 0) + 1
            gitOutputStart = remote == nil && GitOutput.isGitCommand(expanded ?? line) ? pendingServingStart : nil
            noteEcho(line, expanded: expanded)
            commandRunStarted(line)
            status.commandStarted(line, expanded: expanded, at: Self.now)
            sessionsMayHaveEnded()
            // An agent starting here: one installed since the last look along PATH is added for its next start.
            if remote == nil, status.kind == .agent { MCPRegistration.refresh() }
            // Gemini or Qwen starting (or installed since launch): their IDE switch on, for the next start too.
            if ["gemini", "gemini-cli", "qwen", "qwen-code"].contains(status.program) { AppDelegate.shared.enableAgentIDEModes() }
        case .commandFinished(let code):
            onCommandMark?(event)
            commandRunEnded(code)
            ghost.commandEnded(yours: runEnded(exit: code))
            ownLine = nil
            history.prompted(at: Self.now)
            programTitle = nil
            runningEcho = nil
            status.commandFinished(exitCode: code, at: Self.now)
            endColourReports()
            sessionsMayHaveEnded()
            gitCommandEnded(code)
        case .directory(let dir):
            if !dir.isEmpty { directory = dir }
        case .jobs(let count, let summary):
            status.jobsChanged(count: count, summary: summary)
        case .outputEnded:
            return commandRunOutputEnded()
        }
        delegate?.tabDidChange(self)
    }

    /// A program that ended without ending its light and dark reports (mode 2031; it crashed, say) leaves them on, and the
    /// next change of look would type one at the prompt. fish asks for them itself and reads them, so its stay. Not while
    /// the mark that brought us here is still being read.
    private func endColourReports() {
        guard shellName != "fish", view.getTerminal().colorSchemeUpdatesEnabled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.status.running else { return }
            self.view.feed(text: "\u{1b}[?2031l")
        }
    }

    private func attention(_ notice: ProgramNotice? = nil) {
        status.bell(notice: notice, at: Self.now)
        delegate?.tabDidChange(self)
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        // Rows wrapped again: the restore divider's row no longer says where it is.
        if let divider = restoreDivider, newCols != divider.columns { restoreDivider?.row = nil }
        // Programs redraw after a resize; that is not work.
        status.resized(at: Self.now)
        completion.viewChanged()
        ghost.viewChanged()
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard title != programTitle else { return } // the same title again: nothing changed
        // An agent turns a spinner at the start of its title several times a second while it works: when that frame
        // is all that changed, only the tab strip needs drawing, and only where the frame shows.
        let frameOnly = programTitle.map { AgentTitle.withoutSpinnerFrame($0) == AgentTitle.withoutSpinnerFrame(title) } ?? false
        programTitle = title
        if frameOnly { return delegate?.tabSpinnerTurned(self) ?? () }
        matchShownSession()
        delegate?.tabDidChange(self)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // OSC 7 from the user's own shell config: a file:// URL or a bare path. A remote shell
        // (over ssh) reports its own host's paths: those are not folders on this Mac.
        guard let directory, !directory.isEmpty else { return }
        if remote != nil {
            // A remote tab's folder is on its host: take the path whatever host the URL names.
            if let url = URL(string: directory), url.isFileURL, !url.path.isEmpty { self.directory = url.path }
            else if directory.hasPrefix("/") { self.directory = directory }
            delegate?.tabDidChange(self)
            return
        }
        if let url = URL(string: directory), url.isFileURL {
            guard LocalHost.contains(url.host) else { return }
            self.directory = url.path
        } else if directory.hasPrefix("/") {
            self.directory = directory
        }
        delegate?.tabDidChange(self)
    }

    /// `reported` is the raw status from waitpid, as SwiftTerm passes it on: a 0 it may have read before
    /// the process could be reaped is read again.
    func processTerminated(source: TerminalView, exitCode reported: Int32?) {
        guard !exited else { return }
        let waitStatus = ExitStatus.confirmed(reported, pid: view.process.shellPid)
        if let remote {
            RemoteConnection.doneConnecting(self)
            let raw = waitStatus ?? 0
            if raw & 0x7F == 0, (raw >> 8) & 0xFF == 255 {
                // 255: ssh's own failure, or the remote shell's own `exit 255`. After a dropped connection
                // the master is gone too; looked at a moment later, once it had time to go (and ssh's
                // last words have reached the screen).
                loginPrompt = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, !self.exited, !self.view.process.running else { return }
                    if self.remoteConnected, let path = self.controlPath, RemoteConnection.masterAlive(path: path) {
                        self.shellEnded(waitStatus)
                    } else {
                        self.connectionLost(remote)
                    }
                }
                return
            }
        }
        shellEnded(waitStatus)
    }

    private func shellEnded(_ waitStatus: Int32?) {
        exited = true
        runEnded(exit: nil)
        execWatcher?.cancel()
        execWatcher = nil
        guard let waitStatus, waitStatus != 0 else {
            endedByItself = true
            delegate?.tabDidExit(self) // `exit`, Ctrl-D: the tab goes away, like any terminal
            return
        }
        // Anything else stays on screen, so the reason is not lost (a failing `exec tmux` in .zshrc
        // would otherwise close the only window at launch).
        let signal = waitStatus & 0x7F
        let code = (waitStatus >> 8) & 0xFF
        let reason = signal == 0 ? "exited with code \(code)" : "was ended by signal \(signal)"
        view.acceptsInput = false
        status.shellExited(code: signal == 0 ? code : 128 + signal)
        sessionsMayHaveEnded()
        view.feed(text: "\r\n\u{1b}[2m[The shell \(reason). ⌘W closes this tab.]\u{1b}[0m\r\n")
        delegate?.tabDidChange(self)
    }

    // MARK: remote

    /// A kept tab that dropped for a network reason comes back by itself: up to 30 attempts in a row
    /// that never get through once it had connected (about half an hour), 5 when it never did (the host
    /// may be booting, or the Wi-Fi not up yet), and only while ssh says it was the network: a refusal, or
    /// a failure ssh doesn't explain, would only be asked again. Then Return.
    var mayReconnectByItself: Bool {
        guard isKept, !loginRefused else { return false }
        return everConnected ? reconnectAttempts < 30 : lastFailure == .network && reconnectAttempts < 5
    }

    /// The connection dropped or could not be made. The tab stays, says why, and Return reconnects.
    private func connectionLost(_ remote: RemoteTab) {
        // Only an attempt that never proved its own login can have been refused at the login: once the
        // tab's script ran, "Permission denied" on its screen is some program's (a git push), not ssh's.
        let provedLogin = remoteConnected
        if provedLogin { reconnectAttempts = 0 }
        // Read below a restore's divider: a "Permission denied" replayed above it is from before.
        lastFailure = provedLogin ? nil : SSHFailure.classify(liveTail(16))
        let refusal = lastFailure?.message(host: remote.host.name)
        loginRefused = refusal != nil
        let stopped = !isKept && status.running ? status.program : nil
        disconnected = true
        remoteConnected = false
        remoteReady = false
        loginPrompt = false
        status.shellReplaced()
        completion.connectionLost()
        // What ran in a plain remote shell ended with the connection: mark it, as a failure would be.
        if stopped != nil { status.shellExited(code: 255) }
        // tmux or an agent left the terminal in their modes (alternate screen, mouse, keyboard protocol,
        // focus reports, application cursor keys): back to plain. Leaving the alternate screen also
        // restores a saved cursor, so only when it is on (the note would land higher up otherwise).
        if view.getTerminal().isCurrentBufferAlternate { view.feed(text: "\u{1b}[?1049l") }
        view.feed(text: "\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?1004l\u{1b}[?2004l\u{1b}[?2031l\u{1b}[?1l\u{1b}>\u{1b}[=0;1u\u{1b}[?25h\u{1b}[0m")
        let name = remote.host.name
        let note: String
        if let refusal {
            note = "\(refusal) Return tries again; ⌘W closes this tab."
        } else if mayReconnectByItself {
            let delay = [2, 5, 10, 20, 30, 60][min(reconnectAttempts, 5)]
            reconnectAttempts += 1
            // The master went with it: wake as soon as one is up again (another tab, the network back).
            wakesWithMaster = !(controlPath.map(RemoteConnection.masterAlive(path:)) ?? false)
            note = everConnected
                ? "Connection to \(name) lost. Reconnecting in \(delay) s (Return: now). The session keeps running on the host; ⌘W closes this tab."
                : "Could not connect to \(name). Trying again in \(delay) s (Return: now); ⌘W closes this tab."
            let work = DispatchWorkItem { [weak self] in self?.reconnect() }
            reconnectWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
        } else if isKept {
            note = "Could not connect to \(name). Return tries again; ⌘W closes this tab."
        } else {
            let what = stopped.map { "“\($0)” stopped with it" } ?? "what ran in this shell has stopped"
            note = "Connection to \(name) lost: \(what). Return opens a new shell there; ⌘W closes this tab."
        }
        view.feed(text: "\r\n\u{1b}[2m[\(note)]\u{1b}[0m\r\n")
        view.acceptsInput = false
        // Only the user's own Return reconnects: MCP never types into a disconnected tab (see MCPControl).
        view.interceptInput = { [weak self] data in
            if data.contains(13) { self?.reconnect() }
            return true
        }
        delegate?.tabDidChange(self)
    }

    /// Connects again: to the same tmux session or herdr (they kept running), or a new shell.
    func reconnect() {
        guard remote != nil, disconnected, !exited else { return }
        wakesWithMaster = false
        reconnectWork?.cancel()
        reconnectWork = nil
        view.feed(text: "\r\n")
        start()
        delegate?.tabDidChange(self)
    }

    /// While this tab logs in: is ssh asking the user something here (a password, a passphrase, a host
    /// key)? Then the tab says so, and is marked for attention when it is not the one in front.
    private func watchLogin() {
        let asking: Bool
        // ssh asks on the normal screen, on the last line, in a few known shapes; a remote program's own
        // text (a file named password.ts, a MOTD about passwords) is not a question from ssh.
        if remote != nil, !remoteConnected, !disconnected, !waitingForConnection, view.process.running,
           !view.getTerminal().isCurrentBufferAlternate {
            let line = (screenTail(1).last ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            asking = line.hasSuffix("password:") || line.hasSuffix("passphrase:") || line.hasPrefix("enter passphrase for")
                || line.contains("(yes/no") || line.hasSuffix("verification code:") || line.hasSuffix("one-time password:")
                || (line.hasPrefix("enter pin for") && line.hasSuffix(":")) || line.hasSuffix("otp:")
        } else {
            asking = false
        }
        guard asking != loginPrompt else { return }
        loginPrompt = asking
        if asking { status.needsAttention() }
        delegate?.tabDidChange(self)
    }

    /// What the host says about this tab: only once it proves this connection's login got through
    /// (its token), and then what runs in front of its shell, where it is, and its jobs.
    func applyRemote(_ report: RemoteTabReport) {
        guard let remote, !exited, !disconnected else { return }
        let before = (status.running, status.command, directory, remoteConnected, fellBack)
        if let token = report.token, !connectionToken.isEmpty, token == connectionToken {
            remoteConnected = true
            everConnected = true
            loginPrompt = false
            reconnectAttempts = 0
        }
        guard remoteConnected else { return } // files on the host from another connection prove nothing
        if report.plain {
            fellBack = true
            fellBackReason = report.plainReason
        }
        if report.folderMissing { remoteFolderMissing = true }
        if report.sessionCreated, !sessionCreated { madeNewSession(remote) }
        paneInMode = report.inMode
        // A herdr tab shows herdr: its state comes from herdr's agents (applyHerdr), not from what runs in front.
        if let foreground = report.foreground, remote.keep != .herdr || fellBack {
            if foreground.isShell { remoteReady = true }
            let before = (status.running, status.commandsStarted)
            status.observe(foreground, at: Self.now)
            if (status.running, status.commandsStarted) != before { sessionsMayHaveEnded() }
        }
        status.jobsChanged(count: report.jobs, summary: report.jobSummary)
        if let folder = report.directory, folder.hasPrefix("/") { directory = folder }
        completion.remoteReport(folder: report.directory != nil)
        // A title the remote prompt set is stale once a program runs, and the other way round.
        if (status.running, status.command) != (before.0, before.1) { programTitle = nil }
        if (status.running, status.command, directory, remoteConnected, fellBack) != before { delegate?.tabDidChange(self) }
    }

    /// The host made this tab's tmux session anew, the old one gone (ended there, or the host restarted): the title says
    /// so, and a notification does while Next Term is not in front, as for any alert. Once per connection.
    private func madeNewSession(_ remote: RemoteTab) {
        sessionCreated = true
        delegate?.tabDidChange(self)
        guard let controller = delegate as? TerminalWindowController else { return }
        let message = "The tmux session this tab came back to on \(remote.host.name) was gone, so this is a new one: what ran there has stopped."
        let notice = TabNotice(state: .attention, command: "", program: "tmux", kind: .command, stillRunning: true, message: message)
        AppDelegate.shared.post(notice, tab: self, in: controller)
    }

    /// What the host's status checks say about this tab's prompt, for what Next Term types in by itself (Suggest a
    /// Command, Tab completion from the screen); nil for a tab on this Mac.
    var serverPrompt: ServerPrompt? {
        guard let remote else { return nil }
        let alternate = view.getTerminal().isCurrentBufferAlternate
        return ServerPrompt(keep: remote.keep, fellBack: fellBack, connected: remoteConnected && !disconnected && !exited,
                            shellReported: remoteReady, running: status.running, inMode: paneInMode, alternateScreen: alternate,
                            reportsSinceReturn: completion.reportsSinceReturn)
    }

    /// What herdr said on the host (its session's report): the tab follows each of herdr's agents (HerdrAgents) and shows
    /// the one that most needs you, or says why herdr doesn't answer (HerdrWatch). Only once this tab's own connection is
    /// up (herdr's list says nothing about this tab's ssh). A tab that fell back only learns whether herdr is on the host
    /// now.
    func applyHerdr(_ report: HerdrReport) {
        guard !exited else { return }
        if let remote {
            guard remote.keep == .herdr, remoteConnected, !disconnected else { return }
        } else {
            guard localHerdr != nil, report.session == localHerdr?.session else { return }
        }
        let note = herdrWatch.note
        let listed = herdrWatch.observe(report, showsHerdr: !fellBack)
        if herdrWatch.note != note { delegate?.tabDidChange(self) }
        guard let agents = listed else {
            // herdr stopped answering: what its agents do is not known any more, and the tab's own notices are back. A
            // check or two that fail (after a reconnect too) change nothing yet.
            if herdrWatch.agents == nil, !herdrWatch.isRetrying, !herdrTracker.agents.isEmpty {
                herdrTracker = HerdrAgents()
                decisionsToPost = []
                status.suppressesNotices = false
                AppDelegate.shared.withdrawHerdrNotices(of: self)
                delegate?.tabDidChange(self)
            }
            return
        }
        followHerdr(agents, focusedTab: report.focusedTab)
    }

    /// One check's list of herdr's agents: each agent followed, and the tab's own state from them, in order (a decision,
    /// then work, else idle).
    func followHerdr(_ listed: [HerdrAgent], focusedTab: String?) {
        let rows = herdrTracker.rows
        let agents = Self.masked(listed)
        // herdr's view is its session's, so an agent it shows is on screen while any tab of that session is.
        let visible = herdrPeers.contains { $0.isOnScreen }
        let events = herdrTracker.update(agents, focusedTab: focusedTab, tabVisible: visible, now: Self.now)
        let before = (status.state, status.question)
        status.observeAgentHost("herdr", at: Self.now)
        status.suppressesNotices = true // its agents post their own (herdrEvents)
        status.observe(agentScreen: herdrTracker.activity, at: Self.now)
        herdrEvents(events)
        if before != (status.state, status.question) || rows != herdrTracker.rows { delegate?.tabDidChange(self) }
    }

    /// herdr's agents with what their panes say masked, as read_tab masks a tab: their names, titles and folders, which
    /// then show in rows, menus, notices and MCP as they are.
    static func masked(_ agents: [HerdrAgent], mask: SecretMask = .current) -> [HerdrAgent] {
        guard !mask.isEmpty else { return agents }
        return agents.map { agent in
            var copy = agent
            copy.customName = agent.customName.map { mask.mask($0) }
            copy.displayName = agent.displayName.map { mask.mask($0) }
            copy.title = agent.title.map { mask.mask($0) }
            copy.directory = agent.directory.map { mask.mask($0) }
            return copy
        }
    }

    /// What happened to herdr's agents since the last check: a blocked agent's question is read from its pane, then its
    /// notice goes out with it; a finish's goes out at once; a notice about an agent that no longer needs the user as
    /// it said is withdrawn.
    private func herdrEvents(_ events: [HerdrAgents.Event]) {
        for event in events {
            switch event {
            case .needsDecision(let pane):
                if !decisionsToPost.contains(pane) { decisionsToPost.append(pane) }
            case .finished(let pane, let duration):
                postHerdr(pane, question: nil, duration: duration)
            case .resolved(let pane), .gone(let pane):
                decisionsToPost.removeAll { $0 == pane }
            case .needsRead:
                break
            }
        }
        AppDelegate.shared.withdrawStaleHerdrNotices(of: self)
        readHerdrQuestion()
        postDecisions()
    }

    /// Agents whose decision is news, whose notice waits for their question to be read from their pane.
    private var decisionsToPost: [String] = []

    /// The notices of decisions whose question is read now (or whose read found none: herdr's words then).
    private func postDecisions() {
        var waiting: [String] = []
        for pane in decisionsToPost {
            if herdrTracker.awaitsRead(pane) {
                waiting.append(pane)
                continue
            }
            guard let agent = herdrTracker.agents.first(where: { $0.paneID == pane }), agent.status == .blocked else { continue }
            let question = herdrTracker.question(pane)?.text ?? "\(agent.name) (\(pane)) needs a decision"
            postHerdr(pane, question: question, duration: nil)
        }
        decisionsToPost = waiting
    }

    private func postHerdr(_ pane: String, question: String?, duration: TimeInterval?) {
        guard let controller = delegate as? TerminalWindowController,
              let agent = herdrTracker.agents.first(where: { $0.paneID == pane }) else { return }
        AppDelegate.shared.post(herdrAgent: agent, question: question, duration: duration, tab: self, in: controller)
    }

    /// The tabs that show the same herdr session as this one and hear from it now, in tab order, this one included. A
    /// split or a duplicate of a herdr tab is a second client of its session, and herdr says the same of its agents to
    /// each: whether an agent is on screen, seen or muted is the session's, and so is its one notice.
    var herdrPeers: [TerminalTab] {
        let place = herdrPlace
        return AppDelegate.shared.controllers.flatMap(\.tabs).filter { tab in
            tab === self || (tab.followsHerdr && tab.hearsHerdr && tab.herdrPlace == place)
        }
    }

    /// herdr's lists reach it now: on this Mac, or over its own connection while that is up.
    private var hearsHerdr: Bool { !exited && (remote == nil || (remoteConnected && !disconnected)) }

    /// The user chose one of its agents (its row, Go to Agent, its notice): Next Term's unread flag clears and its
    /// notice goes, in every tab of its session.
    func herdrSeen(_ pane: String) {
        for tab in herdrPeers {
            tab.herdrTracker.seen(pane)
            AppDelegate.shared.withdrawHerdrNotice(HerdrTarget(tabID: tab.id.uuidString, pane: pane).id)
            tab.delegate?.tabDidChange(tab)
        }
    }

    /// Keep as Unread (true), or its undoing (seen).
    func keepHerdrUnread(_ pane: String, _ on: Bool) {
        guard on else { return herdrSeen(pane) }
        for tab in herdrPeers {
            tab.herdrTracker.markUnread(pane, now: Self.now)
            tab.delegate?.tabDidChange(tab)
        }
    }

    /// Mute Notices (true), or Unmute, in every tab of its session: a muted agent's notice goes at once.
    func muteHerdr(_ pane: String, _ on: Bool) {
        for tab in herdrPeers {
            tab.herdrTracker.mute(pane, on)
            if on { AppDelegate.shared.withdrawHerdrNotice(HerdrTarget(tabID: tab.id.uuidString, pane: pane).id) }
            tab.delegate?.tabDidChange(tab)
        }
    }

    /// The window's tick: when the tab began to need the user as it does now.
    func noteNeed(at now: TimeInterval) {
        let state = status.state
        guard state != needState else { return }
        needState = state
        needsSince = state == .attention || state == .done || state == .failed ? now : nil
    }

    /// A read of a blocked agent's pane is running: one at a time per tab.
    private var herdrReading = false

    /// Reads the next blocked agent's question from its own pane (what it shows now), as a local agent's screen is read:
    /// its words and choices then stand for herdr's "needs a decision". A pane that shows none, or a read that fails,
    /// leaves herdr's words until herdr counts a change. One read at a time per session: a tab of the same session that
    /// reads already gives this one its answer.
    private func readHerdrQuestion() {
        guard !herdrReading, !exited, let next = herdrTracker.nextRead else { return }
        guard !herdrPeers.contains(where: { $0 !== self && $0.herdrReading }) else { return }
        herdrReading = true
        HerdrRunner.readVisible(next.pane, in: self) { [weak self] result in
            guard let self else { return }
            self.herdrReading = false
            var found: (text: String, menu: AgentMenu?)?
            if case .text(let screen) = result { found = HerdrAgents.question(onScreen: screen) }
            self.herdrQuestionRead(next.pane, seq: next.seq, text: found?.text, menu: found?.menu)
            self.readHerdrQuestion()
            for tab in self.herdrPeers { tab.postDecisions() }
        }
    }

    /// What a read of a blocked agent's pane found (here, or answer_agent's own read): its question, or none, for every
    /// tab of the session that followed herdr to the same change.
    func herdrQuestionRead(_ pane: String, seq: Int?, text: String?, menu: AgentMenu?) {
        for tab in herdrPeers {
            tab.herdrTracker.setQuestion(pane: pane, seq: seq, text: text, choices: menu?.choices ?? [], style: menu?.style)
            tab.status.observe(agentScreen: tab.herdrTracker.activity, at: Self.now)
            tab.delegate?.tabDidChange(tab)
        }
    }

    /// The tab is on screen: in front of its window's visible terminal (TerminalWindowController.isOnScreen).
    var isOnScreen: Bool { (delegate as? TerminalWindowController)?.isOnScreen(self) ?? false }

    // MARK: environment

    /// When this tab was last brought to the front (to find the agent you used most recently).
    var lastSelected = Date.distantPast

    /// PATH as given to the shell (for the self-test).
    private(set) var environmentPath = ""
    /// The Claude Code link's port as given to the shell (for the self-test).
    private(set) var claudePort: String?
    /// What the shell was told about zsh-autosuggestions as it started (ShellIntegration.ghostVariable): Next Term's
    /// suggestions were chosen for it, so its hook turned the plugin's off (GhostSession).
    private(set) var ghostStart: String?

    /// The shell's environment, and how it starts: bash with its integration's arguments (BashIntegrationScript.launch).
    private func environment(shellName: String, args: inout [String], execName: inout String) -> [String] {
        // A fresh terminal, not a child of whatever launched Next Term (see TerminalEnvironment).
        var env = TerminalEnvironment.clean(ProcessInfo.processInfo.environment)
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "NextTerm"
        env["COLORFGBG"] = Theme.terminalIsLight ? "0;15" : "15;0" // light or dark, for programs that pick colours by it (plan 049)
        env["TERM_PROGRAM_VERSION"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        // OpenTUI programs (OpenCode) send their notifications as OSC 777, which a tab reads, unless the user chose.
        ProgramNotice.prepare(&env)
        // Claude Code connects to Next Term as its IDE (and never to another editor's leftover port).
        ClaudeIDEServer.shared.prepare(&env)
        // Its project, or its own folder where it has none (the home folder: ProjectRoot.project).
        GeminiIDEServer.shared.prepare(&env, workspace: canonicalPath(ProjectRoot.project(from: directory) ?? directory))
        // `nxtrm mcp`, started by an agent in this tab, reaches this copy of Next Term.
        if MCPControlServer.shared.isRunning { env[MCPServer.socketVariable] = MCPControlServer.shared.path }
        // `nxtrm` works in every tab from the first launch, with no install step.
        if let bin = CommandLineTool.script?.deletingLastPathComponent().path {
            let path = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            if !path.split(separator: ":").contains(Substring(bin)) { env["PATH"] = path + ":" + bin }
        }
        // Apps opened from Finder get no LANG; without it zsh and most CLIs mangle UTF-8.
        if env["LANG"]?.isEmpty ?? true { env["LANG"] = "en_US.UTF-8" }
        if shellName == "zsh", let zdotdir = AppSupport.zshIntegrationDirectory {
            env["NEXTTERM_USER_ZDOTDIR"] = Self.userZDOTDIR(env)
            env["ZDOTDIR"] = zdotdir.path
            env[ShellIntegration.nonceVariable] = nonce // the shell removes it from its environment at once
            // Tab completion's hook loads; `q`: with zsh-autocomplete's list as you type off from the first prompt.
            if CompletionPreferences.isOn { env[ShellIntegration.completionVariable] = CompletionPreferences.quietsAutocomplete ? "q" : "1" }
            // zsh-autosuggestions' suggestions off from the first line, where Next Term's were chosen for them.
            ghostStart = GhostPreferences.startValue
            if let ghostStart { env[ShellIntegration.ghostVariable] = ghostStart }
        }
        #if DEBUG
        // A self-test's bash or fish tab reads the startup files of a home folder of its own, never the user's.
        if let home = Self.testShell?.home { env["HOME"] = home }
        #endif
        // bash and fish: the prompt marks and the integration's own marks too (BashIntegrationScript,
        // FishIntegrationScript), loaded without editing a file of the user's.
        if shellName == "bash", let zdotdir = AppSupport.zshIntegrationDirectory {
            let launch = BashIntegrationScript.launch(bash: shellPath, script: ShellIntegration.bashScript(zdotdir: zdotdir).path,
                                                      environment: env)
            env.merge(launch.environment) { $1 }
            env[ShellIntegration.nonceVariable] = nonce
            args = launch.arguments
            execName = launch.execName
        } else if shellName == "fish", let zdotdir = AppSupport.zshIntegrationDirectory {
            env.merge(FishIntegrationScript.environment(dataDirectory: ShellIntegration.fishDataDirectory(zdotdir: zdotdir).path,
                                                        environment: env)) { $1 }
            env[ShellIntegration.nonceVariable] = nonce
        }
        environmentPath = env["PATH"] ?? ""
        claudePort = env["CLAUDE_CODE_SSE_PORT"]
        return env.map { "\($0.key)=\($0.value)" }
    }

    #if DEBUG
    /// A self-test's shell for the tabs it opens (a bash or fish), with a home folder of its own; nil: the login shell.
    nonisolated(unsafe) static var testShell: (path: String, home: String)?
    #endif

    private static func loginShell() -> String {
        #if DEBUG
        if let testShell { return testShell.path }
        #endif
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        if let shell = ProcessInfo.processInfo.environment["SHELL"], FileManager.default.isExecutableFile(atPath: shell) {
            return shell
        }
        return "/bin/zsh"
    }

    private static func isDirectory(_ path: String?) -> Bool {
        guard let path else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

/// Whether a URL host names this Mac (file:// URLs from ls, fd, rg and OSC 7 include it).
enum LocalHost {
    static func contains(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty, host != "localhost" else { return true }
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count)
        let local = String(cString: name).lowercased()
        let short = local.split(separator: ".").first.map(String.init) ?? local
        return host == local || host == short || host == short + ".local"
    }
}

/// User preferences that are not per window.
enum Preferences {
    static var optionAsMeta: Bool {
        get { UserDefaults.standard.bool(forKey: "optionAsMeta") }
        set { UserDefaults.standard.set(newValue, forKey: "optionAsMeta") }
    }
}

enum AppSupport {
    /// Where the zsh integration lives; written at launch so it always matches this build. In Next Term's folder in
    /// Application Support, which is the relaunch harness's own for it (`SelfTest.supportFolder`).
    static let zshIntegrationDirectory: URL? = {
        guard let folder = SelfTest.supportFolder else { return nil }
        return try? ShellIntegration.install(in: folder)
    }()
}
