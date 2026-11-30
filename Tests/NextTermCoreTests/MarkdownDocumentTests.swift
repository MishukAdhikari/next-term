import Foundation
import Testing
@testable import NextTermCore

/// A README read into blocks for the editor's Preview: GitHub's anchors, its HTML, callouts, task lists, setext headings,
/// nesting, tables, and the inline text made ready for the renderer.
@Suite struct MarkdownDocumentTests {
    typealias Doc = MarkdownDocument

    private func kinds(_ markdown: String) -> [Doc.Kind] { Doc.parse(markdown).blocks.map(\.kind) }

    private func image(_ index: Int) -> String { "\u{E000}\(index)\u{E001}" }

    @Test func anchorsFollowGitHub() {
        #expect(Doc.slug("Hello, World!") == "hello-world")
        #expect(Doc.slug("API v2: the *new* Guide") == "api-v2-the-new-guide")
        #expect(Doc.slug("snake_case and kebab-case") == "snake_case-and-kebab-case")
        #expect(Doc.slug("Ünïcode Straße") == "ünïcode-straße")
        let parsed = Doc.parse("# Usage\n\n## Usage\n\n### Usage\n\n## The `run` *command*\n\nSetext\n------\n")
        let anchors: [String] = parsed.blocks.compactMap { block in
            if case let .heading(_, _, _, anchor) = block.kind { return anchor }
            return nil
        }
        #expect(anchors == ["usage", "usage-1", "usage-2", "the-run-command", "setext"])
    }

