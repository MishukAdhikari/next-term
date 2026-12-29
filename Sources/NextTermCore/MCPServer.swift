import Foundation

/// Next Term's MCP server, as AI agents see it: `nxtrm mcp`, a stdio server that hands each tool call to
/// the running app over a Unix socket. It is for orchestration: an agent (Claude, Codex, Gemini…) can see
/// every project and tab with its agent's status, start agents in new tabs, give them prompts, wait for
/// them and read their screens, and use the editor. The tool list is fixed: answering `initialize` and
/// `tools/list` never needs the app (some clients cache the list, and must see the same one every time).
public enum MCPServer {
    public static let name = "next-term"
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    /// Set in Next Term's tabs to the running app's socket. Agents that clear the environment (Codex)
    /// fall back to the default path, which is the same unless this is a test run.
    public static let socketVariable = "NEXTTERM_MCP_SOCKET"

    /// The app's socket. From the home folder, not TMPDIR: some agents start servers without TMPDIR.
    public static func socketPath(home: String = NSHomeDirectory()) -> String {
        (home as NSString).appendingPathComponent("Library/Application Support/Next Term/mcp.sock")
    }

    /// What `initialize` says to an agent outside a Next Term tab. Its first line is Secrets' (secretsLead), whole in the
    /// 250 characters Codex shows of a deferred server's first line, so an agent that needs a key looks there before its
    /// shell files or the user; the tab tools follow, then where to learn to set Next Term up (setupPointer) and how keys
    /// are used (secretsUse), all within the 2,048 characters older Claude Code kept. Last, on a line of its own, the
    /// task families the tools Claude Code defers cover (`families`), so its tool search is asked for them when their task
    /// comes up: Claude Code keeps 4,096 characters of a server's instructions, and every variant stays within
    /// `instructionsLimit`.
    public static let instructions = outside(orchestration)

    static func outside(_ orchestration: String) -> String {
        secretsLead + "\n" + "Next Term is the terminal and editor this agent may run in. " + orchestration + " " + setupPointer + " " + secretsUse
            + "\n" + families
    }

    /// Where an agent outside a Next Term tab learns to set Next Term up: an agent in a tab has next-term-setup in the
    /// skills paragraph instead.
    static let setupPointer = "To set Next Term up or change it, read get_skill next-term-setup."

    /// What the tab tools do, between Secrets' first line and its last sentences: the core set every agent has loaded
    /// (MCPServer.alwaysLoaded).
    static let orchestration = """
        list_tabs shows every project, tab and herdr agent with its state. Start \
        an agent with new_tab (a folder and a command such as "claude", "codex" or "opencode"; Command Code's is "cmd"), \
        give it a task with send_to_tab, wait_for_tab until it stops, then read_tab. Asked to orchestrate or hand off work to \
        another agent, use tabs, not subagents: the ask is the yes. An agent awaiting a decision shows \
        "attention" and a question_id for answer_agent. Never type into your own tab ("you": true). \
        A tab Next Term brings back after an update or a quit keeps its id.
        """

    /// The task families of the tools that are not kept loaded, each with its tools' names: Claude Code's tool search
    /// matches names and descriptions, and an agent searches only for what it knows is there. Every tool that changes
    /// something asks the user on the Mac first (the scope tags and each description say which).
    static let families = """
        More Next Term tools load when you search for them (by name, or by task): projects and the editor (list_projects, \
        read_file, find_in_files, git_status, get_diff, get_editor_selection, get_open_files, open_in_editor, propose_edit, \
        write_file, create_file, stage, commit); tabs and panes (show_tab, focus_tab, press_keys, close_tab, rename_tab, \
        split_pane, close_pane, zoom_pane, switch_view, set_token_budget, open_project, reopen_before_update); git worktrees, to see what each \
        holds and free disk space (list_worktrees, remove_worktrees); hosts over ssh \
        (list_hosts, add_host, edit_host, remove_host, check_host, new_remote_tab, host_sessions, host_changes, end_session) \
        and herdr (start_agent); skills (list_skills, install_skill, remove_skill); settings, layout and shortcuts \
        (settings_get, settings_set, set_layout, list_shortcuts, show_settings, apply_setup, list_agent_clis); another \
        app's settings (list_import_sources, preview_import, apply_import, undo_import; never its files); a task for the \
        user (add_task); MCP servers (list_mcp_servers, add_mcp_server); keys (request_secret, store_secret, \
        import_secrets); a command the user must run (run_command); Remote access (remote_access_guide); prompts meant for \
        another tab (forward_prompt). write_file, create_file, stage, commit, remove_worktrees, focus_tab, split_pane, close_pane, zoom_pane, \
        set_layout, settings_set, install_skill, remove_skill, apply_import, undo_import, apply_setup, add_task and \
        add_mcp_server ask the user on the Mac first.
        """

    /// Right after Secrets' first line when the agent runs in a Next Term tab: each of Next Term's own skills offered
    /// (BuiltInSkill.offered), with when to read it; get_skill gives the rules. next-term-tabs leads, while Settings ›
    /// Editor › "Agents offer to run parallel work in tabs" is on. next-term-secrets is left out: the first line already
    /// tells every agent when to look in Secrets, and the 2,048 characters have no room for it. next-term-remote-access
    /// too: remote_access_guide's description names it, and it is needed only while Remote access is set up. Since Secrets' line went
    /// first (2026-10-31), the paragraph no longer ends within the first 512 characters: Codex shows a deferred server's
    /// first line, and that line is the one about keys.
    public static func skillsParagraph(offeringTabs: Bool) -> String {
        let offered = BuiltInSkill.offered(tabs: offeringTabs).filter { $0 != .secrets && $0 != .remoteAccess }.map { $0.name + " " + $0.when }
        return "This agent runs in a Next Term tab. Read get_skill " + offered.joined(separator: "; ") + ". Not in a tab with opened_by."
    }

    /// Whether a process (the MCP bridge, `nxtrm mcp`) runs under the Next Term app at `executable`: an agent in one of its
    /// tabs started it. Walks the parents (the agent, its shell, the app), not the environment, which some agents filter
    /// before they start a server.
    public static func runsUnder(executable: String, from pid: Int32 = getpid()) -> Bool {
        let app = canonicalPath(executable)
        var current = ProcessSnapshot.record(of: pid)?.parent ?? 0
        for _ in 0..<24 where current > 1 {
            if let path = IDEPeer.executablePath(current), canonicalPath(path) == app { return true }
            guard let parent = ProcessSnapshot.record(of: current)?.parent, parent != current else { return false }
            current = parent
        }
        return false
    }

