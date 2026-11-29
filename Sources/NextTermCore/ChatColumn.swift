import Foundation

/// The live chat's reading column (plans 041, 047): the conversation and the composer share it, so their leading edges
/// line up. It fills the pane less a calm margin either side, as the terminal fills it, and follows the pane's width:
/// no centring, so the chat never leaves room on either side of a wide terminal. Only prose has a measure (plan 050
/// KTD3): paragraphs, list items and the prompt stop at about 90 characters (`proseCap`), as lines of 140 to 200 are
/// hard to read; code, tool output, paths, tables, cards and rows keep the column's whole width.
public struct ChatColumn: Equatable, Sendable {
    /// The room either side.
    public static let margin: Double = 20

    /// From the view's leading edge to the column's.
    public let leading: Double
    public let width: Double

    public init(leading: Double, width: Double) {
        self.leading = leading
        self.width = width
    }

    /// The column in a view `width` wide: the width less both margins, never wider than the view, never negative. A view
    /// narrower than both margins splits what it has.
    public static func layout(width: Double) -> ChatColumn {
        let total = max(0, width.isFinite ? width : 0)
        let leading = min(margin, total / 2)
        return ChatColumn(leading: leading, width: max(0, total - 2 * leading))
    }

    /// The characters a line of prose holds at most.
    public static let proseCharacters: Double = 90

    /// The prose measure for a body font whose average character (spaces included) is `averageCharacterWidth` wide:
    /// 90 of them, so it follows View › Bigger and Smaller.
    public static func proseMeasure(averageCharacterWidth: Double) -> Double {
        guard averageCharacterWidth.isFinite, averageCharacterWidth > 0 else { return 0 }
        return proseCharacters * averageCharacterWidth
    }

    /// How far prose runs in a column `columnWidth` wide: the measure, or nil (no cap) when the column is no wider.
    public static func proseCap(columnWidth: Double, averageCharacterWidth: Double) -> Double? {
        let measure = proseMeasure(averageCharacterWidth: averageCharacterWidth)
        guard measure > 0, columnWidth.isFinite, columnWidth > measure else { return nil }
        return measure
    }
}
