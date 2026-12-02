import AppKit
import NextTermCore

/// The Skills library's MCP tools. list_skills and get_skill only read: the skills of the asking agent's project, the
/// user's and Next Term's own, as that agent finds them (SkillLibrary). install_skill and remove_skill are requests:
/// the user sees each in an AgentApprovalWindow and decides; nothing is fetched or written on an agent's
/// say alone. One request is open at a time (others get `busy`). After the user declines, the asker
/// (its tab, or every caller outside Next Term's tabs) is told "declined" for ten minutes, or until
/// quit with Don’t Ask Again, and a source declined once stays declined whatever ref or path is
/// asked next; no asker gets more than ten requests a session. A call answers within `answerWithin`
/// seconds, with `pending` and a request id to ask again with when the user has not decided yet (some
/// clients give up on a tool after 60 seconds).
///
/// The remote door passes its connection's approval policy (MCPApproval), its name as `requester` and its
/// grant id as `connection`, so a Don’t Ask Again pauses that connection only. Under
/// `.preApprovedByGrant` nothing asks: the install or removal runs at once (`runGranted`).
@MainActor
enum SkillsMCP {
    typealias Reply = MCPControl.Reply

    /// How long a call waits for the user's decision before answering `pending`.
    static var answerWithin: TimeInterval = 50
    /// How long an asker is refused after a decline, and how many requests it may make in a session.
    static var cooldown: TimeInterval = 600
    static let maxRequestsPerAsker = 10

    @MainActor final class Request {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        /// What is asked, for spotting the same request again: "install:owner/repo" or "remove:name".
        let key: String
        /// Who asked (MCPWriteControl.asker): a tab's id, a remote connection by its grant id, or "outside"
        /// for other callers outside Next Term's tabs.
        let asker: String
        /// Approved by a remote grant: it runs without a window, and never makes others wait.
        let granted: Bool
        /// Under a grant, exactly what runs ("install:owner/repo/path@ref" or "remove:name"), so the same
        /// request asked again waits for the one running.
        var exact = ""
        /// The final answer, once the user has decided.
        var answer: [String: Any]?
        var waiters: [(token: UUID, reply: Reply)] = []
        /// The asking tab's id, to notice it closing.
        let callerTab: UUID?
        var window: AgentApprovalWindow?
        var review: SkillsReviewSheet?
        /// The fetch running after Fetch and Review, cancelled when the user declines.
        var task: Task<Void, Never>?
        /// Who asked, as the window names it, and when: for a refusal that names this request (ApprovalSlot.busyText).
        var requester = "an agent"
        let since = Date()

        /// What a refusal names while it waits.
        var holder: ApprovalSlot.Holder {
            let fallback = key.hasPrefix("remove:") ? "An agent asks to remove a skill" : "An agent asks to install a skill"
            let title = window?.window?.title ?? ""
            return ApprovalSlot.Holder(title: title.isEmpty ? fallback : title, requester: requester, since: since, closesByItself: false)
        }

        init(key: String, asker: String, callerTab: UUID?, granted: Bool = false) {
            self.key = key
            self.asker = asker
            self.callerTab = callerTab
            self.granted = granted
        }
    }

    /// Requests by id; answered ones are dropped ten minutes after their answer.
    static var requests: [String: Request] = [:]
    /// The request the user is asked about now.
    static var open: Request? { requests.values.first { $0.answer == nil && !$0.granted } }
    /// Sources and names declined until quit.
    static var declined = Set<String>()
    /// Askers refused until this date, or for good (Don’t Ask Again).
    static var quietUntil: [String: Date] = [:]
    static var askedCount: [String: Int] = [:]

    /// Downloads a source for review (the self-test's stands in for GitHub).
    static var fetch: (SkillSource) async throws -> SkillsInstaller.Fetched = { try await SkillsInstaller.fetch($0) }

