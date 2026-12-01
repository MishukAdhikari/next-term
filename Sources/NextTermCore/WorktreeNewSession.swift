import Foundation

// MARK: - Open with New Session, the strip's second choice
// Open as Project moves the agent's tab into the worktree's window; this one leaves that tab working where it is and
// starts a fresh session of the same agent in the worktree's window, asked first to get its bearings there.

extension WorktreeLifecycle {
    /// What Open with New Session starts: the same agent as the tab whose strip offered the worktree, with a first prompt
    /// that asks it to read the worktree before it changes anything. Pure; the app opens the window and the tab.
    public enum NewSession {
        /// The registrar's id for `agent`, as SetupAgent.promptOption knows it.
        static func id(of agent: AgentKind) -> String {
            agent == .commandCode ? "commandcode" : agent.rawValue
        }

        /// The program that starts `agent` when the tab's own can't be used.
        static func program(of agent: AgentKind) -> String {
            switch agent {
            case .claude: return "claude"
            case .codex: return "codex"
            case .commandCode: return "cmd"
            case .gemini: return "gemini"
            case .qwen: return "qwen"
            case .opencode: return "opencode"
            case .cursor: return "cursor-agent"
            case .copilot: return "copilot"
            }
        }

        /// Whether Next Term can start `agent` with a first prompt it keeps talking after: the strip shows the choice
        /// only then.
        public static func canStart(_ agent: AgentKind?) -> Bool {
            guard let agent else { return false }
            return SetupAgent.promptOption[id(of: agent)] != nil
        }

        /// The agent a tab runs and the program word to start it with: `running` is the name Next Term knows its
        /// process by, an agent's other names folded into its own (opencode2 runs as "opencode"), and `typed` the program
        /// the tab's command line names. The typed word wins when it names the same agent, since that one is on the
        /// user's PATH. Nil when neither is an agent Next Term can start with a prompt.
        public static func agent(running: String, typed: String) -> (kind: AgentKind, program: String)? {
            guard let kind = AgentKind(program: running) ?? AgentKind(program: typed), canStart(kind) else { return nil }
            return (kind, AgentKind(program: typed) == kind ? typed : running)
        }

        /// The first prompt: where the session starts, that another one works there too, and what to read first.
        /// `repository` is the repository's name; nil leaves it out.
        public static func prompt(worktree: Checkout, repository: String?, agent: AgentKind) -> String {
            let folder = (worktree.path as NSString).lastPathComponent
            let head: String
            switch worktree.head {
            case let .branch(branch): head = "branch \(branch)"
            case let .detached(commit): head = "detached at \(commit.prefix(7))"
            }
            let of = repository.map { " of \($0)" } ?? ""
            return "You\u{2019}re starting in the git worktree \(folder) (\(head))\(of). Another \(agent.name) session works "
                + "in it and keeps going in its own tab. Get your bearings first: read git status, the last few commits "
                + "(git log --oneline -10) and any notes or plans in the worktree. Then tell me in a few lines what this "
                + "branch is for and what looks left to do. Don\u{2019}t change anything yet."
        }

        /// The line the new tab types: the agent's program, as the source tab ran it (`program`) when that is a plain
        /// name of the same agent, else its usual one, then the prompt as new_tab passes a first prompt (quoted for the
        /// shell; OpenCode's joined to `--prompt=`; Gemini CLI, Qwen Code and Copilot CLI after `-i`). Nil when the
        /// agent can't start with a prompt.
        public static func commandLine(agent: AgentKind, program: String?, prompt: String) -> String? {
            guard let option = SetupAgent.promptOption[id(of: agent)] else { return nil }
            let own = program.flatMap { name -> String? in
                guard !name.contains("/"), AgentKind(program: name) == agent else { return nil }
                return name
            }
            return MCPServer.commandLine(ShellQuote.quote(own ?? Self.program(of: agent)) + option, prompt: prompt)
        }
    }
}
