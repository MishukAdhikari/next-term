import Foundation
import Testing
@testable import NextTermCore

/// The chat's usage line: what the agent records, in calm words with tabular figures.
@Suite struct ChatUsageLineTests {
    @Test func theLineGivesTokensAndThePercentOfContext() {
        let usage = AgentUsage(used: 190_000, window: 200_000)
        #expect(ChatUsageLine.text(usage) == "190k tokens \u{00B7} 95% of context")
        #expect(ChatUsageLine.parts(usage).nearLimit)
        #expect(!ChatUsageLine.parts(AgentUsage(used: 84_000, window: 200_000)).nearLimit)
        #expect(ChatUsageLine.text(AgentUsage(used: 950, window: 200_000)) == "950 tokens \u{00B7} 0% of context")
    }

    @Test func theTooltipBreaksTheLastRequestDown() {
        let usage = AgentUsage(used: 189_200, window: 200_000, model: "claude-opus-5-5",
                               breakdown: .init(input: 1_200, cacheRead: 180_000, cacheWritten: 8_000, output: 800))
        let tip = ChatUsageLine.tooltip(usage, locale: Locale(identifier: "en_US"))
        #expect(tip == "Context: 189,200 of 200,000 tokens (95%)\nLast request: input 1,200, cache read 180,000, cache written 8,000, output 800\nModel: claude-opus-5-5")
        // No breakdown, no model: the context alone.
        #expect(ChatUsageLine.tooltip(AgentUsage(used: 5_000, window: 200_000), locale: Locale(identifier: "en_US")) == "Context: 5,000 of 200,000 tokens (3%)")
    }

    @Test func claudeAndCodexTranscriptsGiveTheBreakdown() {
        let claude = #"{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_read_input_tokens":2000,"cache_creation_input_tokens":300,"output_tokens":40}}}"#
        let c = AgentUsage.read(tail: Data((claude + "\n").utf8), kind: .claude)
        #expect(c?.breakdown == .init(input: 10, cacheRead: 2000, cacheWritten: 300, output: 40))
        let codex = #"{"payload":{"type":"token_count","info":{"model_context_window":258000,"last_token_usage":{"input_tokens":5000,"cached_input_tokens":4000,"output_tokens":200,"total_tokens":5200}}}}"#
        let x = AgentUsage.read(tail: Data((codex + "\n").utf8), kind: .codex)
        #expect(x?.breakdown == .init(input: 1000, cacheRead: 4000, cacheWritten: 0, output: 200))
    }

    @Test func aSessionTakesTheAgentsOwnUsageOnly() {
        var session = ACPSession()
        #expect(session.contextUsage == nil)
        session.apply(update: .object(["update": .object(["sessionUpdate": .string("usage_update"), "used": .number(12_000), "size": .number(200_000)])]))
        #expect(session.contextUsage == AgentUsage(used: 12_000, window: 200_000))
    }

    /// One separator, single spaces (plan 050 R36): the view kerns it for room, it never types a run of spaces.
    @Test func theSeparatorIsOneDotBetweenSingleSpaces() {
        #expect(ChatUsageLine.separator == " \u{00B7} ")
        #expect(!ChatUsageLine.separator.contains("  "))
        let lines = [
            ChatUsageLine.text(AgentUsage(used: 190_000, window: 200_000)),
            ChatProgress(name: "Bash", subject: "swift build", seconds: 134, tail: []).words,
        ]
        for line in lines { #expect(!line.contains("  ") && line.contains(ChatUsageLine.separator), "\(line)") }
    }

    /// A unit never wraps away from its number: a no-break space before "s", "min" and "h".
    @Test func durationsHoldTheirUnitsToTheirNumbers() {
        let nbsp = "\u{00A0}"
        #expect(ChatProgress.duration(8) == "8" + nbsp + "s")
        #expect(ChatProgress.duration(134) == "2" + nbsp + "min 14" + nbsp + "s")
        #expect(ChatProgress.duration(3_779) == "1" + nbsp + "h 2" + nbsp + "min")
        #expect(LiveChat.turnWords(4_000) == "Done in 4" + nbsp + "s")
        #expect(LiveChat.turnWords(125_000) == "Done in 2" + nbsp + "min 5" + nbsp + "s")
        for words in [ChatProgress.duration(134), LiveChat.turnWords(125_000)] {
            #expect(!words.contains(" s") && !words.contains(" min"), "\(words)")
        }
    }
}
