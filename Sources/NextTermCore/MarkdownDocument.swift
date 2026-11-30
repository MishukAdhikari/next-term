import Foundation

/// A whole Markdown file, as a README is written for GitHub, read into blocks for the editor's Preview: ATX and setext
/// headings, paragraphs, lists nested by their indentation (with task items), fenced and indented code with its language,
/// quotes nested in quotes, GitHub's callouts (`> [!NOTE]`), tables with their columns' alignment, rules, footnotes, and
/// the HTML a README uses (`<p align="center">`, `<img>`, `<a>`, `<details>`, `<kbd>`, …) read by a small tolerant
/// tokenizer, never a whole HTML engine. Each block knows the file's line it starts on.
///
/// A block's text is inline Markdown for the renderer, made ready here: an image is a token (`imageStart`, its index in
/// `Parsed.images`, `imageEnd`), `<kbd>`, `<sup>` and `<sub>` are marked by private-use characters, `<br>` and a hard
/// break are a line separator (U+2028), reference links are written inline, bare web addresses are autolinks, and
/// inline HTML is Markdown or dropped. Nothing is fetched.
public enum MarkdownDocument {
    // MARK: the model

    public enum Align: String, Equatable, Sendable {
        case leading, center, trailing
    }

    /// GitHub's callouts, by the word in `> [!NOTE]`.
    public enum Callout: String, CaseIterable, Equatable, Sendable {
        case note, tip, important, warning, caution

        /// As GitHub titles it: Note, Tip, Important, Warning, Caution.
        public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    public enum Marker: Equatable, Sendable {
        case bullet
        case number(Int)
        /// A task item, `- [ ]` or `- [x]`: done or not.
        case task(Bool)
    }

    public struct Item: Equatable, Sendable {
        public var marker: Marker
        public var blocks: [Block]
        public var line: Int
    }

    public struct Image: Equatable, Sendable {
        /// As written: a path, a web address or a data URI.
        public var source: String
        public var alt: String
        /// `<img width>` and `height` in points (pixels on GitHub), or a share of the column (`percent`).
        public var width: Int?
        public var height: Int?
        public var widthPercent: Int?

        public init(source: String, alt: String, width: Int? = nil, height: Int? = nil, widthPercent: Int? = nil) {
            self.source = source
            self.alt = alt
            self.width = width
            self.height = height
            self.widthPercent = widthPercent
        }

        /// A web address: never fetched.
        public var isRemote: Bool {
            let lower = source.lowercased()
            return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//")
        }
    }

    public indirect enum Kind: Equatable, Sendable {
        /// `anchor`: the `#anchor` a link names it by, by GitHub's rules (repeats numbered).
        case heading(level: Int, text: String, align: Align, anchor: String)
        case paragraph(text: String, align: Align)
        case list(items: [Item])
        case code(language: String?, text: String)
        case quote(callout: Callout?, blocks: [Block])
        case table(header: [String], alignments: [Align?], rows: [[String]])
        case rule
        /// A `<details>` element's `<summary>`: the details show open, under it.
        case summary(text: String)
        /// `[^id]: text`, whose anchor is `fn-<id>`.
        case footnote(id: String, text: String)
    }

    public struct Block: Equatable, Sendable {
        public var kind: Kind
        /// The file's line (0-based) the block starts on.
        public var line: Int
        /// Other anchors that land here: an HTML `id` or `<a name>`.
        public var anchors: [String] = []
        /// A code block's first line of code in the file (0-based): after a fence, the block's own line for indented
        /// code, after `<pre>` when its code starts on the next line. Nil for other blocks.
        public var codeLine: Int?

        public init(_ kind: Kind, line: Int, anchors: [String] = [], codeLine: Int? = nil) {
            self.kind = kind
            self.line = line
            self.anchors = anchors
            self.codeLine = codeLine
        }
    }

    public struct Parsed: Equatable, Sendable {
        public var blocks: [Block]
        public var images: [Image]
    }

    // MARK: inline marks

    public static let imageStart: Character = "\u{E000}"
    public static let imageEnd: Character = "\u{E001}"
    public static let kbdOpen: Character = "\u{E002}"
    public static let kbdClose: Character = "\u{E003}"
    public static let supOpen: Character = "\u{E004}"
    public static let supClose: Character = "\u{E005}"
    public static let subOpen: Character = "\u{E006}"
    public static let subClose: Character = "\u{E007}"
    /// A line break inside a paragraph: `<br>`, or two spaces or a backslash at a line's end.
    public static let lineBreak: Character = "\u{2028}"

    // MARK: parsing

    public static func parse(_ markdown: String) -> Parsed {
        let parser = Parser(markdown)
        let blocks = parser.run()
        return Parsed(blocks: blocks, images: parser.images)
    }

    /// The lines (0-based) of every heading drawn, in order, nested ones too: ATX, setext and HTML headings.
    public static func headingLines(_ blocks: [Block]) -> [Int] {
        var lines: [Int] = []
        func walk(_ blocks: [Block]) {
            for block in blocks {
                switch block.kind {
                case .heading: lines.append(block.line)
                case .quote(_, let inner): walk(inner)
                case .list(let items): for item in items { walk(item.blocks) }
                default: break
                }
            }
        }
        walk(blocks)
        return lines
    }

    /// A heading's `#anchor` before a repeat's number, by GitHub's rules: its words as shown, in lower case, spaces as
    /// `-`, every other character but letters, digits, `-` and `_` dropped.
    public static func slug(_ shown: String) -> String {
        MarkdownOutline.slug(shown.trimmingCharacters(in: .whitespaces))
    }

    /// The words a block's inline text shows, without its Markdown, marks or images: what its anchor is made from.
    public static func shownText(_ inline: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let words = (try? AttributedString(markdown: inline, options: options)).map { String($0.characters) } ?? inline
        var out = ""
        var inImage = false
        for character in words {
            if character == imageStart { inImage = true; continue }
            if character == imageEnd { inImage = false; continue }
            if inImage || ("\u{E000}"..."\u{E0FF}").contains(character) { continue }
            out.append(character == lineBreak ? " " : character)
        }
        return out
    }
}

// MARK: - the block parser

extension MarkdownDocument {
    fileprivate struct Line {
        var text: String
        var number: Int
    }

    fileprivate final class Parser {
        var lines: [Line] = []
        var images: [Image] = []
        /// Link reference definitions, by label in lower case.
        var references: [String: String] = [:]
        var referenceLines = Set<Int>()
        var usedAnchors: [String: Int] = [:]
        /// Open `<p align>`, `<div align>` and `<center>` elements, outermost first: their alignment, if any.
        var alignStack: [(tag: String, align: Align?)] = []
        /// Anchors from an HTML block with nothing else in it (`<a name="x"></a>`), for the next block.
        var pendingAnchors: [String] = []
        /// Anchors found inline (`<a name="x"></a>`, an `id`), for the block being read.
        var inlineAnchors: [String] = []
        /// How many quotes and list items the blocks being read are inside. Past `maxDepth` a `>` or a list marker is
        /// text, so a crafted line of thousands of `>` reads in a few frames of stack, not one frame each.
        var depth = 0
        static let maxDepth = 32

        func takeAnchors() -> [String] {
            defer { inlineAnchors = [] }
            return inlineAnchors
        }

        init(_ markdown: String) {
            var all = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
            var first = 0
            // Front matter: left out.
            if all.first?.trimmingCharacters(in: .whitespaces) == "---",
               let end = all.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) {
                first = end + 1
            }
            if first > 0 { all = Array(all[first...]) }
            lines.reserveCapacity(all.count)
            for (offset, text) in all.enumerated() { lines.append(Line(text: Self.expandLeadingTabs(text), number: offset + first)) }
            collectReferences()
        }

