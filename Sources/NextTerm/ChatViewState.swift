import AppKit
import NextTermCore

/// What the user set in a tab's chat view, kept while the tab lives (plan 050 R24, KTD9): the view itself goes when the
/// terminal shows again (it holds a whole TextKit layout) and is built once from the feed and this when the chat shows
/// again, so nothing the user set is lost:
/// - the rows they unfolded, and the tools whose whole output they asked for (Show all);
/// - where they were reading: the block at the top of the view and how far below the view's top its first line was,
///   or that they were at the end, following what comes;
/// - the question whose card was announced already, so a card that came while the chat was away is said once.
@MainActor
final class ChatViewState {
    /// Rows unfolded: tools, thoughts, groups, quiet rows.
    var expanded: Set<String> = []
    /// Tools whose whole output is drawn.
    var showAll: Set<String> = []
    /// The block at the top of the view and its first line's distance below the view's top; nil at the end.
    var anchor: (id: String, offset: CGFloat)?
    /// Whether the view was at the end, following what comes. A view shown again at the end follows the latest.
    var follows = true
    /// The question the card last said to VoiceOver: the same one, shown again, is not said again.
    var announcedQuestion: String?
    /// The closing line last said to VoiceOver, whether the chat has looked for one yet, and the words still to say
    /// while the window is behind (plan 050 R18).
    var announcedTurn: String?
    var lookedForTurnEnd = false
    var turnToSay: String?
    /// The call the working row times and when the chat first saw it run, for an agent that says neither when it
    /// started nor how long it has run: kept with the tab, so a switch to the terminal and back doesn't start it again.
    var running: (callID: String, since: Date)?
    /// The messages sent from the chat and the prompts they became, for their receipts (plan 050 R41).
    var receipts = DeliveryLog()

    /// Each tab's state, by tab id: made when the tab's chat first shows, dropped when the tab closes.
    private static var states: [UUID: ChatViewState] = [:]

    static func of(_ tabID: UUID) -> ChatViewState {
        if let state = states[tabID] { return state }
        let state = ChatViewState()
        states[tabID] = state
        return state
    }

    /// The tab closed.
    static func forget(_ tabID: UUID) { states[tabID] = nil }

    #if DEBUG
    /// For the self-test: whether a tab has a state kept.
    static func kept(_ tabID: UUID) -> ChatViewState? { states[tabID] }
    #endif
}
