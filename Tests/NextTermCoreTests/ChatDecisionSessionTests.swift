import Testing
@testable import NextTermCore

/// The card an agent session's own request makes (plan 047).
@Suite struct ChatDecisionSessionTests {
    private func pending(_ params: ACPWire.Value, question: Bool = false, highlight: Int = 0) -> ACPSession.Permission {
        var session = ACPSession()
        session.requested(permission: .string("p"), params: params, question: question)
        if highlight != 0 { session.moveHighlight(highlight) }
        return session.pending!
    }

    @Test func aPermissionKeepsItsOptionsKindsAndHighlight() {
        let permission = pending(.object([
            "toolCall": .object(["toolCallId": .string("t"), "title": .string("Edit(Login.swift)")]),
            "options": .array([
                .object(["optionId": .string("a"), "name": .string("Allow"), "kind": .string("allow_once")]),
                .object(["optionId": .string("b"), "name": .string("Allow always"), "kind": .string("allow_always")]),
                .object(["optionId": .string("c"), "name": .string("Reject"), "kind": .string("reject_once")]),
            ]),
        ]), highlight: 2)
        let card = ChatDecision.from(permission: permission, agent: "Gemini CLI")
        #expect(card.title == permission.action)
        #expect(card.lead == "Gemini CLI asks to:")
        #expect(card.choices.map(\.name) == ["Allow", "Allow always", "Reject"])
        #expect(card.choices.map(\.number) == [1, 2, 3])
        #expect(card.choices.map(\.needsMac) == [false, true, false])
        #expect(card.highlighted == 2 && card.rejectIndex == 2 && card.defaultIndex == 0)
        #expect(!card.isQuestion)
        // The words the tab reports for it, so answer_agent's question is the card's.
        #expect(card.question == ACPTranscript.question(permission))
    }

    @Test func aQuestionHasNoLeadAndNoReject() {
        let permission = pending(.object([
            "toolCall": .object(["toolCallId": .string("q"), "title": .string("Which environment")]),
            "options": .array([
                .object(["optionId": .string("0"), "name": .string("Staging"), "kind": .string("allow_once")]),
                .object(["optionId": .string("1"), "name": .string("Production"), "kind": .string("allow_once")]),
            ]),
        ]), question: true, highlight: 1)
        let card = ChatDecision.from(permission: permission, agent: "Claude Code")
        #expect(card.isQuestion && card.lead == nil && card.rejectIndex == nil)
        #expect(card.title == permission.action + "?")
        #expect(card.highlighted == 1)
        #expect(card.question == ACPTranscript.question(permission))
    }

    // MARK: plan 050 U15

    private static func option(_ id: String, _ name: String, _ kind: String) -> ACPWire.Value {
        .object(["optionId": .string(id), "name": .string(name), "kind": .string(kind)])
    }

    private static let options: ACPWire.Value = .array([option("a", "Allow", "allow_once"), option("n", "Reject", "reject_once")])

    private static func request(_ callID: String) -> ACPWire.Value {
        .object(["toolCall": .object(["toolCallId": .string(callID)]), "options": options])
    }

    private static func call(_ id: String, _ title: String) -> ACPWire.Value {
        .object(["update": .object(["sessionUpdate": .string("tool_call"), "toolCallId": .string(id), "title": .string(title),
                                    "kind": .string("execute"), "status": .string("pending")])])
    }

    @Test func anACPPermissionKeepsItsQuestionMark() {
        let permission = pending(.object([
            "toolCall": .object(["toolCallId": .string("t"), "title": .string("Run `ls`?")]),
            "options": Self.options,
        ]))
        #expect(permission.action == "Run `ls`?")
        let card = ChatDecision.from(permission: permission, agent: "Gemini CLI")
        #expect(card.title == "Run `ls`?")
        // One question mark, not two.
        #expect(card.question == "Do you want to allow: Run `ls`?")
        #expect(ACPTranscript.question(permission) == "Do you want to allow: Run `ls`?")
    }

    @Test func aQuestionWithItsOwnMarkGetsNoSecond() {
        let permission = pending(.object([
            "toolCall": .object(["toolCallId": .string("q"), "title": .string("Which one?")]),
            "options": .array([Self.option("0", "A", "allow_once"), Self.option("1", "B", "allow_once")]),
        ]), question: true)
        #expect(ChatDecision.from(permission: permission, agent: "Claude Code").title == "Which one?")
    }

