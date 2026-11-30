import AppKit
import CryptoKit
import ImageIO
import NextTermCore
import Shiki

extension NSAttributedString.Key {
    /// The `#anchors` ([String]) that land on a block's first paragraph: a heading's, a footnote's, an HTML `id`.
    static let markdownAnchor = NSAttributedString.Key("NextTermMarkdownAnchor")
    /// The file's line (0-based, an Int) a paragraph of the Preview comes from.
    static let markdownSourceLine = NSAttributedString.Key("NextTermMarkdownSourceLine")
    /// A box drawn behind a run of text (`MarkdownInlineBox`): inline code, a key cap, an image's chip.
    static let markdownInlineBox = NSAttributedString.Key("NextTermMarkdownInlineBox")
    /// What a copy has for each character of the run (a String): "" leaves it out (padding, a list's tab), an image's
    /// alt text stands for its picture.
    static let markdownCopyAs = NSAttributedString.Key("NextTermMarkdownCopyAs")
    /// What the Preview draws under a block (`MarkdownDecoration`): a code panel, a heading's hairline, a rule.
    static let markdownDecoration = NSAttributedString.Key("NextTermMarkdownDecoration")
    /// A quote's bar at each depth (`MarkdownQuoteBar`), one key a depth, so an outer bar runs on past an inner quote.
    static let markdownQuoteBars: [NSAttributedString.Key] = (1...4).map { NSAttributedString.Key("NextTermMarkdownQuote\($0)") }
}

/// The kind of box behind a run of the Preview's text.
enum MarkdownInlineBox: String {
    case code, kbd, chip, linkChip
}

/// A block's decoration, one object a block, so two blocks side by side stay two.
final class MarkdownDecoration: NSObject {
    enum Kind: Equatable {
        /// `indent`: where the panel starts, from the column's edge (a code block in a list starts with its item's text).
        case codePanel(indent: CGFloat, pad: CGFloat)
        case headingRule
        case rule(indent: CGFloat)
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
    }
}

/// One quote's bar: where it stands and its colour (a callout's own).
final class MarkdownQuoteBar: NSObject {
    let x: CGFloat
    let color: NSColor

    init(x: CGFloat, color: NSColor) {
        self.x = x
        self.color = color
    }
}

/// A fenced code block in the Preview, for the editor's syntax engine: its language and lines, and where each line starts.
struct MarkdownCodeRun {
    let language: String
    let lines: [String]
    let starts: [Int]
}

extension MarkdownBlocksRenderer {
    /// The Preview's reading look (only the Preview's: the chat keeps `Style`): a 14-point body at the editor's standard
    /// size, about 1.5 lines, headings at 22, 18, 15 and 14 points, code at 12.5, all scaled with View › Bigger and Smaller.
    struct Reading {
        /// The editor's chat body size over its standard 13 points.
        var scale: CGFloat = 1
        /// The text column's width: the reading measure, or the pane's where it is narrower.
        var columnWidth: CGFloat = 500
        /// The file's folder, for images and links beside it, and the repository's top, for `/`-rooted images.
        var folder: String = "/"
        var root: String?

        var body: CGFloat { 14 * scale }
        var code: CGFloat { 12.5 * scale }
        var small: CGFloat { 12 * scale }
        func heading(_ level: Int) -> CGFloat {
            switch level {
            case 1: 22 * scale
            case 2: 18 * scale
            case 3: 15 * scale
            default: 14 * scale
            }
        }

        /// About 0.75 em between paragraphs.
        var paragraphAfter: CGFloat { (body * 0.75).rounded() }
        var listAfter: CGFloat { (4 * scale).rounded() }
        /// Where a list item's text starts after its marker.
        var markerWidth: CGFloat { (body * 1.75).rounded() }
        var quoteStep: CGFloat { (body * 1.15).rounded() }
        /// Room inside a code panel, either side and above and below.
        var codePad: CGFloat { (12 * scale).rounded() }

        /// The reading measure: about 70 characters of the body font.
        static let measure: CGFloat = 70
        /// The least room either side of the column.
        static let sideMargin: CGFloat = 28

        /// Extra room between lines for about 1.5 lines of `font`.
        static func lineSpacing(_ font: NSFont, ratio: CGFloat = 1.5) -> CGFloat {
            let natural = ceil(font.ascender) + ceil(-font.descender) + font.leading
            return max(0, (font.pointSize * ratio - natural).rounded())
        }
    }

    /// What the Preview draws for a file: the text, its code for the syntax engine, and whether a narrower column
    /// changes it (images and tables are laid out for the column's width).
    struct ReadingResult {
        let text: NSAttributedString
        let code: [MarkdownCodeRun]
        let dependsOnWidth: Bool
    }

    /// A Markdown file drawn in the reading look. Safe off the main thread: it reads only the text and the files its
    /// images name, never a view.
    static func document(_ markdown: String, reading: Reading) -> ReadingResult {
        document(MarkdownDocument.parse(markdown), reading: reading)
    }

    static func document(_ parsed: MarkdownDocument.Parsed, reading: Reading) -> ReadingResult {
        let writer = DocumentWriter(reading: reading, images: parsed.images)
        writer.blocks(parsed.blocks, context: .init(leading: 0, color: Theme.system(.text), quoteDepth: 0, listDepth: 0),
                      after: reading.paragraphAfter, first: true)
        // (`mutableString`, never `string`: that copies the whole text each time.)
        while writer.out.mutableString.hasSuffix("\n") { writer.out.deleteCharacters(in: NSRange(location: writer.out.length - 1, length: 1)) }
        return ReadingResult(text: writer.out, code: writer.code, dependsOnWidth: writer.dependsOnWidth)
    }
}

// MARK: - the writer

private final class DocumentWriter {
    struct Context {
        var leading: CGFloat
        var color: NSColor
        var quoteDepth: Int
        var listDepth: Int
    }

    let reading: MarkdownBlocksRenderer.Reading
    let images: [MarkdownDocument.Image]
    let out = NSMutableAttributedString()
    var code: [MarkdownCodeRun] = []
    var dependsOnWidth = false
    let bodyFont: NSFont
    let bodySpacing: CGFloat
    let linkColor = Theme.chat(.link)

    init(reading: MarkdownBlocksRenderer.Reading, images: [MarkdownDocument.Image]) {
        self.reading = reading
        self.images = images
        bodyFont = NSFont.systemFont(ofSize: reading.body)
        bodySpacing = MarkdownBlocksRenderer.Reading.lineSpacing(bodyFont)
    }