    static func call(_ tool: String, _ arguments: [String: Any], caller: TerminalTab?, callerPID: pid_t? = nil,
                     approval: MCPApproval = .askOnMac, connection: String? = nil, requester: String? = nil, reply: @escaping Reply) {
        switch tool {
        case "list_skills", "get_skill":
            let start: String?
            switch libraryStart(arguments["project"], caller: caller) {
            case .success(let folder): start = folder
            case .failure(let refusal): return reply(MCPControl.fail(refusal.text))
            }
            Task {
                let reader = SkillLibrary.Reader(program: await Task.detached { agent(above: callerPID) }.value)
                if tool == "list_skills" { return reply(MCPControl.ok(await listSkills(from: start, reader: reader))) }
                reply(await getSkill(arguments, from: start, reader: reader))
            }
        default:
            let asker = MCPWriteControl.asker(connection: connection, requester: requester, caller: caller)
            let who = Who(approval: approval, asker: asker, requester: requester ?? describe(caller))
            Task { await ask(tool, arguments, caller: caller, who, reply: reply) }
        }
    }

    /// Who asks a request, and how it is approved.
    struct Who {
        let approval: MCPApproval
        /// Whom a decline quiets (Request.asker).
        let asker: String
        /// As the window names it.
        let requester: String
    }

    // MARK: listing

    /// Where the asking agent works, for its project's skills: the folder given (an open project or a folder in one),
    /// or its tab's folder, or its window's project. nil: no project (a remote caller that names none).
    static func libraryStart(_ raw: Any?, caller: TerminalTab?) -> Result<String?, MCPToolError> {
        let open = AppDelegate.shared.controllers.compactMap(\.project)
        if let text = (raw as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            let projects = MCPProjects(open: open, preferred: nil)
            let real = canonicalPath((text as NSString).expandingTildeInPath)
            if text.hasPrefix("/") || text.hasPrefix("~") {
                guard projects.root(holding: real) != nil else {
                    return .failure(.init("Not in an open project: \(text). Open projects: \(open.isEmpty ? "none" : open.joined(separator: ", "))."))
                }
                return .success(real)
            }
            return projects.project(text).map { Optional($0) }
        }
        guard let caller, caller.remote == nil else { return .success(nil) }
        return .success(caller.directory.isEmpty ? MCPControl.controller(of: caller)?.project : caller.directory)
    }

    /// The agent the bridge (`nxtrm mcp`) at `pid` runs under: the nearest process above it that is an agent, by its
    /// program's name (CommandKind's list). nil when none is (an editor, an agent Next Term doesn't know).
    nonisolated static func agent(above pid: pid_t?) -> String? {
        var current = pid ?? 0
        for _ in 0..<12 {
            guard current > 1, let path = ProcessInspector.executablePath(of: current) else { return nil }
            let argv = ProcessInspector.arguments(of: current, keeping: [])?.arguments ?? []
            if let name = CommandClassifier.agentName(executable: path, arguments: argv) { return name }
            guard let up = ProcessInspector.parent(of: current), up != current else { return nil }
            current = up
        }
        return nil
    }

