import Foundation
import Testing
@testable import NextTermCore

/// Open with New Session: which agents it can start, the first prompt naming the worktree, its branch (or the commit it
/// is detached at) and the repository, and the line the new tab types, quoted as new_tab quotes a first prompt.
@Suite struct WorktreeNewSessionTests {
    typealias NewSession = WorktreeLifecycle.NewSession

    @Test func everyKnownAgentCanStart() {
        for agent in AgentKind.allCases { #expect(NewSession.canStart(agent), "\(agent)") }
        #expect(!NewSession.canStart(nil))
    }

    @Test func promptNamesTheWorktreeAndItsBranch() {
        let worktree = Checkout(path: "/code/shop-wt-120", head: .branch("fix/120-cart"))
        let prompt = NewSession.prompt(worktree: worktree, repository: "shop", agent: .claude)
        #expect(prompt.hasPrefix("You\u{2019}re starting in the git worktree shop-wt-120 (branch fix/120-cart) of shop. "))
        #expect(prompt.contains("Another Claude Code session works in it and keeps going in its own tab."))
        #expect(prompt.contains("git status"))
        #expect(prompt.contains("git log --oneline -10"))
        #expect(prompt.hasSuffix("Don\u{2019}t change anything yet."))
        #expect(!prompt.contains("'") && !prompt.contains("\n"))
    }

    @Test func detachedSaysItsCommit() {
        let worktree = Checkout(path: "/code/wt", head: .detached("0123456789abcdef"))
        let prompt = NewSession.prompt(worktree: worktree, repository: nil, agent: .codex)
        #expect(prompt.hasPrefix("You\u{2019}re starting in the git worktree wt (detached at 0123456). Another Codex session"))
    }

    @Test func commandLineQuotesThePrompt() {
        let prompt = "Read it; don\u{2019}t run $(rm)"
        #expect(NewSession.commandLine(agent: .claude, program: "claude", prompt: prompt) == "claude 'Read it; don\u{2019}t run $(rm)'")
        #expect(NewSession.commandLine(agent: .codex, program: nil, prompt: "Hi there") == "codex 'Hi there'")
        #expect(NewSession.commandLine(agent: .opencode, program: "opencode", prompt: "Hi there") == "opencode --prompt='Hi there'")
        #expect(NewSession.commandLine(agent: .gemini, program: "gemini", prompt: "Hi there") == "gemini -i 'Hi there'")
        #expect(NewSession.commandLine(agent: .copilot, program: nil, prompt: "Hi there") == "copilot -i 'Hi there'")
    }

    @Test func theTypedProgramWinsForTheSameAgent() {
        // opencode2 runs as "opencode", a name the user may not have: the word typed starts it.
        #expect(NewSession.agent(running: "opencode", typed: "opencode2").map { "\($0.kind) \($0.program)" } == "opencode opencode2")
        #expect(NewSession.agent(running: "claude", typed: "claude").map(\.program) == "claude")
        // A typed word of no agent (a wrapper, an interpreter) leaves the running one.
        #expect(NewSession.agent(running: "claude", typed: "node").map { "\($0.kind) \($0.program)" } == "claude claude")
        #expect(NewSession.agent(running: "claude", typed: "opencode").map { "\($0.kind) \($0.program)" } == "claude claude")
        #expect(NewSession.agent(running: "", typed: "codex").map(\.program) == "codex")
        #expect(NewSession.agent(running: "vim", typed: "vim") == nil)
        let line = NewSession.agent(running: "opencode", typed: "opencode2").flatMap {
            NewSession.commandLine(agent: $0.kind, program: $0.program, prompt: "Hi")
        }
        #expect(line == "opencode2 --prompt=Hi")
    }

    @Test func programIsTheTabsOwnWhenPlain() {
        #expect(NewSession.commandLine(agent: .commandCode, program: "command-code", prompt: "Hi") == "command-code Hi")
        #expect(NewSession.commandLine(agent: .commandCode, program: nil, prompt: "Hi") == "cmd Hi")
        // A path, or a program of another agent, falls back to the usual name.
        #expect(NewSession.commandLine(agent: .claude, program: "/opt/bin/claude", prompt: "Hi") == "claude Hi")
        #expect(NewSession.commandLine(agent: .claude, program: "node", prompt: "Hi") == "claude Hi")
        #expect(NewSession.commandLine(agent: .cursor, program: nil, prompt: "Hi") == "cursor-agent Hi")
    }
}
