import Foundation
import Testing
@testable import NextTermCore

/// The editor's Markdown Preview: the text made ready for it, the files remembered in it, and the way back to a line.
@Suite struct MarkdownReadingTests {
    @Test func headingLinesSkipFencesAndFrontMatter() {
        let text = "---\n# not: a heading\n---\n# Title\ntext\n```\n# comment\n```\n## Usage ##\n#nospace\n> ### Quoted"
        #expect(MarkdownReading.headingLines(of: text) == [3, 8, 10])
        // Setext and HTML headings count too.
        let more = "Title\n=====\n\ntext\n\nSub\n---\n\n<h2 align=\"center\">HTML</h2>\n\n## Last"
        #expect(MarkdownReading.headingLines(of: more) == [0, 5, 8, 10])
    }

    @Test func aPlaceInThePreviewFindsItsLine() {
        let text = "intro words here\n# Install\n\nRun the **installer** now.\n\n# Use\n\nRun the app.\n"
        // Under the second heading, the words find their own line, not the first heading's.
        #expect(MarkdownReading.sourceLine(heading: 1, words: "Run the app.", in: text) == 7)
        #expect(MarkdownReading.sourceLine(heading: 0, words: "Install", in: text) == 1)
        // Markup in the file: the first word still finds it.
        #expect(MarkdownReading.sourceLine(heading: 0, words: "Run the installer now.", in: text) == 3)
        // Before the first heading.
        #expect(MarkdownReading.sourceLine(heading: nil, words: "intro words", in: text) == 0)
        // Nothing to go on: the heading's line.
        #expect(MarkdownReading.sourceLine(heading: 1, words: "", in: text) == 5)
        #expect(MarkdownReading.sourceLine(heading: 9, words: "zzz", in: text) == 5)
    }

    @Test func choicesRememberPreviewAndForgetEdit() {
        var choices = MarkdownReadingChoices()
        #expect(!choices.showsPreview("/p/README.md"))
        choices.set(true, for: "/p/README.md")
        choices.set(true, for: "/p/notes.md")
        #expect(choices.paths == ["/p/notes.md", "/p/README.md"])
        choices.set(true, for: "/p/README.md")
        #expect(choices.paths == ["/p/README.md", "/p/notes.md"])
        choices.set(false, for: "/p/README.md")
        #expect(!choices.showsPreview("/p/README.md") && choices.showsPreview("/p/notes.md"))
        for n in 0..<520 { choices.set(true, for: "/p/\(n).md") }
        #expect(choices.paths.count == 500 && choices.paths.first == "/p/519.md" && !choices.showsPreview("/p/notes.md"))
        #expect(MarkdownReadingChoices.decode(choices.encoded()) == choices)
        #expect(MarkdownReadingChoices.decode(Data("nope".utf8)).paths.isEmpty && MarkdownReadingChoices.decode(nil).paths.isEmpty)
    }
}
