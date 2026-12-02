import AppKit
import NextTermCore

/// The project sidebar's sizes now (SidebarTextSizes): the user's choice in Settings › General, View › Sidebar Text
/// Size or MCP's `sidebar_text_size`, where As macOS follows the size macOS gives its own sidebars (System Settings ›
/// Appearance › Sidebar icon size). Every sidebar draws again when they change.
enum SidebarSizing {
    /// Posted when the sizes change: the choice, or macOS's own size as Next Term comes to the front.
    static let changed = Notification.Name("NextTermSidebarTextSizeChanged")

    static var scale: SidebarTextScale {
        get { SidebarTextScale(stored: UserDefaults.standard.string(forKey: SidebarTextScale.key)) }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: SidebarTextScale.key)
            refresh()
        }
    }

    static private(set) var current = sizes(for: scale)
    /// Bumped with every change of sizes, so a cell made at one size is never reused at another (`cellID`).
    static private(set) var generation = 0

    /// A cell's reuse identifier at the sizes now: the outline makes new cells after a change, each drawn at the new
    /// sizes, rather than reusing ones drawn at the old.
    static func cellID(_ name: String) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("\(name)-\(generation)")
    }

    /// The size macOS gives its sidebars, as AppKit resolves it for a source list. A throwaway outline asks, so AppKit
    /// never restyles the sidebar's own cells: they take their sizes from SidebarTextSizes alone.
    static var systemSize: SidebarTextScale {
        let probe = NSOutlineView()
        probe.style = .sourceList
        probe.rowSizeStyle = .default
        switch probe.effectiveRowSizeStyle {
        case .small: return .small
        case .large: return .large
        default: return .medium
        }
    }

    /// `scale`'s sizes: the Mac's own sidebar size is asked only for As macOS, the one scale that reads it.
    private static func sizes(for scale: SidebarTextScale) -> SidebarTextSizes {
        SidebarTextSizes(scale: scale, system: scale == .asMacOS ? systemSize : .medium)
    }

    /// Reads the sizes again; every sidebar draws again when they differ.
    static func refresh() {
        let sizes = sizes(for: scale)
        guard sizes != current else { return }
        current = sizes
        generation += 1
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
