import AppKit
import NextTermCore

extension NSAttributedString.Key {
    /// A chat transcript's tinted panel or bar behind a run of paragraphs (`ChatPanel`), drawn by the transcript's text
    /// view under the text.
    static let chatPanel = NSAttributedString.Key("NextTermChatPanel")
    /// The agent's accent beside one of its messages (plan 050 U31): a thin rule in its mark's colour (an NSColor), drawn
    /// by the transcript's text view in the margin before the text. The text keeps its own colours.
    static let chatAccent = NSAttributedString.Key("NextTermChatAccent")
}

/// One panel behind a run of a chat transcript's text: the user's prompt, a code block, a tool's output, a quote's bar,
/// or the hairline after a turn's closing line. Each block makes its own, so two panels side by side stay two.
final class ChatPanel: NSObject {
    enum Kind {
        case prompt, code, detail, quote, rule
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
    }
}

/// What a click in a chat transcript asks for: links on Next Term's own `nextterm-chat:` scheme, which open nothing
/// outside the app.
enum ChatLink: Equatable {
    /// Unfold or fold a tool's output or a thought.
    case toggle(String)
    /// Show a file change in the editor.
    case diff(String)
    /// Draw a tool's whole output, past the first 400 lines.
    case showAll(String)
    /// Continue the conversation in a terminal tab (the handoff, plan 037 U8), or see there what the chat leaves out.
    case openInTerminal
    /// Read the part of the transcript before where the chat started (plan 050 R10).
    case loadEarlier
    /// Open a block's picture in Quick Look (plan 050 R14): the block's id and which of its pictures.
    case image(String, Int)

    static let scheme = "nextterm-chat"

    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        switch self {
        case .toggle(let id): parts.path = "toggle"; parts.queryItems = [URLQueryItem(name: "id", value: id)]
        case .diff(let id): parts.path = "diff"; parts.queryItems = [URLQueryItem(name: "id", value: id)]
        case .showAll(let id): parts.path = "all"; parts.queryItems = [URLQueryItem(name: "id", value: id)]
        case .openInTerminal: parts.path = "terminal"
        case .loadEarlier: parts.path = "earlier"
        case .image(let id, let index):
            parts.path = "image"
            parts.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "n", value: String(index))]
        }
        return parts.url ?? URL(fileURLWithPath: "/")
    }

    init?(_ link: Any) {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        guard let url, url.scheme == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let id = parts.queryItems?.first { $0.name == "id" }?.value
        switch (parts.path, id) {
        case ("toggle", let id?): self = .toggle(id)
        case ("diff", let id?): self = .diff(id)
        case ("all", let id?): self = .showAll(id)
        case ("terminal", _): self = .openInTerminal
        case ("earlier", _): self = .loadEarlier
        case ("image", let id?):
            guard let index = parts.queryItems?.first(where: { $0.name == "n" })?.value.flatMap({ Int($0) }) else { return nil }
            self = .image(id, index)
        default: return nil
        }
    }
}

/// A streaming message's stable paragraphs as drawn, by block id: the renderer's, so a new renderer (another text
/// size) starts without them.
final class StreamedRuns {
    var runs: [String: (markdown: String, text: NSAttributedString)] = [:]
}

/// A chat transcript's blocks as attributed text (plan 037 KTD15): the user's prompts on a quiet tinted panel, the
/// agent's Markdown full width, thinking folded to one row, tools as compact rows with a status symbol, file changes
/// with their counts and Open Diff, the plan as a checklist, answers, notes and closing lines in secondary text. Each
/// block ends in a line break. Sizes follow the editor's (`ChatTextSizes`); every colour is semantic.
struct ChatBlockRenderer {
    let sizes: ChatTextSizes
    /// A tool title longer than this (in characters) is shown whole above its unfolded output.
    static let wholeCommandAfter = 60
    /// Tools whose whole output is drawn, past the cap.
    var showAll: Set<String> = []
    /// The handoff exists for this chat (Claude Code or Codex): a terminal-only note links to it.
    var offersTerminal = false
    /// Where prose stops, from the column's leading edge (plan 050 KTD3): about 90 average characters of the body font
    /// (`proseMeasure`), or nil when the column is no wider than that. Messages and prompts take it; code, output,
    /// paths, tables and rows keep the whole width.
    var proseCap: CGFloat?
    /// The agent the chat is with (plan 050 U31): its messages carry its accent. Nil draws none.
    var agent: AgentIdentity?
    /// A streaming message's paragraphs drawn already, by its block id (plan 050 KTD8).
    let streamed = StreamedRuns()
    /// Messages are a whole Markdown file read in the editor's Preview: links to files and anchors kept, images dimmed.
    var readsDocument = false

    /// Each prose line's height, as a multiple of the font's own: about 134% of the size for the system font, inside
    /// Practical Typography's 120–145%.
    static let proseLineHeight: CGFloat = 1.12

    /// The body font's average character, spaces included, measured on ordinary English prose.
    static func averageCharacterWidth(body: CGFloat) -> CGFloat {
        if let known = averageWidths[body] { return known }
        let sample = "The agent read the files, ran the tests and wrote a short note on what it changed and why it did so."
        let width = NSAttributedString(string: sample, attributes: [.font: NSFont.systemFont(ofSize: body)]).size().width
        let average = width / CGFloat(sample.count)
        averageWidths[body] = average
        return average
    }

