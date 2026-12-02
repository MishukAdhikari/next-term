import Foundation

/// What the app hands an agent's bridge (`nxtrm mcp`) about the MCP hub: the servers that apply where the agent works
/// (MCPHubScope), each with whether the bridge may start it, the folder they run in and the login shell's PATH. The
/// bridge asks once as the session starts (its tool list is fixed from then on), and again whenever the catalog needs
/// a server the session hasn't seen (one connected meanwhile).
///
/// The hub is `isActive` only once a server the bridge can start applies: until then the bridge answers exactly as it
/// did before the hub (R17). A project's list is someone's commit, so its servers wait for the user's approval of that
/// list as it is now (`approved`: its file and digest). A remote server at a URL (`isRemote`) is reached by the app, never
/// the bridge, so its keys stay in the app (MCPHubRemote): the plan carries its URL as its list has it, `${secret:NAME}`
/// and all, and never its headers.
public struct MCPHubPlan: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The bridge starts it on first need; for a remote one, asks the app to reach it.
        case ready
        /// The user turned it off here.
        case off
        /// From a project's list the user hasn't approved as it is now.
        case needsApproval = "needs_approval"
        /// A remote server of the older HTTP+SSE kind (`sse`), which Next Term doesn't reach.
        case remote
    }

    public struct Server: Codable, Equatable, Sendable {
        public var name: String
        public var state: State
        /// A local server's program and arguments, as its list has them, and its environment's additions.
        public var command: String
        public var args: [String]
        public var env: [String: String]
        /// A remote server's URL, as its list has it: a `${secret:NAME}` in it is filled in by the app alone.
        public var url: String
        /// The list it is from.
        public var list: String
        /// Its cached tool list's digest and size (MCPHubManifest), nil while it has none: the bridge tells the app when
        /// the server lists something else.
        public var manifest: String?
        public var cachedTools: Int?
        /// Its tools as the session's direct tools (MCPHubDirect), when it has them: a ready server whose cached list fits
        /// in what is left of the budget (`allotDirect`).
        public var tools: [MCPHubManifest.Tool]?

        public init(name: String, state: State, command: String = "", args: [String] = [], env: [String: String] = [:],
                    url: String = "", list: String, manifest: String? = nil, cachedTools: Int? = nil, tools: [MCPHubManifest.Tool]? = nil) {
            self.name = name
            self.state = state
            self.command = command
            self.args = args
            self.env = env
            self.url = url
            self.list = list
            self.manifest = manifest
            self.cachedTools = cachedTools
            self.tools = tools
        }

        /// Reached at a URL by the app (MCPHubPlan.remoteTool), not started by the bridge.
        public var isRemote: Bool { !url.isEmpty }

        /// What it starts, one line, for a listing: the program and its arguments, each quoted as a shell needs it.
        public var commandLine: String { ([command] + args).map(ShellQuote.quote).joined(separator: " ") }
    }

    /// The folder the agent works in: where its local servers run.
    public var folder: String
    /// The login shell's PATH, folder by folder (empty: the bridge's own).
    public var path: [String]
    public var servers: [Server]
    /// Lists and entries Next Term passed over, each a sentence for the agent to pass on.
    public var problems: [String]
    /// How many direct tools this agent's session may list; nil for MCPHubDirect.budget. Claude Code, whose tool search
    /// loads an MCP tool only when it is wanted, gets MCPHubDirect.deferredBudget.
    public var budget: Int?
    /// The direct tools are listed deferred (`anthropic/alwaysLoad` false): Claude Code's tool search finds them, so
    /// they cost its context nothing until used.
    public var deferred: Bool?
    /// The longest a catalog or direct tool's call may take for this agent; nil for MCPHubUpstream.Limits.standard's.
    /// Claude Code, whose MCP tool calls have no short timer of their own, gets MCPHubUpstream.Limits.longCall, so a slow
    /// tool isn't cut at 50 seconds; agents with a 60-second limit (Codex) keep the standard one.
    public var callLimit: TimeInterval?

    public init(folder: String, path: [String] = [], servers: [Server] = [], problems: [String] = []) {
        self.folder = folder
        self.path = path
        self.servers = servers
        self.problems = problems
    }

    /// A server the bridge can start applies: the catalog is offered.
    public var isActive: Bool { servers.contains { $0.state == .ready } }

    public func server(named name: String) -> Server? { servers.first { $0.name == name } }

    /// The plan for an agent in `folder`: the servers `resolution` applies there, in name order, then the ones turned off.
    /// `approved`: the project lists the user approved, as `file + "\0" + digest`.
    public static func make(_ resolution: MCPHubScope.Resolution, folder: String, path: [String], approved: Set<String> = []) -> MCPHubPlan {
        func server(_ applied: MCPHubScope.Applied, off: Bool) -> Server {
            let found = applied.server
            let state: State
            if off {
                state = .off
            } else if found.transport == .sse {
                state = .remote
            } else if applied.source.place == .project, !approved.contains(applied.source.file + "\u{0}" + applied.source.digest) {
                state = .needsApproval
            } else {
                state = .ready
            }
            return Server(name: found.name, state: state, command: found.command, args: found.args, env: found.env,
                          url: found.url, list: applied.source.file)
        }
        var problems = resolution.unreadable.map { "\($0.file) can't be read: \($0.problem.reason)" }
        problems += resolution.issues.map { "\($0.name) in \($0.file) is passed over: " + $0.reasons.joined(separator: " ") }
        return MCPHubPlan(folder: folder, path: path,
                          servers: resolution.servers.map { server($0, off: false) } + resolution.off.map { server($0, off: true) },
                          problems: problems)
    }

    /// Where an agent outside Next Term's tabs works, for its plan: the folder its bridge sent (`sent`, an absolute folder
    /// that exists), else the home folder, so the user's own servers apply either way.
    public static func outsideFolder(_ sent: String?, home: String = NSHomeDirectory()) -> String {
        var isFolder: ObjCBool = false
        if let sent, sent.hasPrefix("/"), FileManager.default.fileExists(atPath: sent, isDirectory: &isFolder), isFolder.boolValue {
            return canonicalPath(sent)
        }
        return canonicalPath(home)
    }

    // MARK: over the socket

    /// The tool the bridge asks the app with (`folder`: where the bridge runs): never listed; answered for any agent on
    /// this Mac, for its tab's folder, or outside the tabs for `folder` (outsideFolder).
    public static let tool = "mcp_hub_plan"
    /// The tool the bridge tells the app with how a server's start ended (MCPHubSession.Report): never listed either,
    /// and kept only in the app's memory, for Settings › MCP Servers' state. With `manifest` (MCPHubSession.Remember), a
    /// local server's tool list instead, which the app keeps for the next sessions' direct tools (MCPHubManifest).
    public static let reportTool = "mcp_hub_report"

    /// The tool the bridge asks the app to reach a remote server with (MCPHubRemoteControl): never listed, and answered
    /// only for an agent in a Next Term tab where that server applies. Its arguments: `server`, `list`, `url` (as the plan
    /// has them, checked against the lists as they are now), `op` (`tools` or `call`, with `tool` and `arguments`) and
    /// `seconds`, the most the bridge waits. Its answer: `{"tools": [...]}`; for a call `{"result": {...}, "names": [...]}`,
    /// or the server's tool names alone when it has no such tool; or an error's sentence.
    public static let remoteTool = "mcp_hub_remote"

    /// The plan as the app's answer carries it.
    public var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The plan in the app's answer; nil for none (no tab, no server, an answer it can't read).
    public static func decode(_ text: String) -> MCPHubPlan? {
        guard !text.isEmpty else { return nil }
        return try? JSONDecoder().decode(MCPHubPlan.self, from: Data(text.utf8))
    }
}

