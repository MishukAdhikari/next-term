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