    // MARK: blocks

    func blocks(_ blocks: [MarkdownDocument.Block], context: Context, after: CGFloat, first: Bool = false) {
        for (index, block) in blocks.enumerated() {
            // Footnotes in a row sit close, as a list's items do; the last keeps the block's room below it.
            var gap = after
            if case .footnote = block.kind, index + 1 < blocks.count, case .footnote = blocks[index + 1].kind { gap = reading.listAfter }
            self.block(block, context: context, after: gap, first: first && index == 0)
        }
    }

    func paragraphStyle(_ context: Context, before: CGFloat = 0, after: CGFloat, align: MarkdownDocument.Align = .leading,
                        spacing: CGFloat? = nil) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = context.leading
        style.headIndent = context.leading
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineSpacing = spacing ?? bodySpacing
        style.alignment = Self.alignment(align)
        return style
    }

    static func alignment(_ align: MarkdownDocument.Align) -> NSTextAlignment {
        switch align {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        }
    }

    /// One paragraph: its text, a line break, its style, the file's line, and its anchors.
    func append(_ text: NSAttributedString, style: NSParagraphStyle, line: Int, anchors: [String] = []) {
        let start = out.length
        out.append(text)
        let font = (text.length > 0 ? text.attribute(.font, at: text.length - 1, effectiveRange: nil) as? NSFont : nil) ?? bodyFont
        out.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        let range = NSRange(location: start, length: out.length - start)
        out.addAttribute(.paragraphStyle, value: style, range: range)
        out.addAttribute(.markdownSourceLine, value: line, range: range)
        if !anchors.isEmpty { out.addAttribute(.markdownAnchor, value: anchors, range: range) }
    }

    /// The last paragraph keeps `after` below itself (the block's room before the next).
    func setLastSpacing(_ after: CGFloat) {
        guard out.length > 0 else { return }
        let range = out.mutableString.paragraphRange(for: NSRange(location: out.length - 1, length: 0))
        guard let current = out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
              current.textBlocks.isEmpty, let style = current.mutableCopy() as? NSMutableParagraphStyle else { return }
        style.paragraphSpacing = after
        out.addAttribute(.paragraphStyle, value: style, range: range)
    }

    func block(_ block: MarkdownDocument.Block, context: Context, after: CGFloat, first: Bool) {
        let start = out.length
        defer {
            // A code block's, table's or quote's anchors (an `<a name>` before it) on its first paragraph.
            switch block.kind {
            case .code, .table, .quote: addAnchors(block.anchors, at: start)
            default: break
            }
        }
        switch block.kind {
        case let .heading(level, text, align, anchor):
            heading(level: level, text: text, align: align, anchors: [anchor] + block.anchors, line: block.line, context: context, first: first)
        case let .paragraph(text, align):
            let words = inline(text, font: bodyFont, color: context.color, context: context)
            append(words, style: paragraphStyle(context, after: after, align: align), line: block.line, anchors: block.anchors)
        case .list(let items):
            list(items, context: context, line: block.line, anchors: block.anchors)
            setLastSpacing(after)
        case let .code(language, text):
            codeBlock(language: language, text: text, line: block.codeLine ?? block.line + 1, context: context, after: after, first: first)
        case let .quote(callout, inner):
            quote(callout, inner, line: block.line, context: context)
            setLastSpacing(after)
        case let .table(header, alignments, rows):
            table(header: header, alignments: alignments, rows: rows, line: block.line, context: context, after: after)
        case .rule:
            let style = paragraphStyle(context, before: first ? 0 : 10 * reading.scale, after: 10 * reading.scale + after * 0.5, spacing: 0)
            let mark = NSMutableAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: reading.small),
                                                                                 .markdownCopyAs: "",
                                                                                 .markdownDecoration: MarkdownDecoration(.rule(indent: context.leading))])
            append(mark, style: style, line: block.line, anchors: block.anchors)
        case .summary(let text):
            summary(text, line: block.line, anchors: block.anchors, context: context, after: after)
        case let .footnote(id, text):
            footnote(id: id, text: text, line: block.line, anchors: block.anchors, context: context, after: after)
        }
    }

    /// `anchors` added to those of the paragraph at `start`, if one was drawn there.
    func addAnchors(_ anchors: [String], at start: Int) {
        guard !anchors.isEmpty, start < out.length else { return }
        let range = out.mutableString.paragraphRange(for: NSRange(location: start, length: 0))
        let had = out.attribute(.markdownAnchor, at: start, effectiveRange: nil) as? [String] ?? []
        out.addAttribute(.markdownAnchor, value: anchors + had, range: range)
    }

    func heading(level: Int, text: String, align: MarkdownDocument.Align, anchors: [String], line: Int, context: Context, first: Bool) {
        let size = reading.heading(level)
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let before: CGFloat = first ? 0 : [28, 24, 20, 16][min(level, 4) - 1] * reading.scale
        let ruled = level <= 2
        let after: CGFloat = (ruled ? 16 : 6) * reading.scale
        let style = paragraphStyle(context, before: before, after: after, align: align,
                                   spacing: MarkdownBlocksRenderer.Reading.lineSpacing(font, ratio: 1.25))
        let words = inline(text, font: font, color: context.quoteDepth > 0 ? context.color : Theme.system(.text), context: context)
        let start = out.length
        append(words, style: style, line: line, anchors: anchors)
        let range = NSRange(location: start, length: out.length - start)
        out.addAttribute(.markdownHeading, value: level, range: range)
        if ruled { out.addAttribute(.markdownDecoration, value: MarkdownDecoration(.headingRule), range: range) }
    }

    // MARK: lists

    func list(_ items: [MarkdownDocument.Item], context: Context, line: Int, anchors: [String]) {
        let width = reading.markerWidth
        let inner = Context(leading: context.leading + width, color: context.color, quoteDepth: context.quoteDepth, listDepth: context.listDepth + 1)
        var anchors = anchors
        for item in items {
            let style = paragraphStyle(context, after: reading.listAfter)
            style.headIndent = context.leading + width
            let gap = (reading.body * 0.5).rounded()
            style.tabStops = [NSTextTab(textAlignment: .right, location: context.leading + width - gap),
                              NSTextTab(textAlignment: .left, location: context.leading + width)]
            style.defaultTabInterval = width
            let row = NSMutableAttributedString(string: "\t", attributes: [.font: bodyFont, .markdownCopyAs: ""])
            row.append(marker(item.marker, depth: context.listDepth, color: context.color))
            row.append(NSAttributedString(string: "\t", attributes: [.font: bodyFont, .markdownCopyAs: " "]))
            var rest = item.blocks[...]
            if case let .paragraph(text, _)? = rest.first?.kind {
                row.append(inline(text, font: bodyFont, color: item.marker == .task(true) ? Theme.system(.secondaryLabel) : context.color,
                                  context: inner))
                rest = rest.dropFirst()
            }
            append(row, style: style, line: item.line, anchors: anchors)
            anchors = []
            for block in rest { self.block(block, context: inner, after: reading.listAfter, first: false) }
        }
    }

    func marker(_ marker: MarkdownDocument.Marker, depth: Int, color: NSColor) -> NSAttributedString {
        switch marker {
        case .bullet:
            let glyph = ["\u{2022}", "\u{25E6}", "\u{25AA}"][depth % 3]
            return NSAttributedString(string: glyph, attributes: [.font: bodyFont, .foregroundColor: Theme.system(.secondaryLabel)])
        case .number(let number):
            return NSAttributedString(string: "\(number).", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: reading.body, weight: .regular),
                                                                     .foregroundColor: color])
        case .task(let done):
            let symbol = Self.symbol(done ? "checkmark.square.fill" : "square", size: reading.body,
                                     color: done ? Theme.system(.accent) : Theme.system(.secondaryLabel),
                                     label: done ? "Done" : "To do", font: bodyFont, mark: done ? Theme.ui(.onAccent) : nil)
            let text = NSMutableAttributedString(attributedString: symbol)
            text.addAttribute(.markdownCopyAs, value: done ? "[x]" : "[ ]", range: NSRange(location: 0, length: text.length))
            return text
        }
    }

    // MARK: code

    /// `line`: the file's line of the code's first line.
    func codeBlock(language: String?, text: String, line: Int, context: Context, after: CGFloat, first: Bool) {
        let font = NSFont.monospacedSystemFont(ofSize: reading.code, weight: .regular)
        let spacing = MarkdownBlocksRenderer.Reading.lineSpacing(font, ratio: 1.45)
        let character = NSAttributedString(string: "m", attributes: [.font: font]).size().width
        let pad = reading.codePad
        let decoration = MarkdownDecoration(.codePanel(indent: context.leading, pad: pad))
        let lines = text.replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        let start = out.length
        var starts: [Int] = []
        for (index, codeLine) in lines.enumerated() {
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = context.leading + pad
            // A wrapped line hangs two characters in from its own indent, so it reads as the same line.
            let lead = CGFloat(codeLine.prefix { $0 == " " }.count) * character
            style.headIndent = context.leading + pad + min(lead + 2 * character, reading.columnWidth * 0.5)
            style.tailIndent = -pad
            style.lineSpacing = spacing
            style.lineBreakMode = .byWordWrapping
            style.paragraphSpacingBefore = index == 0 ? (first ? pad : pad + 4 * reading.scale) : 0
            style.paragraphSpacing = index == lines.count - 1 ? pad + after : 0
            starts.append(out.length)
            append(NSAttributedString(string: codeLine, attributes: [.font: font, .foregroundColor: Theme.system(.text)]), style: style,
                   line: line + index)
        }
        out.addAttribute(.markdownDecoration, value: decoration, range: NSRange(location: start, length: out.length - start))
        if let language, !language.isEmpty { code.append(MarkdownCodeRun(language: language, lines: lines, starts: starts)) }
    }

    // MARK: quotes

    func quote(_ callout: MarkdownDocument.Callout?, _ inner: [MarkdownDocument.Block], line: Int, context: Context) {
        let step = reading.quoteStep
        let color = callout.map(Self.calloutColor) ?? Theme.chat(.faint)
        let bar = MarkdownQuoteBar(x: context.leading, color: color)
        let quoted = Context(leading: context.leading + step, color: callout == nil ? Theme.system(.secondaryLabel) : context.color,
                             quoteDepth: context.quoteDepth + 1, listDepth: context.listDepth)
        let start = out.length
        if let callout {
            let font = NSFont.systemFont(ofSize: reading.body, weight: .semibold)
            let title = NSMutableAttributedString(attributedString: Self.symbol(Self.calloutSymbol(callout), size: reading.body, color: color,
                                                                                label: nil, font: font))
            title.addAttribute(.markdownCopyAs, value: "", range: NSRange(location: 0, length: title.length))
            title.append(NSAttributedString(string: "\u{2002}" + callout.label, attributes: [.font: font, .foregroundColor: color]))
            append(title, style: paragraphStyle(quoted, after: reading.listAfter), line: line)
        }
        blocks(inner, context: quoted, after: reading.paragraphAfter)
        if out.length == start {
            append(NSAttributedString(string: " ", attributes: [.font: bodyFont]), style: paragraphStyle(quoted, after: 0), line: line)
        }
        let key = NSAttributedString.Key.markdownQuoteBars[min(context.quoteDepth, 3)]
        out.addAttribute(key, value: bar, range: NSRange(location: start, length: out.length - start))
    }

    static func calloutColor(_ callout: MarkdownDocument.Callout) -> NSColor {
        switch callout {
        case .note: Theme.chat(.link)
        case .tip: Theme.done
        case .important: Theme.graphLane(3)
        case .warning: Theme.attention
        case .caution: Theme.failed
        }
    }

    static func calloutSymbol(_ callout: MarkdownDocument.Callout) -> String {
        switch callout {
        case .note: "info.circle"
        case .tip: "lightbulb"
        case .important: "exclamationmark.bubble"
        case .warning: "exclamationmark.triangle"
        case .caution: "exclamationmark.octagon"
        }
    }

    // MARK: tables

    static let numeric = try? NSRegularExpression(pattern: #"^[-+−]?[$€£¥]?\d[\d,._  ]*(\.\d+)?\s*(%|[kKMGTP]i?B|[kKMGT]|ms|s|x|×)?$"#)

    static func isNumber(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let numeric, !trimmed.isEmpty else { return false }
        return numeric.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil
    }

    /// No grid: a thin rule under the header row only, room in each cell, a number column at the right with tabular
    /// figures, the header semibold. As wide as its words need, up to the column, where its cells wrap.
    func table(header: [String], alignments: [MarkdownDocument.Align?], rows: [[String]], line: Int, context: Context, after: CGFloat) {
        guard !header.isEmpty else { return }
        dependsOnWidth = true
        let columns = header.count
        let font = NSFont.monospacedDigitSystemFont(ofSize: reading.body, weight: .regular)
        let bold = NSFont.monospacedDigitSystemFont(ofSize: reading.body, weight: .semibold)
        let numericColumn: [Bool] = (0..<columns).map { column in
            let cells = rows.map { column < $0.count ? $0[column] : "" }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return !cells.isEmpty && cells.allSatisfy { Self.isNumber(MarkdownDocument.shownText($0)) }
        }
        let all: [[String]] = [header] + rows
        let drawn: [[NSAttributedString]] = all.enumerated().map { index, row in
            (0..<columns).map { column in
                inline(column < row.count ? row[column] : "", font: index == 0 ? bold : font, color: context.color, context: context)
            }
        }
        let padX = (10 * reading.scale).rounded(), padY = (5 * reading.scale).rounded()
        var widths = [CGFloat](repeating: 0, count: columns)
        for row in drawn {
            for (column, cell) in row.enumerated() { widths[column] = max(widths[column], ceil(cell.size().width) + 1) }
        }
        let room = reading.columnWidth - context.leading
        let padding: (Int) -> (CGFloat, CGFloat) = { column in (column == 0 ? 0 : padX, column == columns - 1 ? 0 : padX) }
        let natural = widths.enumerated().reduce(CGFloat(0)) { sum, entry in
            let (left, right) = padding(entry.offset)
            return sum + entry.element + left + right
        }
        let fits = natural <= room
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        // Collapsed borders lay out faster in a long file, but TextKit then drops the cells' margins: the room above the
        // header and below the last row is in their padding instead (no border there shows it).
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        if !fits { table.setContentWidth(100, type: .percentageValueType) }
        let rule = Theme.system(.separator)
        for (rowIndex, row) in drawn.enumerated() {
            for (column, cell) in row.enumerated() {
                let block = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1)
                let (left, right) = padding(column)
                block.setWidth(left, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(right, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(padY + (rowIndex == 0 ? 4 * reading.scale : 0), type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(padY + (rowIndex == drawn.count - 1 ? after : 0), type: .absoluteValueType, for: .padding, edge: .maxY)
                if fits { block.setValue(widths[column], type: .absoluteValueType, for: .width) }
                if column == 0, context.leading > 0 { block.setWidth(context.leading, type: .absoluteValueType, for: .margin, edge: .minX) }
                if rowIndex == 0 {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    block.setBorderColor(rule, for: .maxY)
                }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineSpacing = MarkdownBlocksRenderer.Reading.lineSpacing(font, ratio: 1.35)
                let explicit = column < alignments.count ? alignments[column] : nil
                style.alignment = explicit.map(Self.alignment) ?? (numericColumn[column] ? .right : .natural)
                let text = NSMutableAttributedString(attributedString: cell)
                if text.length == 0 { text.append(NSAttributedString(string: "", attributes: [.font: font])) }
                // Cells copy as a row of tabs.
                let start = out.length
                append(text, style: style, line: line + (rowIndex == 0 ? 0 : rowIndex + 1))
                out.addAttribute(.markdownCopyAs, value: column == columns - 1 ? "\n" : "\t", range: NSRange(location: out.length - 1, length: 1))
                _ = start
            }
        }
    }

    // MARK: details and footnotes

    func summary(_ text: String, line: Int, anchors: [String], context: Context, after: CGFloat) {
        let font = NSFont.systemFont(ofSize: reading.body, weight: .semibold)
        let style = paragraphStyle(context, before: 4 * reading.scale, after: reading.listAfter + 2 * reading.scale)
        let width = reading.markerWidth
        style.headIndent = context.leading + width
        style.tabStops = [NSTextTab(textAlignment: .left, location: context.leading + width)]
        let row = NSMutableAttributedString(attributedString: Self.symbol("chevron.down", size: reading.body * 0.8,
                                                                          color: Theme.system(.secondaryLabel), label: "Details", font: font))
        row.addAttribute(.markdownCopyAs, value: "", range: NSRange(location: 0, length: row.length))
        row.append(NSAttributedString(string: "\t", attributes: [.font: font, .markdownCopyAs: ""]))
        row.append(inline(text, font: font, color: context.color, context: context))
        append(row, style: style, line: line, anchors: anchors)
    }

    func footnote(id: String, text: String, line: Int, anchors: [String], context: Context, after: CGFloat) {
        let font = NSFont.systemFont(ofSize: reading.small)
        let style = paragraphStyle(context, after: after, spacing: MarkdownBlocksRenderer.Reading.lineSpacing(font, ratio: 1.4))
        let row = NSMutableAttributedString(string: id + ".\u{2002}", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: reading.small, weight: .medium),
                                                                                 .foregroundColor: Theme.system(.secondaryLabel)])
        // A wrapped line hangs under the note's words, not its number.
        style.headIndent = context.leading + ceil(row.size().width)
        row.append(inline(text, font: font, color: Theme.system(.secondaryLabel), context: context))
        append(row, style: style, line: line, anchors: anchors)
    }

    // MARK: inline

    /// A block's inline text (MarkdownDocument's): bold, italics, strikethrough, inline code on a tinted box, links of
    /// every kind the Preview opens, key caps, superscripts and subscripts, and each image as a picture or a chip.
    func inline(_ source: String, font: NSFont, color: NSColor, context: Context) -> NSAttributedString {
        // Plain words (most list items and table cells) need no parser.
        if source.rangeOfCharacter(from: Self.inlineSyntax) == nil {
            return NSAttributedString(string: source, attributes: [.font: font, .foregroundColor: color])
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let out = NSMutableAttributedString()
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            out.append(NSAttributedString(string: source, attributes: [.font: font, .foregroundColor: color]))
            return finish(out, font: font, context: context)
        }
        let codeFont = NSFont.monospacedSystemFont(ofSize: font.pointSize * (reading.code / reading.body), weight: .regular)
        for run in parsed.runs {
            var runFont = font
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            var isCode = false
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    runFont = codeFont
                    isCode = true
                    attributes[.markdownInlineBox] = MarkdownInlineBox.code.rawValue
                }
                var traits: NSFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
                if !traits.isEmpty {
                    let descriptor = runFont.fontDescriptor.withSymbolicTraits(runFont.fontDescriptor.symbolicTraits.union(traits))
                    runFont = NSFont(descriptor: descriptor, size: runFont.pointSize) ?? runFont
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.foregroundColor] = Theme.system(.secondaryLabel)
                }
            }
            if let link = run.link, Self.followed(link) {
                attributes[.link] = link
                attributes[.foregroundColor] = linkColor
                attributes[.toolTip] = link.scheme == nil ? link.relativeString : link.absoluteString
            }
            attributes[.font] = runFont
            let words = String(parsed[run.range].characters)
            if isCode {
                var pad = attributes
                pad[.markdownCopyAs] = ""
                out.append(NSAttributedString(string: "\u{202F}", attributes: pad))
                out.append(NSAttributedString(string: words, attributes: attributes))
                out.append(NSAttributedString(string: "\u{202F}", attributes: pad))
            } else {
                out.append(NSAttributedString(string: words, attributes: attributes))
            }
        }
        return finish(out, font: font, context: context)
    }

    /// Characters that may start inline Markdown or a mark: without any, a text is drawn as it is.
    static let inlineSyntax = CharacterSet(charactersIn: "*_`[]<>~\\&!\u{E000}\u{E002}\u{E004}\u{E006}")

    /// Links the Preview opens: the web, mail, and files and anchors in the project. Any other scheme is plain text.
    static func followed(_ link: URL) -> Bool {
        guard let scheme = link.scheme?.lowercased() else { return true }
        return ["http", "https", "mailto"].contains(scheme)
    }

    /// The marks MarkdownDocument left in the text, drawn: key caps, superscripts, subscripts and images.
    func finish(_ text: NSMutableAttributedString, font: NSFont, context: Context) -> NSAttributedString {
        let string = text.string as NSString
        guard string.rangeOfCharacter(from: Self.marks).location != NSNotFound else { return text }
        enum Edit {
            case remove(Int)
            /// A key cap's mark made its padding, styled as the character inside it (after an opening mark, before a closing one).
            case pad(Int, MarkdownInlineBox, opening: Bool)
            case image(NSRange, Int)
        }
        var edits: [Edit] = []
        var open: [(Character, Int)] = []
        var index = 0
        while index < string.length {
            let unit = string.character(at: index)
            switch unit {
            case 0xE000:
                var end = index + 1
                while end < string.length, string.character(at: end) != 0xE001 { end += 1 }
                if end < string.length, let number = Int(string.substring(with: NSRange(location: index + 1, length: end - index - 1))) {
                    edits.append(.image(NSRange(location: index, length: end - index + 1), number))
                    index = end + 1
                    continue
                }
                edits.append(.remove(index))
            case 0xE002, 0xE004, 0xE006:
                open.append((Character(Unicode.Scalar(unit) ?? " "), index))
            case 0xE003, 0xE005, 0xE007:
                let opener = Character(Unicode.Scalar(unit - 1) ?? " ")
                if let match = open.lastIndex(where: { $0.0 == opener }) {
                    let start = open[match].1
                    open.remove(at: match)
                    let inner = NSRange(location: start + 1, length: index - start - 1)
                    switch unit {
                    case 0xE003:
                        let kbd = NSFont.monospacedSystemFont(ofSize: max(font.pointSize - 2.5 * reading.scale, 9), weight: .medium)
                        text.addAttributes([.font: kbd, .markdownInlineBox: MarkdownInlineBox.kbd.rawValue], range: inner)
                        edits.append(.pad(start, .kbd, opening: true))
                        edits.append(.pad(index, .kbd, opening: false))
                    case 0xE005, 0xE007:
                        let sup = unit == 0xE005
                        text.enumerateAttribute(.font, in: inner) { value, range, _ in
                            let base = value as? NSFont ?? font
                            text.addAttribute(.font, value: NSFont(descriptor: base.fontDescriptor, size: base.pointSize * 0.75) ?? base, range: range)
                        }
                        text.addAttribute(.baselineOffset, value: (sup ? 0.38 : -0.18) * font.pointSize, range: inner)
                        edits.append(.remove(start))
                        edits.append(.remove(index))
                    default:
                        break
                    }
                } else {
                    edits.append(.remove(index))
                }
            default:
                break
            }
            index += 1
        }
        for (_, start) in open { edits.append(.remove(start)) }
        // From the end, so each place is still where it was.
        let ordered = edits.sorted { location($0) > location($1) }
        func location(_ edit: Edit) -> Int {
            switch edit {
            case .remove(let at), .pad(let at, _, _): at
            case .image(let range, _): range.location
            }
        }
        for edit in ordered {
            switch edit {
            case .remove(let at):
                text.deleteCharacters(in: NSRange(location: at, length: 1))
            case let .pad(at, box, opening):
                let inside = opening ? min(at + 1, text.length - 1) : max(at - 1, 0)
                var attributes = text.attributes(at: inside, effectiveRange: nil)
                attributes[.markdownInlineBox] = box.rawValue
                attributes[.markdownCopyAs] = ""
                text.replaceCharacters(in: NSRange(location: at, length: 1), with: NSAttributedString(string: "\u{202F}", attributes: attributes))
            case let .image(range, number):
                let attributes = text.attributes(at: range.location, effectiveRange: nil)
                let link = attributes[.link] as? URL
                let picture = number < images.count ? image(images[number], link: link, font: font, context: context) : NSAttributedString()
                text.replaceCharacters(in: range, with: picture)
            }
        }
        return text
    }

    static let marks = CharacterSet(charactersIn: "\u{E000}\u{E001}\u{E002}\u{E003}\u{E004}\u{E005}\u{E006}\u{E007}")

    // MARK: images

    /// A local image as itself, fitted to the column (never larger than it is, nor than its `width`); a web image, or a
    /// file that isn't there, as a small chip of its alt text, a link's when it is in one.
    func image(_ image: MarkdownDocument.Image, link: URL?, font: NSFont, context: Context) -> NSAttributedString {
        let alt = image.alt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !image.isRemote, let loaded = ReadingImages.shared.image(image.source, folder: reading.folder, root: reading.root) {
            dependsOnWidth = true
            let natural = loaded.size
            var width = natural.width, height = natural.height
            if let percent = image.widthPercent {
                width = (reading.columnWidth - context.leading) * CGFloat(min(max(percent, 1), 100)) / 100
                height = natural.height * width / max(natural.width, 1)
            } else if let wanted = image.width {
                width = CGFloat(wanted)
                height = image.height.map(CGFloat.init) ?? natural.height * width / max(natural.width, 1)
            } else if let wanted = image.height {
                height = CGFloat(wanted)
                width = natural.width * height / max(natural.height, 1)
            }
            // Keep the picture's own shape: a given size that differs is fitted inside, never stretched.
            let aspect = natural.width / max(natural.height, 1)
            if abs(width / max(height, 1) - aspect) > 0.01 {
                let fitted = min(width, height * aspect)
                width = fitted
                height = fitted / aspect
            }
            // Never larger than it is, nor than the column.
            let room = max(reading.columnWidth - context.leading, 40)
            let scale = min(1, natural.width / max(width, 1), room / max(width, 1))
            width = (width * scale).rounded()
            height = (height * scale).rounded()
            let attachment = NSTextAttachment()
            let picture = (loaded.image.copy() as? NSImage) ?? loaded.image
            picture.accessibilityDescription = alt.isEmpty ? "Image" : alt
            attachment.image = picture
            attachment.bounds = NSRect(x: 0, y: font.descender, width: width, height: height)
            let text = NSMutableAttributedString(attachment: attachment)
            var attributes: [NSAttributedString.Key: Any] = [.markdownCopyAs: alt, .toolTip: alt.isEmpty ? image.source : alt]
            if let link { attributes[.link] = link }
            text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
            return text
        }
        // A chip: its words unbroken, a little smaller, on a rounded box. Nothing is fetched.
        var words = alt
        if words.isEmpty {
            let name = (URL(string: image.source)?.deletingPathExtension().lastPathComponent).flatMap { $0.removingPercentEncoding }
            words = name.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 } ?? "image"
        }
        words = words.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "-", with: "\u{2011}")
        let chipFont = NSFont.systemFont(ofSize: max(font.pointSize - 2.5 * reading.scale, 9), weight: .medium)
        let box: MarkdownInlineBox = link == nil ? .chip : .linkChip
        var attributes: [NSAttributedString.Key: Any] = [
            .font: chipFont, .foregroundColor: link == nil ? Theme.system(.secondaryLabel) : linkColor, .markdownInlineBox: box.rawValue,
            .toolTip: link.map { $0.scheme == nil ? $0.relativeString : $0.absoluteString } ?? (image.isRemote ? "Image not loaded: " + image.source : image.source),
        ]
        if let link { attributes[.link] = link }
        let chip = NSMutableAttributedString()
        var pad = attributes
        pad[.markdownCopyAs] = ""
        chip.append(NSAttributedString(string: "\u{202F}", attributes: pad))
        chip.append(NSAttributedString(string: words, attributes: attributes))
        chip.append(NSAttributedString(string: "\u{202F}", attributes: pad))
        return chip
    }

    // MARK: pieces

    /// An SF Symbol as an inline picture in `color`, centred on `font`'s capitals. `label` is what VoiceOver reads.
    /// `mark`: the colour of a filled symbol's mark (a checkbox's tick), over `color`.
    static func symbol(_ name: String, size: CGFloat, color: NSColor, label: String?, font: NSFont, mark: NSColor? = nil) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: mark.map { [$0, color] } ?? [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(configuration) else {
            return NSAttributedString(string: "")
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        let imageSize = image.size
        attachment.bounds = NSRect(x: 0, y: ((font.capHeight - imageSize.height) / 2).rounded(), width: imageSize.width, height: imageSize.height)
        return NSAttributedString(attachment: attachment)
    }
}

