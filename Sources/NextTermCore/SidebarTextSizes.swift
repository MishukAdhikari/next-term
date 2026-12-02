/// How big the project sidebar's text is: as macOS sets its own sidebars (System Settings › Appearance › Sidebar icon
/// size), or a size of the user's own. Kept under `key` as the raw value; MCP's `sidebar_text_size` takes the same words.
public enum SidebarTextScale: String, CaseIterable, Equatable, Sendable {
    case asMacOS = "system"
    case small
    case medium
    case large

    public static let key = "sidebarTextSize"

    /// A stored value read back: what is not one of the four is As macOS, the default.
    public init(stored: String?) {
        self = stored.flatMap(SidebarTextScale.init(rawValue:)) ?? .asMacOS
    }

    public var title: String {
        switch self {
        case .asMacOS: return "As macOS"
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    /// How much bigger than the medium design: small and large step about an eighth either way, as Finder's do.
    var factor: Double {
        switch self {
        case .small: return 0.88
        case .asMacOS, .medium: return 1
        case .large: return 1.15
        }
    }
}

/// Every size the project sidebar draws with, for one scale: its text, its symbols and its rows. Medium is the sidebar as
/// it was designed; the cells take their sizes from here and keep none of their own, so a scale changes all of them.
public struct SidebarTextSizes: Equatable, Sendable {
    /// A header, a recent project's name, the Run group's names.
    public let title: Double
    /// A file's, session's, service's or database's name, and a group's title.
    public let name: Double
    /// A sentence or a line of text in a row.
    public let body: Double
    /// The line beside or under a name.
    public let detail: Double
    /// Counts, stats and small buttons.
    public let small: Double
    /// A database's engine badge.
    public let badge: Double

    public let symbolLarge: Double
    public let symbol: Double
    public let symbolSmall: Double
    public let symbolMini: Double
    public let chevron: Double
    public let dot: Double

    /// The height of a row in the tree.
    public let row: Double
    /// The height of a row's icon.
    public let rowIcon: Double
    /// A file's icon, square.
    public let fileIcon: Double
    /// The height of a bar over the tree (the breadcrumbs, a note) and of a recent-project line.
    public let bar: Double
    /// A breadcrumb's button.
    public let barButton: Double
    /// A line in a list without a project (the ways in).
    public let listRow: Double
    /// A note's height.
    public let noteRow: Double

    /// `scale`'s sizes; As macOS takes `system`, the size macOS gives its sidebars (small, medium or large).
    public init(scale: SidebarTextScale, system: SidebarTextScale = .medium) {
        let resolved: SidebarTextScale = scale == .asMacOS ? (system == .asMacOS ? .medium : system) : scale
        let factor = resolved.factor
        // Text in half points and never under 9; symbols in half points and never under 7; lengths in whole points.
        func halves(_ medium: Double) -> Double { (medium * factor * 2).rounded() / 2 }
        func text(_ medium: Double) -> Double { max(min(9, medium), halves(medium)) }
        func glyph(_ medium: Double) -> Double { max(min(7, medium), halves(medium)) }
        func length(_ medium: Double) -> Double { (medium * factor).rounded() }
        title = text(13)
        name = text(12.5)
        body = text(12)
        detail = text(11.5)
        small = text(11)
        badge = text(10)
        symbolLarge = glyph(13)
        symbol = glyph(12)
        symbolSmall = glyph(11)
        symbolMini = glyph(10)
        chevron = glyph(8)
        dot = glyph(7)
        row = length(24)
        rowIcon = length(15)
        fileIcon = length(16)
        bar = length(28)
        barButton = length(22)
        listRow = length(26)
        noteRow = length(20)
    }

    /// Every size, in one order, for checks that compare scales.
    public var all: [Double] {
        [title, name, body, detail, small, badge, symbolLarge, symbol, symbolSmall, symbolMini, chevron, dot,
         row, rowIcon, fileIcon, bar, barButton, listRow, noteRow]
    }
}
