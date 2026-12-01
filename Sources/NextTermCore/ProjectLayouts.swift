import CoreGraphics
import Foundation

/// Each project's window as the user left it, kept under the project's folder (canonical) across closes and launches:
/// the window's frame and screen, and the widths dragged inside it (the project sidebar, the editor's share of the work
/// area beside the terminal and above or below it). A project opened again from Welcome, Open Recent or `nxtrm` comes
/// back at that size, where the session restore never reaches (a window closed before the quit, a launch that shows
/// Welcome). Only what the user set is kept: a width never dragged in this project reads the one shared by every window.
/// The least recently set go first past `limit`.
public struct ProjectLayouts: Equatable, Sendable {
    /// Where they are kept.
    public static let key = "projectLayouts"
    public static let limit = 50

    public struct Entry: Equatable, Sendable {
        /// The window's frame in screen coordinates (AppKit's, y up).
        public var frame: CGRect?
        /// The screen it was on, by `NSScreen.localizedName` (two identical displays share one: the frame tells them apart).
        public var screen: String?
        public var sidebarWidth: CGFloat?
        /// The editor's share with the terminal beside it.
        public var editorShareSideBySide: CGFloat?
        /// The editor's share with the terminal above or below it.
        public var editorShareStacked: CGFloat?
        /// When it was last set, in seconds on any one clock (the caller's): the oldest goes first.
        public var setAt: Double

        public init(frame: CGRect? = nil, screen: String? = nil, sidebarWidth: CGFloat? = nil, editorShareSideBySide: CGFloat? = nil,
                    editorShareStacked: CGFloat? = nil, setAt: Double = 0) {
            self.frame = frame
            self.screen = screen
            self.sidebarWidth = sidebarWidth
            self.editorShareSideBySide = editorShareSideBySide
            self.editorShareStacked = editorShareStacked
            self.setAt = setAt
        }

        /// The editor's share kept for the terminal beside it (`sideBySide`) or above or below it.
        public func editorShare(sideBySide: Bool) -> CGFloat? { sideBySide ? editorShareSideBySide : editorShareStacked }
    }

    public private(set) var entries: [String: Entry]

