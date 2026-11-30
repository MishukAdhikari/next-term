import Foundation

/// A Markdown file read in the editor's Preview (the Edit | Preview switch): the text made ready for the renderer, the
/// files shown in Preview, and the way back from a place in the rendered text to a line of the file.
public enum MarkdownReading {
    /// Front matter at the top (`---` to `---` or `...`) left out, and outside fenced code: images as their alt text in
    /// italics (nothing is fetched), HTML links as Markdown links, an HTML image as its alt text, and the other common
    /// HTML tags of a README (`<p align>`, `<div>`, `<br>`, `<details>`, …) dropped, their text kept.
    public static func prepare(_ markdown: String) -> String {
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) {
            lines.removeSubrange(0...end)
        }
        var fenced = false
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fenced.toggle()
                out.append(line)
                continue
            }
            guard !fenced, line.contains("<") || line.contains("![") else {
                out.append(line)
                continue
            }
            let plain = plainLine(line)
            // A line that held only tags reads as a blank line, ending the paragraph above it.
            out.append(plain.trimmingCharacters(in: .whitespaces).isEmpty ? "" : plain)
        }
        return out.joined(separator: "\n")
    }

    private static let image = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#)
    private static let htmlImage = try? NSRegularExpression(pattern: #"<img\b[^>]*?\balt\s*=\s*["']([^"']*)["'][^>]*>"#, options: [.caseInsensitive])
    private static let htmlLink = try? NSRegularExpression(pattern: #"<a\b[^>]*?\bhref\s*=\s*["']([^"']*)["'][^>]*>(.*?)</a\s*>"#, options: [.caseInsensitive])
    private static let tags = try? NSRegularExpression(
        pattern: #"</?(?:p|div|span|img|br|hr|a|picture|source|details|summary|center|sub|sup|kbd|b|i|em|strong|u|h[1-6]|table|thead|tbody|tr|td|th|ul|ol|li|code|pre)\b[^>]*/?>"#,
        options: [.caseInsensitive])

    private static func plainLine(_ line: String) -> String {
        var text = line
        func replace(_ regex: NSRegularExpression?, _ template: (NSTextCheckingResult, NSString) -> String) {
            guard let regex else { return }
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return }
            let out = NSMutableString(string: text)
            for match in matches.reversed() { out.replaceCharacters(in: match.range, with: template(match, ns)) }
            text = out as String
        }
        func group(_ match: NSTextCheckingResult, _ n: Int, _ ns: NSString) -> String {
            match.range(at: n).location == NSNotFound ? "" : ns.substring(with: match.range(at: n))
        }
        func quiet(_ alt: String) -> String {
            let words = alt.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "")
            return words.isEmpty ? "" : "*" + words + "*"
        }
        replace(image) { match, ns in quiet(group(match, 1, ns)) }
        replace(htmlImage) { match, ns in quiet(group(match, 1, ns)) }
        replace(htmlLink) { match, ns in
            let words = group(match, 2, ns).trimmingCharacters(in: .whitespaces)
            let destination = group(match, 1, ns)
            return words.isEmpty ? "" : "[\(words)](\(destination))"
        }
        replace(tags) { _, _ in "" }
        return text
    }

    /// The ATX headings' lines (`# …` to `###### …`), 0-based, in order, outside fenced code and front matter: the
    /// headings the renderer draws, so the nth drawn heading is on the nth of these lines.
    public static func headingLines(of markdown: String) -> [Int] {
        var lines: [Int] = []
        var fenced = false
        let all = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var first = 0
        if all.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = all.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) {
            first = end + 1
        }
        for (number, raw) in all.enumerated() where number >= first {
            var trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fenced.toggle()
                continue
            }
            if fenced { continue }
            // A heading in a quote is drawn as one too.
            while trimmed.hasPrefix(">") { trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " ",
               !trimmed.dropFirst(hashes).trimmingCharacters(in: CharacterSet(charactersIn: "# ")).isEmpty {
                lines.append(number)
            }
        }
        return lines
    }

    /// The line of `markdown` (0-based) that a place in the rendered text comes from, about: after the heading the place
    /// falls under (`heading`, the nth drawn, nil before the first), the first line holding the start of the words
    /// there (`words`); else that heading's line, or the first line.
    public static func sourceLine(heading: Int?, words: String, in markdown: String) -> Int {
        let headings = headingLines(of: markdown)
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let start: Int, end: Int
        if let heading, !headings.isEmpty {
            let index = min(max(heading, 0), headings.count - 1)
            start = headings[index]
            end = index + 1 < headings.count ? headings[index + 1] : lines.count
        } else {
            start = 0
            end = headings.first ?? lines.count
        }
        // The words' first few, as they are written; the renderer drops markup, so fewer of them until a run is found.
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0.isWhitespace })
        let span = start..<min(max(end, start + 1), lines.count)
        for count in stride(from: min(4, words.count), through: 1, by: -1) {
            let probe = words.prefix(count).joined(separator: " ")
            guard probe.count >= 4 || (count == words.count && probe.count >= 3) else { continue }
            for number in span where lines[number].contains(probe) { return number }
        }
        return start
    }
}

/// The Markdown files last shown in Preview rather than Edit, by path, newest first, the newest 500. Any other file
/// opens in Edit. A renamed file is a new path and opens in Edit.
public struct MarkdownReadingChoices: Equatable, Sendable {
    public static let limit = 500
    public static let defaultsKey = "markdownReadingChoices"

    /// Newest first.
    public private(set) var paths: [String]

    public init(paths: [String] = []) {
        var seen = Set<String>()
        self.paths = Array(paths.filter { seen.insert($0).inserted }.prefix(Self.limit))
    }

    /// Whether the file was last shown in Preview.
    public func showsPreview(_ path: String) -> Bool { paths.contains(path) }

    /// Preview remembered as the newest (the oldest beyond the limit forgotten), or Edit, which forgets the file.
    public mutating func set(_ preview: Bool, for path: String) {
        paths.removeAll { $0 == path }
        guard preview else { return }
        paths.insert(path, at: 0)
        if paths.count > Self.limit { paths.removeLast(paths.count - Self.limit) }
    }

    public func encoded() -> Data {
        (try? JSONEncoder().encode(paths)) ?? Data()
    }

    /// What was saved; anything unreadable reads as none.
    public static func decode(_ data: Data?) -> MarkdownReadingChoices {
        guard let data, let paths = try? JSONDecoder().decode([String].self, from: data) else { return MarkdownReadingChoices() }
        return MarkdownReadingChoices(paths: paths)
    }
}