        static func expandLeadingTabs(_ text: String) -> String {
            guard text.first == "\t" || (text.first == " " && text.contains("\t")) else { return text }
            var out = ""
            var column = 0
            var rest = text[...]
            while let character = rest.first, character == " " || character == "\t" {
                if character == "\t" {
                    let spaces = 4 - column % 4
                    out += String(repeating: " ", count: spaces)
                    column += spaces
                } else {
                    out.append(" ")
                    column += 1
                }
                rest = rest.dropFirst()
            }
            return out + rest
        }

        /// `[label]: destination` lines outside code: kept for reference links, drawn as nothing.
        func collectReferences() {
            var fence: (Character, Int)?
            for line in lines {
                let trimmed = line.text.trimmingCharacters(in: .whitespaces)
                if let open = fence {
                    if let close = fenceMarker(trimmed), close.0 == open.0, close.1 >= open.1, closeIsBare(trimmed, close.1) { fence = nil }
                    continue
                }
                if let open = fenceMarker(trimmed), indent(line.text) < 4 { fence = open; continue }
                guard indent(line.text) < 4, trimmed.hasPrefix("["), !trimmed.hasPrefix("[^"),
                      let close = trimmed.firstIndex(of: "]"), trimmed[trimmed.index(after: close)...].hasPrefix(":") else { continue }
                let label = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).lowercased()
                    .trimmingCharacters(in: .whitespaces)
                var rest = trimmed[trimmed.index(close, offsetBy: 2)...].trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty, !rest.isEmpty else { continue }
                if rest.hasPrefix("<"), let end = rest.firstIndex(of: ">") {
                    rest = String(rest[rest.index(after: rest.startIndex)..<end])
                } else {
                    rest = String(rest.prefix { !$0.isWhitespace })
                }
                if references[label] == nil { references[label] = rest }
                referenceLines.insert(line.number)
            }
        }

        func run() -> [Block] {
            blocks(lines[...])
        }

        // MARK: line tests

        func indent(_ text: String) -> Int { text.prefix { $0 == " " }.count }

        func fenceMarker(_ trimmed: String) -> (Character, Int)? {
            guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
            let count = trimmed.prefix { $0 == first }.count
            guard count >= 3 else { return nil }
            // A backtick fence's info string has no backtick.
            if first == "`", trimmed.dropFirst(count).contains("`") { return nil }
            return (first, count)
        }

        func closeIsBare(_ trimmed: String, _ count: Int) -> Bool {
            trimmed.dropFirst(count).allSatisfy { $0 == " " }
        }

        func atxHeading(_ trimmed: String) -> (Int, String)? {
            let hashes = trimmed.prefix { $0 == "#" }.count
            guard (1...6).contains(hashes) else { return nil }
            let rest = trimmed.dropFirst(hashes)
            guard rest.isEmpty || rest.first == " " else { return nil }
            var text = rest.trimmingCharacters(in: .whitespaces)
            // Closing hashes, after a space.
            if text.hasSuffix("#") {
                let stripped = text.replacingOccurrences(of: "#+$", with: "", options: .regularExpression)
                if stripped.isEmpty || stripped.hasSuffix(" ") { text = stripped.trimmingCharacters(in: .whitespaces) }
            }
            return (hashes, text)
        }

        func isRule(_ trimmed: String) -> Bool {
            guard let first = trimmed.first, first == "-" || first == "*" || first == "_" else { return false }
            var count = 0
            for character in trimmed {
                if character == first { count += 1 } else if character != " " { return false }
            }
            return count >= 3
        }

        /// `===` (1) or `---` (2) under a paragraph.
        func setextLevel(_ trimmed: String) -> Int? {
            guard let first = trimmed.first, first == "=" || first == "-" else { return nil }
            let body = trimmed.trimmingCharacters(in: .whitespaces)
            guard body.allSatisfy({ $0 == first }) else { return nil }
            return first == "=" ? 1 : 2
        }

        struct ListStart {
            var indent: Int
            var ordered: Bool
            var delimiter: Character
            var number: Int
            /// Where the item's text starts, from the line's start.
            var content: Int
            var empty: Bool
        }

        func listStart(_ text: String) -> ListStart? {
            let lead = indent(text)
            let rest = text.dropFirst(lead)
            guard let first = rest.first else { return nil }
            var markerWidth: Int
            var ordered = false
            var number = 0
            var delimiter = first
            if "-*+".contains(first) {
                markerWidth = 1
            } else {
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard !digits.isEmpty, digits.count <= 9, let mark = rest.dropFirst(digits.count).first, mark == "." || mark == ")" else { return nil }
                markerWidth = digits.count + 1
                ordered = true
                number = Int(digits) ?? 1
                delimiter = mark
            }
            let after = rest.dropFirst(markerWidth)
            if after.isEmpty { return ListStart(indent: lead, ordered: ordered, delimiter: delimiter, number: number, content: lead + markerWidth + 1, empty: true) }
            guard after.first == " " else { return nil }
            let spaces = after.prefix { $0 == " " }.count
            let empty = after.dropFirst(spaces).isEmpty
            let gap = (spaces > 4 || empty) ? 1 : spaces
            return ListStart(indent: lead, ordered: ordered, delimiter: delimiter, number: number, content: lead + markerWidth + gap, empty: empty)
        }

        /// Tags that start an HTML block (CommonMark's kind 6, and `<picture>`). A line that starts with an inline tag
        /// (`<img>`, `<a>`, `<b>`, `<kbd>`) is a paragraph, its tags read inline.
        static let blockTags: Set<String> = [
            "p", "div", "center", "h1", "h2", "h3", "h4", "h5", "h6", "details", "summary", "table", "thead", "tbody", "tr", "td",
            "th", "ul", "ol", "li", "hr", "picture", "pre", "blockquote", "section", "article", "header", "footer", "nav", "figure",
            "figcaption", "dl", "dt", "dd",
        ]

        func htmlStart(_ trimmed: String) -> Bool {
            guard trimmed.hasPrefix("<") else { return false }
            if trimmed.hasPrefix("<!--") { return true }
            var name = trimmed.dropFirst()
            if name.hasPrefix("/") { name = name.dropFirst() }
            let tag = name.prefix { $0.isLetter || $0.isNumber }.lowercased()
            guard Self.blockTags.contains(tag) else { return false }
            let after = name.dropFirst(tag.count).first
            return after == nil || after == ">" || after == " " || after == "/" || after == "\t"
        }