    /// By body size; read and written on the main thread only, where chats are drawn.
    nonisolated(unsafe) private static var averageWidths: [CGFloat: CGFloat] = [:]

    /// The prose measure for these sizes: 90 average characters of the body font (ChatColumn).
    var proseMeasure: CGFloat {
        CGFloat(ChatColumn.proseMeasure(averageCharacterWidth: Double(Self.averageCharacterWidth(body: body))))
    }

    /// The one separator between a line's parts, " · ", its spaces kerned a little wider for room (plan 050 R36).
    static func separator(_ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let text = NSMutableAttributedString(string: ChatUsageLine.separator, attributes: attributes)
        let size = (attributes[.font] as? NSFont)?.pointSize ?? 12
        text.addAttribute(.kern, value: (size * 0.15).rounded(), range: NSRange(location: 0, length: 1))
        text.addAttribute(.kern, value: (size * 0.15).rounded(), range: NSRange(location: 2, length: 1))
        return text
    }

    /// Room between two parts of a row: one space, kerned to about two and a half (never a run of spaces).
    static func gap(_ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let size = (attributes[.font] as? NSFont)?.pointSize ?? 12
        var spaced = attributes
        spaced[.kern] = (size * 0.45).rounded()
        return NSAttributedString(string: " ", attributes: spaced)
    }


    private var body: CGFloat { CGFloat(sizes.body) }
    private var secondary: CGFloat { CGFloat(sizes.secondary) }
    private var mono: CGFloat { CGFloat(sizes.monospaced) }

    /// The space a block keeps above itself, by what comes before it.
    func gap(_ block: ChatBlock, after previous: ChatBlock?) -> CGFloat {
        guard let previous else { return 2 }
        let before = Spacing(previous)
        switch block.content {
        case .prompt: return 26
        case .message: return before == .prompt ? 20 : (before == .row ? 10 : 8)
        case .turnEnded: return 12
        case .plan: return 12
        case .note: return before == .row || before == .note ? 4 : 10
        case .quiet, .marker: return before == .row || before == .note ? 4 : 10
        default:
            if Spacing(block) == .row { return before == .row ? 4 : (before == .prompt ? 18 : 10) }
            return 8
        }
    }

    /// A block's kind, for spacing: thoughts, tools, file changes and answers are all compact rows.
    private enum Spacing {
        case prompt, message, row, plan, turnEnd, note

        init(_ block: ChatBlock) {
            switch block.content {
            case .prompt: self = .prompt
            case .message: self = .message
            case .thought, .tool, .group, .change, .answered: self = .row
            case .plan: self = .plan
            case .turnEnded: self = .turnEnd
            case .note, .quiet, .marker: self = .note
            }
        }
    }

    /// Where a row's text starts after its status symbol, and where its wrapped lines line up.
    private var rowIndent: CGFloat { secondary + 8 }

    /// A row's height: one line, at about 1.45 times the row's own size (Practical Typography's 120–145%), so a run of
    /// tool rows reads as a calm list rather than a wall.
    private var rowLine: CGFloat { (max(mono, secondary) * 1.45).rounded() }

    /// A row's paragraph: no space of its own, the text after the symbol at one tab stop so every row's text starts on
    /// the same edge, whatever its symbol's width.
    private func rowParagraph(after: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = paragraph(before: 0, after: after, lineSpacing: 0)
        style.headIndent = rowIndent
        style.tabStops = [NSTextTab(textAlignment: .left, location: rowIndent)]
        style.defaultTabInterval = rowIndent
        return style
    }

    /// A compact row's paragraph: one line, cut with an ellipsis at the column's edge (the whole text is the row's
    /// tooltip, and an unfolded tool shows its whole command above the output).
    private func singleLineRow() -> NSMutableParagraphStyle {
        let style = rowParagraph()
        style.minimumLineHeight = rowLine
        style.maximumLineHeight = rowLine
        style.lineBreakMode = .byTruncatingTail
        return style
    }

