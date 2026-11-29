import Foundation

/// A session's token budget (the owner: "if they ask budget, a very light budget indicator may stay in bottom"): set when
/// the user asks (an agent's `set_token_budget`, or the chat's usage line), shown under the composer only while set,
/// never enforced. What it counts is what the agent itself recorded for the whole session, never an estimate.
public enum TokenBudget {
    /// From this much of the budget on, the indicator is amber.
    public static let warnFraction = 0.9

    /// "2M", "500k", "1.5m", "2000000", or a number: the tokens, or nil for anything else (0 is a valid "clear").
    public static func parse(_ raw: Any) -> Int? {
        if MCPServer.isBoolean(raw) { return nil }
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            return value >= 0 && value <= 1e12 && value == value.rounded() ? Int(value) : nil
        }
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ""),
              !text.isEmpty else { return nil }
        var digits = text
        var scale = 1.0
        if digits.hasSuffix("k") { scale = 1_000; digits.removeLast() }
        else if digits.hasSuffix("m") { scale = 1_000_000; digits.removeLast() }
        guard let value = Double(digits.trimmingCharacters(in: .whitespaces)), value >= 0, value * scale <= 1e12 else { return nil }
        return Int((value * scale).rounded())
    }

    /// "1.2M of 2M budget", and how far along (0 up; past 1 over budget).
    public static func words(spent: Int, budget: Int) -> (text: String, fraction: Double) {
        let fraction = budget > 0 ? Double(spent) / Double(budget) : 0
        return ("\(AgentUsage.tokens(spent)) of \(AgentUsage.tokens(budget)) budget", fraction)
    }
}

/// A session's tokens so far, folded from its transcript's records (plan 050 KTD5) as it grows: Claude Code's each
/// message's fresh input, cache writes and output (cache reads apart, as a budget counts them), each message once though
/// its usage repeats on every record of it; Codex's own running total (total_token_usage), its cached input apart.
/// Feed it what was appended, or let an `AgentFileTail` feed it records.
public struct TokenSpend: AgentRecordProjection {
    public let kind: AgentTranscript.Kind
    /// Claude: each message's tokens by id (the last record of it wins).
    private var messages: [String: Int] = [:]
    private var unnamed = 0
    /// Codex: the last running total read.
    private var codexTotal = 0
    private var lines = AgentLineBuffer()

    public init(kind: AgentTranscript.Kind) { self.kind = kind }

    /// The session's tokens so far.
    public var total: Int {
        switch kind {
        case .claude: return messages.values.reduce(unnamed, +)
        case .codex: return codexTotal
        case .commandCode, .opencode: return 0
        }
    }

    /// Only the lines that can carry it are decoded; Command Code's tokens are not counted for a budget.
    public var markers: [Data]? {
        switch kind {
        case .claude: return [Data("\"usage\"".utf8)]
        case .codex: return [Data("\"token_count\"".utf8)]
        case .commandCode, .opencode: return []
        }
    }

    /// Feeds the bytes appended to the transcript; a line not yet ended waits for the rest of it.
    public mutating func feed(_ data: Data) {
        let markers = self.markers ?? []
        for (_, line) in lines.lines(data) where markers.contains(where: { line.range(of: $0) != nil }) {
            for record in AgentRecordDecoder.records(line: line, format: kind) { take(record) }
        }
    }

    public mutating func take(_ record: AgentRecord) {
        guard case .usage(let usage) = record.kind else { return }
        switch kind {
        case .claude:
            guard let last = usage.last else { return }
            let tokens = last.input + last.cacheWritten + last.output
            if let id = usage.messageID { messages[id] = tokens } else { unnamed += tokens }
        case .codex:
            guard let total = usage.total else { return }
            codexTotal = total.input + total.output
        case .commandCode, .opencode:
            return
        }
    }

    public mutating func reset() {
        messages = [:]
        unnamed = 0
        codexTotal = 0
        lines.clear()
    }
}