        /// A line that starts a block of its own, so it never carries on a paragraph lazily.
        func startsBlock(_ text: String) -> Bool {
            guard indent(text) < 4 else { return false }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return true }
            if fenceMarker(trimmed) != nil || atxHeading(trimmed) != nil || isRule(trimmed) || trimmed.hasPrefix(">") || htmlStart(trimmed) {
                return true
            }
            if let start = listStart(text), !start.empty { return true }
            return false
        }

        func isDelimiterRow(_ trimmed: String) -> [Align?]? {
            guard trimmed.contains("-"), trimmed.allSatisfy({ "|:- ".contains($0) }) else { return nil }
            let cells = tableCells(trimmed)
            var aligns: [Align?] = []
            for cell in cells {
                guard !cell.isEmpty, cell.contains("-") else { return nil }
                let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
                aligns.append(left && right ? .center : (right ? .trailing : (left ? .leading : nil)))
            }
            return aligns.isEmpty ? nil : aligns
        }

        /// A table row's cells, trimmed, without its outer bars; `\|` and a bar in code stay in the cell.
        func tableCells(_ row: String) -> [String] {
            var text = row.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("|") { text.removeFirst() }
            if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
            var cells: [String] = []
            var cell = ""
            var inCode = false
            var escaped = false
            for character in text {
                if escaped {
                    if character != "|" { cell.append("\\") }
                    cell.append(character)
                    escaped = false
                    continue
                }
                if character == "\\" { escaped = true; continue }
                if character == "`" { inCode.toggle() }
                if character == "|", !inCode {
                    cells.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                    continue
                }
                cell.append(character)
            }
            if escaped { cell.append("\\") }
            cells.append(cell.trimmingCharacters(in: .whitespaces))
            return cells
        }

        // MARK: blocks

        var currentAlign: Align {
            alignStack.last(where: { $0.align != nil })?.align ?? .leading
        }

        func anchor(for text: String) -> String {
            MarkdownOutline.unique(MarkdownDocument.slug(MarkdownDocument.shownText(text)), used: &usedAnchors)
        }

        func blocks(_ lines: ArraySlice<Line>) -> [Block] {
            var out: [Block] = []
            var paragraph: [Line] = []
            var index = lines.startIndex

            func flush() {
                guard let first = paragraph.first else { return }
                let text = inline(joined(paragraph))
                let anchors = takeAnchors()
                paragraph = []
                // Only an anchor: it lands on the next block.
                if text.trimmingCharacters(in: .whitespaces).isEmpty {
                    pendingAnchors += anchors
                    return
                }
                out.append(Block(.paragraph(text: text, align: currentAlign), line: first.number, anchors: anchors))
            }

            var mark = 0
            while index < lines.endIndex {
                if !pendingAnchors.isEmpty, out.count > mark {
                    out[mark].anchors = pendingAnchors + out[mark].anchors
                    pendingAnchors = []
                }
                mark = out.count
                let line = lines[index]
                let text = line.text
                let lead = indent(text)
                let trimmed = text.trimmingCharacters(in: .whitespaces)

                if trimmed.isEmpty {
                    flush()
                    index += 1
                    continue
                }
                if referenceLines.contains(line.number), paragraph.isEmpty {
                    index += 1
                    continue
                }
                // Setext: a paragraph underlined.
                if !paragraph.isEmpty, lead < 4, let level = setextLevel(trimmed) {
                    let words = inline(joined(paragraph))
                    out.append(Block(.heading(level: level, text: words, align: currentAlign, anchor: anchor(for: words)), line: paragraph[0].number))
                    paragraph = []
                    index += 1
                    continue
                }
                if lead >= 4, paragraph.isEmpty {
                    // Indented code, through blank lines, without the trailing ones.
                    var code: [String] = []
                    var end = index
                    var scan = index
                    while scan < lines.endIndex {
                        let candidate = lines[scan].text
                        if candidate.trimmingCharacters(in: .whitespaces).isEmpty {
                            code.append("")
                        } else if indent(candidate) >= 4 {
                            code.append(String(candidate.dropFirst(4)))
                            end = scan
                        } else {
                            break
                        }
                        scan += 1
                    }
                    code = Array(code.prefix(end - index + 1))
                    out.append(Block(.code(language: nil, text: code.joined(separator: "\n")), line: line.number, codeLine: line.number))
                    index = end + 1
                    continue
                }
                if lead < 4, let open = fenceMarker(trimmed) {
                    flush()
                    let info = trimmed.dropFirst(open.1).trimmingCharacters(in: .whitespaces)
                    let language = info.split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first.map(String.init)
                    var code: [String] = []
                    var scan = index + 1
                    while scan < lines.endIndex {
                        let candidate = lines[scan].text
                        let bare = candidate.trimmingCharacters(in: .whitespaces)
                        if indent(candidate) < 4, let close = fenceMarker(bare), close.0 == open.0, close.1 >= open.1, closeIsBare(bare, close.1) { break }
                        // The fence's own indent, taken off each line that has it.
                        let strip = min(lead, indent(candidate))
                        code.append(String(candidate.dropFirst(strip)).replacingOccurrences(of: "\t", with: "    "))
                        scan += 1
                    }
                    out.append(Block(.code(language: language?.isEmpty == false ? language : nil, text: code.joined(separator: "\n")),
                                     line: line.number, codeLine: line.number + 1))
                    index = scan + 1
                    continue
                }
                if lead < 4, let (level, words) = atxHeading(trimmed) {
                    flush()
                    let text = inline(words)
                    out.append(Block(.heading(level: level, text: text, align: currentAlign, anchor: anchor(for: text)), line: line.number,
                                     anchors: takeAnchors()))
                    index += 1
                    continue
                }
                if lead < 4, isRule(trimmed) {
                    flush()
                    out.append(Block(.rule, line: line.number))
                    index += 1
                    continue
                }
                if lead < 4, trimmed.hasPrefix(">"), depth < Self.maxDepth {
                    flush()
                    index = quote(lines, from: index, into: &out)
                    continue
                }
                if lead < 4, depth < Self.maxDepth, let start = listStart(text), !(start.empty && !paragraph.isEmpty),
                   paragraph.isEmpty || !start.ordered || start.number == 1 {
                    flush()
                    index = list(lines, from: index, start: start, into: &out)
                    continue
                }
                if lead < 4, htmlStart(trimmed) {
                    flush()
                    index = html(lines, from: index, into: &out)
                    continue
                }
                if lead < 4, trimmed.hasPrefix("[^"), let close = trimmed.firstIndex(of: "]"),
                   trimmed[trimmed.index(after: close)...].hasPrefix(":") {
                    flush()
                    let id = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close])
                    var words = [Line(text: String(trimmed[trimmed.index(close, offsetBy: 2)...]), number: line.number)]
                    var scan = index + 1
                    while scan < lines.endIndex, !lines[scan].text.trimmingCharacters(in: .whitespaces).isEmpty,
                          indent(lines[scan].text) >= 2 || !startsBlock(lines[scan].text) {
                        words.append(lines[scan])
                        scan += 1
                    }
                    out.append(Block(.footnote(id: id, text: inline(joined(words))), line: line.number, anchors: ["fn-" + id.lowercased()]))
                    index = scan
                    continue
                }
                if trimmed.contains("|"), index + 1 < lines.endIndex,
                   let aligns = isDelimiterRow(lines[index + 1].text.trimmingCharacters(in: .whitespaces)),
                   aligns.count == tableCells(trimmed).count {
                    flush()
                    index = table(lines, from: index, aligns: aligns, into: &out)
                    continue
                }
                paragraph.append(line)
                index += 1
            }
            flush()
            if !pendingAnchors.isEmpty, out.count > mark {
                out[mark].anchors = pendingAnchors + out[mark].anchors
                pendingAnchors = []
            }
            return out
        }

        /// A paragraph's lines as one: joined by a space, or by a line break after two spaces or a backslash.
        func joined(_ lines: [Line]) -> String {
            var out = ""
            for (offset, line) in lines.enumerated() {
                var text = line.text.trimmingCharacters(in: .whitespaces)
                if offset < lines.count - 1 {
                    if line.text.hasSuffix("  ") {
                        out += text + String(MarkdownDocument.lineBreak)
                        continue
                    }
                    if text.hasSuffix("\\"), !text.hasSuffix("\\\\") {
                        text.removeLast()
                        out += text + String(MarkdownDocument.lineBreak)
                        continue
                    }
                    out += text + " "
                } else {
                    out += text
                }
            }
            return out
        }

        /// Lines after `>`, lazily carried on, read as blocks of their own; `> [!NOTE]` first makes a callout.
        func quote(_ lines: ArraySlice<Line>, from start: Int, into out: inout [Block]) -> Int {
            var inner: [Line] = []
            var index = start
            var lastBlank = false
            while index < lines.endIndex {
                let text = lines[index].text
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if indent(text) < 4, trimmed.hasPrefix(">") {
                    var rest = trimmed.dropFirst()
                    if rest.first == " " { rest = rest.dropFirst() }
                    inner.append(Line(text: String(rest), number: lines[index].number))
                    lastBlank = rest.trimmingCharacters(in: .whitespaces).isEmpty
                } else if !trimmed.isEmpty, !lastBlank, !startsBlock(text) {
                    inner.append(Line(text: trimmed, number: lines[index].number))
                } else {
                    break
                }
                index += 1
            }
            var callout: Callout?
            if let first = inner.first {
                let head = first.text.trimmingCharacters(in: .whitespaces)
                if head.hasPrefix("[!"), let close = head.firstIndex(of: "]"),
                   let kind = Callout(rawValue: head[head.index(head.startIndex, offsetBy: 2)..<close].lowercased()) {
                    callout = kind
                    let rest = head[head.index(after: close)...].trimmingCharacters(in: .whitespaces)
                    if rest.isEmpty { inner.removeFirst() } else { inner[0].text = rest }
                }
            }
            depth += 1
            let read = blocks(inner[...])
            depth -= 1
            out.append(Block(.quote(callout: callout, blocks: read), line: lines[start].number))
            return index
        }

        /// A list: its items, each with the lines indented under it (from about two spaces in) read as its blocks, so a
        /// nested list is a list inside an item.
        func list(_ lines: ArraySlice<Line>, from begin: Int, start first: ListStart, into out: inout [Block]) -> Int {
            var items: [Item] = []
            var index = begin
            var start = first
            var number = first.number
            while true {
                let line = lines[index]
                var body: [Line] = []
                let head = String(line.text.dropFirst(min(start.content, line.text.count)))
                body.append(Line(text: start.empty ? "" : head, number: line.number))
                // Wrapped lines and children: from two spaces past the marker's start (lenient), or the item's own column.
                let childIndent = min(start.content, start.indent + 2)
                var scan = index + 1
                var lastBlank = start.empty
                while scan < lines.endIndex {
                    let text = lines[scan].text
                    if text.trimmingCharacters(in: .whitespaces).isEmpty {
                        body.append(Line(text: "", number: lines[scan].number))
                        lastBlank = true
                        scan += 1
                        continue
                    }
                    let lead = indent(text)
                    if lead >= childIndent {
                        body.append(Line(text: String(text.dropFirst(min(lead, start.content))), number: lines[scan].number))
                        lastBlank = false
                        scan += 1
                        continue
                    }
                    if !lastBlank, !startsBlock(text) {
                        body.append(Line(text: text.trimmingCharacters(in: .whitespaces), number: lines[scan].number))
                        scan += 1
                        continue
                    }
                    break
                }
                // Trailing blank lines belong between items, not to this one.
                let end = scan
                while body.count > 1, body.last?.text.isEmpty == true { body.removeLast() }
                var marker: Marker = start.ordered ? .number(number) : .bullet
                if !start.ordered, let firstText = body.first?.text {
                    for (prefix, done) in [("[ ]", false), ("[x]", true), ("[X]", true)] where firstText.hasPrefix(prefix) {
                        let after = firstText.dropFirst(3)
                        if after.isEmpty || after.first == " " {
                            marker = .task(done)
                            body[0].text = after.trimmingCharacters(in: .whitespaces)
                        }
                        break
                    }
                }
                depth += 1
                let read = blocks(body[...])
                depth -= 1
                items.append(Item(marker: marker, blocks: read, line: line.number))
                number += 1
                index = end
                guard index < lines.endIndex, let next = listStart(lines[index].text), next.ordered == start.ordered,
                      next.indent < childIndent, next.delimiter == start.delimiter || !start.ordered else { break }
                start = next
            }
            out.append(Block(.list(items: items), line: lines[begin].number))
            return index
        }

        func table(_ lines: ArraySlice<Line>, from start: Int, aligns: [Align?], into out: inout [Block]) -> Int {
            let header = tableCells(lines[start].text).map { inline($0) }
            var rows: [[String]] = []
            var index = start + 2
            while index < lines.endIndex {
                let text = lines[index].text
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !(startsBlock(text) && !trimmed.hasPrefix("|")) else { break }
                var cells = tableCells(trimmed).map { inline($0) }
                if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                rows.append(Array(cells.prefix(header.count)))
                index += 1
            }
            out.append(Block(.table(header: header, alignments: aligns, rows: rows), line: lines[start].number))
            return index
        }

        // MARK: HTML blocks

        /// An HTML block: its lines up to a blank one (a comment, to its end), read by the tokenizer into paragraphs,
        /// headings, rules, summaries and code. An element left open (a `<div align="center">` around Markdown) stays open
        /// for the blocks after it, until it closes.
        func html(_ lines: ArraySlice<Line>, from start: Int, into out: inout [Block]) -> Int {
            var index = start
            var chunk: [String] = []
            var numbers: [Int] = []
            let isComment = lines[start].text.trimmingCharacters(in: .whitespaces).hasPrefix("<!--")
            var inPre = false
            while index < lines.endIndex {
                let text = lines[index].text
                if !isComment, !inPre, text.trimmingCharacters(in: .whitespaces).isEmpty { break }
                chunk.append(text)
                numbers.append(lines[index].number)
                index += 1
                // Open while the line's last `<pre>` is after its last `</pre>` (`<preview>` is not one).
                let lower = text.lowercased()
                let opened = HTML.lastTag("pre", in: lower, closing: false)
                let closed = HTML.lastTag("pre", in: lower, closing: true)
                if let opened, closed.map({ opened > $0 }) ?? true { inPre = true } else if closed != nil { inPre = false }
                if isComment, text.contains("-->") {
                    // The rest of the block after the comment is read too, as a block of its own.
                    break
                }
            }
            let tokens = HTML.tokensWithLines(chunk.joined(separator: "\n"))
            var builder = HTMLBlocks(parser: self, lines: numbers)
            builder.read(tokens)
            out.append(contentsOf: builder.finish())
            return index
        }

        // MARK: inline

        /// A block's text made ready for the renderer (see the type's notes).
        func inline(_ text: String) -> String {
            var scanner = InlineScanner(parser: self, text: text)
            return scanner.run()
        }

        func addImage(_ image: Image) -> String {
            images.append(image)
            return String(MarkdownDocument.imageStart) + String(images.count - 1) + String(MarkdownDocument.imageEnd)
        }
    }
}