    static func listSkills(from start: String?, reader: SkillLibrary.Reader) async -> [String: Any] {
        let inventory = await SkillsStore.scan()
        let home = SkillsStore.home, app: AppDelegate = AppDelegate.shared, nextTerm = app.builtInSkills
        let entries = await Task.detached { SkillLibrary.entries(from: start, home: home, nextTerm: nextTerm, reader: reader) }.value
        let tracked = Dictionary(await SkillsInstaller.tracked().map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let recorded = Set(SkillsInstaller.records().map(\.name))
        var rows = Dictionary(inventory.rows.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // What Settings › Skills knows of one of the user's skills: which of its three agents loads it, where it came
        // from, an update.
        func personal(_ row: SkillRow, into item: inout [String: Any]) {
            var agents: [String: String] = [:]
            for agent in SkillAgent.allCases {
                let load = row.load(for: agent)
                agents[agent.rawValue] = load.skippedBecause != nil ? "skipped" : load.used == nil ? "none" : load.switchedOff ? "off" : "loads"
            }
            item["agents"] = agents
            if item["description"] == nil, let description = row.distinctCopies.first?.frontMatter?.description {
                item["description"] = shortened(description)
            }
            if let source = tracked[row.name] {
                item["source"] = source.source.shortName + (source.path.isEmpty ? "" : "/" + source.path)
                item["installed_by"] = recorded.contains(row.name) ? "next-term" : "npx skills"
            }
            switch SkillsInstaller.updates[row.name] {
            case .available?: item["update"] = "available"
            case .current?: item["update"] = "none"
            default: break
            }
            if row.health != .ok { item["state"] = SkillsSettingsView.stateText(row) }
        }
        var skills: [[String: Any]] = entries.map { entry in
            var item = describe(entry, reader: reader)
            if entry.copy.scope == .personal, let row = rows[entry.name] { personal(row, into: &item) }
            if entry.copy.scope == .nextTerm {
                item["source"] = BuiltInSkill.named(entry.name)?.offersTabs == true
                    ? "built into Next Term (Settings › Editor › Agents offer to run parallel work in tabs; settings_set agents_offer_tabs)"
                    : "built into Next Term (there while agents may control Next Term)"
            }
            rows[entry.name] = nil
            return item
        }
        // The user's skills the library can't read (a broken link, a SKILL.md too large), as Settings › Skills shows them.
        for row in inventory.rows where rows[row.name] != nil {
            var item: [String: Any] = ["name": row.name, "scope": SkillLibrary.Scope.personal.rawValue]
            personal(row, into: &item)
            skills.append(item)
        }
        var result: [String: Any] = ["skills": skills]
        if let start { result["project"] = start }
        if let program = reader.program {
            result["agent"] = program
            result["note"] = "In the order \(program) ranks them. native: \(program) loads that skill itself, so use it as you do; get_skill gives any other's instructions when it fits the task."
        } else {
            result["note"] = "Nearest scope first. get_skill gives a skill's instructions when it fits the task."
        }
        return result
    }

    /// A skill as list_skills and get_skill say it.
    static func describe(_ entry: SkillLibrary.Entry, reader: SkillLibrary.Reader) -> [String: Any] {
        var item: [String: Any] = ["name": entry.name, "scope": entry.copy.scope.rawValue, "place": entry.copy.place]
        if !entry.copy.description.isEmpty { item["description"] = shortened(entry.copy.description) }
        if reader.program != nil { item["native"] = entry.native }
        if !entry.others.isEmpty { item["also"] = entry.others.map { $0.place } }
        return item
    }

    /// A description as list_skills gives it: credentials masked first (MCPRedaction), then cut to 300 characters, so a
    /// value cut in two is never left showing.
    static func shortened(_ description: String) -> String { String(MCPRedaction.redact(description).text.prefix(300)) }

    static func getSkill(_ arguments: [String: Any], from start: String?, reader: SkillLibrary.Reader) async -> MCPServer.CallResult {
        // "/name" and "$name", as agents type them, are the name.
        guard var name = (arguments["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return MCPControl.fail("Give the skill's name, as list_skills gives it.")
        }
        if name.hasPrefix("/") || name.hasPrefix("$") { name.removeFirst() }
        var scope: SkillLibrary.Scope?
        if let raw = arguments["scope"] as? String, !raw.isEmpty {
            guard let known = SkillLibrary.Scope(rawValue: raw) else { return MCPControl.fail("scope is project, personal or next-term.") }
            scope = known
        }
        let home = SkillsStore.home, app: AppDelegate = AppDelegate.shared, nextTerm = app.builtInSkills
        let found = await Task.detached { [name, scope] in
            SkillLibrary.skill(name, scope: scope, from: start, home: home, nextTerm: nextTerm, reader: reader)
        }.value
        guard let found else {
            return MCPControl.fail("No skill called \(name)\(scope.map { " in the \($0.rawValue) scope" } ?? "") here; list_skills shows them.")
        }
        var item = describe(found.entry, reader: reader)
        item["scope"] = found.copy.scope.rawValue
        item["place"] = found.copy.place
        if found.copy != found.entry.copy {
            item["native"] = nil
            item["also"] = ([found.entry.copy] + found.entry.others).filter { $0 != found.copy }.map(\.place)
        }
        if let folder = found.copy.folder {
            item["folder"] = folder
            if !found.files.isEmpty { item["files"] = found.files } // relative to folder: read them when SKILL.md points to them
        }
        // Masked as read_file masks a project's files: a skill is a file anyone may have put in the project.
        item["text"] = MCPRedaction.redact(found.text).text
        return MCPControl.ok(item)
    }

    // MARK: requests

    static func ask(_ tool: String, _ arguments: [String: Any], caller: TerminalTab?, _ who: Who, reply: @escaping Reply) async {
        if let id = (arguments["request_id"] as? String)?.lowercased(), !id.isEmpty {
            guard let request = requests[id] else { return reply(MCPControl.fail("No request with that id; answered requests are forgotten after ten minutes.")) }
            return wait(request, reply: reply)
        }
        let reason = arguments["reason"] as? String
        let asker = who.asker
        let key: String
        var source: SkillSource?
        var removeName: String?
        if tool == "install_skill" {
            guard let text = arguments["source"] as? String, let parsed = SkillSource.parse(text) else {
                return reply(MCPControl.fail("Give source as owner/repo, owner/repo/path/to/skill, or a github.com link to a public repository."))
            }
            source = parsed
            // Declining a repository declines it whatever branch, commit or folder is asked next.
            key = "install:\(parsed.shortName)".lowercased()
        } else {
            guard let name = arguments["name"] as? String, !name.isEmpty else { return reply(MCPControl.fail("Give the skill's name, as list_skills shows it.")) }
            let (_, _, installed) = await SkillsInstaller.removal(name)
            guard installed else {
                return reply(MCPControl.fail("\(name) was not installed by Next Term or npx skills, so it can't be removed through a request; list_skills shows where each skill came from."))
            }
            removeName = name
            key = "remove:" + name
        }
        if declined.contains(key) {
            return reply(MCPControl.ok(["status": "declined", "note": "The user declined this earlier; it stays declined until Next Term quits."]))
        }
        if case .preApprovedByGrant(let grant) = who.approval {
            return runGranted(key: key, asker: asker, grant: grant, source: source, removeName: removeName, reply: reply)
        }
        if let until = quietUntil[asker], until > Date() {
            return reply(MCPControl.ok(["status": "declined", "note": "The user declined a request from you; do not ask again for now."]))
        }
        if let open, open.key == key, open.asker == asker { return wait(open, reply: reply) }
        // Any other request waiting for the user, a write tool's or an import's included: one request at a time, refused
        // at once naming the one waiting.
        if let busy = ApprovalSlotHolder.busyText() { return reply(MCPControl.ok(["status": "busy", "note": busy])) }
        guard askedCount[asker, default: 0] < maxRequestsPerAsker else {
            return reply(MCPControl.ok(["status": "declined", "note": "Too many requests this session; ask the user directly instead."]))
        }
        askedCount[asker, default: 0] += 1
        let request = Request(key: key, asker: asker, callerTab: caller?.id)
        requests[request.id] = request
        let requester = who.requester
        request.requester = requester
        if let source {
            openInstall(request, source: source, requester: requester, reason: reason)
        } else if let removeName {
            let (steps, leftovers, _) = await SkillsInstaller.removal(removeName)
            openRemove(request, name: removeName, steps: steps, leftovers: leftovers, requester: requester, reason: reason)
        }
        wait(request, reply: reply)
    }

    static func describe(_ caller: TerminalTab?) -> String {
        guard let caller else { return "an agent outside Next Term’s tabs (another terminal or an editor)" }
        let project = MCPControl.controller(of: caller)?.project.map { " in \(($0 as NSString).lastPathComponent)" } ?? ""
        return "the agent in \(MCPTabNames.named(caller))\(project)"
    }

    /// Answers with the request's outcome, or `pending` after `answerWithin` seconds.
    static func wait(_ request: Request, reply: @escaping Reply) {
        if let answer = request.answer { return reply(MCPControl.ok(answer)) }
        let token = UUID()
        request.waiters.append((token, reply))
        DispatchQueue.main.asyncAfter(deadline: .now() + answerWithin) {
            MainActor.assumeIsolated {
                guard let index = request.waiters.firstIndex(where: { $0.token == token }) else { return }
                request.waiters.remove(at: index)
                reply(MCPControl.ok(["status": "pending", "request_id": request.id,
                                     "note": "The user has not decided yet. Call again with only request_id to keep waiting."]))
            }
        }
    }

    static func resolve(_ request: Request, _ answer: [String: Any], stopAsking: Bool = false) {
        guard request.answer == nil else { return }
        request.answer = answer
        if answer["status"] as? String == "declined" {
            declined.insert(request.key)
            quietUntil[request.asker] = stopAsking ? .distantFuture : Date().addingTimeInterval(cooldown)
            request.task?.cancel()
        }
        let waiters = request.waiters
        request.waiters = []
        for waiter in waiters { waiter.reply(MCPControl.ok(answer)) }
        request.window = nil
        request.review = nil
        request.task = nil
        // The answer stays for a while, for an agent asking again with the id; then it is forgotten.
        let id = request.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { MainActor.assumeIsolated { _ = requests.removeValue(forKey: id) } }
    }

    /// While the request is open, notices the asking tab closing.
    static func watchRequester(_ request: Request) {
        guard let tab = request.callerTab else { return }
        let watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard request.answer == nil, let window = request.window else { return timer.invalidate() }
                if !AppDelegate.shared.controllers.flatMap(\.tabs).contains(where: { $0.id == tab }) {
                    window.requesterGone()
                    timer.invalidate()
                }
            }
        }
        watch.tolerance = 0.5 // its wakeups may join the system's others
    }

    // MARK: install

    static func openInstall(_ request: Request, source: SkillSource, requester: String, reason: String?) {
        let place = "github.com/\(source.shortName)" + (source.path.isEmpty ? "" : "/" + source.path) + (source.ref.map { " (\($0))" } ?? "")
        let details = "From \(place). Nothing has been fetched yet: Fetch and Review downloads one commit and shows you every file before anything is installed."
        let window = AgentApprovalWindow(.init(title: "An agent asks to install a skill", requester: requester, agentWords: reason,
                                               details: details, approveTitle: "Fetch and Review…", stopTitle: "Don’t Ask Again"),
                                         approve: { window in fetchAndReview(request, source: source, approval: window) },
                                         decline: { stop in resolve(request, ["status": "declined"], stopAsking: stop) })
        request.window = window
        window.present()
        watchRequester(request)
    }

    static func fetchAndReview(_ request: Request, source: SkillSource, approval: AgentApprovalWindow) {
        approval.setBusy(true)
        approval.setStatus("Fetching \(source.shortName)… Decline stops it.")
        request.task = Task {
            do {
                let fetched = try await fetch(source)
                // Declined (or closed) while fetching: nothing opens.
                guard request.answer == nil, !Task.isCancelled else { return fetched.discard() }
                let sheet = SkillsReviewSheet(fetched: fetched) { names in
                    if let names {
                        resolve(request, ["status": "installed", "skills": names])
                    } else {
                        resolve(request, ["status": "declined"])
                    }
                }
                sheet.onDownloadGone = { message in
                    resolve(request, ["status": "failed", "note": message])
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "The skills were not changed"
                    alert.informativeText = message
                    // From the run loop, not inside this main-actor job: a modal opened inside it would
                    // stop terminal output and every MCP call until it closed.
                    RunLoop.main.perform { MainActor.assumeIsolated { _ = alert.runModal() } }
                }
                request.review = sheet
                approval.finish()
                // Like the request, the review never takes the keyboard on its own: the user clicks into it.
                sheet.window?.center()
                sheet.window?.orderFront(nil)
                if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            } catch {
                guard request.answer == nil else { return }
                approval.setStatus((error as? SkillsGitHub.Failure)?.message ?? error.localizedDescription, problem: true)
                approval.setBusy(false)
            }
        }
    }

    // MARK: remove

    static func openRemove(_ request: Request, name: String, steps shown: [SkillStep], leftovers: [String], requester: String, reason: String?) {
        var lines = shown.map { "• " + $0.summary }
        lines.append("Agent sessions open now keep it until they restart.")
        lines += leftovers.map { "• " + $0 }
        lines.append("Undo in Settings › Skills puts it back.")
        let window = AgentApprovalWindow(.init(title: "An agent asks to remove the skill “\(name)”", requester: requester, agentWords: reason,
                                               details: lines.joined(separator: "\n"), approveTitle: "Remove", stopTitle: "Don’t Ask Again",
                                               primaryLook: .destructive),
                                         approve: { window in
                                             window.setBusy(true)
                                             request.task = Task {
                                                 // Worked out again now: what the user saw must still be what happens.
                                                 let (steps, _, _) = await SkillsInstaller.removal(name)
                                                 // Declined meanwhile: the agent was told so, and nothing is removed.
                                                 guard request.answer == nil, !Task.isCancelled else { return }
                                                 guard steps == shown else {
                                                     window.setStatus("The skill changed since this request opened. Nothing was removed.", problem: true)
                                                     window.setBusy(false)
                                                     return
                                                 }
                                                 // From here the removal happens (it may wait for another change first).
                                                 window.setCommitted(true)
                                                 let check = SkillsStore.removalCheck(name, shown: shown)
                                                 switch await SkillsStore.apply(steps, title: "Remove \(name)", precheck: check) {
                                                 case .success:
                                                     SkillsInstaller.updates[name] = nil
                                                     resolve(request, ["status": "removed", "skill": name])
                                                     window.finish()
                                                 case .failure(let failure):
                                                     window.setStatus(failure.message, problem: true)
                                                     window.setCommitted(false)
                                                 }
                                             }
                                         },
                                         decline: { stop in resolve(request, ["status": "declined"], stopAsking: stop) })
        request.window = window
        window.present()
        watchRequester(request)
    }

    // MARK: under a grant

    /// A request the user approved when pairing the remote connection (its “Ask on this Mac before
    /// changes” is off): it runs at once, with no window, cooldown or count, and its answer names the
    /// grant. A source or skill the user declined this session stays declined. The same request running
    /// for the connection already is waited for, not run twice.
    static func runGranted(key: String, asker: String, grant: String, source: SkillSource?, removeName: String?, reply: @escaping Reply) {
        let exact = source.map { "install:\($0.shortName)/\($0.path)@\($0.ref ?? "")".lowercased() } ?? key
        if let running = requests.values.first(where: { $0.granted && $0.answer == nil && $0.exact == exact && $0.asker == asker }) {
            return wait(running, reply: reply)
        }
        let request = Request(key: key, asker: asker, callerTab: nil, granted: true)
        request.exact = exact
        requests[request.id] = request
        let approved = "by grant \(grant)"
        if let source {
            request.task = Task { await installGranted(request, source: source, approved: approved) }
        } else if let removeName {
            request.task = Task { await removeGranted(request, name: removeName, approved: approved) }
        }
        wait(request, reply: reply)
    }

    /// Installs what the review would have ticked: the one skill the source holds, if it passes the
    /// review's checks. A skill of that name from elsewhere, or one the user changed since installing it,
    /// is never replaced without them.
    static func installGranted(_ request: Request, source: SkillSource, approved: String) async {
        let fetched: SkillsInstaller.Fetched
        do {
            fetched = try await fetch(source)
        } catch {
            return resolve(request, ["status": "failed", "note": (error as? SkillsGitHub.Failure)?.message ?? error.localizedDescription])
        }
        let names = fetched.candidates.map(\.name)
        guard names.count == 1, let candidate = fetched.candidates.first else {
            fetched.discard()
            let listed = names.prefix(10).joined(separator: ", ")
            return resolve(request, ["status": "failed", "note": "\(source.shortName) holds \(names.count) skills (\(listed)); give the folder of the one to install, as owner/repo/path/to/skill."])
        }
        guard candidate.installable else {
            fetched.discard()
            let flag = candidate.review.flags.first { $0.level == .refuse }?.text
            let why = candidate.refusal ?? flag ?? "it did not pass the review's checks"
            return resolve(request, ["status": "failed", "note": "\(candidate.name) can't be installed: \(why)"])
        }
        // Claude Code gets the review's default link: none without ~/.claude, none for a plugin folder that runs something.
        let plan = SkillsInstaller.plan(candidate, fetched: fetched, claude: SkillsInstaller.defaultClaudeLink(candidate, fetched: fetched))
        let replaces = plan.existing == .conflict || fetched.editedSinceInstall.contains(candidate.name)
        guard !replaces else {
            fetched.discard()
            return resolve(request, ["status": "failed", "note": "Installing would replace the user's own “\(candidate.name)” (made elsewhere, or changed since it was installed), which only they decide. Ask them to install it from Window › Skills."])
        }
        switch await SkillsInstaller.install([candidate], fetched: fetched) {
        case .success(let note):
            var answer: [String: Any] = ["status": "installed", "skills": [candidate.name], "approved": approved]
            if !note.isEmpty { answer["note"] = note }
            resolve(request, answer)
        case .failure(let failure):
            fetched.discard()
            resolve(request, ["status": "failed", "note": failure.message])
        }
    }

    /// Removes the skill as Remove in its window does, worked out from the disk as it is now.
    static func removeGranted(_ request: Request, name: String, approved: String) async {
        let (steps, _, _) = await SkillsInstaller.removal(name)
        let check = SkillsStore.removalCheck(name, shown: steps)
        switch await SkillsStore.apply(steps, title: "Remove \(name)", precheck: check) {
        case .success: resolve(request, ["status": "removed", "skill": name, "approved": approved])
        case .failure(let failure): resolve(request, ["status": "failed", "note": failure.message])
        }
    }
}