    /// What `initialize` says: for an agent in a Next Term tab (`inTab`), Secrets' line, then Next Term's own skills in
    /// place of the line that names Next Term.
    public static func instructions(inTab: Bool, offeringTabs: Bool) -> String {
        guard inTab else { return instructions }
        return secretsLead + "\n" + skillsParagraph(offeringTabs: offeringTabs) + " " + inTabOrchestration + " " + secretsUse
            + "\n" + families
    }

    /// The orchestration paragraph in a tab: next-term-tabs says that a restored tab keeps its id, which leaves room
    /// for every variant within the limit with or without the hub's line.
    static var inTabOrchestration: String {
        orchestration.replacingOccurrences(of: " A tab Next Term brings back after an update or a quit keeps its id.", with: "")
    }

    /// The most any variant of the instructions says: well within the 4,096 characters Claude Code keeps, with room for
    /// the hub's line. Everything before `families` stays within `essentialsLimit`, the 2,048 older Claude Code kept.
    public static let instructionsLimit = 3_072
    public static let essentialsLimit = 2_048

    /// The instructions without their last line, the task families: what older Claude Code kept.
    public static func essentials(of instructions: String) -> String {
        instructions.hasSuffix("\n" + families) ? String(instructions.dropLast(families.count + 1)) : instructions
    }

    /// `instructions(inTab:offeringTabs:)` with, once servers the user connected in Next Term apply to this agent (the
    /// hub's session is active), a line naming them right after Secrets' first line: an agent uses a tool it knows it has,
    /// and never searches for a server it doesn't know about. When it doesn't fit in the limit, the two sentences an agent
    /// needs least (`spareSentences`) make room; names that still don't fit are counted instead.
    public static func instructions(inTab: Bool, offeringTabs: Bool, hubServers: [String], callOnly: [String] = []) -> String {
        let base = instructions(inTab: inTab, offeringTabs: offeringTabs)
        guard !hubServers.isEmpty else { return base }
        let spared = spareSentences.reduce(base) { $0.replacingOccurrences(of: " " + $1, with: "") }
        // First every name with nothing spared, then as many names as fit with the spare sentences out.
        for (pass, text) in [base, spared].enumerated() {
            guard let lineEnd = text.firstIndex(of: "\n"),
                  let line = hubParagraph(hubServers, callOnly: callOnly, room: instructionsLimit - text.utf16.count - 1,
                                          least: pass == 0 ? hubServers.count : 1)
            else { continue }
            return String(text[..<lineEnd]) + "\n" + line + String(text[lineEnd...])
        }
        return base
    }

    /// What the instructions leave out to make room for the hub's line.
    static let spareSentences = [
        "A tab Next Term brings back after an update or a quit keeps its id.",
    ]

    /// The hub's line for `servers`, within `room` characters and naming at least `least` of them, or nil.
    static func hubParagraph(_ servers: [String], callOnly: [String] = [], room: Int, least: Int = 1) -> String? {
        func line(_ names: [String], more: Int) -> String {
            let listed = names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
            // The servers with no direct tools in this session are named: an agent looks for <server>__<tool> and
            // doesn't find theirs.
            let shown = Set(names)
            let viaCall = callOnly.filter { shown.contains($0) }
            let use = viaCall.isEmpty || viaCall.count == names.count && more == 0
                ? (viaCall.isEmpty ? "Use their tools, <server>__<tool>; " : "Reach them with mcp_tools (server: its name) and mcp_call; ")
                : "Use their tools, <server>__<tool>; for \(viaCall.joined(separator: ", ")), mcp_tools (server: its name) then mcp_call; "
            return "MCP servers connected in Next Term: \(listed). " + use + "mcp_servers, mcp_tools and mcp_call reach all."
        }
        for count in stride(from: servers.count, through: max(1, least), by: -1) {
            let made = line(Array(servers.prefix(count)), more: servers.count - count)
            if made.utf16.count <= room { return made }
        }
        return nil
    }

    // MARK: tools

    public struct Tool: Sendable {
        public let name: String
        public let title: String
        public let description: String
        /// JSON Schema for the arguments, as JSON text.
        public let inputSchema: String
        public let readOnly: Bool
        /// Can run commands or stop work (typing into a terminal, closing a tab).
        public let destructive: Bool
        public let idempotent: Bool
        /// Longest a call can take, for the bridge's wait (wait_for_tab sets its own).
        public let timeout: TimeInterval
        /// Reaches another machine (a server over ssh), not only this Mac.
        public var openWorld = false
        /// Listed for Claude Code to keep loaded (`anthropic/alwaysLoad`). Of Next Term's own tools only the core set has it
        /// (MCPServer.alwaysLoaded, set as `tools` is made); the rest wait for Claude Code's tool search, which the server
        /// instructions point at by task, so they cost nothing until wanted.
        public var alwaysLoad = false
        /// JSON Schema for the tool's structured answer, as JSON text (`structuredContent`); nil for text only.
        public var outputSchema: String? = nil
    }

    private static let tabID = #""tab_id": {"type": "string", "description": "A tab's id from list_tabs."}"#
    /// tab_id for the tools that take a herdr agent's id too: read_tab, wait_for_tab, send_to_tab, press_keys, answer_agent,
    /// show_tab, close_tab and focus_tab (MCPWriteTools).
    static let agentTabID = #""tab_id": {"type": "string", "description": "A tab's id from list_tabs, or a herdr agent's id from its herdr_agents."}"#
    private static let projectRef = #""project": {"type": "string", "description": "An open project's folder or name. Default: your window's project, or the only one open."}"#
    private static let hostRef = #""host": {"type": "string", "description": "A host's id or name from list_hosts."}"#
    private static let keepSchema = #""keep": {"type": "string", "enum": ["off", "tmux", "herdr"], "description": "off (a plain ssh shell; stops when the connection drops), tmux (keeps running on the host; needs tmux there) or herdr (the user's own herdr there). Next Term installs neither."}"#