// MARK: - HTML

extension MarkdownDocument {
    /// A small, tolerant HTML tokenizer: text, start and end tags with their attributes, comments dropped. A `<` that
    /// starts no tag is text.
    public enum HTML {
        public enum Token: Equatable, Sendable {
            case text(String)
            case open(String, [String: String], selfClosing: Bool)
            case close(String)
        }

        public static func tokens(_ html: String) -> [Token] {
            tokensWithLines(html).map(\.token)
        }

        /// The tokens, each with the line (0-based, in `html`) it starts on.
        public static func tokensWithLines(_ html: String) -> [(token: Token, line: Int)] {
            var out: [(token: Token, line: Int)] = []
            var text = ""
            var textLine = 0
            var line = 0
            let characters = Array(html.unicodeScalars)
            var index = 0
            func flush() {
                if !text.isEmpty { out.append((.text(text), textLine)) }
                text = ""
            }
            while index < characters.count {
                let character = characters[index]
                if character == "<" {
                    if let (token, next) = tag(characters, at: index) {
                        flush()
                        if let token { out.append((token, line)) }
                        for scan in index..<next where characters[scan] == "\n" { line += 1 }
                        index = next
                        continue
                    }
                }
                if text.isEmpty { textLine = line }
                text.unicodeScalars.append(character)
                if character == "\n" { line += 1 }
                index += 1
            }
            flush()
            return out
        }

