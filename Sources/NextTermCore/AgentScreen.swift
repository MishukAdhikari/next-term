import Foundation

/// What an AI agent is doing, read from its own screen.
public enum AgentActivity: Equatable, Sendable {
    /// The agent's UI says it is working ("esc to interrupt").
    case working
    /// It is asking for a decision (a permission prompt); the question, if found.
    case asking(String)
    /// The agent's own footer is on screen without its working hint: it waits for your next prompt, and says so
    /// itself (OpenCode, `AgentScreen.Opencode`). Once its working hint has shown this run, its screen, not its
    /// output, says when it works (TabStatus).
    case ready
    /// The agent's own prompt is on screen without its working hint, from an agent whose working hint shows whenever it
    /// works (Command Code, `AgentScreen.CommandCode`): it waits for your next prompt, and its screen, not its output,
    /// says when it works, from its first frame.
    case waiting
    /// The screen shows nothing at all: the agent is between screens (Codex updating itself clears it). No sign either
    /// way, so the tab stays as it was, and output going quiet ends no turn.
    case blank
    /// The agent reported that its turn ended on an error, with its own words for it, if any (ProgramStatus). Never read
    /// from a screen.
    case failed(String?)
    /// None of the above: waiting for your next prompt.
    case idle
}

/// Reads the bottom of an agent's screen the way a person would: agent UIs (Ink, Ratatui) show an
/// "esc to interrupt" hint only while working, and a question with numbered choices when they need a
/// decision. This syncs the tab's status with the agent itself, instead of guessing from output, which
/// keeps flowing when an idle agent redraws a status line or clock.
///
/// The hints are data, checked against the installed agents' own strings (Claude Code 2.1, Codex 0.154,
/// Command Code 1.5x, Gemini CLI).
public enum AgentScreen {
    /// The lines a host passes: the bottom of the screen. Hints and prompts count only in the last
    /// `promptLines` of them; Claude Code's question form is taller, and its question may sit higher.
    public static let scannedLines = 40
    /// Agents draw their status and prompts at the bottom: one further up is history.
    static let promptLines = 24

