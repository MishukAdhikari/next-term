import Foundation

/// What the chat's working row says while a call runs (plan 050 R25): the tool, what it runs (in mono), how long it has
/// run, and its last few lines of output when the agent streams them, so a long command shows it is alive:
/// "Bash · swift build -c release · 2 min 14 s".
public struct ChatProgress: Equatable, Sendable {
    /// The tool's name: Bash, Edit, Read, or a word for the kind when the title names none.
    public var name: String
    /// What it runs or works on: the command or path, whole (the row truncates it); empty when the title is the name.
    public var subject: String
    /// Whole seconds it has run, when known.
    public var seconds: Int?
    /// Its last lines of output, at most `tailLines`, empty ones left out.
    public var tail: [String]

    public init(name: String, subject: String, seconds: Int?, tail: [String]) {
        self.name = name
        self.subject = subject
        self.seconds = seconds
        self.tail = tail
    }

    /// How many lines of live output the row shows under the call.
    public static let tailLines = 3
    /// The longest output line the row keeps: it truncates anyway, and a minified line is not laid out whole.
    public static let tailCharacters = 400

    /// The row for `tool`, which has run `seconds`.
    public static func of(_ tool: ChatTool, seconds: Int?) -> ChatProgress {
        let parts = ChatRisk.split(title: tool.title)
        let name: String
        var subject: String
        if let named = parts.name {
            name = named
            subject = parts.input
        } else {
            name = kindName(tool.kind)
            subject = ChatRisk.commandWords(tool.title, kind: tool.kind)
            if subject.isEmpty { subject = tool.title }
        }
        if subject == name { subject = "" }
        return ChatProgress(name: name, subject: ACPSession.oneLine(subject, limit: ACPSession.wholeLimit), seconds: seconds,
                            tail: tail(of: tool.output))
    }

    /// The row's words: the name, the subject and the time, joined by middle dots.
    public var words: String {
        var parts = [name]
        if !subject.isEmpty { parts.append(subject) }
        if let seconds { parts.append(Self.duration(seconds)) }
        return parts.joined(separator: ChatUsageLine.separator)
    }

    /// A tool kind as the row names it when the title gives no name (an ACP agent's or Codex's call).
    static func kindName(_ kind: String) -> String {
        switch kind {
        case "execute": return "Command"
        case "edit": return "Edit"
        case "read": return "Read"
        case "search": return "Search"
        case "fetch": return "Fetch"
        case "think": return "Agent"
        default: return "Tool"
        }
    }

    /// "8 s", "2 min 14 s", "1 h 3 min".
    public static func duration(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        let unit = ChatUsageLine.unitSpace
        if seconds < 60 { return "\(seconds)\(unit)s" }
        if seconds < 3600 { return "\(seconds / 60)\(unit)min \(seconds % 60)\(unit)s" }
        return "\(seconds / 3600)\(unit)h \((seconds % 3600) / 60)\(unit)min"
    }

    /// The last `count` lines of `output` with text, each as the terminal last drew it (a progress bar's `\r` rewrites
    /// kept to their last), cut to `tailCharacters`. Only the output's end is looked at, however long it is.
    public static func tail(of output: String, count: Int = tailLines) -> [String] {
        guard count > 0, !output.isEmpty else { return [] }
        // The end is enough: a few lines, however long the output (a build's can be half a megabyte).
        let end = output.utf8.count > 16_384 ? String(decoding: Array(output.utf8.suffix(16_384)) as [UInt8], as: UTF8.self) : output
        var lines: [String] = []
        for raw in end.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            let drawn = raw.split(separator: "\r", omittingEmptySubsequences: true).last.map(String.init) ?? ""
            let line = ACPSession.oneLine(drawn, limit: tailCharacters)
            guard !line.isEmpty else { continue }
            lines.append(line)
            if lines.count == count { break }
        }
        return lines.reversed()
    }

    /// Whole seconds a call has run at `now`: from when its file says it started, else as the agent last said (Claude
    /// Code's tool_progress, its own clock), else from when the chat first saw it run. The latest of what is known wins,
    /// so a report a second old never sets the time back.
    public static func seconds(started: Date?, reported: Double?, firstSeen: Date?, now: Date) -> Int? {
        var known: [Double] = []
        if let started { known.append(now.timeIntervalSince(started)) }
        if let reported { known.append(reported) }
        if let firstSeen { known.append(now.timeIntervalSince(firstSeen)) }
        guard let longest = known.max() else { return nil }
        // A clock that disagrees (a file's time ahead of the Mac's) never shows a time below zero, or past a day.
        return Int(min(max(longest, 0), 86_400 * 7).rounded(.down))
    }
}
