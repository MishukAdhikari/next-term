import NextTermCore
import SwiftTerm

// A screen read as text. SwiftTerm keeps a character beyond U+FFFF (most emoji) and one joined with others (a combining
// mark, a flag, an emoji with a skin tone) in a table of its terminal's, the cell holding only its index there: the cell's
// own getCharacter() gives a blank for those. So every read here goes through the terminal the line belongs to.

public extension BufferLine {
    /// The row's text as the screen shows it (ScreenText): an empty cell (character 0, one cleared or erased, or skipped
    /// by a cursor move) as a space, and a wide character's second cell left out. Every place Next Term reads a screen as
    /// text reads it this way: read_tab, the agent's status and its questions, the output it scans.
    func screenText(in terminal: Terminal, trimRight: Bool = true, startCol: Int = 0, endCol: Int = -1) -> String {
        translateToString(trimRight: trimRight, startCol: startCol, endCol: endCol, skipNullCellsFollowingWide: true) { cell in
            ScreenText.character(terminal.getCharacter(for: cell))
        }
    }

    /// The row's text as it is kept (scrollback saved at a quit): the second cell of a wide character skipped, empty
    /// cells kept as they are.
    func keptText(in terminal: Terminal, trimRight: Bool) -> String {
        translateToString(trimRight: trimRight, skipNullCellsFollowingWide: true) { terminal.getCharacter(for: $0) }
    }

    /// Whether column `column` is the second cell of a wide character, which `screenText` leaves out.
    func isWideHalf(_ column: Int) -> Bool {
        column > 0 && column < count && self[column].getCharacter() == "\u{0}" && self[column - 1].width == 2
    }
}

public extension Terminal {
    /// Whether `cell` has something drawn in it: not empty, not a space. A character from the terminal's table (an emoji)
    /// counts.
    func isDrawn(_ cell: CharData) -> Bool {
        let character = getCharacter(for: cell)
        return character != "\u{0}" && character != " "
    }

    /// The first column right of `column` on screen row `row` with something drawn in it (a right prompt), or the
    /// row's end.
    func drawnColumn(row: Int, after column: Int) -> Int {
        guard let line = getLine(row: row) else { return cols }
        let end = min(cols, line.count)
        var x = column + 1
        while x < end {
            if isDrawn(line[x]) { return x }
            x += 1
        }
        return cols
    }
}
