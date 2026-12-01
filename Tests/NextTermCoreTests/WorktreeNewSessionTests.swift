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
        #expect(NewSession.commandLine(agent: .claude, launch: "claude", prompt: prompt) == "claude 'Read it; don\u{2019}t run $(rm)'")
        #expect(NewSession.commandLine(agent: .codex, launch: nil, prompt: "Hi there") == "codex 'Hi there'")
        #expect(NewSession.commandLine(agent: .opencode, launch: "opencode", prompt: "Hi there") == "opencode --prompt='Hi there'")
        #expect(NewSession.commandLine(agent: .gemini, launch: "gemini", prompt: "Hi there") == "gemini -i 'Hi there'")
        #expect(NewSession.commandLine(agent: .copilot, launch: nil, prompt: "Hi there") == "copilot -i 'Hi there'")
        #expect(NewSession.commandLine(agent: .cursor, launch: nil, prompt: "Hi") == "cursor-agent Hi")
        #expect(NewSession.commandLine(agent: .commandCode, launch: nil, prompt: "Hi") == "cmd Hi")
    }

    @Test func theAgentIsKnownByItsProcessOrItsLine() {
        #expect(NewSession.agent(running: "opencode", typed: "opencode") == .opencode)
        #expect(NewSession.agent(running: "claude", typed: "node") == .claude)
        #expect(NewSession.agent(running: "", typed: "codex") == .codex)
        #expect(NewSession.agent(running: "vim", typed: "vim") == nil)
    }

    /// The line as the app gets it: the tab's command line, through CommandClassifier.programName as the app reads it.
    func line(_ commandLine: String, running: String) -> String? {
        guard let kind = NewSession.agent(running: running, typed: CommandClassifier.programName(commandLine)),
              let launch = NewSession.launch(from: commandLine, agent: kind) ?? NewSession.bareProgram(in: commandLine, agent: kind)
        else { return nil }
        return NewSession.commandLine(agent: kind, launch: launch, prompt: "Hi")
    }

    @Test func theProgramWordRunsAsTyped() {
        // opencode2 runs as "opencode", a name the user may not have: the word typed starts it.
        #expect(line("opencode2", running: "opencode") == "opencode2 --prompt=Hi")
        #expect(line("npx -y opencode-ai@latest", running: "opencode") == "npx -y opencode-ai@latest --prompt=Hi")
        #expect(line("bunx @anthropic-ai/claude-code", running: "claude") == "bunx @anthropic-ai/claude-code Hi")
        #expect(line("~/.local/bin/claude", running: "claude") == "~/.local/bin/claude Hi")
        #expect(line("/opt/tools/claude --model opus", running: "claude") == "/opt/tools/claude --model opus Hi")
        #expect(line("command-code", running: "command-code") == "command-code Hi")
    }

    @Test func theAccountAndProfileComeAlongTheSessionDoesNot() {
        #expect(line("CLAUDE_CONFIG_DIR=~/.claude-work claude", running: "claude") == "CLAUDE_CONFIG_DIR=~/.claude-work claude Hi")
        #expect(line("env CODEX_HOME=~/.codex-alt codex", running: "codex") == "env CODEX_HOME=~/.codex-alt codex Hi")
        #expect(line("codex --profile work", running: "codex") == "codex --profile work Hi")
        // A resumed or continued session, and a first prompt, stay behind: the new session is a fresh one.
        #expect(line("claude --resume 0b6c3f8a-1d2e-4f50-9a7b-8c9d0e1f2a3b --model opus", running: "claude") == "claude --model opus Hi")
        #expect(line("claude -c", running: "claude") == "claude Hi")
        #expect(line("claude 'fix the login test'", running: "claude") == "claude Hi")
        #expect(line("codex resume --last", running: "codex") == "codex Hi")
        // The last command that runs it; set-up before it stays behind.
        #expect(line("cd web && ANTHROPIC_MODEL=x claude", running: "claude") == "ANTHROPIC_MODEL=x claude Hi")
        // A value with a space keeps its quotes.
        #expect(line("FOO='a b' claude", running: "claude") == "FOO='a b' claude Hi")
    }

    @Test func aLineThatCantBeRebuiltFallsBackOnlyWhenBare() {
        // A launcher function, an unknown line: nothing to rebuild from, so no choice.
        #expect(NewSession.launch(from: "cw", agent: .claude) == nil)
        #expect(NewSession.bareProgram(in: "cw", agent: .claude) == nil)
        #expect(NewSession.bareProgram(in: "claude --weird thing", agent: .claude) == "claude")
        #expect(NewSession.bareProgram(in: "FOO=1 claude", agent: .claude) == nil)
        #expect(NewSession.bareProgram(in: "/opt/claude", agent: .claude) == nil)
    }

    @Test func anAgentSessionIsKnownByTheWordAfterAgent() {
        #expect(NewSession.agentSessionID(in: "nxtrm agent claude") == "claude")
        #expect(NewSession.agentSessionID(in: "'/Applications/Next Term.app/Contents/MacOS/NextTerm' --cli agent gemini --prompt 'x'") == "gemini")
        #expect(NewSession.agentSessionID(in: "'/Applications/Next Term.app/Contents/Resources/bin/nxtrm' agent opencode") == "opencode")
        #expect(NewSession.agentSessionID(in: "nxtrm secret run X -- claude") == nil)
        #expect(NewSession.agentSessionID(in: "claude") == nil)
    }
}