        /// Where the last `<name` (or `</name`) tag starts in `lower`, a tag of that name exactly: followed by `>`, a
        /// space, `/` or the line's end, so `<preview>` is no `<pre>`.
        static func lastTag(_ name: String, in lower: String, closing: Bool) -> String.Index? {
            let opening = (closing ? "</" : "<") + name
            var found: String.Index?
            var rest = lower.startIndex..<lower.endIndex
            while let match = lower.range(of: opening, range: rest) {
                let after = match.upperBound
                if after == lower.endIndex || " \t>/".contains(lower[after]) { found = match.lowerBound }
                rest = after..<lower.endIndex
            }
            return found
        }

        /// The tag at `start` (a `<`): the token (nil for a comment) and where it ends; nil when no tag starts there.
        static func tag(_ characters: [Unicode.Scalar], at start: Int) -> (Token?, Int)? {
            let count = characters.count
            var index = start + 1
            guard index < count else { return nil }
            // A comment, to its end (or the text's).
            if index + 2 < count, characters[index] == "!", characters[index + 1] == "-", characters[index + 2] == "-" {
                var scan = index + 3
                while scan + 2 < count, !(characters[scan] == "-" && characters[scan + 1] == "-" && characters[scan + 2] == ">") { scan += 1 }
                return (nil, min(count, scan + 3))
            }
            var closing = false
            if characters[index] == "/" {
                closing = true
                index += 1
            }
            guard index < count, characters[index].properties.isAlphabetic, characters[index].isASCII else { return nil }
            var name = ""
            while index < count, characters[index].isASCII, characters[index].properties.isAlphabetic || ("0"..."9").contains(characters[index]) || characters[index] == "-" {
                name.unicodeScalars.append(characters[index])
                index += 1
            }
            guard index < count, characters[index] == ">" || characters[index] == "/" || characters[index] == " "
                    || characters[index] == "\n" || characters[index] == "\t" else { return nil }
            var attributes: [String: String] = [:]
            var selfClosing = false
            while index < count {
                let character = characters[index]
                if character == ">" { break }
                if character == "/" {
                    selfClosing = true
                    index += 1
                    continue
                }
                if character == " " || character == "\n" || character == "\t" || character == "\r" {
                    index += 1
                    continue
                }
                if character == "<" { return nil }
                selfClosing = false
                var key = ""
                while index < count, !" \n\t\r=>/".unicodeScalars.contains(characters[index]) {
                    key.unicodeScalars.append(characters[index])
                    index += 1
                }
                var value = ""
                var scan = index
                while scan < count, characters[scan] == " " { scan += 1 }
                if scan < count, characters[scan] == "=" {
                    scan += 1
                    while scan < count, characters[scan] == " " { scan += 1 }
                    if scan < count, characters[scan] == "\"" || characters[scan] == "'" {
                        let quote = characters[scan]
                        scan += 1
                        while scan < count, characters[scan] != quote {
                            value.unicodeScalars.append(characters[scan])
                            scan += 1
                        }
                        scan += 1
                    } else {
                        while scan < count, !" \n\t>".unicodeScalars.contains(characters[scan]) {
                            // `width=100/>`: the slash closes the tag.
                            if characters[scan] == "/", scan + 1 < count, characters[scan + 1] == ">" { break }
                            value.unicodeScalars.append(characters[scan])
                            scan += 1
                        }
                    }
                    index = scan
                }
                if !key.isEmpty { attributes[key.lowercased()] = decodeEntities(value) }
                if key.isEmpty { index += 1 }
            }
            guard index < count else { return nil }
            let lower = name.lowercased()
            return (closing ? .close(lower) : .open(lower, attributes, selfClosing: selfClosing), index + 1)
        }

        static let entities: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "\u{00A9}", "reg": "\u{00AE}",
            "trade": "\u{2122}", "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}", "middot": "\u{00B7}",
            "bull": "\u{2022}", "rarr": "\u{2192}", "larr": "\u{2190}", "times": "\u{00D7}", "ensp": "\u{2002}", "emsp": "\u{2003}",
            "thinsp": "\u{2009}", "laquo": "\u{00AB}", "raquo": "\u{00BB}", "check": "\u{2713}",
        ]