    /// The session's blocks as the chat draws them, the open card's call among them.
    private func card(_ session: ACPSession, folder: String = "/work/proj") -> ChatDecision? {
        guard let pending = session.pending else { return nil }
        let blocks = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        let tool = ChatDecision.waitingTool(in: blocks, callID: pending.toolCallID)
        return ChatDecision.from(permission: pending, agent: "Gemini CLI")
            .about(tool, folder: folder, earlier: ChatTool.tools(in: blocks), confirming: false)
    }

    @Test func theCardSaysWhatItRunsAndItsRisk() throws {
        var session = ACPSession()
        session.prompted("go")
        session.apply(update: Self.call("t1", "Bash(rm -rf build)"))
        session.requested(permission: .string("p1"), params: Self.request("t1"))
        let shown = try #require(card(session))
        #expect(shown.preview == .command("rm -rf build"))
        #expect(shown.risk?.words == "Deletes files \u{00B7} can't undo")
        #expect(!shown.askedAgain && shown.stateWords == nil)
        // Its call's row reads "Waiting for you" until the answer arrives.
        let blocks = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        let tool = try #require(ChatDecision.waitingTool(in: blocks, callID: "t1"))
        let marked = ChatTool.tools(in: ChatDecision.markWaiting(blocks, tool: tool))
        #expect(marked.filter(\.waiting).map(\.callID) == ["t1"])
    }

    /// Covers AE3: No, then the same command asked again, says so; a different command does not.
    @Test func theSameCommandAskedAgainAfterANoSaysSo() throws {
        var session = ACPSession()
        session.prompted("go")
        session.apply(update: Self.call("t1", "Bash(rm -rf build)"))
        session.requested(permission: .string("p1"), params: Self.request("t1"))
        _ = session.choose(1) // Reject
        session.apply(update: Self.call("t2", "Bash(rm -rf build)"))
        session.requested(permission: .string("p2"), params: Self.request("t2"))
        let again = try #require(card(session))
        #expect(again.askedAgain && again.stateWords == "Asked again")
        _ = session.choose(0)
        session.apply(update: Self.call("t3", "Bash(rm -rf dist)"))
        session.requested(permission: .string("p3"), params: Self.request("t3"))
        #expect(try #require(card(session)).askedAgain == false)
    }

    @Test func anAllowAlwaysOnTheMacSaysSo() throws {
        var session = ACPSession()
        session.apply(update: Self.call("t1", "Bash(ls)"))
        session.requested(permission: .string("p1"), params: Self.request("t1"))
        let pending = try #require(session.pending)
        let card = ChatDecision.from(permission: pending, agent: "Gemini CLI").about(nil, folder: nil, earlier: [], confirming: true)
        #expect(card.confirming && card.stateWords == "Confirm on the Mac")
        #expect(card.risk == nil && card.preview == nil)
    }

    @Test func anInterruptDuringACardClosesItAsCancelled() {
        var session = ACPSession()
        session.prompted("go")
        session.apply(update: Self.call("t1", "Bash(ls)"))
        session.requested(permission: .string("p1"), params: Self.request("t1"))
        session.turnEnded("cancelled")
        #expect(session.pending == nil)
        #expect(session.items.contains(.permission(action: "Bash(ls)", answer: "Cancelled")))
        let blocks = ChatTranscript.blocks(from: session, expanded: [], thoughtTimes: [:])
        #expect(ChatDecision.waitingTool(in: blocks, callID: nil) == nil)
    }

    /// A terminal agent's screen names no call: with two Bash calls open, the card takes the one its question names, and
    /// none (no preview, no risk) when the question names neither; a subagent's open parent never counts.
    @Test func withParallelCallsOpenTheCardTakesOnlyTheOneItsQuestionNames() {
        func row(_ id: String, _ title: String, children: [ChatBlock] = []) -> ChatBlock {
            ChatBlock(id: id, content: .tool(ChatTool(callID: id, title: title, kind: "execute", status: .inProgress, output: "",
                                                      expanded: false, children: children)))
        }
        let blocks: [ChatBlock] = [row("a", "Bash(rm -rf build)"), row("b", "Bash(ls)")]
        #expect(ChatDecision.waitingTool(in: blocks, callID: nil, question: "Run rm -rf build?")?.callID == "a")
        #expect(ChatDecision.waitingTool(in: blocks, callID: nil, question: "Do you want to proceed?") == nil)
        #expect(ChatDecision.waitingTool(in: blocks, callID: nil) == nil)
        let card = ChatDecision.from(question: "Do you want to proceed?", choices: ["Yes", "No"], highlighted: 0, escape: 1)
            .about(ChatDecision.waitingTool(in: blocks, callID: nil, question: "Do you want to proceed?"), folder: "/work/proj",
                   earlier: [], confirming: false)
        #expect(card.preview == nil && card.risk == nil)
        // One call open: it, as before, even under a Task whose subagent runs it.
        let nested: [ChatBlock] = [row("t", "Task(review)", children: [row("c", "Bash(rm -rf build)")])]
        #expect(ChatDecision.waitingTool(in: nested, callID: nil, question: "Do you want to proceed?")?.callID == "c")
        #expect(ChatDecision.waitingTool(in: [row("b", "Bash(ls)")], callID: nil)?.callID == "b")
    }