// MARK: which agent's session

/// Whether an agent's session lists its direct tools deferred (Claude Code, whose tool search loads an MCP tool only
/// when it is wanted) or loaded (every other agent, which loads all tools upfront and keeps the small budget). Claude
/// Code is known three ways, any one enough: the app sees `claude` in the caller's tab (MCPHubSignIns.agent); the bridge
/// sees Claude Code's environment, which it gives every MCP server it starts (`CLAUDECODE`, `CLAUDE_CODE_ENTRYPOINT`),
/// and sends it with its ask for the plan (`client`); and `initialize` names the client (clientInfo.name `claude-code`).
/// The last is the client's own word, so it settles it either way (MCPHubSession.adopt): a session not started by Next
/// Term, a `claude` behind a wrapper script or an alias, or a tab whose program isn't recognised still defers.
public enum MCPHubClient {
    /// What the bridge sends as `client` in its ask for the plan when its environment is Claude Code's.
    public static let claude = "claude"

    /// The bridge's environment is one Claude Code started.
    public static func isClaudeCode(environment: [String: String]) -> Bool {
        environment["CLAUDECODE"] == "1" || !(environment["CLAUDE_CODE_ENTRYPOINT"] ?? "").isEmpty
    }

    /// `initialize`'s clientInfo.name is Claude Code's (`claude-code`, in any case), nil when it gives none.
    public static func isClaudeCode(clientName: String?) -> Bool? {
        guard let name = clientName?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty else { return nil }
        return name.hasPrefix("claude-code") || name == "claude code"
    }

    /// clientInfo.name of an `initialize` message, if any.
    public static func clientName(_ message: [String: Any]) -> String? {
        guard message["method"] as? String == "initialize" else { return nil }
        return ((message["params"] as? [String: Any])?["clientInfo"] as? [String: Any])?["name"] as? String
    }

    /// Whether the plan defers: the caller's tab runs `claude` (`agent`), or the bridge said Claude Code (`client`).
    public static func defers(agent: String?, client: String?) -> Bool {
        agent == claude || client == claude
    }
}

extension MCPHubPlan {
    /// The plan as an agent with (`deferred`) or without tool search takes it: deferred, Claude Code's budget and its
    /// longer call limit; or loaded, within the standard budget (a server's tools all or none, in order, as allotDirect
    /// gives them) and the standard call limit.
    public func adopted(deferring: Bool) -> MCPHubPlan {
        var plan = self
        if deferring {
            plan.budget = MCPHubDirect.deferredBudget
            plan.deferred = true
            plan.callLimit = MCPHubUpstream.Limits.longCall
            return plan
        }
        guard plan.deferred == true else { return plan }
        plan.deferred = nil
        plan.callLimit = nil
        plan.budget = nil
        var left = MCPHubDirect.budget
        for index in plan.servers.indices {
            guard let tools = plan.servers[index].tools else { continue }
            if tools.count <= left { left -= tools.count } else { plan.servers[index].tools = nil }
        }
        return plan
    }
}
