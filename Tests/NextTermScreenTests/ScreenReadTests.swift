import Foundation
import NextTermScreen
import SwiftTerm
import Testing

/// A screen read as text on a headless SwiftTerm terminal: characters SwiftTerm keeps in its terminal's table (past
/// U+FFFF, or joined with others) read as themselves, not as blanks.
@Suite struct ScreenReadTests {
    private final class Host: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    /// A terminal fed `text`, with the host that keeps it.
    private static func terminal(_ text: String, cols: Int = 40) -> (Terminal, Host) {
        let host = Host()
        let terminal = Terminal(delegate: host, options: TerminalOptions(cols: cols, rows: 5))
        terminal.feed(text: text)
        return (terminal, host)
    }

    @Test func plainTextReadsAsBefore() {
        let (terminal, host) = Self.terminal("hello world")
        #expect(terminal.getLine(row: 0)?.screenText(in: terminal) == "hello world")
        withExtendedLifetime(host) {}
    }

    @Test func emojiPastTheBasicPlaneReadsAsItself() {
        let (terminal, host) = Self.terminal("ok 🚀 go")
        let line = terminal.getLine(row: 0)
        #expect(line?.screenText(in: terminal) == "ok 🚀 go")
        // The cell alone gives no rocket: why the terminal is needed.
        #expect(line?[3].getCharacter() != "🚀")
        withExtendedLifetime(host) {}
    }

    @Test func combiningMarksAndJoinedEmojiReadAsThemselves() {
        let (terminal, host) = Self.terminal("cafe\u{301} 👍🏽 🇧🇩!")
        #expect(terminal.getLine(row: 0)?.screenText(in: terminal) == "cafe\u{301} 👍🏽 🇧🇩!")
        withExtendedLifetime(host) {}
    }

    @Test func wideCharactersLeaveOutTheirSecondCell() {
        let (terminal, host) = Self.terminal("a漢b")
        let line = terminal.getLine(row: 0)
        #expect(line?.screenText(in: terminal) == "a漢b")
        #expect(line?.isWideHalf(2) == true && line?.isWideHalf(1) == false)
        withExtendedLifetime(host) {}
    }

    @Test func columnsReadWithAnAstralCharacter() {
        let (terminal, host) = Self.terminal("ab🎉cd")
        let line = terminal.getLine(row: 0)
        // 🎉 takes columns 2 and 3.
        #expect(line?.screenText(in: terminal, endCol: 4) == "ab🎉")
        #expect(line?.screenText(in: terminal, startCol: 2) == "🎉cd")
        withExtendedLifetime(host) {}
    }

    @Test func keptTextResolvesTheTableAndKeepsWrappedCells() {
        let (terminal, host) = Self.terminal("x 🙂", cols: 10)
        let line = terminal.getLine(row: 0)
        #expect(line?.keptText(in: terminal, trimRight: true) == "x 🙂")
        #expect(line?.keptText(in: terminal, trimRight: false).hasPrefix("x 🙂") == true)
        withExtendedLifetime(host) {}
    }

    @Test func aRightPromptOfAnEmojiIsDrawn() {
        // The cursor at column 1, an emoji right prompt at column 10.
        let (terminal, host) = Self.terminal("$ \u{1B}[1;11H🔥\u{1B}[1;2H", cols: 20)
        #expect(terminal.drawnColumn(row: 0, after: 1) == 10)
        #expect(terminal.drawnColumn(row: 1, after: 0) == 20)
        if let line = terminal.getLine(row: 0) {
            #expect(terminal.isDrawn(line[10]))
            #expect(!terminal.isDrawn(line[5]))
        }
        withExtendedLifetime(host) {}
    }
}