    /// Several calls open and a question naming none: the card shows no guessed preview, but the row still reads
    /// "Waiting for you" when only one of them asks before it runs (a Read beside a Bash); two that could ask, none.
    @Test func theBlockedRowIsMarkedWhenOnlyOneOpenCallAsks() throws {
        func row(_ id: String, _ title: String, _ kind: String, background: Bool = false) -> ChatBlock {
            var tool = ChatTool(callID: id, title: title, kind: kind, status: .inProgress, output: "", expanded: false)
            tool.background = background
            return ChatBlock(id: id, content: .tool(tool))
        }
        let question = "Do you want to proceed?"
        let mixed: [ChatBlock] = [row("r", "Read(/work/a.swift)", "read"), row("g", "Grep(TODO)", "search"),
                                  row("b", "Bash(make)", "execute")]
        #expect(ChatDecision.waitingTool(in: mixed, callID: nil, question: question) == nil)
        let blocked = try #require(ChatDecision.blockedTool(in: mixed, callID: nil, question: question))
        #expect(blocked.callID == "b")
        let marked = ChatTool.tools(in: ChatDecision.markWaiting(mixed, tool: blocked))
        #expect(marked.filter(\.waiting).map(\.callID) == ["b"])
        // Two that could ask: neither is marked.
        let two: [ChatBlock] = [row("a", "Bash(make)", "execute"), row("e", "Edit(/work/a.swift)", "edit")]
        #expect(ChatDecision.blockedTool(in: two, callID: nil, question: question) == nil)
        // A subagent's launch never asks; a background command never waits.
        let launch: [ChatBlock] = [row("t", "Task(review)", "other"), row("bg", "Bash(npm run dev)", "execute", background: true),
                                   row("w", "WebFetch(https://example.com)", "fetch")]
        #expect(ChatDecision.blockedTool(in: launch, callID: nil, question: question)?.callID == "w")
        // The card's own call wins, and a request that names a call never falls back.
        #expect(ChatDecision.blockedTool(in: two, callID: nil, question: "Run make?")?.callID == "a")
        #expect(ChatDecision.blockedTool(in: mixed, callID: "gone", question: question) == nil)
        // A background command alone is no open call at all.
        #expect(ChatDecision.waitingTool(in: [row("bg", "Bash(npm run dev)", "execute", background: true)], callID: nil) == nil)
    }

    @Test func aChangeShowsItsFirstLinesAndTheRestOnOpenDiff() {
        let lines: [String] = (1...30).map { "+line \($0)" }
        let preview = ChatDecision.Preview.diff([LiveChat.Diff(path: "a.swift", lines: lines)])
        #expect(preview?.kind == .diff)
        #expect(preview?.lines.first == "a.swift")
        #expect(preview?.lines.count == ChatDecision.previewLines)
        #expect(preview?.leftOut == 11)
        #expect(ChatDecision.Preview.diff([LiveChat.Diff(path: "a.swift", lines: [])]) == nil)
        let tool = ChatTool(callID: "c", title: "Edit(/work/proj/a.swift)", kind: "edit", status: .inProgress, output: "", expanded: false)
        let card = ChatDecision.from(question: "Do you want to make this edit to a.swift?", choices: ["Yes", "No"], highlighted: 0, escape: 1)
            .about(tool, diffs: [LiveChat.Diff(path: "a.swift", lines: lines)], folder: "/work/proj", earlier: [tool], confirming: false)
        #expect(card.preview?.kind == .diff && card.risk == ChatRisk.editsProject && !card.askedAgain)
    }
}