        /// `&amp;`, `&#169;`, `&#xA9;` and the common named entities as their characters; any other `&` as it is.
        public static func decodeEntities(_ text: String) -> String {
            guard text.contains("&") else { return text }
            var out = ""
            var rest = text[...]
            while let amp = rest.firstIndex(of: "&") {
                out += rest[..<amp]
                let after = rest[rest.index(after: amp)...]
                if let semi = after.prefix(10).firstIndex(of: ";") {
                    let name = String(after[..<semi])
                    var decoded: String?
                    if name.hasPrefix("#x") || name.hasPrefix("#X") {
                        decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                    } else if name.hasPrefix("#") {
                        decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                    } else {
                        decoded = entities[name]
                    }
                    if let decoded {
                        out += decoded
                        rest = after[after.index(after: semi)...]
                        continue
                    }
                }
                out.append("&")
                rest = after
            }
            out += rest
            return out
        }
    }

    /// An HTML block's tokens as blocks.
    fileprivate struct HTMLBlocks {
        let parser: Parser
        /// The file's line of each line of the chunk.
        let lines: [Int]
        /// The file's line of the token being read, and of the block being gathered (where its first words or tag are).
        var line: Int
        var blockLine: Int?
        var preLine = 0
        var out: [Block] = []
        var text = ""
        var heading: Int?
        var headingAlign: Align?
        var inSummary = false
        var pre: String?
        var links: [String?] = []
        var anchors: [String] = []
        var listItem = false
        /// Inside `<code>`: text as it is, not escaped.
        var inCode = 0

        init(parser: Parser, lines: [Int]) {
            self.parser = parser
            self.lines = lines
            self.line = lines.first ?? 0
        }

        /// The line the block being gathered starts on, and none gathered any more.
        mutating func takeLine() -> Int {
            defer { blockLine = nil }
            return blockLine ?? line
        }

        /// Text from HTML is shown as written: Markdown's characters escaped.
        static func escaped(_ text: String) -> String {
            var out = ""
            for character in text {
                if "\\`*_[]<>~".contains(character) { out.append("\\") }
                out.append(character)
            }
            return out
        }

        mutating func flush() {
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            if inSummary {
                return
            }
            guard !words.isEmpty else {
                blockLine = nil
                return
            }
            let line = takeLine()
            let align = parser.currentAlign
            if let level = heading {
                let anchor = parser.anchor(for: words)
                out.append(Block(.heading(level: level, text: words, align: headingAlign ?? align, anchor: anchor), line: line, anchors: anchors))
            } else if listItem {
                out.append(Block(.list(items: [Item(marker: .bullet, blocks: [Block(.paragraph(text: words, align: .leading), line: line)], line: line)]),
                                 line: line, anchors: anchors))
            } else {
                out.append(Block(.paragraph(text: words, align: align), line: line, anchors: anchors))
            }
            anchors = []
        }

        mutating func read(_ tokens: [(token: HTML.Token, line: Int)]) {
            for (token, offset) in tokens {
                line = lines.isEmpty ? line : lines[min(max(0, offset), lines.count - 1)]
                if var code = pre {
                    switch token {
                    case .close("pre"): finishPre()
                    case .text(let words): code += HTML.decodeEntities(words); pre = code
                    default: break
                    }
                    continue
                }
                switch token {
                case .text(let words):
                    let collapsed = HTML.decodeEntities(words).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    if blockLine == nil, !collapsed.trimmingCharacters(in: .whitespaces).isEmpty { blockLine = line }
                    text += inCode > 0 ? collapsed : Self.escaped(collapsed)
                case let .open(name, attributes, selfClosing):
                    open(name, attributes, selfClosing: selfClosing)
                case .close(let name):
                    close(name)
                }
            }
        }

        /// A `<pre>`'s text as a code block: at its `</pre>`, or at the chunk's end when it is never closed.
        mutating func finishPre() {
            guard var body = pre else { return }
            var first = preLine
            if body.hasPrefix("\n") {
                body.removeFirst()
                first = lines.firstIndex(of: preLine).map { lines[min($0 + 1, lines.count - 1)] } ?? preLine + 1
            }
            while body.hasSuffix("\n") { body.removeLast() }
            out.append(Block(.code(language: nil, text: body), line: preLine, anchors: anchors, codeLine: first))
            anchors = []
            pre = nil
        }

        mutating func open(_ name: String, _ attributes: [String: String], selfClosing: Bool) {
            if let id = attributes["id"] ?? (name == "a" ? attributes["name"] : nil), !id.isEmpty { anchors.append(id.lowercased()) }
            defer {
                // Inline content (an image, a link, bold) starts the block where it is, if nothing has yet.
                if blockLine == nil, ["img", "a", "b", "strong", "i", "em", "s", "del", "strike", "code", "tt", "kbd", "sup", "sub"].contains(name) {
                    blockLine = line
                }
            }
            switch name {
            case "p", "div", "center", "section", "article", "header", "footer", "figure", "blockquote", "nav", "table":
                flush()
                if !selfClosing {
                    let align = name == "center" ? Align.center : attributes["align"].flatMap(Self.align)
                    parser.alignStack.append((name, align))
                }
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                heading = Int(name.dropFirst()) ?? 1
                headingAlign = attributes["align"].flatMap(Self.align)
                blockLine = line
            case "details":
                flush()
            case "summary":
                flush()
                inSummary = true
                blockLine = line
            case "hr":
                flush()
                out.append(Block(.rule, line: line))
            case "br":
                text.append(MarkdownDocument.lineBreak)
            case "tr", "ul", "ol", "dl", "thead", "tbody", "figcaption", "dt", "dd":
                flush()
            case "li":
                flush()
                listItem = true
                blockLine = line
            case "td", "th":
                if !text.trimmingCharacters(in: .whitespaces).isEmpty { text += "  " }
            case "pre":
                flush()
                pre = ""
                preLine = line
            case "img":
                text += Self.image(attributes, parser: parser)
            case "a":
                if let href = attributes["href"], !href.isEmpty {
                    text += "["
                    links.append(href)
                } else {
                    links.append(nil)
                }
            case "b", "strong": text += "**"
            case "i", "em": text += "*"
            case "s", "del", "strike": text += "~~"
            case "code", "tt":
                text += "`"
                inCode += 1
            case "kbd": text.append(MarkdownDocument.kbdOpen)
            case "sup": text.append(MarkdownDocument.supOpen)
            case "sub": text.append(MarkdownDocument.subOpen)
            default: break
            }
        }

        mutating func close(_ name: String) {
            switch name {
            case "p", "div", "center", "section", "article", "header", "footer", "figure", "blockquote", "nav", "table":
                flush()
                if let open = parser.alignStack.lastIndex(where: { $0.tag == name }) { parser.alignStack.remove(at: open) }
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                heading = nil
                headingAlign = nil
            case "summary":
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                text = ""
                inSummary = false
                out.append(Block(.summary(text: words), line: takeLine(), anchors: anchors))
                anchors = []
            case "li":
                flush()
                listItem = false
            case "tr", "ul", "ol", "dl", "figcaption", "dt", "dd":
                flush()
            case "a":
                if let link = links.popLast(), let href = link {
                    // A link around nothing shows nothing.
                    if text.hasSuffix("[") { text.removeLast() } else { text += "](" + Self.destination(href) + ")" }
                }
            case "b", "strong": text += "**"
            case "i", "em": text += "*"
            case "s", "del", "strike": text += "~~"
            case "code", "tt":
                text += "`"
                inCode = max(0, inCode - 1)
            case "kbd": text.append(MarkdownDocument.kbdClose)
            case "sup": text.append(MarkdownDocument.supClose)
            case "sub": text.append(MarkdownDocument.subClose)
            default: break
            }
        }

        mutating func finish() -> [Block] {
            // A `<pre>` never closed: its text is code still, not lost.
            finishPre()
            if inSummary {
                inSummary = false
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                text = ""
                if !words.isEmpty { out.append(Block(.summary(text: words), line: takeLine())) }
            }
            while links.popLast() != nil {}
            flush()
            // A paragraph or heading never stays open past its block (a browser closes a `<p>` at the next one).
            parser.alignStack.removeAll { $0.tag == "p" }
            if !anchors.isEmpty {
                // An anchor with nothing after it in the block: on the next block.
                parser.pendingAnchors += anchors
                anchors = []
            }
            return out
        }

        static func image(_ attributes: [String: String], parser: Parser) -> String {
            let source = attributes["src"] ?? ""
            guard !source.isEmpty else { return "" }
            var width: Int?, percent: Int?
            if let raw = attributes["width"]?.trimmingCharacters(in: .whitespaces) {
                if raw.hasSuffix("%") { percent = Int(raw.dropLast()) } else { width = Int(raw.replacingOccurrences(of: "px", with: "")) }
            }
            let height = attributes["height"].flatMap { Int($0.replacingOccurrences(of: "px", with: "").trimmingCharacters(in: .whitespaces)) }
            return parser.addImage(Image(source: source, alt: attributes["alt"] ?? attributes["title"] ?? "", width: width, height: height,
                                         widthPercent: percent))
        }

        /// A link's destination, safe inside Markdown's parentheses.
        static func destination(_ href: String) -> String {
            href.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        }

        static func align(_ value: String) -> Align? {
            switch value.lowercased() {
            case "center", "middle": return .center
            case "right": return .trailing
            case "left": return .leading
            default: return nil
            }
        }
    }
}

