import AppKit
import NextTermCore
import SwiftTerm

/// The Run button on a `! command` line an agent printed for the user to run (RunnableLine): it shows at the end of that
/// line while the pointer is over it, in a tab whose agent is running, and a click runs the command in a new pane below,
/// as run_command does once the user clicks Run there (MCPWriteControl.runPrinted). Nothing shows anywhere else, and
/// nothing is read while the pointer is away: the line under the pointer is read as it moves, and again, while the
/// button shows, once a second, so output that scrolled the line away takes the button with it.
///
/// SwiftTerm's mouseMoved can't be overridden from here, so the button follows the pointer through a tracking area of
/// its own over the terminal.
@MainActor
final class RunLineButton: NSButton {
    private weak var terminal: NextTermView?
    /// The command shown, and the scroll-invariant row of the line's last row it sits on.
    private(set) var command: String?
    private var row: Int?
    private var recheck: Timer?
    private let wordFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let word = "Run"

    init(terminal: NextTermView) {
        self.terminal = terminal
        super.init(frame: .zero)
        bezelStyle = .regularSquare
        isBordered = false
        title = ""
        refusesFirstResponder = true // the terminal keeps the keyboard
        isHidden = true
        target = self
        action = #selector(clicked)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    override var intrinsicContentSize: NSSize {
        let size = (Self.word as NSString).size(withAttributes: [.font: wordFont])
        return NSSize(width: ceil(size.width) + 16, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let terminal else { return }
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        // The terminal's own colours, so it sits on any theme as its text does; pressed, it fills as a link darkens.
        (isHighlighted ? terminal.nativeForegroundColor.withAlphaComponent(0.18) : terminal.nativeBackgroundColor).setFill()
        path.fill()
        terminal.nativeForegroundColor.withAlphaComponent(isHighlighted ? 0.8 : 0.45).setStroke()
        path.lineWidth = 1
        path.stroke()
        let size = (Self.word as NSString).size(withAttributes: [.font: wordFont])
        let origin = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
        (Self.word as NSString).draw(at: origin, withAttributes: [.font: wordFont, .foregroundColor: terminal.nativeForegroundColor])
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        window?.invalidateCursorRects(for: self)
    }

    // MARK: following the pointer

    /// The pointer moved over the terminal, to `point` in it: the button shows on a `! command` line there, else hides.
    func pointerMoved(to point: NSPoint) {
        guard let terminal, terminal.runsPrintedCommands(), let found = terminal.printedCommand(at: point) else { return hide() }
        show(found.command, row: found.lastRow)
    }

    func hide() {
        recheck?.invalidate()
        recheck = nil
        command = nil
        row = nil
        guard !isHidden else { return }
        isHidden = true
        toolTip = nil
    }

    private func show(_ command: String, row: Int) {
        guard let terminal, let frame = terminal.runButtonFrame(row: row, size: intrinsicContentSize) else { return hide() }
        let changed = command != self.command || isHidden
        self.command = command
        self.row = row
        self.frame = frame
        if changed {
            let shown = Typography.shortened(command, to: 80)
            toolTip = "Run \u{201C}\(shown)\u{201D} in a new pane below"
            setAccessibilityLabel("Run \(shown)")
            isHidden = false
            needsDisplay = true
        }
        if recheck == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.stillThere() } }
            timer.tolerance = 0.25
            RunLoop.main.add(timer, forMode: .common)
            recheck = timer
        }
    }

    /// Once a second while it shows: its window is still in front and the line it sits on still asks for its command, where
    /// it was.
    private func stillThere() {
        guard let terminal, let row, let command else { return hide() }
        // Its window left the front or its pane went out of sight: the pointer is followed only in the key window, so
        // nothing else would take the button down.
        guard terminal.window?.isKeyWindow == true, !terminal.isHiddenOrHasHiddenAncestor, terminal.runsPrintedCommands(), terminal.printedCommand(endingAt: row) == command,
              let frame = terminal.runButtonFrame(row: row, size: intrinsicContentSize) else { return hide() }
        if frame != self.frame { self.frame = frame }
    }

    @objc private func clicked() {
        // What is run is what the line says now, never a command that scrolled away under the button.
        guard let terminal, let row, let command, terminal.printedCommand(endingAt: row) == command else { return hide() }
        hide()
        terminal.runPrinted?(command)
    }
}