    func render(_ block: ChatBlock, after previous: ChatBlock?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        switch block.content {
        case .prompt(let text): prompt(text, into: out)
        case .message(let markdown, let streaming):
            if streaming { streamingMessage(markdown, id: block.id, into: out) } else { message(markdown, into: out) }
            // The agent's rule beside its words; the user's own prompts stay neutral.
            if let agent, out.length > 0 {
                out.addAttribute(.chatAccent, value: Theme.chatMark(agent), range: NSRange(location: 0, length: out.length))
            }
        case .thought(let thought): self.thought(thought, id: block.id, into: out)
        case .tool(let tool): self.tool(tool, id: block.id, into: out)
        case .group(let group): self.group(group, id: block.id, into: out)
        case .change(let change): self.change(change, id: block.id, into: out)
        case .plan(let entries): plan(entries, into: out)
        case .answered(let action, let answer, let outcome): answered(action, answer: answer, outcome: outcome, into: out)
        case .note(let text, let tone): note(text, tone: tone, into: out)
        case .turnEnded(let words, let usage, let reason): turnEnded(words, usage: usage, reason: reason, into: out)
        case .quiet(let quiet): self.quiet(quiet, id: block.id, into: out)
        case .marker(let marker): self.marker(marker, into: out)
        }
        if !block.images.isEmpty { pictures(block, into: out) }
        if let receipt = block.receipt { self.receipt(receipt, into: out) }
        if !out.string.hasSuffix("\n") { out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: secondary)])) }
        Self.setGap(gap(block, after: previous), on: out)
        return out
    }

    // MARK: blocks

    /// A block's pictures (plan 050 R14, KTD18): one line of thumbnails under it, no taller than 48 points, each a click
    /// away from Quick Look. One not decoded yet holds its place; one that can't be is the words "[Image]". In the
    /// prompt's panel for a prompt; set in under a tool's row.
    private func pictures(_ block: ChatBlock, into out: NSMutableAttributedString) {
        if !out.string.hasSuffix("\n"), out.length > 0 { out.append(NSAttributedString(string: "\n")) }
        let font = NSFont.systemFont(ofSize: secondary)
        let style = paragraph(before: 6, after: 6, lineSpacing: 4)
        var panel: ChatPanel?
        switch block.content {
        case .prompt:
            style.paragraphSpacingBefore = 4
            style.paragraphSpacing = 0
            style.firstLineHeadIndent = 12
            style.headIndent = 12
            style.tailIndent = -12
            // The prompt's own panel, so the pictures sit inside its tint.
            panel = out.length > 0 ? out.attribute(.chatPanel, at: out.length - 1, effectiveRange: nil) as? ChatPanel : nil
        case .tool, .group:
            style.firstLineHeadIndent = rowIndent
            style.headIndent = rowIndent
        default:
            break
        }
        let line = NSMutableAttributedString()
        for (index, picture) in block.images.enumerated() {
            if index > 0 { line.append(NSAttributedString(string: "  ", attributes: [.font: font])) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .link: ChatLink.image(block.id, index).url,
                                                             .toolTip: "Click to open in Quick Look"]
            let thumbnail = ChatThumbnails.shared.thumbnail(picture)
            if thumbnail.failed {
                attributes[.foregroundColor] = Theme.chat(.dim)
                line.append(NSAttributedString(string: ACPSession.imageMarker, attributes: attributes))
                continue
            }
            let attachment = NSTextAttachment()
            let image = thumbnail.image ?? Self.placeholder
            image.accessibilityDescription = "Image"
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: font.descender, width: image.size.width, height: image.size.height)
            let run = NSMutableAttributedString(attachment: attachment)
            run.addAttributes(attributes, range: NSRange(location: 0, length: run.length))
            line.append(run)
        }
        line.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        if let panel { line.addAttribute(.chatPanel, value: panel, range: NSRange(location: 0, length: line.length)) }
        out.append(line)
    }

    /// A sent prompt's receipt (plan 050 R41): one quiet line under its panel, in from the panel's edge as its words
    /// are, in the chat's dim ink. An older one keeps its final word and recedes a point smaller rather than paler, so
    /// it still reads at WCAG's least (R35).
    private func receipt(_ receipt: ChatReceipt, into out: NSMutableAttributedString) {
        if !out.string.hasSuffix("\n"), out.length > 0 { out.append(NSAttributedString(string: "\n")) }
        // Clear of the panel's padding below the prompt's last line.
        let style = paragraph(before: 10, after: 0, lineSpacing: 0)
        style.firstLineHeadIndent = 12
        style.headIndent = 12
        let size = receipt.current ? secondary : max(secondary - 1, 9)
        out.append(NSAttributedString(string: receipt.words + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: Theme.chat(.dim), .paragraphStyle: style,
            .toolTip: receipt.current ? "What became of this message" : "What became of this message, when a newer one was sent",
        ]))
    }

    /// What holds a thumbnail's place while it decodes: its tallest, square, empty.
    static let placeholder: NSImage = {
        let side = ChatThumbnails.height
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            Theme.system(.quaternaryLabel).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).fill()
            return true
        }
    }()

    private func prompt(_ text: String, into out: NSMutableAttributedString) {
        let font = NSFont.systemFont(ofSize: body)
        let lines = text.components(separatedBy: "\n")
        let panel = ChatPanel(.prompt)
        for line in lines {
            let style = paragraph(before: 0, after: 0, lineSpacing: 0)
            style.lineHeightMultiple = Self.proseLineHeight
            style.firstLineHeadIndent = 12
            style.headIndent = 12
            // Prose: at the measure where the column is wider (the panel hugs it), else 12 points in from its edge.
            style.tailIndent = proseCap.map { $0 + 12 } ?? -12
            out.append(NSAttributedString(string: line + "\n", attributes: [.font: font, .foregroundColor: Theme.chat(.text),
                                                                           .paragraphStyle: style, .chatPanel: panel]))
        }
    }

    /// An agent's message, or a Markdown file in the editor's Preview (`readsDocument`), as the chat draws it.
    func message(_ markdown: String, keepingBreak: Bool = false, into out: NSMutableAttributedString) {
        var style = MarkdownBlocksRenderer.Style()
        style.body = body
        style.largeHeading = CGFloat(sizes.heading)
        style.smallHeading = body
        style.code = mono
        style.lineSpacing = 0
        style.lineHeightMultiple = Self.proseLineHeight
        style.proseTail = proseCap
        style.paragraphAfter = 8
        style.listAfter = 4
        style.headingBefore = 14
        style.headingAfter = 6
        style.codeBefore = 10
        style.codeAfter = 14
        style.codeInset = 12
        style.codeAttributes = [.chatPanel: ChatPanel(.code)]
        style.isDocument = readsDocument
        let text = MarkdownBlocksRenderer.message(markdown, style: style, quoteAttributes: [.chatPanel: ChatPanel(.quote)],
                                                  keepingBreak: keepingBreak)
        // Code wraps by character: a long command or path breaks at the column's edge, never past it.
        text.enumerateAttribute(.chatPanel, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard (value as? ChatPanel)?.kind == .code else { return }
            Self.charWrap(text, in: range)
        }
        // Web links read as links; Next Term's own rows set their own colours.
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            text.addAttribute(.foregroundColor, value: Theme.chat(.link), range: range)
        }
        out.append(text)
        if out.length == 0 { out.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: body)])) }
    }

    /// A message still streaming: the paragraphs before its last stable break are drawn once and kept, so each chunk
    /// draws only the paragraph it adds to; once it ends, the whole message is drawn as any other.
    private func streamingMessage(_ markdown: String, id: String, into out: NSMutableAttributedString) {
        guard let split = Self.stableBreak(markdown) else {
            streamed.runs[id] = nil
            return message(markdown, into: out)
        }
        let stable = String(markdown[..<split])
        let head: NSAttributedString
        if let kept = streamed.runs[id], kept.markdown == stable {
            head = kept.text
        } else {
            // With its last line break, as a whole draw has it before the paragraph that follows.
            let drawn = NSMutableAttributedString()
            message(stable, keepingBreak: true, into: drawn)
            head = drawn
            streamed.runs[id] = (stable, drawn)
        }
        out.append(head)
        let rest = NSMutableAttributedString()
        message(String(markdown[split...]), into: rest)
        out.append(rest)
    }

    /// Where a streaming message's last stable paragraph break ends: after a blank line outside a code fence, before a
    /// line that starts a block of its own (not a list item, a quote, a table row or an indented line, which carry on
    /// what is above them). Nil when there is none.
    static func stableBreak(_ markdown: String) -> String.Index? {
        var fenced = false
        var found: String.Index?
        var previousBlank = false
        var index = markdown.startIndex
        while index < markdown.endIndex {
            let end = markdown[index...].firstIndex(of: "\n") ?? markdown.endIndex
            let line = markdown[index..<end]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !fenced, previousBlank, !trimmed.isEmpty, Self.startsAfresh(line) { found = index }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle() }
            previousBlank = !fenced && trimmed.isEmpty
            index = end < markdown.endIndex ? markdown.index(after: end) : end
        }
        return found
    }

    /// A line that begins a block alone: not indented, and not a list item, a quote or a table row; nor a heading,
    /// whose space above depends on whether it comes first.
    private static func startsAfresh(_ line: Substring) -> Bool {
        guard let first = line.first, first != " ", first != "\t", !">|-*+#".contains(first) else { return false }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, let next = line.dropFirst(digits.count).first, next == "." || next == ")" { return false }
        return true
    }

    private func thought(_ thought: ChatThought, id: String, into out: NSMutableAttributedString) {
        // Roman, as every other row: italics read as an aside.
        let font = NSFont.systemFont(ofSize: secondary)
        let row = NSMutableAttributedString()
        row.append(symbol(thought.folded ? "chevron.right" : "chevron.down", size: secondary - 2, color: Theme.chat(.faint),
                          label: thought.folded ? "Folded" : "Unfolded", weight: .semibold, on: font))
        row.append(NSAttributedString(string: "\t" + thought.title, attributes: [.font: font, .foregroundColor: Theme.chat(.dim)]))
        row.addAttribute(.link, value: ChatLink.toggle(id).url, range: NSRange(location: 0, length: row.length))
        row.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        row.addAttribute(.paragraphStyle, value: singleLineRow(), range: NSRange(location: 0, length: row.length))
        out.append(row)
        guard !thought.folded, !thought.text.isEmpty else { return }
        let text = NSFont.systemFont(ofSize: secondary)
        let lines = thought.text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        let panel = ChatPanel(.quote)
        for (index, line) in lines.enumerated() {
            let style = paragraph(before: index == 0 ? 6 : 0, after: index == lines.count - 1 ? 4 : 0, lineSpacing: 2)
            style.firstLineHeadIndent = rowIndent
            style.headIndent = rowIndent
            out.append(NSAttributedString(string: line + "\n", attributes: [.font: text, .foregroundColor: Theme.chat(.dim),
                                                                           .paragraphStyle: style, .chatPanel: panel]))
        }
    }

    /// Finished look-ups as one row; unfolded, its members follow as their own rows, set in by one more slot.
    private func group(_ group: ChatToolGroup, id: String, into out: NSMutableAttributedString) {
        let font = NSFont.monospacedSystemFont(ofSize: mono, weight: .regular)
        let row = NSMutableAttributedString()
        row.append(symbol(group.expanded ? "chevron.down" : "chevron.right", size: secondary - 2, color: Theme.chat(.faint),
                          label: group.expanded ? "Unfolded," : "Folded,", weight: .semibold, on: font))
        // The words in the system font, only the file names after the dot in mono: "Read 3 files · a.swift, b.swift".
        let words = NSFont.systemFont(ofSize: secondary)
        let dim = Theme.chat(.dim)
        let title = group.title
        if let dot = title.range(of: ChatUsageLine.separator) {
            row.append(NSAttributedString(string: "\t" + String(title[..<dot.lowerBound]), attributes: [.font: words, .foregroundColor: dim]))
            row.append(Self.separator([.font: words, .foregroundColor: dim]))
            row.append(NSAttributedString(string: String(title[dot.upperBound...]), attributes: [.font: font, .foregroundColor: dim]))
        } else {
            row.append(NSAttributedString(string: "\t" + title, attributes: [.font: words, .foregroundColor: dim]))
        }
        let whole = NSRange(location: 0, length: row.length)
        row.addAttribute(.link, value: ChatLink.toggle(id).url, range: whole)
        let files = group.tools.map(\.shownTitle).joined(separator: "\n")
        row.addAttribute(.toolTip, value: files + "\n\n" + (group.expanded ? "Click to fold" : "Click to show each one"), range: whole)
        row.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        let style = singleLineRow()
        style.lineBreakMode = .byTruncatingTail
        row.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: row.length))
        out.append(row)
        guard group.expanded else { return }
        for member in group.members {
            guard case .tool(let tool) = member.content else { continue }
            let text = NSMutableAttributedString()
            self.tool(tool, id: member.id, into: text)
            // One slot further in: the members read as the group's.
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length), options: []) { value, range, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                style.firstLineHeadIndent += rowIndent
                style.headIndent += rowIndent
                style.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location + rowIndent) }
                text.addAttribute(.paragraphStyle, value: style, range: range)
            }
            out.append(text)
        }
    }

    private func tool(_ tool: ChatTool, id: String, into out: NSMutableAttributedString) {
        let font = NSFont.monospacedSystemFont(ofSize: mono, weight: .regular)
        let row = NSMutableAttributedString()
        let color: NSColor
        let titleColor: NSColor
        switch tool.status {
        case .pending: color = Theme.chat(.faint); titleColor = Theme.chat(.text)
        case .inProgress: color = Theme.chat(.accent); titleColor = Theme.chat(.text)
        case .completed: color = Theme.chat(.dim); titleColor = Theme.chat(.text)
        case .failed: color = Theme.chat(.failed); titleColor = Theme.chat(.failed)
        // The user's own No and Stop are not the tool's failure: quiet, never red.
        case .rejected, .stopped: color = Theme.chat(.faint); titleColor = Theme.chat(.dim)
        }
        // An end that is not plain done says so in words as well as colour, before the title so a long one never cuts
        // it off: "Failed  Bash(npm test)". VoiceOver reads the symbol's description first: "Done, Bash(npm test)". The
        // call the card asks about reads "Waiting for you" until the answer arrives (plan 050 R16).
        let says = tool.waiting || ([.failed, .rejected, .stopped] as [ACPSession.ToolCall.Status]).contains(tool.status)
        let symbolName = tool.waiting ? "hand.raised" : tool.symbolName
        let symbolColor = tool.waiting ? Theme.chat(.attention) : color
        row.append(symbol(symbolName, size: secondary, color: symbolColor, label: says ? nil : tool.statusWord.capitalized + ",", on: font))
        let title = ChatTool.withoutStyleCodes(tool.shownTitle).replacingOccurrences(of: "\n", with: " ")
        row.append(NSAttributedString(string: "\t", attributes: [.font: font]))
        if says {
            let words = tool.waiting ? "Waiting for you" : tool.statusWord.capitalized
            let wordColor = tool.waiting ? Theme.attention : (tool.status == .failed ? color : Theme.chat(.dim))
            let said: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: secondary, weight: .medium), .foregroundColor: wordColor]
            row.append(NSAttributedString(string: words, attributes: said))
            row.append(Self.gap(said))
        }
        row.append(NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: titleColor]))
        // A subagent's tools, and its failures, show on the folded row (plan 050 R13).
        let count = tool.childTools
        if count > 0 {
            // Counts that change while the subagent works: tabular digits, so the row doesn't jiggle.
            let small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: secondary, weight: .regular),
                                                        .foregroundColor: Theme.chat(.dim)]
            row.append(Self.separator(small))
            row.append(NSAttributedString(string: count == 1 ? "1 tool" : "\(count) tools", attributes: small))
            let failed = tool.failedChildren
            if failed > 0 {
                row.append(Self.separator(small))
                row.append(NSAttributedString(string: "\(failed) failed",
                                              attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: secondary, weight: .medium),
                                                           .foregroundColor: Theme.chat(.failed)]))
            }
        }
        // One line, the whole command in the tooltip; a click unfolds the output (with the whole command above it).
        let opens = !tool.output.isEmpty || !tool.children.isEmpty
        let whole = NSRange(location: 0, length: row.length)
        if opens {
            row.addAttribute(.link, value: ChatLink.toggle(id).url, range: whole)
            let what = tool.children.isEmpty ? "the output" : "what it did"
            row.addAttribute(.toolTip, value: title + "\n\n" + (tool.expanded ? "Click to hide " : "Click to show ") + what, range: whole)
        } else {
            row.addAttribute(.toolTip, value: title, range: whole)
        }
        row.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        // A command is known by its start; a file by its name, at the end: cut in the middle so the name stays.
        let rowStyle = singleLineRow()
        if tool.kind != "execute" { rowStyle.lineBreakMode = .byTruncatingMiddle }
        row.addAttribute(.paragraphStyle, value: rowStyle, range: NSRange(location: 0, length: row.length))
        out.append(row)
        guard tool.expanded, opens else { return }
        if !tool.output.isEmpty { output(tool, id: id, title: title, into: out) }
        // The subagent's rows, one slot further in, as a group's members are.
        var previous: ChatBlock?
        for child in tool.children {
            let text = NSMutableAttributedString(attributedString: render(child, after: previous))
            previous = child
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length), options: []) { value, range, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                style.firstLineHeadIndent += rowIndent
                style.headIndent += rowIndent
                style.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location + rowIndent) }
                text.addAttribute(.paragraphStyle, value: style, range: range)
            }
            out.append(text)
        }
    }

    /// An unfolded tool's output panel.
    private func output(_ tool: ChatTool, id: String, title: String, into out: NSMutableAttributedString) {
        // Lines, line length and characters are all capped before Show all (ChatTool.shownOutput).
        let shown = tool.shownOutput(all: showAll.contains(id))
        let lines = shown.lines
        let total = shown.totalLines
        let capped = shown.capped
        let panel = ChatPanel(.detail)
        let detail = NSFont.monospacedSystemFont(ofSize: mono, weight: .regular)
        // The row shows one line of the command: the panel opens with all of it, in secondary text.
        if title.count > Self.wholeCommandAfter {
            let style = paragraph(before: 10, after: 6, lineSpacing: 1)
            style.firstLineHeadIndent = rowIndent + 10
            style.headIndent = style.firstLineHeadIndent
            style.tailIndent = -10
            style.lineBreakMode = .byCharWrapping
            out.append(NSAttributedString(string: title + "\n", attributes: [.font: detail, .foregroundColor: Theme.chat(.dim),
                                                                              .paragraphStyle: style, .chatPanel: panel]))
        }
        let opened = title.count > Self.wholeCommandAfter
        for (index, line) in lines.enumerated() {
            let last = index == lines.count - 1 && !capped
            let style = paragraph(before: index == 0 && !opened ? 10 : 0, after: last ? 10 : 0, lineSpacing: 1)
            style.firstLineHeadIndent = rowIndent + 10
            style.headIndent = style.firstLineHeadIndent
            style.tailIndent = -10
            style.lineBreakMode = .byCharWrapping
            out.append(NSAttributedString(string: line + "\n", attributes: [.font: detail, .foregroundColor: Theme.chat(.text),
                                                                           .paragraphStyle: style, .chatPanel: panel]))
        }
        if capped {
            let style = paragraph(before: 4, after: 10)
            style.firstLineHeadIndent = rowIndent + 10
            style.headIndent = style.firstLineHeadIndent
            let words = shown.linesLeftOut ? "Show all \(total) lines" : "Show the whole output"
            out.append(NSAttributedString(string: words + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: secondary), .foregroundColor: Theme.chat(.link), .paragraphStyle: style,
                .link: ChatLink.showAll(id).url, .chatPanel: panel,
            ]))
        }
    }

    private func change(_ change: ChatChange, id: String, into out: NSMutableAttributedString) {
        let font = NSFont.monospacedSystemFont(ofSize: mono, weight: .regular)
        let small = NSFont.systemFont(ofSize: secondary)
        let row = NSMutableAttributedString()
        row.append(symbol(change.created ? "doc.badge.plus" : "pencil", size: secondary, color: Theme.chat(.dim),
                          label: change.created ? "Created" : "Edited", on: font))
        row.append(NSAttributedString(string: "\t" + change.path, attributes: [.font: font, .foregroundColor: Theme.chat(.text)]))
        row.append(Self.gap([.font: font]))
        row.append(NSAttributedString(string: "+\(change.added)", attributes: [.font: font, .foregroundColor: Theme.chat(.added)]))
        row.append(NSAttributedString(string: " \u{2212}\(change.removed)", attributes: [.font: font, .foregroundColor: Theme.chat(.removed)]))
        row.append(Self.gap([.font: small]))
        row.append(NSAttributedString(string: "Open Diff", attributes: [.font: small, .foregroundColor: Theme.chat(.link),
                                                                       .link: ChatLink.diff(id).url,
                                                                       .toolTip: "Show this file\u{2019}s changes in the editor"]))
        row.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        let style = rowParagraph()
        style.minimumLineHeight = rowLine
        style.lineBreakMode = .byCharWrapping
        row.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: row.length))
        out.append(row)
    }

    private func plan(_ entries: [ACPSession.PlanEntry], into out: NSMutableAttributedString) {
        let head = paragraph(before: 0, after: 4)
        out.append(NSAttributedString(string: "Plan\n", attributes: [.font: NSFont.systemFont(ofSize: secondary, weight: .semibold),
                                                                    .foregroundColor: Theme.chat(.dim), .paragraphStyle: head]))
        let font = NSFont.systemFont(ofSize: body)
        for (index, entry) in entries.enumerated() {
            let row = NSMutableAttributedString()
            let name: String
            let color: NSColor
            let word: String
            switch entry.status {
            case .pending: name = "circle"; color = Theme.chat(.faint); word = "To do,"
            case .inProgress: name = "circle.lefthalf.filled"; color = Theme.chat(.accent); word = "In progress,"
            case .completed: name = "checkmark.circle.fill"; color = Theme.chat(.dim); word = "Done,"
            }
            row.append(symbol(name, size: secondary, color: color, label: word))
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.chat(.text)]
            if entry.status == .completed {
                attributes[.foregroundColor] = Theme.chat(.dim)
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.strikethroughColor] = Theme.chat(.faint)
            }
            // The text at the row's tab stop, as every row's: wrapped lines hang under it.
            row.append(NSAttributedString(string: "\t", attributes: [.font: font]))
            row.append(NSAttributedString(string: entry.content, attributes: attributes))
            row.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            row.addAttribute(.paragraphStyle, value: rowParagraph(after: index == entries.count - 1 ? 0 : 3),
                             range: NSRange(location: 0, length: row.length))
            out.append(row)
        }
    }

    private func answered(_ action: String, answer: String, outcome: ChatTranscript.Outcome, into out: NSMutableAttributedString) {
        let name: String
        let color: NSColor
        switch outcome {
        case .allowed: name = "checkmark.shield"; color = Theme.chat(.dim)
        case .rejected: name = "xmark.shield"; color = Theme.chat(.failed)
        case .cancelled: name = "minus.circle"; color = Theme.chat(.faint)
        case .answered: name = "text.bubble"; color = Theme.chat(.dim)
        }
        let row = NSMutableAttributedString()
        row.append(symbol(name, size: secondary, color: color, label: nil, on: NSFont.systemFont(ofSize: secondary)))
        row.append(NSAttributedString(string: "\t" + ChatTranscript.answerLine(action: action, answer: answer) + "\n",
                                      attributes: [.font: NSFont.systemFont(ofSize: secondary), .foregroundColor: Theme.chat(.dim)]))
        row.addAttribute(.paragraphStyle, value: rowParagraph(), range: NSRange(location: 0, length: row.length))
        out.append(row)
    }

    private func note(_ text: String, tone: ChatTranscript.Tone, into out: NSMutableAttributedString) {
        let name: String
        let color: NSColor
        switch tone {
        case .info: name = "info.circle"; color = Theme.chat(.faint)
        case .warning: name = "exclamationmark.triangle"; color = Theme.chat(.attention)
        case .error: name = "xmark.octagon"; color = Theme.chat(.failed)
        }
        let font = NSFont.systemFont(ofSize: secondary)
        let row = NSMutableAttributedString()
        row.append(symbol(name, size: secondary, color: color, label: tone == .info ? nil : (tone == .error ? "Error:" : "Warning:")))
        let words = NSMutableAttributedString(string: "\t" + text + "\n", attributes: [.font: font, .foregroundColor: Theme.chat(.dim)])
        // A terminal-only command's note links its Open in Terminal (R4).
        let offer = (words.string as NSString).range(of: "Open in Terminal")
        if offersTerminal, offer.location != NSNotFound {
            words.addAttributes([.link: ChatLink.openInTerminal.url, .foregroundColor: Theme.chat(.link)], range: offer)
        }
        row.append(words)
        row.addAttribute(.paragraphStyle, value: rowParagraph(), range: NSRange(location: 0, length: row.length))
        out.append(row)
    }

    /// A quiet row: one dim line, its symbol by kind. One with more than that line unfolds on a click to all of it.
    private func quiet(_ quiet: ChatQuiet, id: String, into out: NSMutableAttributedString) {
        let name: String
        switch quiet.kind {
        case .rejected: name = "hand.raised"
        case .stopped: name = "stop.circle"
        case .hookError: name = "exclamationmark.triangle"
        case .rateLimit: name = "hourglass"
        case .compacted: name = "arrow.down.right.and.arrow.up.left"
        case .commandOutput: name = "chevron.left.forwardslash.chevron.right"
        case .notification, .backgroundSummary: name = "bell"
        case .recap, .info: name = "info.circle"
        }
        let font = NSFont.systemFont(ofSize: secondary)
        let dim: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.chat(.dim)]
        let row = NSMutableAttributedString()
        row.append(symbol(name, size: secondary, color: Theme.chat(.dim), label: nil, on: font))
        guard quiet.folds else {
            row.append(NSAttributedString(string: "\t" + quiet.text + "\n", attributes: dim))
            row.addAttribute(.paragraphStyle, value: rowParagraph(), range: NSRange(location: 0, length: row.length))
            out.append(row)
            return
        }
        let lines = quiet.text.components(separatedBy: "\n")
        let first = lines.first ?? ""
        // Folded, the first line alone, cut at the column's edge, and a mark saying there is more.
        row.append(NSAttributedString(string: "\t" + first, attributes: dim))
        if !quiet.expanded {
            let more = lines.count > 1 ? "  +\(lines.count - 1) " + (lines.count == 2 ? "line" : "lines") : ""
            if !more.isEmpty { row.append(NSAttributedString(string: more, attributes: dim)) }
        }
        let whole = NSRange(location: 0, length: row.length)
        row.addAttribute(.link, value: ChatLink.toggle(id).url, range: whole)
        row.addAttribute(.toolTip, value: quiet.expanded ? "Click to fold" : "Click to show all of it", range: whole)
        row.append(NSAttributedString(string: "\n", attributes: dim))
        row.addAttribute(.paragraphStyle, value: quiet.expanded ? rowParagraph() : singleLineRow(), range: NSRange(location: 0, length: row.length))
        out.append(row)
        guard quiet.expanded, lines.count > 1 else { return }
        let rest = NSMutableAttributedString(string: lines.dropFirst().joined(separator: "\n") + "\n", attributes: dim)
        let style = rowParagraph()
        style.firstLineHeadIndent = rowIndent
        rest.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: rest.length))
        out.append(rest)
    }

    /// A marker: one dim line saying what the chat leaves out, its action a link (Load earlier; Open in terminal where
    /// the chat has a terminal to show).
    private func marker(_ marker: ChatMarker, into out: NSMutableAttributedString) {
        let name: String
        switch marker.kind {
        case .earlier: name = "arrow.up.to.line"
        case .hidden: name = "eye.slash"
        }
        let font = NSFont.systemFont(ofSize: secondary)
        let dim: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.chat(.dim)]
        let row = NSMutableAttributedString()
        row.append(symbol(name, size: secondary, color: Theme.chat(.dim), label: nil, on: font))
        row.append(NSAttributedString(string: "\t" + marker.words, attributes: dim))
        let link: ChatLink?
        switch marker.kind {
        case .earlier: link = .loadEarlier
        case .hidden: link = offersTerminal ? .openInTerminal : nil
        }
        if let action = marker.action, let link {
            row.append(Self.separator(dim))
            row.append(NSAttributedString(string: action, attributes: [.font: font, .foregroundColor: Theme.chat(.link), .link: link.url]))
        }
        row.append(NSAttributedString(string: "\n", attributes: dim))
        row.addAttribute(.paragraphStyle, value: rowParagraph(), range: NSRange(location: 0, length: row.length))
        out.append(row)
    }

    private func turnEnded(_ words: String, usage: String?, reason: ACPSession.StopReason, into out: NSMutableAttributedString) {
        // Tabular digits: the time and the change counts line up from turn to turn.
        let font = NSFont.monospacedDigitSystemFont(ofSize: secondary, weight: .regular)
        let color: NSColor = reason == .endTurn ? Theme.chat(.quiet) : Theme.chat(.dim)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let line = NSMutableAttributedString(string: words, attributes: attributes)
        if let usage {
            line.append(Self.separator(attributes))
            line.append(NSAttributedString(string: usage, attributes: attributes))
        }
        line.append(NSAttributedString(string: "\n", attributes: attributes))
        line.addAttributes([.paragraphStyle: paragraph(before: 0, after: 6), .chatPanel: ChatPanel(.rule)],
                           range: NSRange(location: 0, length: line.length))
        out.append(line)
    }

    // MARK: pieces

    func paragraph(before: CGFloat, after: CGFloat, lineSpacing: CGFloat = 2) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineSpacing = lineSpacing
        return style
    }

    /// An SF Symbol as an inline image in `color`, centred on the text's capital letters. `label` is what VoiceOver
    /// reads for it; nil keeps it silent.
    func symbol(_ name: String, size: CGFloat, color: NSColor, label: String?, weight: NSFont.Weight = .regular,
                on rowFont: NSFont? = nil) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(configuration) else {
            return NSAttributedString(string: "")
        }
        image.accessibilityDescription = label
        let attachment = NSTextAttachment()
        attachment.image = image
        // Centred on the capitals of the text it sits beside (the row's own font), so a symbol lines up with its text.
        let font = rowFont ?? NSFont.systemFont(ofSize: body)
        let imageSize = image.size
        attachment.bounds = NSRect(x: 0, y: (font.capHeight - imageSize.height) / 2, width: imageSize.width, height: imageSize.height)
        return NSAttributedString(attachment: attachment)
    }

    /// The paragraphs in `range` wrap by character (code, paths, tool output).
    static func charWrap(_ text: NSMutableAttributedString, in range: NSRange) {
        text.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, part, _ in
            let current = value as? NSParagraphStyle ?? NSParagraphStyle.default
            guard current.lineBreakMode != .byCharWrapping, let style = current.mutableCopy() as? NSMutableParagraphStyle else { return }
            style.lineBreakMode = .byCharWrapping
            text.addAttribute(.paragraphStyle, value: style, range: part)
        }
    }

    /// The block's first paragraph keeps `gap` above itself.
    static func setGap(_ gap: CGFloat, on text: NSMutableAttributedString) {
        guard text.length > 0 else { return }
        let first = (text.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        let current = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle ?? NSParagraphStyle.default
        guard let style = current.mutableCopy() as? NSMutableParagraphStyle else { return }
        style.paragraphSpacingBefore = gap
        text.addAttribute(.paragraphStyle, value: style, range: first)
    }
}