// MARK: - inline

extension MarkdownDocument {
    /// One pass over a block's text: code spans copied as they are, images made tokens, inline HTML made Markdown or
    /// marks, reference links written inline, footnote references made superscript links, bare web addresses made
    /// autolinks. Linear in the text, but for a reference link's words, which are read once more.
    fileprivate struct InlineScanner {
        let parser: Parser
        let characters: [Character]
        var out = ""
        var index = 0
        /// How deep in a link's words: no autolinks there.
        var bracketDepth = 0
        var links: [String?] = []
        /// Read once, when first needed, so each `<` or `[` costs no scan of the rest of the text (a long paragraph of
        /// them would take seconds otherwise): the next `>` from where the last search began (`characters.count`: none),
        /// each `[`'s matching `]`, and the text's scalars with where each character starts among them.
        var nextGreater = -1
        var matches: [Int: Int]?
        var scalars: [Unicode.Scalar] = []
        var scalarStarts: [Int] = []

        init(parser: Parser, text: String) {
            self.parser = parser
            self.characters = Array(text)
        }

        static let inlineTags: Set<String> = [
            "b", "strong", "i", "em", "s", "del", "strike", "code", "tt", "kbd", "sup", "sub", "br", "img", "a", "span", "u", "ins",
            "mark", "small", "big", "font", "picture", "source", "abbr", "cite", "q", "var", "samp", "p", "div", "center", "details",
            "summary", "wbr", "h1", "h2", "h3", "h4", "h5", "h6",
        ]

        mutating func run() -> String {
            while index < characters.count {
                let character = characters[index]
                switch character {
                case "\\":
                    out.append(character)
                    if index + 1 < characters.count { out.append(characters[index + 1]) }
                    index += 2
                case "`":
                    codeSpan()
                case "<":
                    if !htmlOrAutolink() {
                        out.append(character)
                        index += 1
                    }
                case "!" where peek(1) == "[":
                    if !markdownImage() {
                        out.append(character)
                        index += 1
                    }
                case "[":
                    bracket()
                case "]":
                    out.append(character)
                    index += 1
                    if bracketDepth > 0 { bracketDepth -= 1 }
                    // An inline link's destination, as written.
                    if peek(0) == "(" { copyParenthesised() }
                case "h", "w":
                    if bracketDepth == 0, atWordStart(), bareURL() { continue }
                    out.append(character)
                    index += 1
                default:
                    out.append(character)
                    index += 1
                }
            }
            return out
        }

        func peek(_ offset: Int) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }

        func atWordStart() -> Bool {
            guard index > 0 else { return true }
            let before = characters[index - 1]
            return before.isWhitespace || "(*_~".contains(before) || before == MarkdownDocument.lineBreak
        }

        func starts(with word: String, at offset: Int) -> Bool {
            var position = offset
            for character in word {
                guard position < characters.count, characters[position].lowercased() == String(character) else { return false }
                position += 1
            }
            return true
        }

        mutating func codeSpan() {
            let run = characters[index...].prefix { $0 == "`" }.count
            var scan = index + run
            while scan < characters.count {
                if characters[scan] == "`" {
                    let close = characters[scan...].prefix { $0 == "`" }.count
                    if close == run {
                        out += String(characters[index..<(scan + close)])
                        index = scan + close
                        return
                    }
                    scan += close
                } else {
                    scan += 1
                }
            }
            out += String(characters[index..<(index + run)])
            index += run
        }

        /// `(…)` after a link's words, copied to its balanced close.
        mutating func copyParenthesised() {
            var depth = 0
            var scan = index
            while scan < characters.count {
                let character = characters[scan]
                if character == "\\" { scan += 2; continue }
                if character == "(" { depth += 1 }
                if character == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                scan += 1
            }
            guard scan < characters.count else { return }
            out += String(characters[index...scan])
            index = scan + 1
        }

        /// The index of the `]` closing the `[` at `open`, brackets nested and escaped ones skipped.
        mutating func closingBracket(from open: Int) -> Int? {
            if matches == nil {
                var found: [Int: Int] = [:]
                var stack: [Int] = []
                var scan = 0
                while scan < characters.count {
                    let character = characters[scan]
                    if character == "\\" { scan += 2; continue }
                    if character == "[" { stack.append(scan) }
                    if character == "]", let start = stack.popLast() { found[start] = scan }
                    scan += 1
                }
                matches = found
            }
            return matches?[open]
        }

        /// The first `>` at or after `start`, found once for a run of searches that move forward.
        mutating func greater(from start: Int) -> Int? {
            if nextGreater < start { nextGreater = characters[start...].firstIndex(of: ">") ?? characters.count }
            return nextGreater < characters.count ? nextGreater : nil
        }

