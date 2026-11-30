import Testing
@testable import NextTermCore

/// The live chat's reading column: the pane's width less a margin either side, at every width, with a measure for
/// prose only (plan 050 KTD3).
@Suite struct ChatColumnTests {
    @Test func itFillsThePaneLessTheMargins() {
        #expect(ChatColumn.layout(width: 800) == ChatColumn(leading: 20, width: 760))
        #expect(ChatColumn.layout(width: 520) == ChatColumn(leading: 20, width: 480))
    }

    @Test func aWideTerminalGetsAWideChatWithNoRoomLeftOver() {
        // No centring, and the column itself has no cap: the chat follows the terminal's width (prose measure only).
        for width in [1400.0, 2400, 3600] {
            #expect(ChatColumn.layout(width: width) == ChatColumn(leading: 20, width: width - 40))
        }
    }

    @Test func neverWiderThanTheViewNorNegative() {
        for width in [0.0, 1, 10, 39, 40, 41, 300, 899, 2000, -5, .infinity, .nan] {
            let column = ChatColumn.layout(width: width)
            let total = max(0, width.isFinite ? width : 0)
            #expect(column.width >= 0 && column.leading >= 0)
            #expect(column.leading * 2 + column.width == total)
        }
    }

    @Test func proseStopsAtNinetyAverageCharacters() {
        // An average character of 6.8 pt (about 13 pt text): 90 of them.
        let w = 6.8
        #expect(ChatColumn.proseMeasure(averageCharacterWidth: w) == 90 * w)
        #expect(ChatColumn.proseCap(columnWidth: 1360, averageCharacterWidth: w) == 90 * w)
        #expect(ChatColumn.proseCap(columnWidth: 3560, averageCharacterWidth: w) == 90 * w)
    }

    @Test func aColumnNoWiderThanTheMeasureHasNoCap() {
        let w = 6.8
        #expect(ChatColumn.proseCap(columnWidth: 90 * w - 1, averageCharacterWidth: w) == nil)
        #expect(ChatColumn.proseCap(columnWidth: 90 * w, averageCharacterWidth: w) == nil)
        #expect(ChatColumn.proseCap(columnWidth: 480, averageCharacterWidth: w) == nil)
        #expect(ChatColumn.proseCap(columnWidth: .nan, averageCharacterWidth: w) == nil)
        #expect(ChatColumn.proseCap(columnWidth: 2000, averageCharacterWidth: 0) == nil)
    }

    @Test func aBiggerFontGivesALongerMeasure() {
        // View › Bigger: the average character grows with the size, and the measure with it.
        let at13 = 6.8, at16 = 6.8 * 16 / 13
        #expect(ChatColumn.proseMeasure(averageCharacterWidth: at16) > ChatColumn.proseMeasure(averageCharacterWidth: at13))
        #expect(ChatColumn.proseCap(columnWidth: 700, averageCharacterWidth: at13) == 90 * at13)
        // The same column holds no cap at the bigger size: it is narrower than the bigger measure.
        #expect(ChatColumn.proseCap(columnWidth: 700, averageCharacterWidth: at16) == nil)
    }
}
