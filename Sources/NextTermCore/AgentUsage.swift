import Foundation

/// How full an agent's context is, read from the tail of the transcript its own screen writes (the one
/// `AgentTranscript` finds): Claude Code's last main-chain assistant message, or Codex's last `token_count` event.
/// Nothing is sent anywhere; it is shown on the agent's tab.
public struct AgentUsage: Equatable, Sendable {
    /// Tokens the last request held in its context.
    public var used: Int
    /// The context window those tokens count against.
    public var window: Int
    /// The model, when the transcript names it.
    public var model: String?
    /// Codex's rate limits, as it reports them (Claude Code's transcript has none).
    public var limits: [Limit]

    public struct Limit: Equatable, Sendable {
        /// Minutes the limit spans (300 is the 5-hour one, 10,080 the weekly one).
        public var minutes: Int?
        public var usedPercent: Double
        public var resetsAt: Date?

        public init(minutes: Int?, usedPercent: Double, resetsAt: Date?) {
            self.minutes = minutes
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
        }

        /// "5-hour limit", "weekly limit", or "limit".
        public var name: String {
            switch minutes {
            case 300?: return "5-hour limit"
            case 10_080?: return "weekly limit"
            case let minutes? where minutes % 1440 == 0: return "\(minutes / 1440)-day limit"
            case let minutes? where minutes % 60 == 0: return "\(minutes / 60)-hour limit"
            default: return "limit"
            }
        }
    }

    /// The last request's tokens by kind, when the transcript gives them (Claude Code's and Codex's do).
    public var breakdown: Breakdown?

    public struct Breakdown: Equatable, Sendable {
        /// Input not read from a cache.
        public var input: Int
        public var cacheRead: Int
        public var cacheWritten: Int
        public var output: Int

        public init(input: Int, cacheRead: Int, cacheWritten: Int, output: Int) {
            self.input = input
            self.cacheRead = cacheRead
            self.cacheWritten = cacheWritten
            self.output = output
        }
    }

    public init(used: Int, window: Int, model: String? = nil, limits: [Limit] = [], breakdown: Breakdown? = nil) {
        self.used = used
        self.window = window
        self.model = model
        self.limits = limits
        self.breakdown = breakdown
    }

    /// Whole percent of the window used, 0 to 100.
    public var percent: Int {
        guard window > 0 else { return 0 }
        return min(100, max(0, Int((Double(used) / Double(window) * 100).rounded())))
    }

    /// From this much on, the tab marks it.
    public static let warnPercent = 80

    /// "42%", for the pane header.
    public var short: String { "\(percent)%" }

    /// "Context 84k of 200k (42%)", then a line per rate limit, for the tab's hover tip.
    public var lines: [String] {
        var lines = ["Context \(Self.tokens(used)) of \(Self.tokens(window)) (\(percent)%)"]
        for limit in limits { lines.append("\(limit.name.prefix(1).uppercased() + String(limit.name.dropFirst())) \(Int(limit.usedPercent.rounded()))%") }
        return lines
    }

    /// For `list_tabs`: `used`, `window` and `percent`, with `model` and `limits` when known.
    public var fields: [String: Any] {
        var fields: [String: Any] = ["used": used, "window": window, "percent": percent]
        if let model { fields["model"] = model }
        if !limits.isEmpty {
            fields["limits"] = limits.map { limit -> [String: Any] in
                var item: [String: Any] = ["name": limit.name, "used_percent": Int(limit.usedPercent.rounded())]
                if let resets = limit.resetsAt { item["resets_at"] = ISO8601DateFormatter().string(from: resets) }
                return item
            }
        }
        return fields
    }

    /// 950, 84k, 1.2M.
    public static func tokens(_ count: Int) -> String {
        if count < 1000 { return "\(count)" }
        if count < 1_000_000 { return "\(Int((Double(count) / 1000).rounded()))k" }
        let millions = Double(count) / 1_000_000
        return millions == millions.rounded() ? "\(Int(millions))M" : String(format: "%.1fM", millions)
    }

    // MARK: reading

    /// Claude Code's window: 1M for a model named with it (`[1m]`, `-1m`) or once a request held more than 200k,
    /// else 200k. Its transcript does not say which.
    public static func claudeWindow(model: String?, used: Int) -> Int {
        let name = model?.lowercased() ?? ""
        if name.contains("[1m]") || name.hasSuffix("-1m") || used > 200_000 { return 1_000_000 }
        return 200_000
    }

    /// The usage the tail's last record of it gives, or nil when there is none. A partial first or last line is skipped.
    public static func read(tail: Data, kind: AgentTranscript.Kind) -> AgentUsage? {
        // Command Code's usage is not read for the line.
        guard let markers = Fold(format: kind).markers, !markers.isEmpty else { return nil }
        var lines: [Data] = []
        var start = tail.startIndex
        while start < tail.endIndex {
            let end = tail[start...].firstIndex(of: 0x0A) ?? tail.endIndex
            if end > start { lines.append(tail.subdata(in: start..<end)) }
            start = end < tail.endIndex ? tail.index(after: end) : end
        }
        for line in lines.reversed() where markers.contains(where: { line.range(of: $0) != nil }) {
            for record in AgentRecordDecoder.records(line: line, format: kind).reversed() {
                if let usage = AgentUsage(record, format: kind) { return usage }
            }
        }
        return nil
    }

    /// The usage one record gives: Claude Code's main conversation's request that held tokens, or Codex's last request
    /// against its window; nil for any other record, and for Command Code's.
    public init?(_ record: AgentRecord, format: AgentFormat) {
        guard case .usage(let usage) = record.kind, let last = usage.last else { return nil }
        let breakdown = Breakdown(input: last.input, cacheRead: last.cacheRead, cacheWritten: last.cacheWritten, output: last.output)
        switch format {
        case .claude:
            guard !record.isSidechain else { return nil }
            let used = last.input + last.cacheWritten + last.cacheRead
            guard used > 0 else { return nil }
            self.init(used: used, window: Self.claudeWindow(model: usage.model, used: used), model: usage.model, breakdown: breakdown)
        case .codex:
            // Codex counts cached input inside its input; its own total when it gives one.
            let used = usage.lastTotal > 0 ? usage.lastTotal : last.input + last.cacheRead + last.output
            guard used > 0, let window = usage.window, window > 0 else { return nil }
            self.init(used: used, window: window, limits: usage.limits, breakdown: breakdown)
        case .commandCode, .opencode:
            return nil
        }
    }

    /// The usage line as a projection of the transcript's records: the last request that gives one.
    public struct Fold: AgentRecordProjection {
        public let format: AgentFormat
        public private(set) var usage: AgentUsage?

        public init(format: AgentFormat) { self.format = format }

        public var markers: [Data]? {
            switch format {
            case .claude: return [Data("\"usage\"".utf8)]
            case .codex: return [Data("\"token_count\"".utf8)]
            case .commandCode, .opencode: return []
            }
        }

        public mutating func take(_ record: AgentRecord) {
            if let found = AgentUsage(record, format: format) { usage = found }
        }

        public mutating func reset() { usage = nil }
    }
}