// MARK: - images

/// The Preview's local pictures, decoded off the main thread and kept by path and the file's date, so a redraw decodes
/// nothing again. Large pictures are kept at most 2048 pixels on their longer side. What is kept is bounded: about
/// 256 MB of decoded pixels, the least used let go first, and all of it when the Mac runs short of memory (NSCache).
final class ReadingImages: @unchecked Sendable {
    static let shared = ReadingImages()
    static let maxPixels = 2048
    static let kinds: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico", "icns", "avif"]

    struct Loaded {
        let image: NSImage
        /// Its size in points: one pixel a point, as on GitHub.
        let size: NSSize
    }

    private final class Entry {
        let date: Date?
        let loaded: Loaded?

        init(date: Date?, loaded: Loaded?) {
            self.date = date
            self.loaded = loaded
        }

        /// Its decoded pixels' bytes.
        var cost: Int {
            guard let loaded else { return 1024 }
            // The bitmap's pixels when it has them; a drawing (an SVG) as its size, capped as a decoded picture is.
            var pixels = loaded.image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
            if pixels <= 0 { pixels = Int(min(loaded.size.width, CGFloat(ReadingImages.maxPixels)) * min(loaded.size.height, CGFloat(ReadingImages.maxPixels))) }
            return max(1024, pixels * 4)
        }
    }

