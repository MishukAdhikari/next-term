import Foundation
import Testing
@testable import NextTermCore

@Suite struct ReviewCommentsTests {
    let file = ["a", "b", "c", "d", "e", "f"]

    func comment(_ lines: ClosedRange<Int>, _ quoted: String, inFile: Bool = true) -> ReviewComment {
        ReviewComment(path: "/repo/src/x.swift", lines: lines, quoted: quoted, note: "Rename this", language: "swift", inFile: inFile)
    }

    @Test func staysWhereItsLinesStill() {
        let moved = ReviewComments.reanchor(comment(3...4, "c\nd"), fileLines: file)
        #expect(moved.lines == 3...4)
        #expect(!moved.outdated)
    }

    @Test func followsItsLinesWhenTheyMove() {
        let moved = ReviewComments.reanchor(comment(3...4, "c\nd"), fileLines: ["new", "new"] + file)
        #expect(moved.lines == 5...6)
        #expect(!moved.outdated)
    }

    @Test func takesTheNearestCopy() {
        let lines = ["x", "y", "a", "x", "y", "b", "c", "d", "x", "y"]
        #expect(ReviewComments.reanchor(comment(8...9, "x\ny"), fileLines: lines).lines == 9...10)
        #expect(ReviewComments.reanchor(comment(4...5, "x\ny"), fileLines: lines).lines == 4...5)
    }

    @Test func outdatedWhenItsLinesAreGone() {
        let gone = ReviewComments.reanchor(comment(3...4, "c\nd"), fileLines: ["a", "b", "C", "d"])
        #expect(gone.outdated)
        #expect(gone.lines == 3...4)
        #expect(ReviewComments.reanchor(comment(3...4, "c\nd"), fileLines: nil).outdated)
        // Back again: no longer outdated.
        #expect(!ReviewComments.reanchor(gone, fileLines: file).outdated)
    }

    @Test func gapsAnchorByTheFirstShownLines() {
        let moved = ReviewComments.reanchor(comment(2...6, "b\nc\n⋯\nf"), fileLines: ["z"] + file)
        #expect(moved.lines == 3...7)
    }

    @Test func removedLinesStayAsText() {
        let removed = comment(3...4, "old", inFile: false)
        #expect(ReviewComments.reanchor(removed, fileLines: file) == removed)
    }

    @Test func linesOfText() {
        #expect(ReviewComments.lines(of: "a\r\nb\n") == ["a", "b"])
        #expect(ReviewComments.lines(of: "") == [])
    }

    @Test func prompt() {
        var outdated = comment(7...7, "g")
        outdated.outdated = true
        outdated.note = "Why?\u{1b}[201~"
        let text = ReviewComments.prompt([comment(3...4, "c\nd"), comment(2...2, "old", inFile: false), outdated], relativeTo: "/repo")
        #expect(text == """
        Review comments on your changes:

        1. src/x.swift:3-4
        ```swift
        c
        d
        ```
        Rename this

        2. src/x.swift, removed lines (were 2)
        ```swift
        old
        ```
        Rename this

        3. src/x.swift:7 (outdated: these lines have changed since)
        ```swift
        g
        ```
        Why?[201~
        """)
        #expect(ReviewComments.prompt([comment(1...1, "```")], relativeTo: "/other").contains("1. /repo/src/x.swift:1\n````swift\n```\n````"))
        #expect(ReviewComments.prompt([comment(1...1, "a")], relativeTo: "/repo").hasPrefix("Review comment on your changes:"))
    }

    @Test func emptyNoteMakesNoComment() {
        let selection = DiffSelection(side: .new, text: "a", linesText: "a", lines: 1...1, isInFile: true, changedOnly: true, start: nil, end: nil)
        let share = DiffShare(path: "/repo/a", selection: selection, holdsSecrets: false, isUncommitted: true, version: .workingTree, language: "text")
        #expect(ReviewComment(share: share, note: "  \n") == nil)
        #expect(ReviewComment(share: share, note: " fix ")?.note == "fix")
        #expect(ReviewComment(share: share, note: "fix")?.inFile == true)
    }

    @Test func marksSplitBySideWithNotesAfterTheLastLine() {
        var removed = comment(3...4, "c\nd", inFile: false)
        removed.note = "Why was this removed?"
        var outdated = comment(5...5, "e")
        outdated.outdated = true
        var other = comment(1...1, "a")
        other.path = "/repo/src/other.swift"
        let marks = ReviewComments.marks([comment(2...3, "b\nc"), comment(3...3, "c"), removed, outdated, other], path: "/repo/src/x.swift")
        #expect(marks.new == [2, 3])
        #expect(marks.old == [3, 4])
        #expect(marks.newNotes == [3: "Rename this  ·  Rename this"])
        #expect(marks.oldNotes == [4: "Why was this removed?"])
        #expect(ReviewComments.marks([outdated], path: "/repo/src/x.swift").isEmpty)
    }

    @Test func aNoteShowsAsOneLine() {
        #expect(ReviewComments.inline("  Rename this  ") == "Rename this")
        #expect(ReviewComments.inline("\nFirst\nsecond") == "First…")
        #expect(ReviewComments.inline("abcdef", limit: 3) == "abc…")
        #expect(ReviewComments.inline(" \n ") == "")
    }

    // Plan 050 R39: the composer's next message carries the comments on files under the tab's folder.
    @Test func twoCommentsThenTheMessage() {
        var second = comment(9...9, "i")
        second.note = "And this"
        let text = ReviewComments.message([comment(3...4, "c\nd"), second], text: "fix these", relativeTo: "/repo")
        #expect(text.hasPrefix("Review comments on your changes:\n\n1. src/x.swift:3-4\n"))
        #expect(text.contains("\n\n2. src/x.swift:9\n```swift\ni\n```\nAnd this"))
        #expect(text.hasSuffix("And this\n\nfix these"))
        #expect(ReviewComments.message([], text: "fix these", relativeTo: "/repo") == "fix these")
        #expect(ReviewComments.message([second], text: " \n", relativeTo: "/repo").hasSuffix("\nAnd this"))
    }

    @Test func onlyCommentsUnderTheTabsFolder() {
        var elsewhere = comment(1...1, "a")
        elsewhere.path = "/repository/src/x.swift"
        var root = comment(1...1, "a")
        root.path = "/repo"
        let all = [comment(3...4, "c\nd"), elsewhere, root]
        #expect(ReviewComments.under("/repo", all).map(\.path) == ["/repo/src/x.swift", "/repo"])
        #expect(ReviewComments.under("/repo/", all).count == 2)
        #expect(ReviewComments.under("/repo/src", all).map(\.path) == ["/repo/src/x.swift"])
        #expect(ReviewComments.under("/elsewhere", all).isEmpty)
        #expect(ReviewComments.under("/", all).count == 3)
    }

    @Test func commandsGoWithoutTheComments() {
        #expect(ReviewComments.carries("fix these"))
        #expect(ReviewComments.carries(""))
        #expect(!ReviewComments.carries("/compact keep the tests"))
        #expect(!ReviewComments.carries("  !ls"))
    }
}
