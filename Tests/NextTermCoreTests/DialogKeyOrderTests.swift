import CoreGraphics
import Foundation
import Testing
@testable import NextTermCore

@Suite struct DialogKeyOrderTests {
    @Test func rowsGoTopToBottomEachLeadingToTrailing() {
        // A field on top, then a row of three buttons (Don't Ask Again, Decline, Approve), one a point lower.
        let frames: [CGRect] = [
            CGRect(x: 300, y: 20, width: 80, height: 22), // Approve
            CGRect(x: 20, y: 120, width: 400, height: 22), // field
            CGRect(x: 20, y: 21, width: 100, height: 16), // Don't Ask Again
            CGRect(x: 210, y: 20, width: 80, height: 22), // Decline
        ]
        #expect(DialogKeyOrder.order(frames) == [1, 2, 3, 0])
    }

    @Test func anAlertsStackedButtonsGoTopToBottom() {
        let frames: [CGRect] = [
            CGRect(x: 20, y: 90, width: 220, height: 28),
            CGRect(x: 20, y: 54, width: 220, height: 28),
            CGRect(x: 20, y: 18, width: 220, height: 28),
        ]
        #expect(DialogKeyOrder.order(frames) == [0, 1, 2])
    }

    @Test func noControlsNoOrder() {
        #expect(DialogKeyOrder.order([]) == [])
    }

    @Test func tabGoesRoundBothEnds() {
        #expect(DialogKeyOrder.next(from: nil, count: 3, forward: true) == 0)
        #expect(DialogKeyOrder.next(from: nil, count: 3, forward: false) == 2)
        #expect(DialogKeyOrder.next(from: 0, count: 3, forward: true) == 1)
        #expect(DialogKeyOrder.next(from: 2, count: 3, forward: true) == 0)
        #expect(DialogKeyOrder.next(from: 0, count: 3, forward: false) == 2)
        #expect(DialogKeyOrder.next(from: 7, count: 3, forward: true) == 0)
        #expect(DialogKeyOrder.next(from: 0, count: 0, forward: true) == nil)
    }

    @Test func returnStaysOnASafeDefault() {
        #expect(DialogDefaults.returnButton(current: 0, titles: ["Save", "Cancel", "Don't Save"], destructive: [false, false, false]) == 0)
    }

    @Test func returnMovesFromADestructiveChoiceToCancel() {
        #expect(DialogDefaults.returnButton(current: 0, titles: ["Close Window", "Cancel"], destructive: [true, false]) == 1)
        // No Cancel: the first that destroys nothing.
        #expect(DialogDefaults.returnButton(current: 0, titles: ["Delete", "Keep", "Later"], destructive: [true, false, false]) == 1)
        // Every one destroys something: Return presses none.
        #expect(DialogDefaults.returnButton(current: 0, titles: ["Delete", "Erase"], destructive: [true, true]) == nil)
    }

    @Test func noDefaultStaysNone() {
        #expect(DialogDefaults.returnButton(current: nil, titles: ["Allow", "Cancel"], destructive: [false, false]) == nil)
    }
}