    static let byteLimit = 256 << 20
    private let lock = NSLock()
    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = ReadingImages.byteLimit
        return cache
    }()

    private func entry(_ key: String) -> Entry? { cache.object(forKey: key as NSString) }

    private func keep(_ entry: Entry, for key: String) { cache.setObject(entry, forKey: key as NSString, cost: entry.cost) }

    /// A data URI's key: its digest, not its text (which may be megabytes of base64).
    static func dataKey(_ source: String) -> String {
        "data:" + SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    #if DEBUG
    /// For the self-test: how many files were decoded.
    private(set) var decodes = 0
    #endif

    /// The file `source` names (beside `folder`, or under `root` for a `/`-rooted path that is not on disk), if it is a
    /// picture that decodes.
    func image(_ source: String, folder: String, root: String?) -> Loaded? {
        if source.lowercased().hasPrefix("data:image/") { return data(source) }
        guard let path = Self.path(source, folder: folder, root: root) else { return nil }
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        if let entry = entry(path), entry.date == date { return entry.loaded }
        let loaded = Self.decode(path: path)
        keep(Entry(date: date, loaded: loaded), for: path)
        #if DEBUG
        lock.lock()
        decodes += 1
        lock.unlock()
        #endif
        return loaded
    }

    /// Whether drawing `source` would decode a file now (a local picture not decoded yet, or changed since).
    func needsDecoding(_ source: String, folder: String, root: String?) -> Bool {
        if source.lowercased().hasPrefix("data:image/") { return entry(Self.dataKey(source)) == nil }
        guard let path = Self.path(source, folder: folder, root: root) else { return false }
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard let known = entry(path) else { return true }
        return known.date != date
    }

    /// Where a picture's source is on disk, if it is a file there with a picture's extension.
    static func path(_ source: String, folder: String, root: String?) -> String? {
        var written = source
        if let cut = written.firstIndex(where: { $0 == "?" || $0 == "#" }) { written = String(written[..<cut]) }
        if written.lowercased().hasPrefix("file://") { written = URL(string: written)?.path ?? written }
        written = written.removingPercentEncoding ?? written
        guard !written.isEmpty, kinds.contains((written as NSString).pathExtension.lowercased()) else { return nil }
        var candidates: [String] = []
        if written.hasPrefix("/") {
            candidates.append(written)
            if let root { candidates.append(root + written) }
        } else {
            candidates.append(folder + "/" + written)
        }
        for candidate in candidates {
            let path = (candidate as NSString).standardizingPath
            var folder: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue { return path }
        }
        return nil
    }

    static func decode(path: String) -> Loaded? {
        let url = URL(fileURLWithPath: path) as CFURL
        if let source = CGImageSourceCreateWithURL(url, nil), let loaded = decode(source) { return loaded }
        // An SVG, or anything else NSImage reads.
        guard let image = NSImage(contentsOfFile: path), image.size.width > 0, image.size.height > 0 else { return nil }
        return Loaded(image: image, size: image.size)
    }

    static func decode(_ source: CGImageSource) -> Loaded? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? CGFloat, var height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else { return nil }
        // Turned as the file says (a phone's photo).
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) { swap(&width, &height) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, Int(max(width, height))), kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let size = NSSize(width: width, height: height)
        return Loaded(image: NSImage(cgImage: image, size: size), size: size)
    }

    private func data(_ source: String) -> Loaded? {
        let key = Self.dataKey(source)
        if let entry = entry(key) { return entry.loaded }
        var loaded: Loaded?
        if let comma = source.firstIndex(of: ","), source[..<comma].lowercased().hasSuffix(";base64"),
           let bytes = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters),
           let image = CGImageSourceCreateWithData(bytes as CFData, nil) {
            loaded = Self.decode(image)
        }
        keep(Entry(date: nil, loaded: loaded), for: key)
        return loaded
    }
}