    /// Every tool as written, before the core set is marked kept loaded (`tools`).
    private static let ownTools: [Tool] = [
        Tool(name: "list_tabs", title: "List projects and tabs",
             description: "Every Next Term window and its tabs: each tab's id, title, directory, program and state: idle, running, working, done, failed (error: a failed turn's), attention, exited, connecting or disconnected. attention has attention_kind when known (permission, question, sign_in, bell); a decision also question, choices, question_id for answer_agent, waiting_seconds. \"you\": true is your own tab: never type into it. opened_by: another agent started that tab, so its agent opens no tabs unless the user asks it to, there. pinned: close_tab on it asks the user first. Remote tabs have host (login_prompt: the user must answer ssh there). herdr_agents: each with a herdr agent's id the tab tools take as tab_id. An agent tab in git has branch and sync. A tab brought back after an update or a quit keeps its id; restored says what the restart did (line_held: send_to_tab is refused there; held_because). response_format: concise (the default) or detailed (adds each tab's command line, context, checkout and merged windows); herdr_layout adds herdr's whole session. Every field: get_skill next-term-tabs.",
             inputSchema: #"{"type": "object", "properties": {"project": {"type": "string", "description": "Only the window of this project folder."}, "response_format": {"type": "string", "enum": ["concise", "detailed"], "description": "concise (default): what an agent acts on; detailed: every field."}, "herdr_layout": {"type": "boolean", "description": "Also each herdr tab's whole session: herdr_workspaces, their tabs and panes with ids the tab tools take (<tab id>/ws:w1, <tab id>/tab:w1:t1). Default false."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "read_tab", title: "Read a tab's screen",
             description: "A tab's screen: the last lines its terminal printed (lines, default 80) and its state, with the question and question_id while its agent asks. At a zsh prompt in a tab on this Mac also input: the line being typed (line, cursor) and a plugin's suggestion, which is not typed and is left out of screen. Takes a herdr agent's id too, read through herdr. With last_command, the last finished command instead: its command, output, exit_status and directory.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID), "lines": {"type": "integer", "minimum": 1, "maximum": 2000, "description": "How many lines from the end. Default 80."}, "last_command": {"type": "boolean", "description": "The last command that finished, from the shell's prompt marks (Next Term's zsh, bash and fish, or a remote shell's own), instead of the screen. Default false."}}, "required": ["tab_id"], "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "wait_for_tab", title: "Wait for a tab",
             description: "Waits until a tab's agent stops working (done, failed with its error, or waiting for input or a decision) or its command finishes, then returns the state and the screen's last lines, with input at a zsh prompt as read_tab gives it. Returns early with \"timed_out\": true: call again to keep waiting. match: until the screen shows that text (regex: true for a regular expression). With a herdr agent's id, until herdr says it stopped, or reached one of until's states.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID), "timeout_seconds": {"type": "integer", "minimum": 1, "maximum": 300, "description": "Default 50: some clients give up after 60 seconds unless they send a progress token and reset their timeout on progress (the wait sends progress every 20 seconds); call again to keep waiting."}, "until": {"type": "array", "items": {"type": "string", "enum": ["idle", "working", "blocked", "done", "unknown"]}, "description": "A herdr agent's id: the states to wait for (herdr agent wait --until)."}, "match": {"type": "string", "description": "Text to wait for on the screen (herdr pane wait-output for a herdr pane)."}, "regex": {"type": "boolean", "description": "match is a regular expression. Default false."}}, "required": ["tab_id"], "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 300),
        Tool(name: "list_projects", title: "List projects",
             description: "Projects open in Next Term and recently opened ones (folder paths): open and recent, and projects, both together with the one used last first, each with open and last_used.",
             inputSchema: #"{"type": "object", "properties": {}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "get_editor_selection", title: "Get the editor selection",
             description: "The file open in front in the editor of your window (or the front window), with the selected text and its line range (1-based). Unsaved edits are included.",
             inputSchema: #"{"type": "object", "properties": {}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "get_open_files", title: "Get open files",
             description: "Files open in the editor, per window, with the one in front and those with unsaved changes. preview: opened by a single click in the project sidebar; the next file clicked there takes its place.",
             inputSchema: #"{"type": "object", "properties": {}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "read_file", title: "Read a file in a project",
             description: "Reads a text file in an open project as saved on disk: path relative to the project, or absolute inside an open project (a symlink only if it stays inside). Up to limit lines from offset (1-based), with total_lines; next_offset reads on. Refused, with why: binary files, files over 5 MB, and files that usually hold secrets (.env files, keys and certificates such as *.pem and *.key, ssh keys, credentials files, git's own folder). Values that look like tokens or passwords are replaced by •••.",
             inputSchema: #"{"type": "object", "properties": {"path": {"type": "string", "description": "The file: relative to the project, or absolute."}, \#(projectRef), "offset": {"type": "integer", "minimum": 1, "description": "First line to return (1-based). Default 1."}, "limit": {"type": "integer", "minimum": 1, "maximum": 2000, "description": "How many lines. Default 400."}}, "required": ["path"], "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "find_in_files", title: "Find in a project's files",
             description: "Searches an open project's files as Find in Files does: what git tracks plus untracked files it does not ignore (outside git, all but dependency and build folders), skipping binaries, files over 5 MB and files that usually hold secrets. Each match's path, line, column (1-based) and text, sorted by path, up to max_results, with the total found. Values that look like tokens or passwords are replaced by •••.",
             inputSchema: #"{"type": "object", "properties": {"query": {"type": "string", "description": "The text to find, or a regular expression with regex: true."}, \#(projectRef), "regex": {"type": "boolean", "description": "query is a regular expression (ICU syntax). Default false."}, "case_sensitive": {"type": "boolean", "description": "Default false."}, "whole_word": {"type": "boolean", "description": "Default false."}, "glob": {"type": "string", "description": "File masks, comma-separated: \"*.ts\", \"src/**/*.swift\", and \"!*.min.js\" to leave files out."}, "max_results": {"type": "integer", "minimum": 1, "maximum": 200, "description": "Default 50."}}, "required": ["query"], "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 60),
        Tool(name: "git_status", title: "Git status of a project",
             description: "An open project's git state: branch, upstream with commits ahead and behind, and each changed file's state (modified, added, deleted, renamed, untracked, conflicted), staged and unstaged, with lines added and removed. Never takes git's index lock.",
             inputSchema: #"{"type": "object", "properties": {\#(projectRef)}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 30),
        Tool(name: "get_diff", title: "Diff of a project's changes",
             description: "A unified diff of an open project's changes: against HEAD (staged and unstaged, the default), staged only, or unstaged only; one file (path) or every changed file. Cut at max_chars. Files that usually hold secrets are left out (the answer says which), and values that look like tokens or passwords are replaced by •••. Never takes git's index lock.",
             inputSchema: #"{"type": "object", "properties": {"path": {"type": "string", "description": "The file: relative to the project, or absolute. Default: every changed file."}, \#(projectRef), "which": {"type": "string", "enum": ["head", "staged", "unstaged"], "description": "head: all changes against the last commit (default); staged: what the next commit holds; unstaged: what is not staged yet."}, "context": {"type": "integer", "minimum": 0, "maximum": 20, "description": "Unchanged lines around each change. Default 3."}, "max_chars": {"type": "integer", "minimum": 1000, "maximum": 200000, "description": "Longest diff to return. Default 60000."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 30),
        Tool(name: "open_project", title: "Open a project",
             description: "Opens a folder as a project in its own window (or brings it to the front) and returns its tabs; a project opened before comes back at the size the user left it. With tab_id, that tab moves into the project's window and keeps running, as the strip's Open as Project does for an agent's worktree; the user is asked on the Mac first.",
             inputSchema: #"{"type": "object", "properties": {"path": {"type": "string", "description": "Absolute folder path."}, "tab_id": {"type": "string", "description": "A tab's id from list_tabs (your own, to move with your worktree): it moves into the project's window."}, \#(reasonArgument)}, "required": ["path"], "additionalProperties": false}"#,
             readOnly: false, destructive: false, idempotent: true, timeout: 60),
        Tool(name: "new_tab", title: "New tab",
             description: "Run another agent (Claude Code \"claude\", Codex \"codex\", OpenCode \"opencode\", Gemini \"gemini\", Command Code's \"cmd\") or a command in a new tab. Whenever the user asks to run, start, hand off or orchestrate work with another agent or in another tab (\"run cmd in the next tab\"), use this and send_to_tab, not your own subagents: their ask is the yes. Before starting agents in several tabs for parallel work they did not ask for, offer it and wait for their yes. Opens in the window of the project that holds directory, else yours (new_window: a window of its own), or as a pane beside a tab (split_beside); returns the tab's id. Its window comes forward (Settings: agents_bring_tabs_forward), but in the window the user works in it opens behind their tab, and it never takes the user's keyboard until they click it. A tab you start has yours as its opened_by, unless hand_off. Rules: get_skill next-term-tabs.",
             inputSchema: #"{"type": "object", "properties": {"directory": {"type": "string", "description": "Absolute folder path."}, "new_window": {"type": "boolean", "description": "Open the folder's project in a window of its own when no open project holds it, instead of a tab in your window. Default false."}, "command": {"type": "string", "description": "Typed at the prompt and run."}, "agent_session": {"type": "string", "description": "Instead of command: an agent session (claude, codex, or an Agent Client Protocol agent installed here: gemini, qwen, opencode, cursor, copilot, goose…) Next Term follows exactly: wait_for_tab returns when its turn ends or it asks permission; answer_agent answers those. prompt is its first prompt. A name not installed is refused, with the ones that are."}, "view": {"type": "string", "enum": ["chat", "terminal"], "description": "With agent_session: how it first shows. Default: Settings › Agents › Open agent tabs as chat."}, "prompt": {"type": "string", "description": "With command or agent_session: the agent's first prompt, as plain text. Next Term quotes it for the shell after command (OpenCode's as opencode --prompt='Fix the login test', unless command has --prompt or is opencode run), so never quote it yourself."}, "hand_off": {"type": "boolean", "description": "It carries on your own conversation with the user (a hand-off), not a task of yours: no opened_by. Default false."}, "title": {"type": "string", "description": "Tab title: for an agent, its task. One line, cut at 100; a hidden or direction character is refused, and nothing opens."}, "split_beside": {"type": "string", "description": "A tab id: a pane beside that tab instead of a new tab. A herdr agent's or pane's id: herdr splits that pane and runs command there, once the user approves on the Mac; the answer's id is the new pane's (wait_for_tab: match)."}, "direction": {"type": "string", "enum": ["right", "down"], "description": "With split_beside. Default right."}}, "required": ["directory"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 30),
        Tool(name: "send_to_tab", title: "Type into a tab",
             description: "Gives the agent in a tab (one new_tab started, or the user's) its task or an answer: types text as if pasted and presses Return unless submit is false; also a shell command. With a herdr agent's id, the text goes to that agent through herdr even when another pane has herdr's keyboard (with submit, as a prompt herdr refuses while the agent awaits a decision). Text holding a stored key is refused.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID), "text": {"type": "string"}, "submit": {"type": "boolean", "description": "Press Return after the text. Default true."}}, "required": ["tab_id", "text"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 15),
        Tool(name: "press_keys", title: "Press keys in a tab",
             description: "Presses keys in a tab, in order: enter, escape, tab, shift+tab, up, down, left, right, backspace, space, ctrl+c, ctrl+d, or a single character such as \"1\" or \"y\". For menus and confirmations in an agent's screen. With a herdr agent's id, through herdr, to that pane.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID), "keys": {"type": "array", "items": {"type": "string"}, "minItems": 1, "maxItems": 20}}, "required": ["tab_id", "keys"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 15),
        Tool(name: "answer_agent", title: "Answer an agent's question",
             description: "Answers the question an agent in a tab asks (state \"attention\") with one of its choices (choice, or answer: its words). Give the question_id from list_tabs, read_tab or wait_for_tab: if the tab has moved on to another question, or asks nothing, nothing is typed and the answer says what it shows now. Keys as the agent's screen takes them: up or down in a list, left or right in a row of buttons, then Return; y or n and Return for a y/n prompt; Esc alone for the choice Esc picks (OpenCode's Reject or Cancel; a fullscreen prompt that Esc first shrinks gets a second Esc once it shows shrunk); the digit alone for a numbered question that takes it (OpenCode's, options 1 to 9). In a list or a row of buttons, Return is pressed only once the screen shows the choice selected. A form with several questions has no choices here: press_keys answers it. Returns the choice picked and the tab's state after.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID), "question_id": {"type": "string", "description": "The question_id that came with the question."}, "choice": {"type": "integer", "minimum": 1, "description": "The choice's number in choices (1 is the first)."}, "answer": {"type": "string", "description": "Instead of choice: the choice's words, such as \"Yes\" (or y or n for a y/n prompt)."}}, "required": ["tab_id", "question_id"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 15),
        Tool(name: "show_tab", title: "Show a tab",
             description: "Brings a tab and its window to the front for the user to see, without the keyboard (focus_tab asks to give it): in the window the user works in it stays behind their tab. A herdr agent's id shows its herdr tab, as a herdr tab's or workspace's id does (list_tabs herdr_layout); herdr's own view does not move.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID)}, "required": ["tab_id"], "additionalProperties": false}"#,
             readOnly: false, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "switch_view", title: "Switch a tab's view",
             description: "Use when the user asks to see an agent's session as a chat, or its terminal again: a local Claude Code, Codex or Command Code tab, or an agent session Next Term started (new_tab agent_session). A view change only: the agent keeps running and nothing is typed. Refused for other tabs and while Settings › Agents › Chat view for agent tabs is off.",
             inputSchema: #"{"type": "object", "properties": {\#(tabID), "view": {"type": "string", "enum": ["chat", "terminal"], "description": "chat: the session as a chat; terminal: the agent's own screen, or an agent session's text view."}}, "required": ["tab_id", "view"], "additionalProperties": false}"#,
             readOnly: false, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "set_token_budget", title: "Set a session's token budget",
             description: "Use when the user asks for a token budget for an agent's session (\"give this session a 2M budget\"), or to clear one: the tab's chat view shows what the session spent against it, from the agent's own record (cache reads apart). Shown, never enforced. Local Claude Code and Codex tabs only; others are refused. Lasts while the tab is open; list_tabs gives it.",
             inputSchema: #"{"type": "object", "properties": {\#(tabID), "tokens": {"type": ["number", "string"], "description": "The budget in tokens: a number, or words such as \"2M\" or \"500k\". 0 clears it."}}, "required": ["tab_id", "tokens"], "additionalProperties": false}"#,
             readOnly: false, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "close_tab", title: "Close a tab",
             description: "Closes a tab. One with something running is refused unless force is true, which stops it. A tab the user pinned asks the user on the Mac first. A remote tmux tab only detaches: its session keeps running on the host (new_remote_tab with session reattaches); force ends that session once the user approves on the Mac. A herdr tab only detaches; herdr keeps its agents. With a herdr agent's id (or a pane's), herdr closes that pane once the user approves on the Mac (a working agent needs force; never the session's last pane; the session keeps running); a herdr tab's or workspace's id closes it (never the session's last panes); <herdr tab id>/session:<name> stops that herdr session (delete: true deletes a stopped one), never one a tab here shows; remove_worktree also removes a linked worktree's checkout, refused while it has uncommitted work. The last tab of a window with unsaved files asks the user to save first: closed false and asking_user. Details: get_skill next-term-tabs.",
             inputSchema: #"{"type": "object", "properties": {\#(agentTabID), "force": {"type": "boolean"}, "remove_worktree": {"type": "boolean", "description": "With a linked worktree's herdr workspace id: remove the worktree and its checkout too. Default false."}, "delete": {"type": "boolean", "description": "With a herdr session's id: delete the stopped session's files. Default false."}, \#(reasonArgument)}, "required": ["tab_id"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 60),
        Tool(name: "rename_tab", title: "Rename a tab",
             description: "Renames your own tab, or a tab or pane you opened, as Rename Tab… does; an empty title gives it back its own. A tmux session's name never changes; a herdr agent, tab or workspace you started is renamed in herdr.",
             inputSchema: #"{"type": "object", "properties": {\#(tabID), "title": {"type": "string", "description": "One line of characters that show as themselves; cut at 100 characters."}}, "required": ["tab_id", "title"], "additionalProperties": false}"#,
             readOnly: false, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "start_agent", title: "Start an agent in herdr",
             description: "Starts one of herdr's agent kinds where herdr runs: a new herdr tab, beside a pane (split_beside), a shell pane (pane), a new workspace or a git worktree; it returns the agent's id for the tab tools. The user is asked on the Mac first, seeing herdr's commands.",
             inputSchema: #"{"type": "object", "properties": {"tab_id": {"type": "string", "description": "A tab that shows herdr, from list_tabs."}, "kind": {"type": "string", "description": "One of herdr's agent kinds, such as claude or codex."}, "name": {"type": "string", "description": "The agent's name in herdr: lowercase letters, digits, _ and -. Default: the kind."}, "directory": {"type": "string", "description": "Absolute folder for the new herdr tab. Default: herdr's own."}, "words": {"type": "array", "items": {"type": "string"}, "maxItems": 16, "description": "Arguments for the agent, each a plain word."}, "split_beside": {"type": "string", "description": "A herdr agent's or pane's id in that tab: the agent starts in a new pane beside it (herdr pane split)."}, "direction": {"type": "string", "enum": ["right", "down"], "description": "With split_beside. Default right."}, "pane": {"type": "string", "description": "Instead: a herdr shell pane at its prompt, by its id, to start the agent in."}, "new_workspace": {"type": "boolean", "description": "Instead: a new herdr workspace in directory."}, "worktree": {"type": "string", "description": "Instead: a new branch, for a git worktree of the repository at directory in a herdr workspace of its own (herdr worktree create)."}, \#(reasonArgument)}, "required": ["tab_id", "kind"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 120, openWorld: true),
        Tool(name: "list_hosts", title: "List remote hosts",
             description: "Servers the user connects to from Next Term (Connect VPS): id, name, ssh destination, port, default folder, and how agents are kept there (keep: off, tmux or herdr), and tmux_prefix and tmux_history when set. Remote tabs are in list_tabs with their host.",
             inputSchema: #"{"type": "object", "properties": {}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "add_host", title: "Add or update a remote host",
             description: "Saves a server to connect to with the system ssh (the user's keys, ssh agent and ~/.ssh/config; Next Term stores no password). destination is user@host or a Host alias. For a name already saved only directory and keep change; another server takes edit_host, or remove_host then add_host. Nothing is installed or run on the host. The user is asked on the Mac first.",
             inputSchema: #"{"type": "object", "properties": {"name": {"type": "string", "description": "Short name, such as web-1."}, "destination": {"type": "string", "description": "user@host, host, or an alias from ~/.ssh/config."}, "port": {"type": "integer", "minimum": 1, "maximum": 65535}, "directory": {"type": "string", "description": "Default folder on the host: absolute, or starting with ~. Default ~."}, \#(keepSchema), \#(reasonArgument)}, "required": ["name", "destination"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: true, timeout: 60),
        Tool(name: "remove_host", title: "Remove a remote host",
             description: "Forgets a saved host. Sessions kept on it (tmux, herdr) keep running there. The user is asked on the Mac first.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef), \#(reasonArgument)}, "required": ["host"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: true, timeout: 60),
        Tool(name: "edit_host", title: "Change a remote host",
             description: "Changes a saved host: only the fields given, and a new destination or port points it at another server with a new id. The user is asked on the Mac first.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef), "name": {"type": "string"}, "destination": {"type": "string", "description": "user@host, host, or an alias from ~/.ssh/config."}, "port": {"type": "integer", "minimum": 1, "maximum": 65535}, "clear_port": {"type": "boolean", "description": "Back to ssh's own port."}, "directory": {"type": "string", "description": "Default folder on the host: absolute, or starting with ~."}, \#(keepSchema), "tmux_prefix": {"type": "string", "enum": ["C-b", "C-a", "C-Space", "C-]"], "description": "The prefix key of Next Term's tmux on the host."}, "tmux_history": {"type": "integer", "minimum": 1000, "maximum": 200000, "description": "Lines of history each tmux pane keeps there."}, \#(reasonArgument)}, "required": ["host"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: true, timeout: 60),
        Tool(name: "check_host", title: "Check a remote host",
             description: "What a host has: OS, login shell, tmux and herdr versions, git, the agents on PATH (claude, codex, gemini, opencode), and Next Term's kept tmux sessions. Runs over the open connection of a remote tab on that host and never logs in by itself: with none connected, open one (new_remote_tab) and let the user answer ssh in it.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef)}, "required": ["host"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: true, timeout: 30, openWorld: true),
        Tool(name: "new_remote_tab", title: "New tab on a remote host",
             description: "Opens a terminal tab on a saved host, in a folder there (default: the host's), kept the host's way unless keep is given, optionally running a command such as an agent (\"claude\", \"codex\", \"opencode\"). session attaches to one of Next Term's tmux sessions on the host (host_sessions; while a tab there is connected, one the host does not list is refused rather than made); with keep herdr, one of herdr_sessions from host_sessions. If ssh needs a password or a host key confirmation, the tab shows ssh's prompt to the user and the command waits. Returns the tab's id, for send_to_tab, read_tab and wait_for_tab.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef), "directory": {"type": "string", "description": "Folder on the host: absolute, or starting with ~."}, "command": {"type": "string", "description": "Typed at the prompt and run once the tab's shell is ready."}, "title": {"type": "string", "description": "One line, cut at 100; a hidden or direction character is refused, and nothing opens."}, \#(keepSchema), "session": {"type": "string", "description": "A tmux session name from host_sessions, to attach to it; with keep herdr, one of herdr_sessions from host_sessions."}}, "required": ["host"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 60, openWorld: true),
        Tool(name: "host_sessions", title: "Sessions kept on a host",
             description: "What keeps running on a host while no Mac is connected: Next Term's tmux sessions (name, folder, program in front, clients attached) and, where herdr runs, herdr_sessions (name, default, running) and their agents with state and session, each with its herdr agent's id while a tab shows that session. Connects like check_host.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef)}, "required": ["host"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: true, timeout: 30, openWorld: true),
        Tool(name: "end_session", title: "End a session on a host",
             description: "Ends one of Next Term's tmux sessions on a host (from host_sessions), what runs in it and the tabs here showing it; close_tab stops a herdr session. The user is asked on the Mac first, seeing who is attached, and nothing ends if another client attaches meanwhile.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef), "session": {"type": "string", "description": "A tmux session name from host_sessions."}, \#(reasonArgument)}, "required": ["host", "session"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 60, openWorld: true),
        Tool(name: "host_changes", title: "Changes in a work tree on a host",
             description: "What changed in a git work tree on a host (what its agents did): the branch, the changed files (git status; untracked files are listed), a diffstat, and the diff against HEAD, cut at max_bytes. It never takes git's index lock. Connects like check_host.",
             inputSchema: #"{"type": "object", "properties": {\#(hostRef), "directory": {"type": "string", "description": "Folder on the host. Default: the host's folder."}, "diff": {"type": "boolean", "description": "Include the diff. Default true."}, "max_bytes": {"type": "integer", "minimum": 1000, "maximum": 2000000, "description": "Longest diff to return. Default 200000."}}, "required": ["host"], "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: true, timeout: 60, openWorld: true),
        Tool(name: "list_skills", title: "List agent skills",
             description: "The agent skills you can use here, found as your agent finds them: the project's (.agents/skills, .claude/skills, .codex/skills, .commandcode/skills, .opencode/skills, in your folder and each above it to the repository's top), the user's (the same in the home folder, and ~/.config/opencode/skills; with which of Claude Code, Codex, Command Code and OpenCode loads each, its source and updates), and Next Term's own (next-term-tabs, next-term-worktrees, next-term-setup, next-term-secrets: using the user's keys by name, next-term-remote-access). One entry a name (others: the other copies), with name, description, scope, place and native (your agent loads it itself). get_skill reads one.",
             inputSchema: #"{"type": "object", "properties": {"project": {"type": "string", "description": "A folder in an open project. Default: your tab's folder."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "get_skill", title: "Get a skill",
             description: "Reads a skill: its SKILL.md instructions, folder and other files, from Next Term's library of the project's, the user's and Next Term's own skills (the copy your agent's rule picks; scope picks another); works for any agent. Read one when its description fits the task and your agent doesn't load it itself (list_skills: native false). Next Term's own: next-term-tabs before running work in parallel in Next Term tabs, next-term-worktrees when the user pastes a repo, branch or PR the project has a worktree or branch for, next-term-setup before changing Next Term for the user, next-term-secrets when something needs an API key, token or password, and next-term-remote-access when the user wants a web client such as claude.ai or ChatGPT to reach Next Term.",
             inputSchema: #"{"type": "object", "properties": {"name": {"type": "string", "description": "The skill's name, as list_skills gives it."}, "scope": {"type": "string", "enum": ["project", "personal", "next-term"], "description": "That scope's copy instead of the one your agent's rule picks."}, "project": {"type": "string", "description": "A folder in an open project. Default: your tab's folder."}}, "required": ["name"], "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "list_shortcuts", title: "List keyboard shortcuts",
             description: "The user's keyboard shortcuts as Next Term has them now: the shortcut set, and each command's title, where it is (a menu path such as \"File › New Tab\", or the part it works in), its key (null: none) and its default when changed. query narrows to commands whose title or place has all its words, or whose key it is (\"⌥⌘T\"). Tell the user keys from here, never from memory. dialog_keys: how Tab, Return, Space and Escape answer Next Term's dialogs and approval panels; fixed keys (the terminal's, palettes', Find in Files', Settings' and the chat view's) are in next-term-setup.",
             inputSchema: #"{"type": "object", "properties": {"query": {"type": "string", "description": "Words in the command's title or menu path (\"split\", \"terminal position\"), or a key such as ⌘T. Default: every command."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        showSettings,
        Tool(name: "remote_access_guide", title: "Guide Remote access setup",
             description: "Read-only guide to setting up Remote access (claude.ai, ChatGPT and other web MCP clients reaching Next Term through a tunnel), as Settings › Remote Access shows it; it turns nothing on. Answers on and status; the saved and recommended tunnel and why; each tunnel's readiness; the steps left for one tunnel (tunnel, else the saved, the recommended, or cloudflare) with current_step; door_address; cloudflare_checks; host and connector_url (what the user adds in the web client); the security checklist and can_turn_on; users_part, what only the user does. Read get_skill next-term-remote-access first.",
             inputSchema: #"{"type": "object", "properties": {"tunnel": {"type": "string", "enum": ["funnel", "cloudflare", "own_server", "advanced"], "description": "The tunnel to give the steps for. Default: the saved one, else the one ready now, else cloudflare."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 20),
        Tool(name: "list_agent_clis", title: "List the coding agents' CLIs",
             description: "The coding agents' command-line tools on this Mac, as Settings › Agents shows them: id, name, path (and other_copies), version, installed_by, latest with update_available, updates_itself, auto_update, update_command, and a note when Next Term can't update it (it never uses sudo). Read-only: updating or a schedule is the user's, in Settings › Agents (show_settings tab agents). all: also the agents not installed.",
             inputSchema: #"{"type": "object", "properties": {"all": {"type": "boolean", "description": "Also list the agents not installed. Default false."}}, "additionalProperties": false}"#,
             readOnly: true, destructive: false, idempotent: true, timeout: 15),
        Tool(name: "install_skill", title: "Ask to install a skill",
             description: "Asks the user to install an agent skill from a public GitHub repository. Nothing is fetched or written on this request alone: the user reviews the skill's files in Next Term and decides. Answers within about 50 seconds: installed (with the names), declined, failed (and why), busy (another approval waits on the Mac, named in its note; ask later), or pending with a request_id: call again with only request_id to keep waiting. A source the user declined stays declined until Next Term quits.",
             inputSchema: #"{"type": "object", "properties": {"source": {"type": "string", "description": "owner/repo, owner/repo/path/to/skill, or a github.com link to a repository, folder or SKILL.md."}, "reason": {"type": "string", "description": "Why, in a sentence; shown to the user as your words."}, "request_id": {"type": "string", "description": "A pending request's id, to keep waiting for the user's answer."}}, "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 60, openWorld: true),
        Tool(name: "remove_skill", title: "Ask to remove a skill",
             description: "Asks the user to remove an installed skill (its copy in ~/.agents/skills and its Claude Code link); the user sees what goes and decides, and can undo it. Answers like install_skill: removed, declined, busy, or pending with a request_id to call again with.",
             inputSchema: #"{"type": "object", "properties": {"name": {"type": "string", "description": "The skill's name, as list_skills gives it."}, "reason": {"type": "string", "description": "Why, in a sentence; shown to the user as your words."}, "request_id": {"type": "string", "description": "A pending request's id, to keep waiting for the user's answer."}}, "additionalProperties": false}"#,
             readOnly: false, destructive: true, idempotent: false, timeout: 60),
        Tool(name: "open_in_editor", title: "Open in the editor",
             description: "Opens a file in Next Term's editor, at a line and column if given (1-based).",
             inputSchema: #"{"type": "object", "properties": {"path": {"type": "string", "description": "Absolute file path."}, "line": {"type": "integer", "minimum": 1}, "column": {"type": "integer", "minimum": 1}}, "required": ["path"], "additionalProperties": false}"#,
             readOnly: false, destructive: false, idempotent: true, timeout: 15),
    ]

    /// Next Term's tools, the core set kept loaded. Joined one list at a time, so Swift 6.1 type-checks it in time.
    public static let tools: [Tool] = {
        var all: [Tool] = ownTools
        let groups: [[Tool]] = [controlTools, handoverTools, hubTools, worktreeTools, importTools, setupTools, taskTools, secretTools]
        for group in groups { all.append(contentsOf: group) }
        return all.map { (tool: Tool) -> Tool in
            var tool = tool
            tool.alwaysLoad = alwaysLoaded.contains(tool.name)
            return tool
        }
    }()

    /// The tools Claude Code keeps loaded: what an agent needs at hand with no search. The tab tools, so an agent (a
    /// weaker model too) runs parallel work in Next Term's tabs unprompted and answers their questions (next-term-tabs);
    /// Secrets' two, which the instructions' first line sends every agent to before it asks for a key; and get_skill,
    /// which the instructions name for every built-in skill. Every other tool is found by tool search when its task comes
    /// up (the instructions name each task family); every other agent loads them all anyway. The hub's catalog keeps
    /// mcp_tools and mcp_call loaded once a server applies (MCPHubCatalog).
    public static let alwaysLoaded: Set<String> = [
        "list_tabs", "new_tab", "send_to_tab", "read_tab", "wait_for_tab", "answer_agent", "list_secrets", "run_with_secrets", "get_skill",
    ]

    public static func tool(named name: String) -> Tool? { tools.first { $0.name == name } }

    /// show_settings, with Settings › MCP Servers (`mcp`) among its tabs.
    static var showSettings: Tool {
        let tabs = MCPShortcuts.settingsTabs
        let named = "agents (the coding agents' CLIs: versions, how each was installed, updates), skills, mcp (MCP Servers: the servers agents reach through Next Term), tasks"
        let schema = #"{"type": "object", "properties": {"tab": {"type": "string", "enum": ["# + tabs.map { "\"\($0)\"" }.joined(separator: ", ")
            + #"], "description": "The Settings tab."}}, "required": ["tab"], "additionalProperties": false}"#
        return Tool(name: "show_settings", title: "Show Settings",
                    description: "Opens Next Term's Settings at a tab, in front of the user, for what agents don't change themselves: general, editor, terminal, notifications, keys (Keyboard Shortcuts), import, \(named) (where the todo folder is), secrets or remote_access (Remote Access: the tunnel, the master key, the connections; remote_access_guide says what to do there). It changes no setting (settings_set and set_layout change the ones agents may). front is false when Next Term isn't the app in front: its Dock icon bounces instead.",
                    inputSchema: schema, readOnly: false, destructive: false, idempotent: true, timeout: 15)
    }

    /// The `tools/list` entries for these tools (the remote door lists only what a connection's options admit).
    static func listing(of offered: [Tool]) -> [[String: Any]] { listing(offered) }

    static func listing(_ listed: [Tool] = tools) -> [[String: Any]] {
        listed.map { tool in
            var listed: [String: Any] = [
                "name": tool.name,
                "title": tool.title,
                "description": tool.description,
                "inputSchema": (try? JSONSerialization.jsonObject(with: Data(tool.inputSchema.utf8))) ?? ["type": "object"],
                "annotations": [
                    "title": tool.title,
                    "readOnlyHint": tool.readOnly,
                    "destructiveHint": tool.destructive,
                    "idempotentHint": tool.idempotent,
                    "openWorldHint": tool.openWorld,
                ],
                // Claude Code defers MCP tools behind its tool search; most are worth having at hand (Tool.alwaysLoad).
                "_meta": tool.meta,
            ]
            if let schema = tool.outputSchema, let object = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) {
                listed["outputSchema"] = object
            }
            return listed
        }
    }

    // MARK: JSON-RPC over stdio

    /// What a tool call returns: text for the model, and whether it is an error.
    public struct CallResult: Sendable {
        public var text: String
        public var isError: Bool
        /// The same answer as JSON text, for a tool with an outputSchema: sent as `structuredContent` beside the text.
        public var structured: String?
        public init(text: String, isError: Bool = false, structured: String? = nil) {
            self.text = text
            self.isError = isError
            self.structured = structured
        }
    }

    /// Answers one JSON-RPC message (nil for notifications). `call` runs a tool; it may block. `extra`: tools listed after
    /// Next Term's own, each call to one answered whole by `callExtra` (the MCP hub's catalog, MCPHubCatalog); none
    /// leaves every answer as it is without them. Next Term's own tools are listed whole, add_mcp_server and
    /// list_mcp_servers among them, with or without a list of MCP servers, so an agent can add the first one (R17).
    public static func respond(to message: [String: Any], version: String, instructions said: String = instructions,
                               extra: [Tool] = [], callExtra: (_ name: String, _ arguments: [String: Any]) -> [String: Any] = { _, _ in [:] },
                               call: (_ name: String, _ arguments: [String: Any]) -> CallResult) -> [String: Any]? {
        respond(to: message, version: version, tools: tools, instructions: said, listChanged: false, extra: extra, callExtra: callExtra, call: call)
    }

    /// The same, offering only `offered` with these instructions: a name outside `offered` is an unknown tool
    /// and never reaches `call`. The remote door passes a connection's tools and `listChanged: true`, and no `extra`:
    /// the MCP hub's catalog is never offered remotely.
    public static func respond(to message: [String: Any], version: String, tools offered: [Tool],
                               instructions text: String, listChanged: Bool,
                               extra: [Tool] = [], callExtra: (_ name: String, _ arguments: [String: Any]) -> [String: Any] = { _, _ in [:] },
                               call: (_ name: String, _ arguments: [String: Any]) -> CallResult) -> [String: Any]? {
        guard let method = message["method"] as? String else { return nil } // a response to us: none expected
        guard let id = message["id"], !(id is NSNull) else { return nil } // a notification
        func result(_ value: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": value] }
        func error(_ code: Int, _ text: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]]
        }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return result([
                "protocolVersion": supportedVersions.contains(asked) ? asked : supportedVersions[0],
                "capabilities": ["tools": ["listChanged": listChanged], "prompts": ["listChanged": false]],
                "serverInfo": ["name": name, "title": "Next Term", "version": version],
                "instructions": text,
            ])
        case "ping":
            return result([String: Any]())
        case "tools/list":
            return result(["tools": listing(offered) + listing(extra)])
        case "tools/call":
            if let name = params["name"] as? String, extra.contains(where: { $0.name == name }) {
                return result(callExtra(name, params["arguments"] as? [String: Any] ?? [:]))
            }
            guard let name = params["name"] as? String, offered.contains(where: { $0.name == name }) else {
                return error(-32602, "Unknown tool: \(params["name"] as? String ?? "")")
            }
            let outcome = call(name, params["arguments"] as? [String: Any] ?? [:])
            var answer: [String: Any] = ["content": [["type": "text", "text": outcome.text]], "isError": outcome.isError]
            if let structured = outcome.structured, let object = try? JSONSerialization.jsonObject(with: Data(structured.utf8)) {
                answer["structuredContent"] = object
            }
            return result(answer)
        case "resources/list":
            return result(["resources": [Any]()])
        case "prompts/list":
            return result(["prompts": promptListing()])
        case "prompts/get":
            guard let name = params["name"] as? String, let prompt = prompt(named: name) else {
                return error(-32602, "Unknown prompt: \(params["name"] as? String ?? "")")
            }
            return result(promptMessages(prompt))
        default:
            return error(-32601, "Method not found: \(method)")
        }
    }

    // MARK: the app socket

    /// One request to the app: a line of JSON. The answer is one line too. `caller`: what the bridge knows of the agent
    /// that called (MCPCalls.Request.caller).
    public static func request(tool: String, arguments: [String: Any], caller: [String: String] = [:]) -> Data? {
        guard JSONSerialization.isValidJSONObject(arguments) else { return nil }
        var object: [String: Any] = ["tool": tool, "arguments": arguments]
        if !caller.isEmpty { object["caller"] = caller }
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        data.append(0x0A)
        return data
    }

    /// The caller fields the bridge sends from its environment: the herdr pane it runs in, and herdr's socket.
    public static func herdrCaller(_ environment: [String: String]) -> [String: String] {
        var caller: [String: String] = [:]
        if let pane = environment["HERDR_PANE_ID"], HerdrTarget.isPane(pane) { caller["herdr_pane"] = pane }
        if let socket = environment["HERDR_SOCKET_PATH"], !socket.isEmpty { caller["herdr_socket"] = socket }
        return caller
    }

    public static func decodeAnswer(_ line: Data) -> CallResult? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let text = object["text"] as? String else { return nil }
        return CallResult(text: text, isError: object["isError"] as? Bool ?? false, structured: object["structured"] as? String)
    }

    public static func encodeAnswer(_ result: CallResult) -> Data {
        var answer: [String: Any] = ["text": result.text, "isError": result.isError]
        if let structured = result.structured { answer["structured"] = structured }
        var data = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }

    /// Model-facing JSON: keys sorted, slashes as they are.
    public static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]) else {
            return "\(value)"
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: keys

    /// The bytes a key name sends to a terminal (nil: not a key we know).
    public static func keyBytes(_ name: String) -> String? {
        switch name.lowercased() {
        case "enter", "return": return "\r"
        case "escape", "esc": return "\u{1b}"
        case "tab": return "\t"
        case "shift+tab", "backtab": return "\u{1b}[Z"
        case "up": return "\u{1b}[A"
        case "down": return "\u{1b}[B"
        case "right": return "\u{1b}[C"
        case "left": return "\u{1b}[D"
        case "backspace": return "\u{7f}"
        case "space": return " "
        case "ctrl+c": return "\u{03}"
        case "ctrl+d": return "\u{04}"
        default:
            // One printable character.
            guard name.count == 1, let scalar = name.unicodeScalars.first, scalar.value >= 0x20, scalar.value != 0x7f else { return nil }
            return name
        }
    }
}
