import Foundation

/// A Markdown file read in the editor's Preview (the Edit | Preview switch): the files shown in Preview, and the way back
/// from a place in the rendered text to a line of the file. MarkdownDocument reads the file into blocks.
public enum MarkdownReading {
    /// The headings' lines (0-based), in order, as the Preview draws them (MarkdownDocument): ATX (`# …`), setext (text
    /// over `===` or `---`) and HTML (`<h2>`) headings, nested ones in quotes and lists too, none in code or front
    /// matter. The nth drawn heading is on the nth of these lines.
    public static func headingLines(of markdown: String) -> [Int] {
        MarkdownDocument.headingLines(MarkdownDocument.parse(markdown).blocks)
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