    /// "✻ Pondering… (12s · ↓ 1.2k tokens · esc to interrupt)", "Working (5s • esc to interrupt)",
    /// Gemini's "(esc to cancel, 12s)".
    static let working: [NSRegularExpression] = [
        #"\besc\s+to\s+interrupt\b"#,
        #"\(esc to cancel,\s*\d+\s*s\)"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// A question a person has to answer. "Ready to submit your answers?" ends Claude Code's form when
    /// it asks more than one question.
    static let question = try! NSRegularExpression(
        pattern: #"^[\s│|>❯›*•·]*((?:Do you want to|Would you like to|Allow|Approve|Ready to submit your answers)\b[^?\n]{0,200}\?)"#,
        options: [.caseInsensitive, .anchorsMatchLines])

    /// Choices drawn under such a question.
    static let choices: [NSRegularExpression] = [
        #"Yes, and don['’]t ask again"#,
        #"^[\s│|>❯›]*(?:1\.|\[1\]|1\))\s*Yes\b"#,
        #"No, and tell \w+ what to do differently"#,
        #"Enter to select"#,
        #"\(y/n\)|\[y/N\]|\[Y/n\]"#,
        #"^[\s│|>❯›]*1\.\s*Submit answers$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive, .anchorsMatchLines]) }

    /// Claude Code's question form (its AskUserQuestion tool): the question and the options are the
    /// model's own words, so the form is known by its own rows under the options instead: "Chat about
    /// this", or the "Type something." row for an answer of your own, and the "Enter to select" hint.
    static let formRow = try! NSRegularExpression(pattern: #"^(?:\d{1,2}\.\s+)?(?:Chat about this|(?:\[.\]\s+)?Type something\.?)$"#)
    static let formHint = "Enter to select"
    /// An option of the form, at the left edge (a preview box beside the list can hold numbered lines too).
    static let formOption = try! NSRegularExpression(pattern: #"^\s{0,3}(?:[❯›>]\s+)?(\d{1,2})\.\s+(\S.*)$"#)
    /// What the form says when its question has scrolled out of reach.
    static let formFallback = "Choose one of the options"

    /// An agent updating itself, in front of its own screen: Codex's "Updating Codex via `npm install -g …`…", until it
    /// says how the update went.
    static let updating = try! NSRegularExpression(pattern: #"^\s*Updating Codex via\b"#, options: [.caseInsensitive])
    static let updated = try! NSRegularExpression(pattern: #"\bUpdate (?:ran successfully|failed)\b"#, options: [.caseInsensitive])

    /// `mask` masks stored keys in a question before it is cut or its rows are joined (`SecretMask.current` unless a test
    /// gives its own). An empty cell read as U+0000 is a blank (`ScreenText`), whoever read the rows.
    public static func activity(screenLines lines: [String], mask: SecretMask = .current) -> AgentActivity {
        let bottom = ScreenText.lines(Array(lines.suffix(scannedLines)))
        // Nothing on screen says nothing: not a finish (Codex clears it while it updates itself).
        if bottom.allSatisfy(ScreenText.isBlank) { return .blank }
        // A question with its choices on screen wins: the agent is blocked on you.
        if let asked = form(in: bottom, mask: mask)?.question ?? prompt(in: bottom, mask: mask)?.question { return .asking(asked) }
        let recent = Array(bottom.suffix(promptLines))
        let text = recent.joined(separator: "\n")
        let range = NSRange(location: 0, length: (text as NSString).length)
        if working.contains(where: { $0.firstMatch(in: text, range: range) != nil }) { return .working }
        if let update = recent.lastIndex(where: { matches(updating, $0) }),
           !recent[update...].contains(where: { matches(updated, $0) }) { return .working }
        return .idle
    }

    /// `activity(screenLines:)` for a tab that shows `agent` (nil: not known): an agent with shapes of its own (OpenCode,
    /// Command Code) is read with them too; every other agent as every agent is.
    public static func activity(screenLines lines: [String], agent: AgentKind?, mask: SecretMask = .current) -> AgentActivity {
        switch agent {
        case .opencode?: return activity(screenLines: lines, opencode: true, mask: mask)
        case .commandCode?:
            let read = activity(screenLines: lines, mask: mask)
            guard read == .idle, CommandCode.waits(ScreenText.lines(Array(lines.suffix(scannedLines)))) else { return read }
            return .waiting
        default: return activity(screenLines: lines, mask: mask)
        }
    }

    /// `activity(screenLines:)` for a tab that shows OpenCode (`opencode`): OpenCode's own shapes first, then every
    /// agent's. Other agents' tabs never see OpenCode's shapes, and OpenCode's screen is never read as another's
    /// prompt while its own footer or question is there.
    ///
    /// The host passes an OpenCode tab's whole screen (at least `scannedLines`), so a fullscreen prompt's header, at its
    /// top, is read with its buttons at the bottom; every agent's shapes still read only the last `scannedLines`. `mask`
    /// masks stored keys over the rows of OpenCode's question too, before they are joined.
    public static func activity(screenLines lines: [String], opencode: Bool, mask: SecretMask = .current) -> AgentActivity {
        guard opencode else { return activity(screenLines: lines, mask: mask) }
        let own = Opencode.activity(ScreenText.lines(lines), mask: mask)
        return own == .idle ? activity(screenLines: lines, mask: mask) : own
    }

    /// A question with fixed words ("Do you want to…?") and its choices, in the last `promptLines`
    /// of `lines`: the question and the row it is on.
    static func prompt(in lines: [String], mask: SecretMask = .current) -> (row: Int, question: String)? {
        let start = max(0, lines.count - promptLines)
        // An agent session's menu (`nxtrm agent`) is read by its own hint first: its question wraps whole, and a line of
        // the transcript above it can hold words a question starts with.
        if let asked = sessionQuestion(in: lines, from: start, mask: mask) { return asked }
        let text = lines[start...].joined(separator: "\n")
        if choices.contains(where: { matches($0, text) }) {
            // The lowest question is the live one: a pane shorter than the agent's frame leaves its earlier frames of the
            // same prompt in scrollback above it (clearing the screen does not clear them), cursor on an older choice.
            for row in (start..<lines.count).reversed() {
                let line = lines[row]
                let ns = line as NSString
                guard let match = question.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
                let asked = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                // Masked before the cut: a stored key across it would keep its start, with no mark left to match.
                return (row, String(mask.mask(asked).prefix(200)))
            }
        }
        return listQuestion(in: lines, from: start, mask: mask)
    }

    /// The hint an agent draws under a list it asks you to pick from, where Return picks: Claude Code's folder trust
    /// ("Enter to confirm · Esc to cancel"), Codex's ("enter continue · esc back", "Press enter to continue"), Command
    /// Code's ("↑/↓ to navigate · enter to select · esc to exit", "↑↓ · enter ok · esc skip · n never").
    static let listHint = try! NSRegularExpression(
        pattern: #"(?:^|[·•]\s*)(?:press\s+)?enter(?:\s+to)?\s+(?:select|confirm|continue|ok)\b"#, options: [.caseInsensitive])
    /// How far over its hint a list's last choice may be, and how far over its first choice its question.
    static let hintGap = 3
    static let questionGap = 12

    /// A question in an agent's own words over a list it asks you to pick from, known by the list's hint under it
    /// (`listHint`): a folder trust question ("Is this a project you created or one you trust?", "Trust this folder?",
    /// "Do you trust the files in this folder?") or Command Code's "Build Your Coding Taste". The list is numbered from 1,
    /// or has its cursor on a row, just over the hint; the question is the sentence ending in the nearest "?" over the list
    /// (a wrapped one joined from its rows), else the first row of the box the list is in. The row is the question's.
    static func listQuestion(in lines: [String], from start: Int, mask: SecretMask) -> (row: Int, question: String)? {
        guard let hint = lines[start...].lastIndex(where: { matches(listHint, inner($0)) }) else { return nil }
        // Up from the hint, over blank rows, to the list's last row, then to its first: option 1 of a numbered list (a
        // long option wraps onto rows of its own), or the first row of an unnumbered one with its cursor on a row.
        var row = hint - 1
        while row > start, hint - row <= hintGap, inner(lines[row]).isEmpty || isBoxTop(inner(lines[row])) { row -= 1 }
        guard row >= start, hint - row <= hintGap else { return nil }
        var first = row, lowest: Int?, cursor = false
        var at = row
        while at >= start {
            let text = inner(lines[at])
            guard !text.isEmpty, !isBoxTop(text), !matches(listHint, text) else { break }
            let (pointed, rest) = splitCursor(text)
            if let (number, _) = numberedLabel(rest) {
                guard lowest == nil || number == lowest! - 1 else { break }
                lowest = number
                first = at
                cursor = cursor || pointed
                if number == 1 { break }
            } else if let lowest, lowest > 1 {
                // A wrapped option's later row.
            } else if lowest == nil {
                first = at
                cursor = cursor || pointed
            } else {
                break
            }
            at -= 1
        }
        guard lowest == 1 || (lowest == nil && cursor && row > first) else { return nil }
        // Up from the list to its question.
        var above = first - 1
        while above >= max(start, first - questionGap) {
            let line = inner(lines[above])
            // The dialog ends at a box's edge, another list, or the transcript over it (a reply's bullet).
            if isBoxTop(line) || numberedLabel(splitCursor(line).rest) != nil || isTranscriptRow(line) { break }
            if let mark = line.lastIndex(of: "?") {
                var rows = [String(line[...mark])]
                var top = above
                // A wrapped sentence goes on from the row over it: its row starts in lower case.
                while let initial = rows[0].first, initial.isLowercase, top - 1 >= start {
                    let previous = inner(lines[top - 1])
                    guard !previous.isEmpty, !isBoxTop(previous) else { break }
                    rows.insert(previous, at: 0)
                    top -= 1
                }
                let asked = sentence(ending: maskedQuestion(rows, mask: mask))
                return (above, String(asked.prefix(200)))
            }
            above -= 1
        }
        // No question mark: the first row of the box the list is in says what it asks ("Build Your Coding Taste"). A box,
        // drawn from its corner: a rule across the screen (Claude Code's over its prompt) is no dialog.
        var top = first - 1
        while top >= start, !isBoxTop(inner(lines[top])), first - top <= questionGap { top -= 1 }
        guard top >= start, let corner = inner(lines[top]).first, "╭┌".contains(corner),
              let title = lines[(top + 1)..<first].firstIndex(where: { !inner($0).isEmpty }) else { return nil }
        return (title, String(maskedQuestion([inner(lines[title])], mask: mask).prefix(200)))
    }

    /// A row of the transcript over a dialog: a reply, a tool's output or a status the agent printed ("⏺", "•", "⎿").
    private static func isTranscriptRow(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return "⏺•⎿✻■".contains(first)
    }

    /// The top or bottom of a box an agent draws around a dialog, or a rule across the screen.
    private static func isBoxTop(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return "╭╰┌└─━═".contains(first)
    }

    /// The last sentence of `text`, which ends in "?": what follows the last ". ", ": " or "! " before it.
    static func sentence(ending text: String) -> String {
        let body = text.dropLast()
        var start = body.startIndex
        for stop in [". ", ": ", "! ", "? "] {
            if let found = body.range(of: stop, options: .backwards), found.upperBound > start { start = found.upperBound }
        }
        return String(text[start...]).trimmingCharacters(in: .whitespaces)
    }

    /// The menu an agent session (`nxtrm agent`) draws, a permission's ("Do you want to allow: …?") or a question in the
    /// agent's own words (Claude's AskUserQuestion, plan 035): known by the session's own hint under the menu. Its question
    /// ends in "?" just over option 1 and is whole, not cut (R5): a long one wraps, its later rows indented
    /// (`ACPTranscript.questionIndent`), and its rows are joined with spaces. The row is the question's last, just over
    /// the choices. When its first row is above `lines`, what shows is the question, after "…".
    private static func sessionQuestion(in lines: [String], from start: Int, mask: SecretMask) -> (row: Int, question: String)? {
        guard let hint = lines[start...].lastIndex(where: { $0.contains(ACPTranscript.menuHint) }) else { return nil }
        var row = hint - 1
        while row > start {
            let line = inner(lines[row])
            if let (number, _) = numberedLabel(splitCursor(line).rest), number == 1 {
                let last = row - 1
                guard inner(lines[last]).hasSuffix("?") else { return nil }
                var first = last
                while first > 0, isQuestionContinuation(lines[first]) { first -= 1 }
                let seen = !(first == 0 && isQuestionContinuation(lines[0]))
                let rows = lines[first...last].map(inner)
                let asked = maskedQuestion(rows, mask: mask)
                return (last, seen ? asked : "\u{2026}" + asked)
            }
            row -= 1
        }
        return nil
    }

    /// A wrapped session question's later row: indented, with words.
    private static func isQuestionContinuation(_ line: String) -> Bool {
        line.hasPrefix(ACPTranscript.questionIndent) && !line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Claude Code's question form, its own rows in the last `promptLines` of `lines`: the question
    /// above its options (a long one wraps, drawn with a "│" gutter) and the row of option 1. The row
    /// is nil when the options reach above `lines`.
    static func form(in lines: [String], mask: SecretMask = .current) -> (row: Int?, question: String)? {
        let start = max(0, lines.count - promptLines)
        // No hint line, no form: what almost every screen says, found without reading each row's text.
        guard lines[start...].contains(where: { $0.contains(formHint) }) else { return nil }
        // Its own rows sit just over its hint, with no other list between: the same rows in the transcript,
        // with another picker's hint further down, are not the form.
        guard let mark = lines[start...].lastIndex(where: { matches(formRow, splitCursor(inner($0)).rest) }),
              let hint = lines[mark...].firstIndex(where: { $0.contains(formHint) }), hint - mark <= 4,
              !lines[mark..<hint].dropFirst().contains(where: { formOptionLabel($0) != nil }) else { return nil }
        // Up from the form's own rows, the options count down to 1.
        var expected: Int?
        var first: Int?
        var row = mark - 1
        while row >= 0, first == nil {
            if let (number, _) = formOptionLabel(lines[row]) {
                guard expected == nil || number == expected else { return (nil, formFallback) }
                if number == 1 { first = row }
                expected = number - 1
            }
            row -= 1
        }
        guard let first else { return (nil, formFallback) }
        var above = first - 1
        while above >= 0, inner(lines[above]).isEmpty { above -= 1 }
        var words: [String] = []
        while above >= 0, !isEdge(inner(lines[above])) {
            words.insert(inner(lines[above]), at: 0)
            above -= 1
        }
        let asked = maskedQuestion(words, mask: mask)
        return (first, asked.isEmpty ? formFallback : String(asked.prefix(200)))
    }

    /// A form's question rows joined with spaces, stored keys masked over the rows first (`SecretMask.mask(rows:)`): a key
    /// the wrap split is masked in both parts, and is one ••• in the question.
    static func maskedQuestion(_ rows: [String], mask: SecretMask) -> String {
        let masked = mask.mask(rows: rows)
        let joined = masked.joined(separator: " ")
        guard masked != rows else { return joined }
        return joined.replacingOccurrences(of: MCPRedaction.mask + " " + MCPRedaction.mask, with: MCPRedaction.mask)
    }

    /// The number and label of a form's option row, without a preview drawn beside it.
    static func formOptionLabel(_ line: String) -> (Int, String)? {
        let ns = line as NSString
        guard let match = formOption.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              let number = Int(ns.substring(with: match.range(at: 1))) else { return nil }
        var label = ns.substring(with: match.range(at: 2))
        if let gap = label.range(of: "   ") { label = String(label[..<gap.lowerBound]) }
        return (number, label.trimmingCharacters(in: .whitespaces))
    }
}

/// The choices drawn under an agent's question, read from its screen, and the keys that pick one.
public struct AgentMenu: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// A list: the arrow keys move its cursor and Return picks (Claude Code, Codex, Gemini CLI, Command Code).
        case list
        /// A "(y/n)" prompt: a letter, then Return.
        case yesNo
        /// A row of buttons: left and right move the selection, round from either end, and Return picks (OpenCode).
        case row
        /// Numbered options: the option's digit alone picks it and sends the answer, with no Return (OpenCode's question).
        case digits
    }

    /// The question the choices answer, as `AgentScreen.activity` reads it.
    public let question: String
    public let style: Style
    public let choices: [String]
    /// The choice the list's cursor is on (0-based), nil when the screen draws none.
    public let highlighted: Int?
    /// The choice Esc picks by itself, wherever the selection is (OpenCode's Reject and Cancel); nil when none.
    public let escape: Int?
    /// Esc first shrinks the prompt from fullscreen (OpenCode 2.x), so the Esc choice takes a second Esc, sent only once
    /// the prompt shows shrunk.
    public let shrinksFirst: Bool
    /// Why no key picks a choice now, said for the caller: OpenCode's box for an answer of your own may take the key
    /// (`AgentScreen.Opencode.digitsRefusal`). Nil when keys can.
    public let blocked: String?

    public init(question: String, style: Style, choices: [String], highlighted: Int?, escape: Int? = nil,
                shrinksFirst: Bool = false, blocked: String? = nil) {
        self.question = question
        self.style = style
        self.choices = choices
        self.highlighted = highlighted
        self.escape = escape
        self.shrinksFirst = shrinksFirst
        self.blocked = blocked
    }

    /// The 0-based choice an answer names: `choice` as numbered on screen (1-based), or `answer`, a
    /// choice's words ("Yes", or y/n for a y/n prompt). The error is a sentence for the caller.
    public func index(choice: Int?, answer: String?) -> Result<Int, AgentMenuError> {
        let listed = choices.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "; ")
        if let choice {
            guard (1...choices.count).contains(choice) else {
                return .failure(.init("choice is 1 to \(choices.count) here: \(listed)."))
            }
            return .success(choice - 1)
        }
        guard let raw = answer?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .failure(.init("Give choice (its number) or answer (its words). The choices: \(listed)."))
        }
        if let number = Int(raw) { return index(choice: number, answer: nil) }
        let wanted = Self.normalized(raw)
        if style == .yesNo {
            if ["y", "yes"].contains(wanted) { return .success(0) }
            if ["n", "no"].contains(wanted) { return .success(1) }
        }
        let labels = choices.map(Self.normalized)
        if let exact = labels.firstIndex(of: wanted) { return .success(exact) }
        let starting = labels.indices.filter { labels[$0].hasPrefix(wanted) }
        if starting.count == 1 { return .success(starting[0]) }
        return .failure(.init("“\(raw)” is \(starting.isEmpty ? "not one of the choices" : "the start of more than one choice"); give its number. The choices: \(listed)."))
    }

    /// The keys that pick choice `index` (key names as press_keys takes them): the arrows from the
    /// cursor to it, then Return; for a y/n prompt, the letter and Return. Arrows, not the choice's
    /// digit: some agents pick on the digit alone, and the Return after it would answer whatever comes
    /// next. Nil when the list's cursor is not drawn, so where the arrows would start is unknown.
    /// Esc alone for the choice Esc picks (twice when the first only shrinks the prompt). In a row of buttons, left or
    /// right the shorter way round from the selected one, then Return. For numbered options, the digit alone, which
    /// only options 1 to 9 have. Nil for every choice while `blocked`.
    public func keys(toPick index: Int) -> [String]? {
        guard blocked == nil, choices.indices.contains(index) else { return nil }
        if index == escape { return shrinksFirst ? ["escape", "escape"] : ["escape"] }
        switch style {
        case .yesNo:
            return [index == 0 ? "y" : "n", "enter"]
        case .list:
            guard let highlighted else { return nil }
            return Array(repeating: index > highlighted ? "down" : "up", count: abs(index - highlighted)) + ["enter"]
        case .row:
            guard let highlighted else { return nil }
            let right: Int = (index - highlighted + choices.count) % choices.count
            let left: Int = (highlighted - index + choices.count) % choices.count
            let steps: [String] = right <= left ? Array(repeating: "right", count: right) : Array(repeating: "left", count: left)
            return steps + ["enter"]
        case .digits:
            return index < 9 ? [String(index + 1)] : nil
        }
    }

    /// Why `keys(toPick:)` gives no keys for choice `index`, said for the caller.
    public func refusal(toPick index: Int) -> String {
        if let blocked { return blocked }
        let label = choices.indices.contains(index) ? choices[index] : "that choice"
        if style == .digits {
            return "OpenCode picks options 1 to 9 by their digit, and “\(label)” is option \(index + 1); nothing was typed. press_keys can answer: Down to it, then Return."
        }
        return "That screen does not show which choice is selected, so the way to “\(label)” is unknown; nothing was typed. press_keys can answer."
    }

    /// Whether this is the menu of `question`, the question the tab reports: the same words, read from the same screen.
    public func asks(_ question: String) -> Bool {
        self.question == question
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespaces)
    }
}

public struct AgentMenuError: Error, Equatable, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
}

extension AgentScreen {
    /// New for each launch of Next Term: question ids hash it (`questionID`).
    public static let launchNonce = UUID().uuidString.lowercased()

    /// The id of the question a tab's agent is asking (MCP's answer_agent takes it back): it changes
    /// whenever the tab asks a new question, even in the same words (`serial` is
    /// TabStatus.questionSerial), so an answer meant for one question never lands on the next. Not a
    /// secret, only a guard against stale answers. It hashes `nonce` too, new for each launch, so an id
    /// from before a restart never matches, though a restored tab keeps its id and its serial and
    /// question can come out the same (KTD17).
    public static func questionID(tab: String, serial: Int, question: String, nonce: String = launchNonce) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a
        for byte in "\(nonce)\n\(tab.lowercased())\n\(serial)\n\(question)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return "q_" + String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// The cursor agents draw beside the chosen line of a list.
    static let cursors: Set<Character> = ["❯", "›", ">", "▶", "▸", "●", "→", "➜"]
    /// An unchosen radio button (some lists draw one on every other line).
    static let unchosen: Set<Character> = ["○", "◯"]
    static let numberedChoice = try! NSRegularExpression(pattern: #"^(?:(\d{1,2})[.)]|\[(\d{1,2})\])\s+(\S.*)$"#)
    static let yesNo = try! NSRegularExpression(pattern: #"\(y/n\)|\[y/N\]|\[Y/n\]"#, options: [.caseInsensitive])
    /// A key hint after a choice: "(esc)", "(shift+tab)", Codex's "(y)".
    static let keyHint = try! NSRegularExpression(pattern: #"\s*\((?:esc|tab|shift\+tab|ctrl\+\w|\w)\)$"#, options: [.caseInsensitive])

    /// The menu under `question`, the one `activity` read from `lines`, for an agent to read: matched on `lines`, like
    /// with like, with its choices from `shown`, the same rows with stored keys masked over whole lines
    /// (`SecretMask.mask(window:rows:text:)`), so a key the screen split inside a choice shows none of it. Matched on
    /// `shown`, a key split across a form's question rows with no gutter is "••• •••" there, where the question has one
    /// "•••". Nil when either reads no menu, its question is another, or the two differ in their number of choices,
    /// their style or their cursor.
    public static func menu(asking question: String, screenLines lines: [String], shown: [String],
                            mask: SecretMask = .current) -> AgentMenu? {
        guard let read = menu(screenLines: lines, mask: mask), read.question == question,
              let masked = menu(screenLines: shown, mask: mask), masked.choices.count == read.choices.count,
              masked.style == read.style, masked.highlighted == read.highlighted else { return nil }
        return AgentMenu(question: question, style: masked.style, choices: masked.choices, highlighted: masked.highlighted,
                         escape: masked.escape, shrinksFirst: masked.shrinksFirst, blocked: masked.blocked)
    }

    /// The menu under the question an agent is asking (the one `activity` reports), or nil if the
    /// screen shows none.
    public static func menu(screenLines lines: [String], mask: SecretMask = .current) -> AgentMenu? {
        let bottom = ScreenText.lines(Array(lines.suffix(scannedLines)))
        if let asked = form(in: bottom, mask: mask) {
            guard let first = asked.row else { return nil }
            return formMenu(bottom, first: first, question: asked.question)
        }
        guard let (row, asked) = prompt(in: bottom, mask: mask) else { return nil }
        if matches(yesNo, bottom[row]) || (row + 1 < bottom.count && matches(yesNo, bottom[row + 1])) {
            return AgentMenu(question: asked, style: .yesNo, choices: ["Yes", "No"], highlighted: nil)
        }
        var choices: [String] = []
        var highlighted: Int?
        var numbered = false
        var started = false
        for index in (row + 1)..<bottom.count {
            let line = inner(bottom[index])
            if isEdge(line) {
                if started { break }
                continue
            }
            let (cursor, rest) = splitCursor(line)
            if let (number, label) = numberedLabel(rest) {
                guard !started || numbered, number == choices.count + 1 else {
                    if started { break }
                    continue
                }
                numbered = true
                started = true
                if cursor { highlighted = choices.count }
                choices.append(label)
                continue
            }
            if numbered { continue } // a long choice wrapped onto the next line
            guard cursor || started else { continue }
            if !started {
                // An unnumbered list whose cursor is not on its first line: the lines just above are choices too.
                started = true
                var above = index - 1
                while above > row {
                    let previous = inner(bottom[above])
                    if isEdge(previous) { break }
                    choices.insert(clean(splitCursor(previous).rest), at: 0)
                    above -= 1
                }
            }
            if cursor { highlighted = choices.count }
            choices.append(clean(rest))
        }
        guard choices.count >= 2 else { return nil }
        return AgentMenu(question: asked, style: .list, choices: choices, highlighted: highlighted)
    }

    /// The form's options, from option 1 down to its own rows. The row for an answer of your own
    /// ("Type something.", or what was typed there) and "Chat about this" are not choices, but the
    /// cursor can sit on them. Nil for a question that takes several answers (its options have
    /// checkboxes): one choice and Return does not answer it.
    private static func formMenu(_ lines: [String], first: Int, question: String) -> AgentMenu? {
        var choices: [String] = []
        var highlighted: Int?
        var chatNumbered: Bool?
        for line in lines[first...] {
            let (cursor, rest) = splitCursor(inner(line))
            if rest.hasSuffix("Chat about this"), matches(formRow, rest) {
                let number = numberedLabel(rest)?.0
                if cursor { highlighted = number.map { $0 - 1 } ?? choices.count }
                chatNumbered = number != nil
                break
            }
            guard let (number, label) = formOptionLabel(line), number == choices.count + 1 else { continue }
            if cursor { highlighted = choices.count }
            choices.append(label)
        }
        // Beside a preview there is no row of your own; otherwise it is the last numbered one.
        if chatNumbered != false, !choices.isEmpty { choices.removeLast() }
        guard choices.count >= 2, !choices.contains(where: { $0.hasPrefix("[") && $0.dropFirst(2).hasPrefix("]") }) else { return nil }
        return AgentMenu(question: question, style: .list, choices: choices, highlighted: highlighted)
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// A line without the box an agent may draw around its prompt ("┃" is OpenCode's).
    private static func inner(_ line: String) -> String {
        // By index, once over the line: Collection's dropLast() counts the whole line at each character it drops.
        func edge(_ c: Character) -> Bool { boxSides.contains(c) || c.isWhitespace }
        var start = line.startIndex, end = line.endIndex
        while start < end, edge(line[start]) { start = line.index(after: start) }
        while end > start, edge(line[line.index(before: end)]) { end = line.index(before: end) }
        return String(line[start..<end])
    }

    static let boxSides: Set<Character> = ["│", "|", "┃"]

    /// A blank line, a box's edge, or the hint line under a list: where the choices end. OpenCode's hints too
    /// ("↑↓ select … esc dismiss" under its questions, "⇆ select  enter confirm" beside its buttons).
    private static func isEdge(_ line: String) -> Bool {
        if line.isEmpty { return true }
        if let first = line.first, "╭╰┌└─━═".contains(first) { return true }
        let lower = line.lowercased()
        let hints = ["enter to select", "esc to cancel", "to navigate", "↑↓", "↑/↓", "esc dismiss", "⇆ select", "enter confirm"]
        return hints.contains { lower.contains($0) } || matches(listHint, line)
    }

    private static func splitCursor(_ line: String) -> (cursor: Bool, rest: String) {
        guard let first = line.first else { return (false, line) }
        let rest = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
        if cursors.contains(first), line.dropFirst().first?.isWhitespace ?? false { return (true, rest) }
        if unchosen.contains(first) { return (false, rest) }
        return (false, line)
    }

    private static func numberedLabel(_ text: String) -> (Int, String)? {
        let ns = text as NSString
        guard let match = numberedChoice.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let digits = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
        guard let number = Int(ns.substring(with: digits)) else { return nil }
        return (number, clean(ns.substring(with: match.range(at: 3))))
    }

    private static func clean(_ label: String) -> String {
        let range = NSRange(location: 0, length: (label as NSString).length)
        return keyHint.stringByReplacingMatches(in: label, range: range, withTemplate: "").trimmingCharacters(in: .whitespaces)
    }
}
