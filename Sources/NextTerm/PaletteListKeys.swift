import AppKit
import NextTermCore

/// The list keys every palette and switcher shares, typed in its search field while the field keeps the keyboard: ↓ ↑
/// and ⌃N ⌃P a row, Page Down and Page Up a page, ⌘↓ and ⌘↑ the last and the first row (ListMove). Home and End stay
/// the field's. Go to File, Go to Anything, Go to Heading, the branch popup, the agent sessions list and Welcome use it.
@MainActor
enum PaletteListKeys {
    /// The row the list's selection moves to for the field's command `selector`, or nil when the command is no list key
    /// (or the list has no row to select).
    static func target(_ selector: Selector, in table: NSTableView, count: Int,
                       selectable: (Int) -> Bool = { (_: Int) -> Bool in true }) -> Int?? {
        guard let move = ListMove(command: NSStringFromSelector(selector)) else { return nil }
        let current: Int? = table.selectedRow >= 0 ? table.selectedRow : nil
        return .some(move.target(from: current, count: count, page: page(of: table), selectable: selectable))
    }

    /// Moves `table`'s selection for `selector`: true when it was a list key (handled, even with nothing to select).
    static func move(_ selector: Selector, in table: NSTableView, count: Int,
                     selectable: (Int) -> Bool = { (_: Int) -> Bool in true }) -> Bool {
        guard let found = target(selector, in: table, count: count, selectable: selectable) else { return false }
        guard let row = found else { return true }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }

    /// The rows a page holds: as many as the list shows, less one so the row selected stays in sight.
    static func page(of table: NSTableView) -> Int {
        let height: CGFloat = table.enclosingScrollView?.contentView.bounds.height ?? table.visibleRect.height
        let row: CGFloat = max(table.rowHeight + table.intercellSpacing.height, 1)
        return max(1, Int(height / row) - 1)
    }
}