    @Test func theHTMLTokenizerIsSmallAndTolerant() {
        let tokens = Doc.HTML.tokens("<p align=\"center\"><img src='a.png' width=100/>x &amp; y<!-- gone --></p><br>")
        #expect(tokens == [
            .open("p", ["align": "center"], selfClosing: false),
            .open("img", ["src": "a.png", "width": "100"], selfClosing: true),
            .text("x &amp; y"),
            .close("p"),
            .open("br", [:], selfClosing: false),
        ])
        // A `<` that starts no tag is text; a tag never closed is text. (Which names are HTML is the reader's call: inline,
        // `Array<Int>` stays text.)
        #expect(Doc.HTML.tokens("1 < 2 and a <= b") == [.text("1 < 2 and a <= b")])
        #expect(kinds("An Array<Int> here") == [.paragraph(text: "An Array<Int> here", align: .leading)])
        #expect(Doc.HTML.tokens("<a href=\"x\"") == [.text("<a href=\"x\"")])
        #expect(Doc.HTML.decodeEntities("&lt;b&gt; &copy; &#169; &#xA9; & &bogus;") == "<b> \u{00A9} \u{00A9} \u{00A9} & &bogus;")
    }

    @Test func calloutsAndNestedQuotes() {
        let parsed = kinds("> [!WARNING]\n> Mind the gap.\n\n> outer\n> > inner\n\n> [!tip] Inline title\n")
        #expect(parsed.count == 3)
        if case let .quote(callout, blocks) = parsed[0] {
            #expect(callout == .warning && blocks.map(\.kind) == [.paragraph(text: "Mind the gap.", align: .leading)])
        } else { Issue.record("no callout") }
        if case let .quote(nil, outer) = parsed[1], outer.count == 2, case let .quote(nil, inner) = outer[1].kind {
            #expect(outer[0].kind == .paragraph(text: "outer", align: .leading) && inner.map(\.kind) == [.paragraph(text: "inner", align: .leading)])
        } else { Issue.record("no nested quote: \(parsed[1])") }
        if case let .quote(callout, blocks) = parsed[2] {
            #expect(callout == .tip && blocks.map(\.kind) == [.paragraph(text: "Inline title", align: .leading)])
        }
        #expect(Doc.Callout.important.label == "Important")
        // Not a callout: an unknown word stays the quote's text.
        if case let .quote(callout, _) = kinds("> [!NOPE] x")[0] { #expect(callout == nil) }
    }

    @Test func taskListsAndNestedLists() {
        let parsed = Doc.parse("- [ ] to do\n- [x] done\n  - nested *item*\n    1. deep\n- plain\n\n3. three\n4. four\n")
        guard case let .list(items) = parsed.blocks[0].kind else { Issue.record("no list"); return }
        #expect(items.map(\.marker) == [.task(false), .task(true), .bullet])
        #expect(items[0].blocks.map(\.kind) == [.paragraph(text: "to do", align: .leading)])
        #expect(items.map(\.line) == [0, 1, 4])
        guard items[1].blocks.count == 2, case let .list(nested) = items[1].blocks[1].kind,
              case let .list(deep) = nested[0].blocks[1].kind else { Issue.record("no nesting: \(items[1].blocks)"); return }
        #expect(nested[0].blocks[0].kind == .paragraph(text: "nested *item*", align: .leading) && deep[0].marker == .number(1))
        guard case let .list(ordered) = parsed.blocks[1].kind else { Issue.record("no ordered list"); return }
        #expect(ordered.map(\.marker) == [.number(3), .number(4)])
        // A wrapped line carries on its item; `*emphasis*` is no list.
        #expect(kinds("- one\ncarried on\n\n*not a list*") == [
            .list(items: [Doc.Item(marker: .bullet, blocks: [Doc.Block(.paragraph(text: "one carried on", align: .leading), line: 0)], line: 0)]),
            .paragraph(text: "*not a list*", align: .leading),
        ])
    }

    @Test func setextHeadingsRulesAndBreaks() {
        #expect(kinds("Title\n===\nSub *title*\n---\n\n***\n\nline one  \nline two\\\nthree\nfour") == [
            .heading(level: 1, text: "Title", align: .leading, anchor: "title"),
            .heading(level: 2, text: "Sub *title*", align: .leading, anchor: "sub-title"),
            .rule,
            .paragraph(text: "line one\u{2028}line two\u{2028}three four", align: .leading),
        ])
        // A rule alone (after a blank line) is no heading.
        #expect(kinds("para\n\n---") == [.paragraph(text: "para", align: .leading), .rule])
    }

    @Test func codeKeepsItsLanguageAndIndentation() {
        #expect(kinds("```swift title=x\nlet a = 1\n  b\n```\n\n    indented\n    code\n\n~~~\n```inner```\n~~~") == [
            .code(language: "swift", text: "let a = 1\n  b"),
            .code(language: nil, text: "indented\ncode"),
            .code(language: nil, text: "```inner```"),
        ])
        // HTML and Markdown in code are left alone.
        #expect(kinds("```html\n<p align=\"center\">![x](y.png)</p>\n```") == [.code(language: "html", text: "<p align=\"center\">![x](y.png)</p>")])
    }

    @Test func tablesKeepAlignmentAndCells() {
        #expect(kinds("| Name | Size | Note |\n|:-----|-----:|:----:|\n| a | 12 | `x|y` |\n| b \\| c | 3.5 |\n\nafter") == [
            .table(header: ["Name", "Size", "Note"], alignments: [.leading, .trailing, .center], rows: [["a", "12", "`x|y`"], ["b | c", "3.5", ""]]),
            .paragraph(text: "after", align: .leading),
        ])
        // As on GitHub, a row needs no bars once the table has begun; a blank line ends it.
        #expect(kinds("| a |\n|---|\nb\n\nc").count == 2)
        // A line with a bar but no delimiter row under it is a paragraph.
        #expect(kinds("a | b\nc") == [.paragraph(text: "a | b c", align: .leading)])
    }

    @Test func readmeHTMLHeaderBadgesAndDetails() {
        let markdown = """
        <p align="center">
          <img src="docs/logo.png" alt="Logo" width="120">
        </p>
        <h1 align="center">My Tool</h1>
        <p align="center">
          <a href="https://ci.example.com"><img src="https://img.shields.io/badge/build-passing-green" alt="build"></a>
          <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="license"></a>
        </p>

        <details>
        <summary>More <b>details</b></summary>

        Hidden **text**.

        </details>

        <!-- a comment
        over lines -->
        Press <kbd>Ctrl</kbd>+<kbd>C</kbd>, H<sub>2</sub>O, x<sup>2</sup>.<br>Next <span>kept</span> <i>it</i>
        """
        let parsed = Doc.parse(markdown)
        #expect(parsed.images.count == 3)
        #expect(parsed.images[0] == Doc.Image(source: "docs/logo.png", alt: "Logo", width: 120))
        #expect(!parsed.images[0].isRemote && parsed.images[1].isRemote && parsed.images[2].alt == "license")
        #expect(parsed.blocks.map(\.kind) == [
            .paragraph(text: image(0), align: .center),
            .heading(level: 1, text: "My Tool", align: .center, anchor: "my-tool"),
            .paragraph(text: "[\(image(1))](https://ci.example.com) [\(image(2))](LICENSE)", align: .center),
            .summary(text: "More **details**"),
            .paragraph(text: "Hidden **text**.", align: .leading),
            .paragraph(text: "Press \u{E002}Ctrl\u{E003}+\u{E002}C\u{E003}, H\u{E006}2\u{E007}O, x\u{E004}2\u{E005}.\u{2028}Next kept *it*", align: .leading),
        ])
        // Text from an HTML block is shown as written, not read as Markdown.
        #expect(kinds("<p>a *star* and_under</p>") == [.paragraph(text: "a \\*star\\* and\\_under", align: .leading)])
    }

    @Test func aCentredDivHoldsTheMarkdownInsideIt() {
        #expect(kinds("<div align=\"center\">\n\n# Title\n\nWords.\n\n</div>\n\nAfter.") == [
            .heading(level: 1, text: "Title", align: .center, anchor: "title"),
            .paragraph(text: "Words.", align: .center),
            .paragraph(text: "After.", align: .leading),
        ])
        // An HTML anchor lands on the block after it.
        let parsed = Doc.parse("<a name=\"top\"></a>\n\nFirst.")
        #expect(parsed.blocks.first?.anchors == ["top"])
    }

    @Test func inlineTextIsMadeReady() {
        let markdown = """
        See https://example.com/a_b, www.example.org and <https://x.dev>, not [https://in.link](https://in.link) or `https://code`.
        A [ref link][docs] and [docs] and ![shot][img] and a note[^1] and Array<Int>.

        [docs]: docs/guide.md "Guide"
        [img]: ./shot.png
        [^1]: The note.
        """
        let parsed = Doc.parse(markdown)
        #expect(parsed.blocks.map(\.kind) == [
            .paragraph(text: "See <https://example.com/a_b>, [www.example.org](http://www.example.org) and <https://x.dev>, not [https://in.link](https://in.link) or `https://code`. A [ref link](docs/guide.md) and [docs](docs/guide.md) and \(image(0)) and a note[\u{E004}1\u{E005}](#fn-1) and Array<Int>.", align: .leading),
            .footnote(id: "1", text: "The note."),
        ])
        #expect(parsed.blocks[1].anchors == ["fn-1"])
        #expect(parsed.images == [Doc.Image(source: "./shot.png", alt: "shot")])
        #expect(Doc.shownText("The **`run`** \(image(0)) [link](x) \u{E002}K\u{E003}") == "The run  link K")
    }

    @Test func frontMatterIsLeftOutAndLinesAreTheFiles() {
        let parsed = Doc.parse("---\ntitle: x\n---\n# Title\n\ntext\n")
        #expect(parsed.blocks.map(\.line) == [3, 5])
    }

    @Test func aLargeReadmeParsesInLinearTime() {
        let section = "## Section\n\nSome **words** with a [link](https://example.com) and `code`.\n\n- item\n  - nested\n\n```swift\nlet x = 1\n```\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n"
        let small = String(repeating: section, count: 200)
        let large = String(repeating: section, count: 2000)
        let clock = ContinuousClock()
        let smallTime = clock.measure { _ = Doc.parse(small) }
        let largeTime = clock.measure { _ = Doc.parse(large) }
        // Ten times the text, about ten times the time (well under the hundred a quadratic parse would take).
        #expect(largeTime < smallTime * 30 + .milliseconds(200), "\(smallTime) vs \(largeTime)")
    }
}
