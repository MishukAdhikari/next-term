import Foundation
import Testing
@testable import NextTermCore

/// Escape answers every confirm with its safe choice (plan R1), and palettes' lists share their keys (R13).
@Suite struct DialogEscapeTests {
    @Test func aCancelGivenReturnStillAnswersEscape() {
        // Return moved to Cancel (`returnCancels`, a Cancel given "\r" by hand): NSAlert gives Escape to no button, so
        // DialogKeys presses the one this names.
        #expect(DialogDefaults.escapeButton(titles: ["Remove", "Cancel"], holdsEscape: [false, false], destructive: [true, false]) == 1)
        #expect(DialogDefaults.escapeButton(titles: ["Open in TablePlus", "Cancel"], holdsEscape: [false, false], destructive: [false, false]) == 1)
    }

    @Test func aButtonHoldingEscapeIsLeftToAppKit() {
        #expect(DialogDefaults.escapeButton(titles: ["Install", "Cancel"], holdsEscape: [false, true], destructive: [false, false]) == nil)
        #expect(DialogDefaults.escapeButton(titles: ["Keep", "Not Now"], holdsEscape: [false, true], destructive: [false, false]) == nil)
    }

    @Test func aSafeAnswerOtherThanCancel() {
        #expect(DialogDefaults.escapeButton(titles: ["Continue", "Not Now"], holdsEscape: [false, false], destructive: [false, false]) == 1)
        #expect(DialogDefaults.escapeButton(titles: ["Allow", "Don\u{2019}t Allow"], holdsEscape: [false, false], destructive: [false, false]) == 1)
        #expect(DialogDefaults.escapeButton(titles: ["Keep Tools", "Remove"], holdsEscape: [false, false], destructive: [false, true]) == 0)
        // Cancel wins over another safe title, wherever it is.
        #expect(DialogDefaults.escapeButton(titles: ["Later", "Install", "Cancel"], holdsEscape: [false, false, false], destructive: [false, false, false]) == 2)
    }

    @Test func noSafeChoiceNoEscape() {
        #expect(DialogDefaults.escapeButton(titles: ["Install", "Open Page"], holdsEscape: [false, false], destructive: [false, false]) == nil)
        // A lone button that destroys is never Escape's.
        #expect(DialogDefaults.escapeButton(titles: ["Delete"], holdsEscape: [false], destructive: [true]) == nil)
        // A lone go-ahead is never Escape's; an alert that only tells answers with its OK.
        #expect(DialogDefaults.escapeButton(titles: ["Update Now"], holdsEscape: [false], destructive: [false]) == nil)
        #expect(DialogDefaults.escapeButton(titles: ["OK"], holdsEscape: [false], destructive: [false]) == 0)
        #expect(DialogDefaults.escapeButton(titles: ["OK", "Cancel"], holdsEscape: [false, false], destructive: [false, false]) == 1)
        #expect(DialogDefaults.escapeButton(titles: [], holdsEscape: [], destructive: []) == nil)
    }

    /// The guard: Escape reaches the safe button through one place, DialogKeys, installed at launch, so a Cancel given
    /// Return anywhere in the app (by `returnCancels`, by hand, or by DialogKeys keeping Return safe) still answers Escape.
    @Test func everyReturnOnCancelGoesThroughTheOneEscapePath() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/NextTerm")
        let keys = try String(contentsOf: root.appendingPathComponent("DialogKeys.swift"), encoding: .utf8)
        let app = try String(contentsOf: root.appendingPathComponent("AppDelegate.swift"), encoding: .utf8)
        #expect(app.contains("DialogKeys.install()"), "DialogKeys watches the keys from launch")
        #expect(keys.contains("DialogDefaults.escapeButton("), "DialogKeys' Escape asks DialogDefaults which button is safe")
        // Every title a file gives Return by hand on a Cancel-like button is one Escape finds.
        let names = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".swift") }
        let given = try NSRegularExpression(pattern: #"withTitle: "([^"]+)"\)\.keyEquivalent = "\\r""#)
        var missed: [String] = []
        for name in names {
            let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            for match in given.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let title = String(text[range])
                // Only a button that keeps things as they are is a Cancel's equivalent; a go-ahead holding Return is no
                // Cancel and is left to AppKit's own Escape.
                let looksSafe = title == "Cancel" || title.hasPrefix("Not ") || title.hasPrefix("Don") || title.hasPrefix("Keep")
                guard looksSafe else { continue }
                if DialogDefaults.escapeButton(titles: ["Go Ahead", title], holdsEscape: [false, false], destructive: [true, false]) != 1 {
                    missed.append("\(name): \(title)")
                }
            }
        }
        #expect(missed.isEmpty, "a safe button given Return that Escape would not press: \(missed)")
    }

    @Test func listKeysFromTheField() {
        #expect(ListMove(command: "moveDown:") == .by(1))
        #expect(ListMove(command: "moveUp:") == .by(-1))
        #expect(ListMove(command: "scrollPageDown:") == .pages(1))
        #expect(ListMove(command: "pageUp:") == .pages(-1))
        #expect(ListMove(command: "moveToBeginningOfDocument:") == .first)
        #expect(ListMove(command: "moveToEndOfDocument:") == .last)
        #expect(ListMove(command: "moveToBeginningOfLine:") == nil, "Home stays the field's")
        #expect(ListMove(command: "insertNewline:") == nil)
    }

    @Test func listMovesStopAtTheEnds() {
        #expect(ListMove.by(1).target(from: 3, count: 10, page: 4) == 4)
        #expect(ListMove.by(1).target(from: 9, count: 10, page: 4) == 9)
        #expect(ListMove.by(-1).target(from: 0, count: 10, page: 4) == 0)
        #expect(ListMove.pages(1).target(from: 3, count: 10, page: 4) == 7)
        #expect(ListMove.pages(1).target(from: 8, count: 10, page: 4) == 9)
        #expect(ListMove.pages(-1).target(from: 2, count: 10, page: 4) == 0)
        #expect(ListMove.first.target(from: 5, count: 10, page: 4) == 0)
        #expect(ListMove.last.target(from: 5, count: 10, page: 4) == 9)
        #expect(ListMove.last.target(from: nil, count: 0, page: 4) == nil)
        // Nothing selected: down starts at the first row, up at the last.
        #expect(ListMove.by(1).target(from: nil, count: 5, page: 4) == 0)
        #expect(ListMove.by(-1).target(from: -1, count: 5, page: 4) == 4)
    }

    @Test func listMovesPassOverHeaders() {
        let headers: Set<Int> = [0, 4]
        let selectable: (Int) -> Bool = { (row: Int) -> Bool in !headers.contains(row) }
        #expect(ListMove.first.target(from: 6, count: 8, page: 3, selectable: selectable) == 1)
        #expect(ListMove.by(1).target(from: 3, count: 8, page: 3, selectable: selectable) == 5)
        #expect(ListMove.by(-1).target(from: 5, count: 8, page: 3, selectable: selectable) == 3)
        #expect(ListMove.pages(-1).target(from: 7, count: 8, page: 3, selectable: selectable) == 3)
        #expect(ListMove.by(-1).target(from: 1, count: 8, page: 3, selectable: selectable) == 1)
    }
}