// MARK: - drawing and copying

extension MarkdownReadingTextView {
    /// The Preview's boxes and lines under its text, in `paragraphs`: code panels, quote bars, a heading's hairline,
    /// rules, and inline code, key caps and chips.
    func drawMarkdownDecorations(in paragraphs: NSRange) {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let hairline = 1 / max(1, window?.backingScaleFactor ?? 2)
        let width = container.size.width
        let whole = NSRange(location: 0, length: storage.length)
        // A block's whole range, though only part of it shows: a panel's top and bottom stay where they are.
        func full(_ key: NSAttributedString.Key, _ range: NSRange) -> NSRange {
            var longest = range
            _ = storage.attribute(key, at: range.location, longestEffectiveRange: &longest, in: whole)
            return longest
        }
        storage.enumerateAttribute(.markdownDecoration, in: paragraphs, options: []) { value, part, _ in
            guard let decoration = value as? MarkdownDecoration else { return }
            let range = full(.markdownDecoration, part)
            let box = lineBox(range, layout: layout, container: container)
            guard box.height > 0 else { return }
            switch decoration.kind {
            case let .codePanel(indent, pad):
                let fill = NSRect(x: origin.x + indent, y: origin.y + box.minY - pad + 2, width: width - indent, height: box.height + 2 * pad - 4)
                Theme.system(.label).withAlphaComponent(0.05).setFill()
                let path = NSBezierPath(roundedRect: fill, xRadius: 6, yRadius: 6)
                path.fill()
                Theme.system(.separator).withAlphaComponent(0.5).setStroke()
                path.lineWidth = 0.5
                path.stroke()
            case .headingRule:
                let y = origin.y + box.maxY + 7
                Theme.system(.separator).setFill()
                NSRect(x: origin.x + (paragraphStyle(at: range.location)?.firstLineHeadIndent ?? 0), y: y.rounded(),
                       width: width - (paragraphStyle(at: range.location)?.firstLineHeadIndent ?? 0), height: hairline).fill()
            case .rule(let indent):
                Theme.system(.separator).setFill()
                NSRect(x: origin.x + indent, y: (origin.y + box.midY).rounded(), width: width - indent, height: max(hairline, 1)).fill()
            }
        }
        for key in NSAttributedString.Key.markdownQuoteBars {
            storage.enumerateAttribute(key, in: paragraphs, options: []) { value, part, _ in
                guard let bar = value as? MarkdownQuoteBar else { return }
                let range = full(key, part)
                let box = lineBox(range, layout: layout, container: container)
                guard box.height > 0 else { return }
                bar.color.setFill()
                NSBezierPath(roundedRect: NSRect(x: origin.x + bar.x, y: origin.y + box.minY, width: 3, height: box.height), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        storage.enumerateAttribute(.markdownInlineBox, in: paragraphs, options: []) { value, range, _ in
            guard let raw = value as? String, let kind = MarkdownInlineBox(rawValue: raw) else { return }
            drawInlineBox(kind, characters: range, layout: layout, container: container)
        }
    }

    /// The box around the used part of `characters`' lines, in the container: from the top of the first to the bottom
    /// of the last, without paragraph spacing.
    private func lineBox(_ characters: NSRange, layout: NSLayoutManager, container: NSTextContainer) -> NSRect {
        var range = characters
        if range.length > 1, textStorage?.mutableString.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var top = CGFloat.greatestFiniteMagnitude
        var bottom: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, lineGlyphs, _ in
            // The line's own height, less the spacing below it.
            let style = self.paragraphStyle(at: layout.characterIndexForGlyph(at: lineGlyphs.location))
            top = min(top, used.minY)
            bottom = max(bottom, used.maxY - (style?.lineSpacing ?? 0))
            _ = rect
        }
        guard top <= bottom else { return .zero }
        return NSRect(x: 0, y: top, width: container.size.width, height: bottom - top)
    }

    private func drawInlineBox(_ kind: MarkdownInlineBox, characters: NSRange, layout: NSLayoutManager, container: NSTextContainer) {
        guard let storage = textStorage else { return }
        let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        let origin = textContainerOrigin
        layout.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, lineGlyphs, _ in
            let part = NSIntersectionRange(lineGlyphs, glyphs)
            guard part.length > 0 else { return }
            let bounds = layout.boundingRect(forGlyphRange: part, in: container)
            let baseline = lineRect.minY + layout.location(forGlyphAt: part.location).y
            let font = storage.attribute(.font, at: layout.characterIndexForGlyph(at: part.location), effectiveRange: nil) as? NSFont
                ?? NSFont.systemFont(ofSize: 13)
            var box = NSRect(x: origin.x + bounds.minX, y: origin.y + baseline - font.ascender - 2,
                             width: bounds.width, height: font.ascender - font.descender + 4)
            switch kind {
            case .code:
                Theme.system(.label).withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            case .kbd:
                box = box.insetBy(dx: 1, dy: 0)
                Theme.system(.separator).setFill()
                NSBezierPath(roundedRect: box.offsetBy(dx: 0, dy: 1), xRadius: 4, yRadius: 4).fill()
                Theme.system(.label).withAlphaComponent(0.04).setFill()
                let face = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
                Theme.background.setFill()
                face.fill()
                Theme.system(.label).withAlphaComponent(0.05).setFill()
                face.fill()
                Theme.system(.separator).setStroke()
                face.lineWidth = 0.75
                face.stroke()
            case .chip, .linkChip:
                box = box.insetBy(dx: 1.5, dy: 0)
                (kind == .linkChip ? Theme.chat(.link).withAlphaComponent(0.1) : Theme.system(.label).withAlphaComponent(0.07)).setFill()
                NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
            }
        }
    }

    fileprivate func paragraphStyle(at location: Int) -> NSParagraphStyle? {
        guard let storage = textStorage, location < storage.length else { return nil }
        return storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }

    /// The selection as plain text: an image as its alt text, a task box as `[ ]` or `[x]`, no padding, tabs or marks.
    func plainText(_ ranges: [NSRange]) -> String {
        guard let storage = textStorage else { return "" }
        var out = ""
        for range in ranges where range.length > 0 {
            let clipped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            storage.enumerateAttribute(.markdownCopyAs, in: clipped, options: []) { value, part, _ in
                if let replacement = value as? String {
                    for _ in 0..<part.length { out += replacement }
                } else {
                    var words = storage.mutableString.substring(with: part)
                    words = words.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{00A0}", with: " ")
                        .replacingOccurrences(of: "\u{2011}", with: "-").replacingOccurrences(of: "\u{2028}", with: "\n")
                        .replacingOccurrences(of: "\u{200B}", with: "")
                    out += words
                }
            }
            if ranges.count > 1 { out += "\n" }
        }
        return out
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        return pboard.setString(plainText(selectedRanges.map(\.rangeValue)), forType: .string)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        pboard.declareTypes([.string], owner: nil)
        return writeSelection(to: pboard, type: .string)
    }
}

// MARK: - code colours

/// Fenced code in the Preview, coloured by the editor's own syntax engine by its language. The engine is the main
/// thread's, so this works there in slices of a few milliseconds, a line at a time (a block of thousands of lines is
/// many slices, never one long stop); colours are the layout manager's (no change to the text), and a block's colours
/// are kept by its language and text, so a redraw colours it at once.
@MainActor
final class ReadingCodeColours {
    static var cache: [String: [(NSRange, NSColor)]] = [:]
    static let cacheLimit = 400

