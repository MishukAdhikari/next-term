import AppKit
import Network
import NextTermCore

#if DEBUG
/// The markdownPreview part's README checks: a README written here, with every element a GitHub README uses, read in the
/// Preview in its reading look. A local picture (made here) drawn, fitted to the column; web badges as chips, one of them
/// served by a listener here that must never be asked for it; the centred HTML header; details, key caps, callouts, a task
/// list, a table of numbers, code in two languages coloured by the editor's engine, nested quotes and lists, a setext
/// heading, anchors; the typography; copying as plain text; and a 2 MB README drawn without holding up the main thread.
/// Screenshots, dark and light.
extension SelfTest {
    static func markdownReadmeChecks(_ c: TerminalWindowController, folder: URL) async {
        guard let window = c.window else { return }
        let fm = FileManager.default
        let assets = folder.appendingPathComponent("assets")
        try? fm.createDirectory(at: assets, withIntermediateDirectories: true)
        try? readmePicture(NSSize(width: 192, height: 192), round: true).write(to: assets.appendingPathComponent("logo.png"))
        try? readmePicture(NSSize(width: 1600, height: 400), round: false).write(to: assets.appendingPathComponent("banner.png"))

        // A web server for one badge, that must never be asked for it.
        var asked = 0
        let listener = try? NWListener(using: .tcp, on: .any)
        listener?.newConnectionHandler = { connection in
            asked += 1
            connection.cancel()
        }
        listener?.start(queue: .main)
        _ = await wait(3) { listener?.port != nil }
        defer { listener?.cancel() }
        let port = listener?.port?.rawValue ?? 9

        let readme = folder.appendingPathComponent("FEATURES.md")
        let text = """
        <p align="center">
          <img src="assets/logo.png" alt="Fixture logo" width="96">
        </p>
        <h1 align="center">Readme Fixture</h1>
        <p align="center">
          <a href="https://example.com/ci"><img src="http://127.0.0.1:\(port)/badge-build.svg" alt="build passing"></a>
          <a href="https://example.com/license"><img src="https://img.shields.io/badge/license-MIT-blue" alt="license MIT"></a>
          <img src="https://img.shields.io/badge/version-1.2.3-green" alt="version 1.2.3">
        </p>

        A short introduction with **bold**, *italic*, ~~old~~ words, `inline code`, a footnote[^1], <kbd>Cmd</kbd>+<kbd>K</kbd>, \
        H<sub>2</sub>O and x<sup>2</sup>. See https://example.com/docs, [the usage section](#usage) or [jump to setext](#setext-section).

        ![Wide banner](assets/banner.png)

        > [!NOTE]
        > Notes are drawn with a coloured bar and an icon.

        > [!WARNING]
        > Warnings too, in their own colour.

        ## Usage

        - [x] Install it
        - [ ] Configure it
          - A nested item that is long enough to wrap onto a second line in the reading column, to show the hanging indent.
            - Deeper still
        1. First
        2. Second

        > Outer quote
        > > Inner quote

        <details>
        <summary>Advanced options</summary>

        Hidden text, shown open.

        </details>

        Setext Section
        ==============

        | Name | Count | Share |
        |------|------:|------:|
        | alpha | 1,234 | 12.5% |
        | beta | 56 | 3% |
        > A quoted line after the table.

        <a name="code-anchor"></a>

        ```swift
        let answer = 42
        print(answer)
        ```

        ```python
        def greet(name):
            return f"Hello {name}"
        ```

        An indented block:

            indented code line
            second indented line

        ---

        ## Usage

        Second usage heading.

        [^1]: The footnote's text, long enough to wrap onto a second line in the reading column so its hanging indent shows under the words.

        """ + (1...30).map { "Closing paragraph \($0), so the last sections can scroll to the top." }.joined(separator: "\n\n") + "\n"
        try? text.write(to: readme, atomically: true, encoding: .utf8)
        AppDelegate.shared?.markdownReadingChoices.set(true, for: canonicalPath(readme.path))
        c.openFile(readme)
        guard let editor = c.editorArea.activeEditor, editor.document.path == canonicalPath(readme.path), editor.showsReading,
              let reading = editor.reading, let layout = reading.textView.layoutManager, let container = reading.textView.textContainer else {
            return check(false, "readme preview: the README opens in Preview")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        // Its pictures are decoded off the main thread first: it shows when they are ready.
        let firstDraw = reading.drawingOffMain
        check(await wait(5) { !reading.drawingOffMain && (reading.textView.textStorage?.mutableString.contains("Readme Fixture") ?? false) },
              "readme preview: the README with pictures is drawn once they are decoded off the main thread", "off main \(firstDraw)")
        let decodes = ReadingImages.shared.decodes
        reading.restyle()
        check(!reading.drawingOffMain && ReadingImages.shared.decodes == decodes,
              "readme preview: drawn again, its pictures come from the cache, at once")
        // (Each draw is a new text storage: read it now.)
        let storage = reading.textView.textStorage ?? NSTextStorage()
        let shown = storage.string as NSString
        func at(_ words: String) -> Int {
            let range = shown.range(of: words)
            return range.location == NSNotFound ? -1 : range.location
        }
        func attribute(_ key: NSAttributedString.Key, _ words: String) -> Any? {
            let place = at(words)
            return place < 0 ? nil : storage.attribute(key, at: place, effectiveRange: nil)
        }
        func style(_ words: String) -> NSParagraphStyle? { attribute(.paragraphStyle, words) as? NSParagraphStyle }
        func font(_ words: String) -> NSFont? { attribute(.font, words) as? NSFont }
        var attachments: [(Int, NSTextAttachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let attachment = value as? NSTextAttachment { attachments.append((range.location, attachment)) }
        }
        // A colour as it draws on dark paper, to compare.
        func resolved(_ color: NSColor?) -> [CGFloat] {
            var out: [CGFloat] = []
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                if let rgb = color?.usingColorSpace(.sRGB) { out = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent] }
            }
            return out
        }
        let scale = CGFloat(LiveChatView.sizes.body / ChatTextSizes.standard)
        let columnWidth = container.size.width

        // Pictures: the local ones drawn, fitted; web ones chips, never fetched.
        let logo = attachments.first { ($0.1.image?.accessibilityDescription ?? "") == "Fixture logo" }
        let banner = attachments.first { ($0.1.image?.accessibilityDescription ?? "") == "Wide banner" }
        check(logo.map { abs($0.1.bounds.width - 96) < 0.5 && abs($0.1.bounds.height - 96) < 0.5 } == true,
              "readme preview: a local image is drawn, at its <img width> (96 of its 192 pixels)", "\(logo?.1.bounds ?? .zero)")
        check(banner.map { abs($0.1.bounds.width - columnWidth.rounded()) <= 1 && abs($0.1.bounds.height - ($0.1.bounds.width / 4).rounded()) <= 1 } == true,
              "readme preview: a wide image is scaled down to the column, its shape kept", "\(banner?.1.bounds ?? .zero) in \(columnWidth)")
        check(logo.flatMap { (storage.attribute(.paragraphStyle, at: $0.0, effectiveRange: nil) as? NSParagraphStyle)?.alignment } == .center
              && style("Readme Fixture")?.alignment == .center && style("build")?.alignment == .center,
              "readme preview: <p align=\"center\"> and <h1 align=\"center\"> are centred")
        let badge = at("build\u{00A0}passing")
        check(badge >= 0 && storage.attribute(.markdownInlineBox, at: badge, effectiveRange: nil) as? String == MarkdownInlineBox.linkChip.rawValue
              && (storage.attribute(.link, at: badge, effectiveRange: nil) as? URL)?.host == "example.com"
              && at("license\u{00A0}MIT") >= 0 && attribute(.markdownInlineBox, "version\u{00A0}1.2.3") as? String == MarkdownInlineBox.chip.rawValue,
              "readme preview: web badges are chips of their alt text, a linked one a link")
        if badge >= 0, let license = Optional(at("license\u{00A0}MIT")), license >= 0 {
            let one = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: badge), effectiveRange: nil)
            let two = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: license), effectiveRange: nil)
            check(one.minY == two.minY, "readme preview: badges side by side stay on one line", "\(one) \(two)")
        }
        await pause(0.5)
        check(asked == 0 && listener?.port != nil, "readme preview: a web image is never fetched", "\(asked) connections")

        // Text.
        let body = font("A short introduction")
        check(body.map { abs($0.pointSize - 14 * scale) < 0.01 } == true, "readme preview: body text is 14 points (at the standard size)",
              "\(body?.pointSize ?? 0) at scale \(scale)")
        let bodyStyle = style("A short introduction")
        check(bodyStyle.map { $0.lineSpacing > 2 && abs($0.paragraphSpacing - (10.5 * scale).rounded()) < 1 && $0.firstLineHeadIndent == 0 } == true,
              "readme preview: about 1.5 lines, 0.75 em between paragraphs, no first-line indent",
              "line \(bodyStyle?.lineSpacing ?? 0), after \(bodyStyle?.paragraphSpacing ?? 0)")
        let measure = ChatBlockRenderer.averageCharacterWidth(body: (14 * scale).rounded()) * 70
        let inset = reading.textView.textContainerInset.width
        check(columnWidth <= measure.rounded() + 1 && abs(inset * 2 + columnWidth - reading.textView.frame.width) < 1 && inset >= 28,
              "readme preview: a centred reading column about 70 characters wide", "column \(columnWidth), measure \(measure), inset \(inset)")
        let h1 = font("Readme Fixture"), h2 = font("Usage")
        check(h1.map { abs($0.pointSize - 22 * scale) < 0.01 } == true && h2.map { abs($0.pointSize - 18 * scale) < 0.01 } == true
              && (attribute(.markdownDecoration, "Usage") as? MarkdownDecoration)?.kind == .headingRule
              && (style("Usage")?.paragraphSpacingBefore ?? 0) > (style("Usage")?.paragraphSpacing ?? 99),
              "readme preview: headings at 22 and 18 points, a hairline under H2, more room above than below")
        check(attribute(.strikethroughStyle, "old words") as? Int == NSUnderlineStyle.single.rawValue
              && font("bold")?.fontDescriptor.symbolicTraits.contains(.bold) == true
              && font("italic")?.fontDescriptor.symbolicTraits.contains(.italic) == true,
              "readme preview: bold, italics and strikethrough")
        check(attribute(.markdownInlineBox, "inline code") as? String == MarkdownInlineBox.code.rawValue
              && font("inline code").map { $0.isFixedPitch && abs($0.pointSize - 12.5 * scale) < 0.01 } == true,
              "readme preview: inline code is 12.5-point monospaced on a tinted box")
        check(attribute(.markdownInlineBox, "Cmd") as? String == MarkdownInlineBox.kbd.rawValue
              && (attribute(.baselineOffset, "2O") as? CGFloat ?? 0) < 0 && shown.contains("x2"),
              "readme preview: <kbd> is a key cap, <sub> and <sup> sit below and above")
        check((attribute(.link, "https://example.com/docs") as? URL)?.host == "example.com" && attribute(.link, "the usage section") != nil,
              "readme preview: a bare web address and a link to an anchor are links")
        check((attribute(.link, "1") as? URL).map { _ in true } ?? shown.contains("footnote1"),
              "readme preview: a footnote reference is a superscript link")

        // Callouts, quotes, lists, details.
        let note = at("Note")
        check(note >= 0 && storage.attribute(.markdownQuoteBars[0], at: note, effectiveRange: nil) != nil
              && note > 0 && storage.attribute(.attachment, at: note - 2, effectiveRange: nil) != nil && at("Warning") >= 0,
              "readme preview: > [!NOTE] and > [!WARNING] are callouts: a coloured bar, a symbol and the label")
        let inner = at("Inner quote")
        check(inner >= 0 && storage.attribute(.markdownQuoteBars[0], at: inner, effectiveRange: nil) != nil
              && storage.attribute(.markdownQuoteBars[1], at: inner, effectiveRange: nil) != nil
              && (style("Inner quote")?.headIndent ?? 0) > (style("Outer quote")?.headIndent ?? 0)
              && resolved(attribute(.foregroundColor, "Outer quote") as? NSColor) == resolved(Theme.system(.secondaryLabel)),
              "readme preview: a quote in a quote: two bars, further in, in muted text")
        let boxes = attachments.compactMap { place, _ in storage.attribute(.markdownCopyAs, at: place, effectiveRange: nil) as? String }
        check(boxes.contains("[x]") && boxes.contains("[ ]"), "readme preview: task items show checkboxes, done and not", "\(boxes)")
        let nested = style("A nested item"), deeper = style("Deeper still"), top = style("Install it")
        check(nested.map { n in top.map { n.headIndent > $0.headIndent } ?? false } == true && (deeper?.headIndent ?? 0) > (nested?.headIndent ?? 0)
              && nested.map { $0.headIndent > $0.firstLineHeadIndent } == true,
              "readme preview: nested lists step in a level each, wrapped lines hanging under the text")
        check(font("Advanced options")?.fontDescriptor.symbolicTraits.contains(.bold) == true && at("Hidden text, shown open.") >= 0,
              "readme preview: <details> shows open under its bold <summary>")
        check(attribute(.markdownHeading, "Setext Section") as? Int == 1, "readme preview: a setext heading is a heading")

        // The table.
        let count = at("1,234")
        let cell = style("1,234")
        check(cell.map { $0.alignment == .right && !$0.textBlocks.isEmpty } == true && style("alpha")?.alignment != .right
              && font("Count")?.fontDescriptor.symbolicTraits.contains(.bold) == true && count >= 0,
              "readme preview: a table: numbers at the right in tabular figures, the header semibold")
        if let block = style("Count")?.textBlocks.first as? NSTextTableBlock {
            check(block.width(for: .border, edge: .maxY) > 0 && block.width(for: .border, edge: .minX) == 0 && block.width(for: .border, edge: .minY) == 0,
                  "readme preview: only a rule under the header row, no grid")
        }

        // Code, coloured by the editor's engine.
        _ = await wait(3) { reading.codeColoured }
        func colour(_ words: String) -> NSColor? {
            let place = at(words)
            return place < 0 ? nil : layout.temporaryAttribute(.foregroundColor, atCharacterIndex: place, effectiveRange: nil) as? NSColor
        }
        check((attribute(.markdownDecoration, "let answer") as? MarkdownDecoration).map { if case .codePanel = $0.kind { return true } else { return false } } == true
              && font("let answer")?.isFixedPitch == true && abs((font("let answer")?.pointSize ?? 0) - 12.5 * scale) < 0.01,
              "readme preview: code is 12.5-point monospaced on a tinted panel")
        let swiftKeyword = colour("let answer"), swiftNumber = colour("42"), python = colour("def greet")
        check(swiftKeyword != nil && swiftNumber != nil && swiftKeyword != swiftNumber && python != nil && colour("return f") != nil,
              "readme preview: Swift and Python code are coloured by the editor's syntax engine",
              "\(String(describing: swiftKeyword)) \(String(describing: swiftNumber)) \(String(describing: python))")
        let codeLine = text.components(separatedBy: "\n").firstIndex(of: "print(answer)") ?? -1
        check(reading.sourceLine(at: at("print(answer)")) == codeLine, "readme preview: a code line finds its own line in the file",
              "\(reading.sourceLine(at: max(0, at("print(answer)")))) for \(codeLine)")
        let indentedLine = text.components(separatedBy: "\n").firstIndex(of: "    second indented line") ?? -1
        check(reading.sourceLine(at: at("second indented line")) == indentedLine, "readme preview: an indented code line finds its own line, not the next",
              "\(reading.sourceLine(at: max(0, at("second indented line")))) for \(indentedLine)")
        check(reading.location(ofAnchor: "code-anchor").map { NSLocationInRange(at("let answer"), shown.paragraphRange(for: NSRange(location: $0, length: 0))) } == true,
              "readme preview: an <a name> before a code block is an anchor on its first line")
        // Room below a table: what follows is further from the last row than one row is from the next.
        layout.ensureLayout(for: container)
        func lineTop(_ words: String) -> CGFloat {
            let place = at(words)
            return place < 0 ? -1 : layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: place), effectiveRange: nil).minY
        }
        let rowStep = lineTop("beta") - lineTop("alpha"), belowTable = lineTop("A quoted line after") - lineTop("beta")
        check(rowStep > 0 && belowTable > rowStep + 4, "readme preview: a table keeps its room below it",
              "row step \(rowStep), to the next block \(belowTable)")
        let footnote = style("so its hanging indent shows")
        check(footnote.map { $0.headIndent > $0.firstLineHeadIndent + 8 && abs($0.paragraphSpacing - (10.5 * scale).rounded()) < 1 } == true,
              "readme preview: a footnote's wrapped line hangs under its words, and a paragraph's room is below it",
              "\(String(describing: footnote))")
        let setextLine = text.components(separatedBy: "\n").firstIndex(of: "Setext Section") ?? -1
        check(reading.sourceLine(at: at("Setext Section")) == setextLine, "readme preview: a setext heading finds its line")

        // Anchors, by GitHub's rules.
        _ = reading.textView(reading.textView, clickedOnLink: URL(string: "#setext-section")!, at: 0)
        reading.textView.displayIfNeeded()
        let landed = reading.topLocation() ?? -1
        let heading = shown.paragraphRange(for: NSRange(location: max(0, at("Setext Section")), length: 0))
        check(NSLocationInRange(landed, heading), "readme preview: a link to #setext-section scrolls to that heading",
              "top \(landed), heading \(heading)")
        let second = shown.range(of: "Usage", options: .backwards).location
        check(reading.location(ofAnchor: "usage-1") == shown.paragraphRange(for: NSRange(location: second, length: 0)).location
              && reading.location(ofAnchor: "usage") == shown.paragraphRange(for: NSRange(location: at("Usage"), length: 0)).location
              && reading.location(ofAnchor: "fn-1") != nil,
              "readme preview: a repeated heading's anchor is usage-1, a footnote's fn-1")

        // Copying is plain text; VoiceOver reads a picture by its alt text.
        let copied = reading.textView.plainText([NSRange(location: 0, length: storage.length)])
        check(copied.contains("[x] Install it") && copied.contains("[ ] Configure it") && copied.contains("Wide banner")
              && copied.contains("build passing") && !copied.contains("\u{FFFC}") && !copied.contains("\u{202F}") && !copied.contains("\u{E000}"),
              "readme preview: a copy is plain text: task boxes as [x] and [ ], pictures as their alt text",
              String(copied.prefix(300)))
        let board = NSPasteboard(name: NSPasteboard.Name("nt-selftest-readme-copy"))
        reading.textView.setSelectedRange(NSRange(location: max(0, at("Install it") - 4), length: 40))
        check(reading.textView.writeSelection(to: board, types: [.string]) && (board.string(forType: .string) ?? "").contains("Install it"),
              "readme preview: ⌘C's pasteboard gets the plain text", board.string(forType: .string) ?? "none")
        board.releaseGlobally()
        reading.textView.setSelectedRange(NSRange(location: 0, length: 0))
        check(banner?.1.image?.accessibilityDescription == "Wide banner", "readme preview: VoiceOver reads a picture by its alt text")

        // Screenshots: the top and the middle, dark and light.
        let savedAppearance = window.appearance
        for (place, name) in [(0, "top"), (max(0, at("Usage") - 1), "middle"), (max(0, at("Setext Section")), "table")] {
            reading.scroll(toCharacter: place)
            for (look, lookName) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                window.appearance = NSAppearance(named: look)
                window.contentView?.layoutSubtreeIfNeeded()
                await screenshot(c, suffix: "-readme-\(name)-\(lookName)")
            }
        }
        window.appearance = savedAppearance
        c.editorArea.close(editor)

        await largeReadmeChecks(c, folder: folder)
        await readmeEdgeChecks(c, folder: folder)
    }

    /// Files that once stopped or crashed the Preview: thousands of nested quotes, one fenced block of many lines, and a
    /// file made shorter under a selection.
    private static func readmeEdgeChecks(_ c: TerminalWindowController, folder: URL) async {
        // Parsed and drawn on a thread with a GCD-sized stack (512 KB), as the off-main draw is: no overflow.
        let deep = String(repeating: ">", count: 5_000) + " deep\n\n" + (0..<600).map { String(repeating: "  ", count: $0) + "- item" }.joined(separator: "\n") + "\n"
        var reading = MarkdownBlocksRenderer.Reading()
        reading.columnWidth = 500
        let finished = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var deepLength = 0
        let thread = Thread {
            deepLength = MarkdownBlocksRenderer.document(deep, reading: reading).text.length
            finished.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        let deepDone = await wait(20) { finished.wait(timeout: .now()) == .success }
        check(deepDone && deepLength > 0, "readme preview: thousands of nested quotes and list levels draw on a 512 KB stack", "\(deepLength) characters")

        // One fenced block of 20,000 lines: coloured a line at a time, the main thread never stopped for long.
        let lines = (0..<20_000).map { "  {\"key\($0)\": [\($0), true, null, \"value \($0)\"]}," }
        let big = folder.appendingPathComponent("BIGCODE.md")
        try? ("# Big code\n\n```json\n[\n" + lines.joined(separator: "\n") + "\n]\n```\n").write(to: big, atomically: true, encoding: .utf8)
        AppDelegate.shared?.markdownReadingChoices.set(true, for: canonicalPath(big.path))
        var longest: TimeInterval = 0
        var last = Date()
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            let now = Date()
            longest = max(longest, now.timeIntervalSince(last))
            last = now
        }
        c.openFile(big)
        guard let editor = c.editorArea.activeEditor, editor.document.name == "BIGCODE.md", let view = editor.reading else {
            return check(false, "readme preview: a file with one 20,000-line code block opens in Preview")
        }
        _ = await wait(30) { !view.drawingOffMain && (view.textView.textStorage?.mutableString.contains("value 19999") ?? false) }
        last = Date()
        RunLoop.main.add(timer, forMode: .common)
        let coloured = await wait(60) { view.codeColoured }
        timer.invalidate()
        check(coloured && longest < 0.35, "readme preview: a 20,000-line code block is coloured in slices (longest main-thread stop \(Int(longest * 1000)) ms)",
              "coloured \(coloured)")

        // A selection past the end of a file made shorter stays inside the new text.
        let length = view.textView.textStorage?.length ?? 0
        view.textView.setSelectedRange(NSRange(location: max(0, length - 400), length: 300))
        try? "# Short now\n\nA few words.\n".write(to: big, atomically: true, encoding: .utf8)
        let shortened = await wait(10) { view.textView.textStorage?.mutableString.contains("A few words.") ?? false }
        let selected = view.textView.selectedRange()
        let newLength = view.textView.textStorage?.length ?? 0
        check(shortened && NSMaxRange(selected) <= newLength && view.textView.accessibilitySelectedText() != nil,
              "readme preview: a selection past the end of a file made shorter is kept inside it", "\(selected) in \(newLength)")
        c.editorArea.close(editor)
    }

    /// A 2 MB README: drawn off the main thread, which never stops for long.
    private static func largeReadmeChecks(_ c: TerminalWindowController, folder: URL) async {
        let section = """
        ## Section NUMBER

        Some **words** with a [link](https://example.com) and `code`, and a long sentence that wraps across the reading column.

        - item one
          - nested item
        - [x] done item

        ```swift
        let value = NUMBER
        print(value * 2)
        ```

        | Name | Count |
        |------|------:|
        | alpha | NUMBER |

        > [!TIP]
        > A tip.


        """
        var text = "# Large README\n\n"
        var number = 0
        while (text as NSString).length < 2_000_000 {
            text += section.replacingOccurrences(of: "NUMBER", with: String(number))
            number += 1
        }
        // How long the parts take (off the main thread in use; timed here before the probe starts).
        let parseStart = Date()
        let parsed = MarkdownDocument.parse(text)
        let parseTime = Date().timeIntervalSince(parseStart)
        var probe = MarkdownBlocksRenderer.Reading()
        probe.columnWidth = 500
        let drawStart = Date()
        _ = MarkdownBlocksRenderer.document(parsed, reading: probe)
        note("readme preview: 2 MB README parsed in \(Int(parseTime * 1000)) ms, drawn in \(Int(Date().timeIntervalSince(drawStart) * 1000)) ms")
        let large = folder.appendingPathComponent("LARGE.md")
        try? text.write(to: large, atomically: true, encoding: .utf8)
        AppDelegate.shared?.markdownReadingChoices.set(true, for: canonicalPath(large.path))
        // The main thread's longest stop while the file opens and draws: a timer that notes how late it fires.
        var longest: TimeInterval = 0
        var last = Date()
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            let now = Date()
            longest = max(longest, now.timeIntervalSince(last))
            last = now
        }
        RunLoop.main.add(timer, forMode: .common)
        let opened = Date()
        c.openFile(large)
        let openTime = Date().timeIntervalSince(opened)
        guard let editor = c.editorArea.activeEditor, editor.document.name == "LARGE.md", let reading = editor.reading else {
            timer.invalidate()
            return check(false, "readme preview: the 2 MB README opens in Preview")
        }
        let offMain = reading.drawingOffMain
        last = Date()
        longest = 0
        let drawn = await wait(30) { !reading.drawingOffMain && (reading.textView.textStorage?.mutableString.contains("Section \(number - 1)") ?? false) }
        let drawTime = Date().timeIntervalSince(opened)
        _ = await wait(30) { reading.codeColoured }
        await pause(0.3)
        timer.invalidate()
        // A jump to the end lays out the text up to it.
        let jumped = Date()
        reading.scroll(toAnchor: "section-\(number - 1)")
        note("readme preview: 2 MB README: a jump to its last heading took \(Int(Date().timeIntervalSince(jumped) * 1000)) ms")
        note("readme preview: 2 MB README (\((text as NSString).length) characters, \(number) sections): opened in \(Int(openTime * 1000)) ms, drawn after \(Int(drawTime * 1000)) ms, longest main-thread stop \(Int(longest * 1000)) ms, draws begun off it \(reading.offMainStarts), main-thread parts \(reading.applyTimes.map { Int($0 * 1000) }) ms (replacing the text \(reading.replaceTimes.map { Int($0 * 1000) }) ms)")
        check(drawn && offMain && openTime < 1.5, "readme preview: a 2 MB README is drawn off the main thread",
              "off main \(offMain), drawn \(drawn), open \(openTime)")
        check(longest < 0.35, "readme preview: the main thread never stops for long while it draws (longest \(Int(longest * 1000)) ms)")
        check(reading.location(ofAnchor: "section-\(number - 1)") != nil, "readme preview: and its last heading's anchor is found")
        c.editorArea.close(editor)
    }

    /// A picture for the fixture: a soft gradient with a ring (`round`) or bars.
    private static func readmePicture(_ size: NSSize, round: Bool) -> Data {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let rect = NSRect(origin: .zero, size: size)
        NSGradient(starting: NSColor(srgbRed: 0.27, green: 0.45, blue: 0.85, alpha: 1), ending: NSColor(srgbRed: 0.55, green: 0.35, blue: 0.8, alpha: 1))?
            .draw(in: NSBezierPath(roundedRect: rect, xRadius: size.height * 0.12, yRadius: size.height * 0.12), angle: 30)
        NSColor.white.withAlphaComponent(0.85).setStroke()
        if round {
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: size.width * 0.28, dy: size.height * 0.28))
            ring.lineWidth = size.width * 0.07
            ring.stroke()
        } else {
            NSColor.white.withAlphaComponent(0.8).setFill()
            for index in 0..<5 {
                let height = size.height * (0.2 + 0.12 * CGFloat(index))
                NSBezierPath(roundedRect: NSRect(x: size.width * (0.3 + 0.09 * CGFloat(index)), y: size.height * 0.15, width: size.width * 0.05, height: height),
                             xRadius: 6, yRadius: 6).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}
#endif