/// Follows the pointer over the terminal for its Run button: a tracking area's owner, as SwiftTerm keeps mouseMoved.
@MainActor
final class RunLinePointer: NSResponder {
    private weak var button: RunLineButton?
    private weak var terminal: NextTermView?

    init(button: RunLineButton, terminal: NextTermView) {
        self.button = button
        self.terminal = terminal
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseMoved(with event: NSEvent) {
        guard let terminal else { return }
        button?.pointerMoved(to: terminal.convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) { button?.hide() }
}

extension NextTermView {
    /// The Run button and the tracking area it follows the pointer by, made once the view is in a window.
    func installRunButton() {
        guard runButton == nil else { return }
        let button = RunLineButton(terminal: self)
        addSubview(button)
        let pointer = RunLinePointer(button: button, terminal: self)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: pointer, userInfo: nil))
        runButton = button
        runPointer = pointer
    }

    /// The `! command` on the line at `point` (its wrapped rows joined), with the scroll-invariant row of its last row.
    func printedCommand(at point: NSPoint) -> (command: String, lastRow: Int)? {
        guard let row = invariantRow(at: point), let line = logicalLine(at: row),
              let command = RunnableLine.command(in: line.text) else { return nil }
        return (command, line.last)
    }

    /// The `! command` of the line whose last row is `row`, if that row is still its line's last.
    func printedCommand(endingAt row: Int) -> String? {
        guard let line = logicalLine(at: row), line.last == row else { return nil }
        return RunnableLine.command(in: line.text)
    }

    /// The scroll-invariant row of the last row of the line `row` is part of (`row` when it is no line).
    func lastRow(ofLineAt row: Int) -> Int { logicalLine(at: row)?.last ?? row }

    /// The line `row` is part of: its rows from the first to the last that wraps on from it, joined.
    private func logicalLine(at row: Int) -> (text: String, last: Int)? {
        let terminal = getTerminal()
        let top = terminal.buffer.totalLinesTrimmed
        guard row >= top, let here = terminal.getScrollInvariantLine(row: row) else { return nil }
        var first = row
        var line = here
        while line.isWrapped, first > top, let above = terminal.getScrollInvariantLine(row: first - 1) {
            first -= 1
            line = above
            if row - first > 40 { return nil } // a wall of wrapped text is no command
        }
        var text = ""
        var last = first
        var current: BufferLine? = line
        while let this = current {
            text += this.screenText(in: terminal, trimRight: false)
            guard let next = terminal.getScrollInvariantLine(row: last + 1), next.isWrapped, last - first < 40 else { break }
            last += 1
            current = next
        }
        return (text, last)
    }

    /// Where the Run button sits for the line ending at scroll-invariant `row`: just after its text, on that row, inside
    /// the view; nil when the row is out of sight.
    func runButtonFrame(row: Int, size: NSSize) -> NSRect? {
        let terminal = getTerminal()
        let cell = cellSize
        let y = row - terminal.buffer.totalLinesTrimmed - terminal.buffer.yDisp
        guard y >= 0, y < terminal.rows, cell.height > 0, let line = terminal.getScrollInvariantLine(row: row) else { return nil }
        let textEnd = CGFloat(min(line.getTrimmedLength(), terminal.cols)) * cell.width
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle)
        let x = min(textEnd + cell.width, bounds.width - scroller - size.width - 4)
        let rowBottom = frame.height - CGFloat(y + 1) * cell.height
        return NSRect(x: max(0, x), y: rowBottom + (cell.height - size.height) / 2, width: size.width, height: size.height).integral
    }
}