    public init(_ entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    /// The narrowest and widest sidebar kept.
    public static let sidebarRange: ClosedRange<CGFloat> = 160...1200

    /// As kept in preferences: a dictionary from folder to its fields. What is not a number, or out of range, is left out
    /// of the entry; an entry with nothing left is dropped.
    public init(propertyList: Any?) {
        var entries: [String: Entry] = [:]
        for (folder, value) in propertyList as? [String: Any] ?? [:] {
            guard let fields = value as? [String: Any] else { continue }
            func number(_ key: String) -> Double? {
                guard let value = (fields[key] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
                return value
            }
            var entry = Entry(setAt: number("setAt") ?? 0)
            if let x = number("x"), let y = number("y"), let width = number("width"), let height = number("height"), width > 0, height > 0 {
                entry.frame = CGRect(x: x, y: y, width: width, height: height)
                entry.screen = fields["screen"] as? String
            }
            if let width = number("sidebarWidth"), Self.sidebarRange.contains(CGFloat(width)) { entry.sidebarWidth = CGFloat(width) }
            if let share = number("editorShareSideBySide"), share > 0, share < 1 { entry.editorShareSideBySide = CGFloat(share) }
            if let share = number("editorShareStacked"), share > 0, share < 1 { entry.editorShareStacked = CGFloat(share) }
            guard entry.frame != nil || entry.sidebarWidth != nil || entry.editorShareSideBySide != nil || entry.editorShareStacked != nil else { continue }
            entries[folder] = entry
        }
        self.entries = entries
    }

    /// To keep in preferences.
    public var propertyList: [String: Any] {
        var list: [String: Any] = [:]
        for (folder, entry) in entries {
            var fields: [String: Any] = ["setAt": entry.setAt]
            if let frame = entry.frame {
                fields["x"] = Double(frame.minX)
                fields["y"] = Double(frame.minY)
                fields["width"] = Double(frame.width)
                fields["height"] = Double(frame.height)
                if let screen = entry.screen { fields["screen"] = screen }
            }
            if let width = entry.sidebarWidth { fields["sidebarWidth"] = Double(width) }
            if let share = entry.editorShareSideBySide { fields["editorShareSideBySide"] = Double(share) }
            if let share = entry.editorShareStacked { fields["editorShareStacked"] = Double(share) }
            list[folder] = fields
        }
        return list
    }

    public func entry(for folder: String) -> Entry? { entries[folder] }

    /// With `folder`'s entry changed by `change` (a new one when it has none), set at `now`; past `limit`, the least
    /// recently set go.
    public func updating(_ folder: String, now: Double, _ change: (inout Entry) -> Void) -> ProjectLayouts {
        var kept = entries
        var entry = kept[folder] ?? Entry()
        change(&entry)
        entry.setAt = now
        kept[folder] = entry
        guard kept.count > Self.limit else { return ProjectLayouts(kept) }
        let oldestFirst: [String] = kept.keys.sorted { (first: String, second: String) -> Bool in
            let a: Double = kept[first]?.setAt ?? 0
            let b: Double = kept[second]?.setAt ?? 0
            return a == b ? first < second : a < b
        }
        for gone in oldestFirst.prefix(kept.count - Self.limit) { kept[gone] = nil }
        return ProjectLayouts(kept)
    }
}

/// Where a saved window frame goes on the screens there are now: kept whole where it fits, else made to fit.
public enum WindowPlacement {
    /// A screen by name, with the part of it windows may use (`NSScreen.visibleFrame`).
    public struct Screen: Equatable, Sendable {
        public var name: String
        public var visible: CGRect

        public init(name: String, visible: CGRect) {
            self.name = name
            self.visible = visible
        }
    }

    /// The screen a saved frame goes on. A frame lying wholly on a screen stays there (the one it was saved on first, as
    /// two identical displays share a name). Otherwise, among the screens with the name it was saved on, the one it
    /// overlaps most (the first of them when it overlaps none); with no screen of that name, the one it overlaps most of
    /// all; else the first (the main screen, as `NSScreen.screens` lists it).
    public static func screen(for frame: CGRect, named name: String?, screens: [Screen]) -> Screen? {
        let holding: [Screen] = screens.filter { (screen: Screen) -> Bool in screen.visible.contains(frame) }
        if let found = holding.first(where: { (screen: Screen) -> Bool in screen.name == name }) ?? holding.first { return found }
        func overlap(_ screen: Screen) -> CGFloat {
            let common = screen.visible.intersection(frame)
            return common.isNull ? 0 : common.width * common.height
        }
        func most(_ among: [Screen]) -> Screen? {
            var best: Screen?
            var bestArea: CGFloat = 0
            for screen in among where overlap(screen) > bestArea {
                best = screen
                bestArea = overlap(screen)
            }
            return best
        }
        if let name {
            let named: [Screen] = screens.filter { (screen: Screen) -> Bool in screen.name == name }
            if let found = most(named) ?? named.first { return found }
        }
        return most(screens) ?? screens.first
    }

    /// `frame` brought onto `visible`: no larger than it, no smaller than `minimum` (unless the screen is), moved in
    /// until it lies wholly on it. Nil for a frame that is no frame (not finite, or empty).
    public static func clamped(_ frame: CGRect, to visible: CGRect, minimum: CGSize) -> CGRect? {
        let values: [CGFloat] = [frame.minX, frame.minY, frame.width, frame.height]
        guard values.allSatisfy(\.isFinite), frame.width > 0, frame.height > 0, visible.width > 0, visible.height > 0 else { return nil }
        let width: CGFloat = min(max(frame.width, minimum.width), visible.width)
        let height: CGFloat = min(max(frame.height, minimum.height), visible.height)
        let x: CGFloat = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y: CGFloat = min(max(frame.minY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// A saved frame as it opens now: on its screen (`screen(for:named:screens:)`), clamped to it. Nil when there is no
    /// screen or no frame.
    public static func placed(_ frame: CGRect, screen name: String?, screens: [Screen], minimum: CGSize) -> CGRect? {
        guard let screen = screen(for: frame, named: name, screens: screens) else { return nil }
        return clamped(frame, to: screen.visible, minimum: minimum)
    }
}
