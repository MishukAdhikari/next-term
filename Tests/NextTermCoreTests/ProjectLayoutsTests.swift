import CoreGraphics
import Foundation
import Testing
@testable import NextTermCore

@Suite struct ProjectLayoutsTests {
    @Test func anEntryRoundTripsThroughPreferences() {
        let layouts = ProjectLayouts().updating("/p/app", now: 10) { (entry: inout ProjectLayouts.Entry) in
            entry.frame = CGRect(x: 40, y: 60, width: 1400, height: 900)
            entry.screen = "Built-in Display"
            entry.sidebarWidth = 312
            entry.editorShareSideBySide = 0.42
        }
        let back = ProjectLayouts(propertyList: layouts.propertyList)
        #expect(back == layouts)
        let entry = back.entry(for: "/p/app")
        #expect(entry?.frame == CGRect(x: 40, y: 60, width: 1400, height: 900))
        #expect(entry?.screen == "Built-in Display")
        #expect(entry?.sidebarWidth == 312)
        #expect(entry?.editorShare(sideBySide: true) == 0.42)
        #expect(entry?.editorShare(sideBySide: false) == nil)
        #expect(entry?.setAt == 10)
    }

    @Test func anUpdateKeepsWhatItDoesNotChange() {
        let first = ProjectLayouts().updating("/p", now: 1) { $0.sidebarWidth = 250 }
        let second = first.updating("/p", now: 2) { $0.frame = CGRect(x: 0, y: 0, width: 800, height: 600) }
        #expect(second.entry(for: "/p")?.sidebarWidth == 250)
        #expect(second.entry(for: "/p")?.frame?.width == 800)
        #expect(second.entry(for: "/p")?.setAt == 2)
    }

    @Test func whatIsNoValueIsLeftOut() {
        let list: [String: Any] = [
            "/a": ["x": 0, "y": 0, "width": 0, "height": 600, "sidebarWidth": 90, "editorShareStacked": 1.5],
            "/b": "not an entry",
            "/c": ["sidebarWidth": 240, "editorShareStacked": 0.6, "setAt": 3],
        ]
        let layouts = ProjectLayouts(propertyList: list)
        #expect(layouts.entry(for: "/a") == nil) // nothing in it was a value
        #expect(layouts.entry(for: "/b") == nil)
        #expect(layouts.entry(for: "/c")?.sidebarWidth == 240)
        #expect(layouts.entry(for: "/c")?.editorShareStacked == 0.6)
        #expect(ProjectLayouts(propertyList: nil).entries.isEmpty)
    }

    @Test func theLeastRecentlySetGoPastTheLimit() {
        var layouts = ProjectLayouts()
        for index in 0..<(ProjectLayouts.limit + 3) {
            layouts = layouts.updating("/p\(index)", now: Double(index)) { $0.sidebarWidth = 200 }
        }
        #expect(layouts.entries.count == ProjectLayouts.limit)
        #expect(layouts.entry(for: "/p0") == nil)
        #expect(layouts.entry(for: "/p2") == nil)
        #expect(layouts.entry(for: "/p3") != nil)
    }

    private let main = WindowPlacement.Screen(name: "Main", visible: CGRect(x: 0, y: 0, width: 1440, height: 875))
    private let side = WindowPlacement.Screen(name: "Side", visible: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
    private let minimum = CGSize(width: 420, height: 240)

    @Test func aFrameThatFitsIsKeptWhole() {
        let frame = CGRect(x: 100, y: 80, width: 1200, height: 700)
        #expect(WindowPlacement.placed(frame, screen: "Main", screens: [main, side], minimum: minimum) == frame)
        let there = CGRect(x: 1600, y: 100, width: 1500, height: 900)
        #expect(WindowPlacement.placed(there, screen: "Side", screens: [main, side], minimum: minimum) == there)
    }

    @Test func aFrameTooLargeIsMadeToFitKeepingWhatItCan() {
        let frame = CGRect(x: 1700, y: 50, width: 1800, height: 1000)
        // Its screen is gone: onto the main one, as large as that allows.
        let placed = WindowPlacement.placed(frame, screen: "Side", screens: [main], minimum: minimum)
        #expect(placed == CGRect(x: 0, y: 0, width: 1440, height: 875))
    }

    @Test func aFrameOffItsScreenIsMovedOn() {
        let frame = CGRect(x: -500, y: 700, width: 800, height: 500)
        #expect(WindowPlacement.clamped(frame, to: main.visible, minimum: minimum) == CGRect(x: 0, y: 375, width: 800, height: 500))
    }

    @Test func aFrameTooSmallGrowsToTheMinimum() {
        let frame = CGRect(x: 10, y: 10, width: 100, height: 50)
        #expect(WindowPlacement.clamped(frame, to: main.visible, minimum: minimum) == CGRect(x: 10, y: 10, width: 420, height: 240))
    }

    @Test func aScreenNamedNowhereIsTheOneItOverlapsMost() {
        let frame = CGRect(x: 1500, y: 100, width: 800, height: 500)
        #expect(WindowPlacement.screen(for: frame, named: "Gone", screens: [main, side]) == side)
        #expect(WindowPlacement.screen(for: CGRect(x: -9000, y: 0, width: 10, height: 10), named: nil, screens: [main, side]) == main)
        #expect(WindowPlacement.screen(for: frame, named: nil, screens: []) == nil)
    }

    @Test func twoScreensWithOneNameAreToldApartByTheFrame() {
        let left = WindowPlacement.Screen(name: "Twin", visible: CGRect(x: 0, y: 0, width: 1920, height: 1055))
        let right = WindowPlacement.Screen(name: "Twin", visible: CGRect(x: 1920, y: 0, width: 1920, height: 1055))
        let frame = CGRect(x: 2100, y: 100, width: 1200, height: 800)
        #expect(WindowPlacement.placed(frame, screen: "Twin", screens: [left, right], minimum: minimum) == frame)
        // Partly off both: the one of that name it overlaps most.
        let across = CGRect(x: 1800, y: 100, width: 1200, height: 800)
        #expect(WindowPlacement.screen(for: across, named: "Twin", screens: [left, right]) == right)
    }

    @Test func aFrameWhollyOnAnotherScreenStaysThere() {
        // Saved on Main, but the displays were rearranged: it lies wholly on Side now, and stays.
        let frame = CGRect(x: 1600, y: 100, width: 1000, height: 700)
        #expect(WindowPlacement.placed(frame, screen: "Main", screens: [main, side], minimum: minimum) == frame)
        // Off every screen: onto the one it was saved on.
        #expect(WindowPlacement.screen(for: CGRect(x: 1300, y: 600, width: 900, height: 700), named: "Main", screens: [main, side]) == main)
    }

    @Test func noFrameNoPlace() {
        #expect(WindowPlacement.clamped(CGRect(x: 0, y: 0, width: 0, height: 10), to: main.visible, minimum: minimum) == nil)
        #expect(WindowPlacement.clamped(CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), to: main.visible, minimum: minimum) == nil)
    }
}