    private var runs: [MarkdownCodeRun]
    private weak var layout: NSLayoutManager?
    private var scheduled = false
    /// The first block's colouring so far, when a slice ended inside it.
    private struct Progress {
        var made: [(NSRange, NSColor)] = []
        var state: ShikiGrammarState?
        var line = 0
        var offset = 0
    }
    private var progress: Progress?
    var finished: Bool { runs.isEmpty }

    init(runs: [MarkdownCodeRun], layout: NSLayoutManager) {
        self.runs = runs
        self.layout = layout
    }

    /// Colours blocks in order until `budget` is spent; the rest on the next turns of the run loop.
    func run(budget: TimeInterval) {
        let deadline = Date().addingTimeInterval(budget)
        while let next = runs.first, let layout {
            if colour(next, in: layout, until: deadline) { runs.removeFirst() }
            if Date() > deadline { break }
        }
        guard !runs.isEmpty, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.run(budget: 0.008)
        }
    }

    func cancel() {
        runs = []
        progress = nil
    }

    /// Colours `run` until `deadline`, a line at a time: true when the block is done, false when the deadline came
    /// first (the next slice goes on from that line).
    private func colour(_ run: MarkdownCodeRun, in layout: NSLayoutManager, until deadline: Date) -> Bool {
        guard let storage = layout.textStorage else { progress = nil; return true }
        let key = run.language + "\u{0}" + run.lines.joined(separator: "\n")
        if let known = Self.cache[key] {
            progress = nil
            apply(known, of: run, in: layout, storage: storage)
            return true
        }
        guard let engine = SyntaxEngine.shared, let language = engine.language(run.language.lowercased()) else {
            progress = nil
            return true
        }
        var work = progress ?? Progress()
        while work.line < run.lines.count {
            let line = run.lines[work.line]
            guard let result = engine.tokenize(line: line, language: language, after: work.state) else { work.line = run.lines.count; break }
            for token in result.tokens {
                let length = (token.content as NSString).length
                guard length > 0, let color = engine.color(token.color) else { continue }
                work.made.append((NSRange(location: work.offset + token.offset, length: length), color))
                // On at once: the line is coloured as soon as it is read.
                let target = NSRange(location: run.starts[work.line] + token.offset, length: length)
                if NSMaxRange(target) <= storage.length { layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: target) }
            }
            work.state = result.state
            work.offset += (line as NSString).length + 1
            work.line += 1
            if work.line < run.lines.count, Date() > deadline {
                progress = work
                return false
            }
        }
        progress = nil
        if Self.cache.count > Self.cacheLimit { Self.cache.removeAll() }
        Self.cache[key] = work.made
        return true
    }

    private func apply(_ colours: [(NSRange, NSColor)], of run: MarkdownCodeRun, in layout: NSLayoutManager, storage: NSTextStorage) {
        // Each line's offset in the text, from the block's first line.
        guard !run.starts.isEmpty else { return }
        var lineOffset = 0
        var lineIndex = 0
        for (range, color) in colours {
            while lineIndex + 1 < run.lines.count, range.location >= lineOffset + (run.lines[lineIndex] as NSString).length + 1 {
                lineOffset += (run.lines[lineIndex] as NSString).length + 1
                lineIndex += 1
            }
            let start = run.starts[lineIndex] + range.location - lineOffset
            let target = NSRange(location: start, length: range.length)
            guard NSMaxRange(target) <= storage.length else { continue }
            layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: target)
        }
    }
}
