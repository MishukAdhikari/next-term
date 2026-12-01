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

        /// The agent a tab runs, by the name Next Term knows its process by (`running`, an agent's other names folded into
        /// its own) or else the program its command line names (`typed`). Nil when neither is an agent Next Term can start
        /// with a prompt.
        public static func agent(running: String, typed: String) -> AgentKind? {
            guard let kind = AgentKind(program: running) ?? AgentKind(program: typed), canStart(kind) else { return nil }
            return kind
        }

        /// How the tab started `agent`, rebuilt from its command line (`commandLine`, aliases expanded) for a new session:
        /// the last simple command that runs it, with everything before the program kept as typed (`NAME=value`
        /// assignments, `env`, `npx -y`, `bunx`), the program word as typed (`opencode2`, `~/.local/bin/claude`,
        /// `opencode-ai@latest`), and the options that choose its account, profile or model; never what names or picks
        /// a session (`--resume <id>`, `--continue`, Codex's `resume`), a one-shot option or a prompt word. Nil when no
        /// command runs it, or its options can't all be told apart from prompt words: a bare program name then, and only
        /// when nothing came before it, is the caller's to choose.
        public static func launch(from commandLine: String, agent: AgentKind) -> String? {
            for segment in CommandClassifier.segments(commandLine).reversed() {
                let tokens = shellTokens(segment)
                let words = tokens.map(\.word)
                guard let program = CommandClassifier.program(in: words), AgentKind(program: program.name) == agent else { continue }
                let lead = tokens[...program.index].map(\.raw)
                let arguments = Array(tokens[(program.index + 1)...])
                let restore = RestoreAgent(kind: agent)
                guard let options = restore.launchOptions(in: arguments.map(\.word)) else { return nil }
                let reading = restore.reading(options, confirmed: [])
                guard reading.leftOff.isEmpty else { return nil }
                // Each kept word as it was typed (a `~` unquoted stays the shell's to expand), in order.
                var kept: [String] = [], next = arguments.startIndex
                for word in reading.line {
                    if let found = arguments[next...].firstIndex(where: { $0.word == word }) {
                        kept.append(arguments[found].raw)
                        next = found + 1
                    } else {
                        kept.append(ShellQuote.quote(word))
                    }
                }
                return (lead + kept).joined(separator: " ")
            }
            return nil
        }

        /// The program word alone, when `commandLine` started `agent` with nothing before it (no assignment, wrapper or
        /// path): the line `launch` falls back to when the options can't be kept. Nil otherwise.
        public static func bareProgram(in commandLine: String, agent: AgentKind) -> String? {
            for segment in CommandClassifier.segments(commandLine).reversed() {
                let words = shellTokens(segment).map(\.word)
                guard let program = CommandClassifier.program(in: words), AgentKind(program: program.name) == agent else { continue }
                let word = words[program.index]
                guard program.index == 0, !word.contains("/"), AgentKind(program: word) == agent else { return nil }
                return ShellQuote.quote(word)
            }
            return nil
        }

        /// The agent a Next Term agent session runs (`nxtrm agent claude`, `… --cli agent gemini --prompt …`): the word
        /// after `agent`. Nil for any other line.
        public static func agentSessionID(in commandLine: String) -> String? {
            for segment in CommandClassifier.segments(commandLine).reversed() {
                let words = shellTokens(segment).map(\.word)
                guard let index = words.firstIndex(where: { ["nxtrm", "NextTerm"].contains(CommandClassifier.baseName($0)) }) else { continue }
                var rest = words[(index + 1)...]
                if rest.first == "--cli" { rest = rest.dropFirst() }
                guard rest.first == "agent", rest.count >= 2 else { continue }
                let id = rest[rest.startIndex + 1]
                return id.hasPrefix("-") ? nil : id
            }
            return nil
        }

        /// A simple command's words as the shell splits them (CommandClassifier.words), each with the text it was typed as.
        static func shellTokens(_ command: String) -> [(raw: String, word: String)] {
            var tokens: [(raw: String, word: String)] = []
            var raw = "", word = ""
            var inWord = false, escaped = false
            var quote: Character?
            for ch in command {
                if escaped {
                    word.append(ch)
                    raw.append(ch)
                    escaped = false
                    continue
                }
                if quote == nil, ch == " " || ch == "\t" {
                    if inWord { tokens.append((raw, word)) }
                    raw = ""
                    word = ""
                    inWord = false
                    continue
                }
                raw.append(ch)
                inWord = true
                if ch == "\\" && quote != "'" {
                    escaped = true
                } else if let open = quote {
                    if ch == open { quote = nil } else { word.append(ch) }
                } else if ch == "'" || ch == "\"" {
                    quote = ch
                } else {
                    word.append(ch)
                }
            }
            if inWord { tokens.append((raw, word)) }
            return tokens
        }

        /// The first prompt: where the session starts, that another one works there too, and what to read first.
        /// `repository` is the repository's name; nil leaves it out.
        public static func prompt(worktree: Checkout, repository: String?, agent: AgentKind) -> String {
            prompt(worktree: worktree, repository: repository, agentName: agent.name)
        }

        /// The same, for an agent named `agentName` (an agent session's, which AgentKind may not know).
        public static func prompt(worktree: Checkout, repository: String?, agentName: String) -> String {
            let folder = (worktree.path as NSString).lastPathComponent
            let head: String
            switch worktree.head {
            case let .branch(branch): head = "branch \(branch)"
            case let .detached(commit): head = "detached at \(commit.prefix(7))"
            }
            let of = repository.map { " of \($0)" } ?? ""
            return "You\u{2019}re starting in the git worktree \(folder) (\(head))\(of). Another \(agentName) session works "
                + "in it and keeps going in its own tab. Get your bearings first: read git status, the last few commits "
                + "(git log --oneline -10) and any notes or plans in the worktree. Then tell me in a few lines what this "
                + "branch is for and what looks left to do. Don\u{2019}t change anything yet."
        }

        /// The line the new tab types: `launch` (the tab's own start, rebuilt), else the agent's usual program, then the
        /// prompt as new_tab passes a first prompt (quoted for the shell; OpenCode's joined to `--prompt=`; Gemini CLI,
        /// Qwen Code and Copilot CLI after `-i`). Nil when the agent can't start with a prompt.
        public static func commandLine(agent: AgentKind, launch: String?, prompt: String) -> String? {
            guard let option = SetupAgent.promptOption[id(of: agent)] else { return nil }
            return MCPServer.commandLine((launch ?? ShellQuote.quote(Self.program(of: agent))) + option, prompt: prompt)
        }
    }
}