        /// `(destination "title")` at `open`: the destination and the index after `)`.
        func destination(at open: Int) -> (String, Int)? {
            guard open < characters.count, characters[open] == "(" else { return nil }
            var scan = open + 1
            while scan < characters.count, characters[scan] == " " { scan += 1 }
            var target = ""
            if scan < characters.count, characters[scan] == "<" {
                scan += 1
                while scan < characters.count, characters[scan] != ">" { target.append(characters[scan]); scan += 1 }
                scan += 1
            } else {
                var depth = 0
                while scan < characters.count {
                    let character = characters[scan]
                    if character == " " { break }
                    if character == "(" { depth += 1 }
                    if character == ")" {
                        if depth == 0 { break }
                        depth -= 1
                    }
                    target.append(character)
                    scan += 1
                }
            }
            // A title, skipped.
            while scan < characters.count, characters[scan] != ")" {
                if characters[scan] == "\"" || characters[scan] == "'" {
                    let quote = characters[scan]
                    scan += 1
                    while scan < characters.count, characters[scan] != quote { scan += 1 }
                }
                scan += 1
            }
            guard scan < characters.count else { return nil }
            return (target, scan + 1)
        }

        mutating func markdownImage() -> Bool {
            let open = index + 1
            guard let close = closingBracket(from: open) else { return false }
            let alt = String(characters[(open + 1)..<close])
            if let (source, after) = destination(at: close + 1) {
                out += parser.addImage(Image(source: source, alt: MarkdownDocument.shownText(alt)))
                index = after
                return true
            }
            // `![alt][ref]` or `![ref]`.
            var label = alt
            var after = close + 1
            if close + 1 < characters.count, characters[close + 1] == "[", let end = closingBracket(from: close + 1) {
                let written = String(characters[(close + 2)..<end])
                if !written.isEmpty { label = written }
                after = end + 1
            }
            guard let source = parser.references[label.lowercased().trimmingCharacters(in: .whitespaces)] else { return false }
            out += parser.addImage(Image(source: source, alt: MarkdownDocument.shownText(alt)))
            index = after
            return true
        }

        mutating func bracket() {
            // A footnote reference: superscript, a link to its note.
            if peek(1) == "^", let close = closingBracket(from: index), close > index + 2 {
                let id = String(characters[(index + 2)..<close])
                if !id.contains(" ") {
                    out += "[" + String(MarkdownDocument.supOpen) + id + String(MarkdownDocument.supClose) + "](#fn-" + id.lowercased() + ")"
                    index = close + 1
                    return
                }
            }
            guard let close = closingBracket(from: index) else {
                out.append("[")
                index += 1
                return
            }
            let next: Character? = close + 1 < characters.count ? characters[close + 1] : nil
            if next == "(" {
                // An inline link: its words are read as they come.
                out.append("[")
                bracketDepth += 1
                index += 1
                return
            }
            // A reference link: `[words][label]`, `[label][]` or `[label]`.
            let words = String(characters[(index + 1)..<close])
            var label = words
            var after = close + 1
            if next == "[", let end = closingBracket(from: close + 1) {
                let written = String(characters[(close + 2)..<end])
                if !written.isEmpty { label = written }
                after = end + 1
            }
            if let target = parser.references[label.lowercased().trimmingCharacters(in: .whitespaces)] {
                var inner = InlineScanner(parser: parser, text: words)
                inner.bracketDepth = 1
                out += "[" + inner.run() + "](" + HTMLBlocks.destination(target) + ")"
                index = after
                return
            }
            out.append("[")
            bracketDepth += 1
            index += 1
        }

        /// `<…>`: an autolink kept for the Markdown parser, an HTML tag made Markdown or a mark, a comment dropped; false
        /// when it is none of these (`Array<Int>`), so the `<` is text.
        mutating func htmlOrAutolink() -> Bool {
            // Autolinks: <https://…>, <mailto:…>, <name@host>.
            if let end = greater(from: index), end > index + 1 {
                let inside = String(characters[(index + 1)..<end])
                let lower = inside.lowercased()
                if !inside.contains(" "), lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
                    || (inside.contains("@") && inside.contains(".") && !inside.contains("/")) {
                    out += "<" + inside + ">"
                    index = end + 1
                    return true
                }
            }
            if scalarStarts.isEmpty {
                scalarStarts.reserveCapacity(characters.count + 1)
                for character in characters {
                    scalarStarts.append(scalars.count)
                    scalars.append(contentsOf: character.unicodeScalars)
                }
                scalarStarts.append(scalars.count)
            }
            guard let (token, end) = HTML.tag(scalars, at: scalarStarts[index]) else { return false }
            // The tag's length in characters: up to the character its last scalar ends.
            var after = index + 1
            while after < characters.count, scalarStarts[after] < end { after += 1 }
            let consumed = after - index
            guard let token else {
                index += consumed
                return true
            }
            switch token {
            case let .open(name, attributes, _):
                guard Self.inlineTags.contains(name) else { return false }
                if let id = attributes["id"] ?? (name == "a" ? attributes["name"] : nil), !id.isEmpty { parser.inlineAnchors.append(id.lowercased()) }
                switch name {
                case "b", "strong": out += "**"
                case "i", "em": out += "*"
                case "s", "del", "strike": out += "~~"
                case "code", "tt": out += "`"
                case "kbd": out.append(MarkdownDocument.kbdOpen)
                case "sup": out.append(MarkdownDocument.supOpen)
                case "sub": out.append(MarkdownDocument.subOpen)
                case "br": out.append(MarkdownDocument.lineBreak)
                case "img":
                    out += HTMLBlocks.image(attributes, parser: parser)
                case "a":
                    if let href = attributes["href"], !href.isEmpty {
                        out += "["
                        links.append(href)
                        bracketDepth += 1
                    } else {
                        links.append(nil)
                    }
                default: break
                }
            case .close(let name):
                guard Self.inlineTags.contains(name) else { return false }
                switch name {
                case "b", "strong": out += "**"
                case "i", "em": out += "*"
                case "s", "del", "strike": out += "~~"
                case "code", "tt": out += "`"
                case "kbd": out.append(MarkdownDocument.kbdClose)
                case "sup": out.append(MarkdownDocument.supClose)
                case "sub": out.append(MarkdownDocument.subClose)
                case "a":
                    if let link = links.popLast(), let href = link {
                        if bracketDepth > 0 { bracketDepth -= 1 }
                        if out.hasSuffix("[") { out.removeLast() } else { out += "](" + HTMLBlocks.destination(href) + ")" }
                    }
                default: break
                }
            case .text:
                return false
            }
            index += consumed
            return true
        }

        /// A bare `https://…`, `http://…` or `www.…` address as an autolink, its trailing punctuation left out.
        mutating func bareURL() -> Bool {
            let web = starts(with: "https://", at: index) || starts(with: "http://", at: index)
            let www = !web && starts(with: "www.", at: index)
            guard web || www else { return false }
            var end = index
            while end < characters.count, !characters[end].isWhitespace, characters[end] != "<", characters[end] != MarkdownDocument.lineBreak {
                end += 1
            }
            var address = String(characters[index..<end])
            while let last = address.last, ".,:;!?\"'*_~".contains(last) || (last == ")" && address.filter({ $0 == "(" }).count < address.filter({ $0 == ")" }).count) {
                address.removeLast()
            }
            let minimum = web ? (starts(with: "https://", at: index) ? 9 : 8) : 5
            guard address.count >= minimum, address.dropFirst(minimum - 1).contains(where: { $0.isLetter || $0.isNumber }) else { return false }
            out += www ? "[" + address + "](http://" + address + ")" : "<" + address + ">"
            index += address.count
            return true
        }
    }
}
