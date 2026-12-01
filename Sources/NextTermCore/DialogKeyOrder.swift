import CoreGraphics
import Foundation

/// The order Tab moves through a dialog's controls, and which button Return presses, without macOS's Keyboard navigation
/// (Full Keyboard Access, off by default, without which AppKit's Tab reaches only text fields). The app reads the frames
/// and the buttons; these are its rules, kept here so they are tested.
public enum DialogKeyOrder {
    /// The controls' frames in window coordinates (y up, as AppKit's) in the order Tab visits them: rows top to bottom,
    /// each row leading to trailing. Two controls share a row when their middles are within half the shorter one's height
    /// of each other, so a button a point lower than its neighbour still reads as beside it.
    public static func order(_ frames: [CGRect]) -> [Int] {
        let byTop: [Int] = frames.indices.sorted { (a: Int, b: Int) -> Bool in
            frames[a].midY != frames[b].midY ? frames[a].midY > frames[b].midY : a < b
        }
        var rows: [[Int]] = []
        for index in byTop {
            let frame = frames[index]
            if let last = rows.last, let first = last.first {
                let other = frames[first]
                let tolerance: CGFloat = min(frame.height, other.height) / 2
                if abs(other.midY - frame.midY) <= max(tolerance, 1) {
                    rows[rows.count - 1].append(index)
                    continue
                }
            }
            rows.append([index])
        }
        return rows.flatMap { (row: [Int]) -> [Int] in
            row.sorted { (a: Int, b: Int) -> Bool in frames[a].minX != frames[b].minX ? frames[a].minX < frames[b].minX : a < b }
        }
    }

    /// Where Tab (forward) or Shift-Tab goes from `current` among `count` stops, round both ends. Nothing focused yet:
    /// Tab starts at the first, Shift-Tab at the last.
    public static func next(from current: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current >= 0, current < count else { return forward ? 0 : count - 1 }
        return forward ? (current + 1) % count : (current - 1 + count) % count
    }
}

/// Which button Return presses in a dialog: the safe or common choice, never one that destroys or loses something.
public enum DialogDefaults {
    /// The button that should hold Return, as an index into the dialog's buttons: `current` (the one holding it now) unless
    /// it is destructive; then Cancel; then the first that is not destructive; nil when every button is.
    public static func returnButton(current: Int?, titles: [String], destructive: [Bool], cancelTitle: String = "Cancel") -> Int? {
        func isDestructive(_ index: Int) -> Bool { destructive.indices.contains(index) && destructive[index] }
        if let current, titles.indices.contains(current), !isDestructive(current) { return current }
        guard current != nil else { return nil }
        if let cancel = titles.firstIndex(of: cancelTitle), !isDestructive(cancel) { return cancel }
        return titles.indices.first { (index: Int) -> Bool in !isDestructive(index) }
    }
}

extension DialogDefaults {
    /// The titles that answer a question safely, keeping things as they are: what Escape presses where no button has
    /// Escape's key. "Cancel" first, as NSAlert gives it Escape itself unless its key was moved (to Return).
    public static let safeTitles: [String] = ["Cancel", "Not Now", "Later", "Remind Me Later", "Don't Allow", "Decline", "Keep",
                                              "Keep Tools", "Close", "Skip", "No",
                                              // An alert that only tells: its acknowledgement.
                                              "OK", "Done"]

    /// The button Escape presses in a dialog, as an index into its buttons: nil when one holds Escape's key already (AppKit
    /// presses it), else Cancel, else the first whose title is a safe answer (`safeTitles`; a curly apostrophe reads as a
    /// straight one; OK and Done, an alert's that only tells, come last). Never one that destroys something.
    public static func escapeButton(titles: [String], holdsEscape: [Bool], destructive: [Bool]) -> Int? {
        if holdsEscape.contains(true) { return nil }
        func isDestructive(_ index: Int) -> Bool { destructive.indices.contains(index) && destructive[index] }
        func plain(_ title: String) -> String {
            title.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces).lowercased()
        }
        let plainTitles: [String] = titles.map(plain)
        for safe in safeTitles {
            if let index = plainTitles.firstIndex(of: plain(safe)), !isDestructive(index) { return index }
        }
        return nil
    }
}

/// How a palette's list moves under the keys typed in its search field, the field keeping the keyboard: ↓ ↑ (and ⌃N ⌃P,
/// which the field turns into the same commands), Page Down and Page Up, ⌘↓ and ⌘↑ to the last and the first row. Home
/// and End stay the field's.
public enum ListMove: Equatable, Sendable {
    case by(Int)
    case pages(Int)
    case first
    case last

    /// The move a field editor's command `selector` (its name, as NSStringFromSelector gives it) makes; nil leaves the
    /// command to the field.
    public init?(command selector: String) {
        switch selector {
        case "moveDown:": self = .by(1)
        case "moveUp:": self = .by(-1)
        case "pageDown:", "scrollPageDown:": self = .pages(1)
        case "pageUp:", "scrollPageUp:": self = .pages(-1)
        case "moveToBeginningOfDocument:": self = .first
        case "moveToEndOfDocument:": self = .last
        default: return nil
        }
    }

    /// The row selected after the move, from `current` (nil or out of range: nothing selected) among `count` rows,
    /// `page` rows to a page, passing over the rows `selectable` refuses (a header). It stops at the last row it can
    /// reach; nil when no row can be selected.
    public func target(from current: Int?, count: Int, page: Int, selectable: (Int) -> Bool = { (_: Int) -> Bool in true }) -> Int? {
        let rows: [Int] = (0..<max(count, 0)).filter(selectable)
        guard let firstRow = rows.first, let lastRow = rows.last else { return nil }
        let steps: Int
        switch self {
        case .first: return firstRow
        case .last: return lastRow
        case .by(let count): steps = count
        case .pages(let pages): steps = pages * max(page, 1)
        }
        guard let current, current >= 0, current < count else { return steps >= 0 ? firstRow : lastRow }
        if steps == 0 { return selectable(current) ? current : firstRow }
        if steps > 0 {
            let after: [Int] = rows.filter { (row: Int) -> Bool in row > current }
            return after.isEmpty ? (selectable(current) ? current : lastRow) : after[min(steps, after.count) - 1]
        }
        let before: [Int] = rows.filter { (row: Int) -> Bool in row < current }
        return before.isEmpty ? (selectable(current) ? current : firstRow) : before[max(before.count + steps, 0)]
    }
}
