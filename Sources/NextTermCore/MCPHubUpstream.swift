import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// One local MCP server an agent's bridge started for its session (R16): a child process spoken to over its stdin and
/// stdout, one JSON-RPC message a line. It starts on first need (`tools`, `call`), and ends with the bridge (`stop`),
/// or when it stops by itself; the next need starts it again.
///
/// One that keeps failing waits before it is started again (`Limits.backoff`): two failures in a row (a start that fails
/// once the program ran, or a run that ends by itself within `Limits.steady` of its start) and each need is told at once
/// why and when it is tried again, 5 seconds after the second, doubling to 5 minutes. No need pays for a start that is
/// sure to fail, and a server started through `nxtrm secret run` doesn't ask the user for its keys over and over. A
/// run that lasts, or a call it answers, clears the count.
///
/// Everything that can go wrong ends in a sentence for the agent, never a hang or a crash: a program not found, no answer
/// within the limits, an exit (with the last of what it wrote to stderr), output that isn't MCP (counted, the first line
/// quoted), an MCP version Next Term doesn't speak, a message over `Limits.message`, and one Next Term couldn't finish
/// writing because the server stopped reading, which both stop it. What it wrote is quoted with anything that looks like
/// a key masked (MCPRedaction): it goes on to the agent's vendor.
///
/// Two eras, decided by MCPClientDialect. It is started with `initialize`, as always; only a server that refuses that
/// (a JSON-RPC error, or a 2026-07-28 version in its answer) is asked `server/discover`, on the same process, for at
/// most `discoverWait`. MCP's stdio transport suggests asking `server/discover` first; that isn't done, on purpose: a
/// local server that ignores a method it doesn't know would hold every start until it timed out, and every server that
/// works today would see new bytes. A server of 2026-07-28 gets no `initialized`, its version in each request's
/// `_meta`, and no answer to a request of its own. The probe is part of its start, so it never counts as a failure of
/// its own: a start that fails after it still counts once, with the start's own sentence.
public final class MCPHubUpstream: @unchecked Sendable {
    public struct Limits: Sendable {
        /// From starting the program to its tool list. `nxtrm secret run` may wait up to 25 seconds for the user's approval.
        public var start: TimeInterval = 30
        /// A whole catalog call, starting included: under the 60 seconds agents give a tool call (Codex's tool_timeout_sec).
        public var call: TimeInterval = 50
        /// The longest message read: a server past it is stopped.
        public var message = 32 * 1024 * 1024
        /// The wait after the second failure in a row; each failure after doubles it, to `backoffMost`.
        public var backoff: TimeInterval = 5
        public var backoffMost: TimeInterval = 300
        /// A run that ends by itself sooner than this after its start is a failure; one that lasted clears the count.
        public var steady: TimeInterval = 60

        public init(start: TimeInterval = 30, call: TimeInterval = 50, message: Int = 32 * 1024 * 1024,
                    backoff: TimeInterval = 5, backoffMost: TimeInterval = 300, steady: TimeInterval = 60) {
            self.start = start
            self.call = call
            self.message = message
            self.backoff = backoff
            self.backoffMost = backoffMost
            self.steady = steady
        }

        /// The wait before the next start after `failures` failures in a row, or nil to start at once.
        public func wait(after failures: Int) -> TimeInterval? {
            guard failures >= 2 else { return nil }
            return min(backoffMost, backoff * pow(2, Double(min(failures - 2, 16))))
        }

        public static let standard = Limits()
        /// A call's longest wait for an agent with no short tool timer of its own (Claude Code: about 28 hours).
        public static let longCall: TimeInterval = 300
    }

    /// What is started: the program (a full path), its arguments, its whole environment and its folder.
    public struct Launch: Equatable, Sendable {
        public var executable: String
        public var arguments: [String]
        public var environment: [String: String]
        public var directory: String

        public init(executable: String, arguments: [String], environment: [String: String], directory: String) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.directory = directory
        }
    }

    /// Why a need wasn't met, as a sentence for the agent.
    public struct Failure: Error, Equatable, Sendable {
        public let text: String
        public init(_ text: String) { self.text = text }
    }

    /// The longest `server/discover` waits after `initialize` was refused: a server that refuses and then hangs
    /// costs no more of a start than this.
    static let discoverWait: TimeInterval = 5

    public let name: String
    public let launch: Launch
    let limits: Limits
    let clientVersion: String

    private let lock = NSLock()
    /// Held while starting, so a second need waits for the first one's start.
    private let starting = NSLock()
    private let writing = NSLock()
    private var process: Process?
    private var input: Int32 = -1
    private var nextID = 1
    private var pending: [Int: Waiter] = [:]
    /// Its tool list, once it started.
    private var listed: [[String: Any]]?
    /// The era it is spoken to in, from its start until it stops.
    private var era: MCPClientDialect.Era?
    /// Why it stopped, once it has: every need until the next start is told this.
    private var ended: String?
    private var lastFailure: String?
    private var stderrTail = Data()
    private var garbage = 0
    private var firstGarbage: String?
    /// Ended for good (`retire`): the session it was started for is over, so no need starts it again.
    private var retired = false
    /// Failures in a row, when this run started, and the earliest the next start may be (the backoff).
    private var failures = 0
    private var startedAt: Date?
    private var retryAt: Date?

    public init(name: String, launch: Launch, limits: Limits = .standard, clientVersion: String) {
        self.name = name
        self.launch = launch
        self.limits = limits
        self.clientVersion = clientVersion
    }

    // MARK: state

    public enum Status: Equatable, Sendable {
        case notStarted
        case running(tools: Int)
        case failed(String)
    }

    public var status: Status {
        lock.lock()
        defer { lock.unlock() }
        if let listed, ended == nil { return .running(tools: listed.count) }
        if let lastFailure { return .failed(lastFailure) }
        return .notStarted
    }

    // MARK: needs

    /// Its tools as it listed them, starting it first if it isn't running.
    public func tools(until deadline: Date) -> Result<[[String: Any]], Failure> {
        lock.lock()
        if let listed, ended == nil { lock.unlock(); return .success(listed) }
        lock.unlock()
        guard starting.lock(before: deadline) else {
            return .failure(Failure("\(name) is still starting for another call; try again in a moment."))
        }
        defer { starting.unlock() }
        lock.lock()
        if let listed, ended == nil { lock.unlock(); return .success(listed) }
        if retired { lock.unlock(); return .failure(Failure("\(name) was stopped.")) }
        if let retryAt, retryAt > Date() {
            let seconds = Int(retryAt.timeIntervalSinceNow.rounded(.up))
            let last = lastFailure.map { " The last time: " + $0 } ?? ""
            let text = "\(name) failed \(failures) times in a row, so Next Term waits before starting it again: "
                + "in \(seconds) second\(seconds == 1 ? "" : "s").\(last)"
            lock.unlock()
            return .failure(Failure(text))
        }
        lock.unlock()
        let (result, ran) = start(until: min(deadline, Date().addingTimeInterval(limits.start)))
        lock.lock()
        switch result {
        case .success(let tools):
            listed = tools
            lastFailure = nil
            startedAt = Date()
        case .failure(let failure):
            lastFailure = failure.text
            if ran { failed() } // a program not found, or its folder gone, costs nothing to try again
        }
        lock.unlock()
        return result
    }

    /// One more failure in a row (call with `lock` held).
    private func failed() {
        failures += 1
        retryAt = limits.wait(after: failures).map { Date().addingTimeInterval($0) }
    }

    /// It works: the count starts again (call with `lock` held).
    private func cleared() {
        failures = 0
        retryAt = nil
    }

    /// Calls one of its tools: the result object it answered (content, isError, structuredContent), as it is, and only
    /// ever a complete one. A 2026-07-28 server that asks only to be asked again (its `requestState`) is, with a new
    /// id, up to MCPClientDialect.mrtrRounds times, all within `deadline`; one that asks for more is a sentence.
    public func call(_ tool: String, arguments: [String: Any], until deadline: Date) -> Result<[String: Any], Failure> {
        if case .failure(let failure) = tools(until: deadline) { return .failure(failure) }
        var params: [String: Any] = ["name": tool, "arguments": arguments]
        var round = 0
        while true {
            let answer: [String: Any]
            switch request("tools/call", params, until: deadline) {
            case .failure(let failure): return .failure(failure)
            case .success(let found): answer = found
            }
            switch MCPClientDialect.read(answer: answer) {
            case .complete(let result):
                lock.lock()
                cleared()
                lock.unlock()
                return .success(result)
            case .error(let code, let message, _):
                if code == MCPWire.missingCapability, isModern {
                    return .failure(Failure(MCPClientDialect.capabilitySentence(name: name, tool: tool, message: message)))
                }
                return .failure(Failure("\(name) answered \(tool) with an error: \(message)"))
            case .notMCP:
                return .failure(Failure("\(name) answered \(tool) with something that isn't a tool's result."))
            case .other(let type):
                return .failure(Failure(MCPClientDialect.unknownTypeSentence(name: name, tool: tool, type: type)))
            case .inputRequired(let asks, let state):
                guard let again = MCPClientDialect.mrtrRetry(params: params, asks: asks, state: state, round: round) else {
                    return .failure(Failure(asks.isEmpty ? MCPClientDialect.roundsSentence(name: name, tool: tool)
                                                         : MCPClientDialect.inputSentence(name: name, tool: tool, asks: asks)))
                }
                params = again
                round += 1
            }
        }
    }

    /// Whether it is spoken to in 2026-07-28 now.
    private var isModern: Bool {
        lock.lock()
        defer { lock.unlock() }
        return era?.isModern == true
    }

    /// Ends it: its stdin closes, which ends a well-behaved server; one still running a moment later is terminated, then
    /// killed. The next need starts it again.
    public func stop(because why: String? = nil) {
        lock.lock()
        let running = process
        process = nil
        let fd = input
        input = -1
        listed = nil
        era = nil
        if running != nil { ended = why ?? "\(name) was stopped." }
        if running != nil, let why { lastFailure = why } // stopped for a fault of its own: mcp_servers says so
        lock.unlock()
        closeInput(fd)
        guard let running else { return }
        for (wait, signal) in [(0.5, SIGTERM), (1.0, SIGKILL)] {
            let until = Date().addingTimeInterval(wait)
            while running.isRunning, Date() < until { usleep(20_000) }
            guard running.isRunning else { return }
            kill(running.processIdentifier, signal)
        }
    }

    /// Ends it for good, as its session ends: a need from then on, or one starting it meanwhile, starts nothing.
    public func retire() {
        lock.lock()
        retired = true
        lock.unlock()
        stop()
    }

    // MARK: starting

    /// Starts it: its tool list, or why not, and whether its program ran (a failure after it did counts for the backoff).
    private func start(until deadline: Date) -> (Result<[[String: Any]], Failure>, ran: Bool) {
        stop() // what is left of the last run
        guard FileManager.default.isExecutableFile(atPath: launch.executable) else {
            return (.failure(Failure("\(name) didn't start: \(launch.executable) is not a program this Mac can run.")), false)
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: launch.directory, isDirectory: &isFolder), isFolder.boolValue else {
            return (.failure(Failure("\(name) didn't start: its folder, \(launch.directory), is not there.")), false)
        }
        return (run(until: deadline), true)
    }

    private func run(until deadline: Date) -> Result<[[String: Any]], Failure> {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: launch.executable)
        child.arguments = launch.arguments
        child.environment = launch.environment
        child.currentDirectoryURL = URL(fileURLWithPath: launch.directory)
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in exited.signal() }
        do {
            try child.run()
        } catch {
            return .failure(Failure("\(name) didn't start: \(error.localizedDescription)"))
        }
        let fd = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1) // a server gone while we write: an error, not this process's end
        // Never blocking: a server that stops reading its stdin fills the pipe, and a write then waits for room only
        // until its need's deadline (`send`).
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        lock.lock()
        process = child
        input = dup(fd)
        ended = nil
        stderrTail = Data()
        garbage = 0
        firstGarbage = nil
        let ending = retired
        lock.unlock()
        // Its own descriptor (`dup`), closed when it stops; Process closes the child's ends of the pipes itself.
        try? stdin.fileHandleForWriting.close()
        let reader = Thread { [weak self] in self?.read(stdout.fileHandleForReading, of: child, exited: exited) }
        reader.stackSize = 1 << 20
        reader.start()
        let errors = Thread { [weak self] in self?.readErrors(stderr.fileHandleForReading) }
        errors.start()
        if ending { // retired while it was being started
            stop()
            return .failure(Failure("\(name) was stopped."))
        }

        let hello: [String: Any] = [
            "protocolVersion": MCPServer.supportedVersions[1], "capabilities": [String: Any](),
            "clientInfo": ["name": MCPServer.name, "title": "Next Term", "version": clientVersion],
        ]
        let started: [String: Any]
        switch request("initialize", hello, until: deadline, starting: true) {
        case .failure(let failure):
            stop()
            return .failure(failure)
        case .success(let answer): started = answer
        }
        // The version it answered is the one both sides then speak; one Next Term doesn't know, it can't (MCP's
        // lifecycle: the client disconnects). A refusal may be a server of 2026-07-28: it is asked.
        switch MCPClientDialect.afterInitialize(.message(started)) {
        case .legacy(let version):
            lock.lock()
            era = .legacy(version: version)
            lock.unlock()
            notify("notifications/initialized")
        case .tryModern:
            guard let failure = discover(until: deadline, otherwise: startFailure(started)) else { break }
            stop()
            return .failure(failure)
        case .fail:
            stop()
            return .failure(startFailure(started))
        }
        var tools: [[String: Any]] = []
        var cursor: String?
        for _ in 0..<50 {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let page: [String: Any]
            switch request("tools/list", params, until: deadline, starting: true) {
            case .failure(let failure):
                stop()
                return .failure(failure)
            case .success(let answer): page = answer
            }
            guard let result = page["result"] as? [String: Any], let found = result["tools"] as? [[String: Any]] else {
                stop()
                return .failure(Failure("\(name) started, and its tool list isn't one MCP has."))
            }
            tools += found.filter { $0["name"] is String }
            cursor = result["nextCursor"] as? String
            if cursor == nil || tools.count >= 2_000 { break }
        }
        return .success(tools)
    }

    /// Why an answer to `initialize` didn't start it, as it has always been said.
    private func startFailure(_ answer: [String: Any]) -> Failure {
        if let error = answer["error"] as? [String: Any] {
            return Failure("\(name) refused to start: \(error["message"] as? String ?? "no reason given").")
        }
        guard let answered = answer["result"] as? [String: Any] else {
            return Failure("\(name) answered Next Term's start with something that isn't MCP's.")
        }
        let named = (answered["protocolVersion"] as? String).map { "MCP version \($0)" } ?? "no MCP version"
        return Failure("\(name) answered with \(named), and Next Term speaks " + MCPServer.supportedVersions.joined(separator: ", ") + ".")
    }

    /// 2026-07-28's start, after `initialize` was refused: `server/discover` on the same process, for at most
    /// `discoverWait`, and the version both sides speak (MCPClientDialect.afterDiscover). Nil once it is spoken to in
    /// that era; else why the start failed: the start's own failure, `otherwise`, unless it named versions Next Term
    /// doesn't speak.
    private func discover(until deadline: Date, otherwise refused: Failure) -> Failure? {
        let probe = MCPClientDialect.Era.modern(version: MCPWire.modernVersions[0])
        let wait = min(deadline, Date().addingTimeInterval(Self.discoverWait))
        let reply: MCPClientDialect.Reply
        switch request("server/discover", [:], until: wait, starting: true, era: probe) {
        case .success(let answer): reply = .message(answer)
        case .failure: reply = .none
        }
        switch MCPClientDialect.afterDiscover(reply, name: name) {
        case .modern(let version):
            lock.lock()
            era = .modern(version: version)
            lock.unlock()
            return nil
        case .fail(let sentence):
            return sentence.map { Failure($0) } ?? refused
        }
    }

    // MARK: messages

    private final class Waiter: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var answer: [String: Any]?
        var failure: String?
    }

    /// One request and its answer (the whole message, its `result` or `error` in it), built for its era
    /// (MCPClientDialect.request): `era` given, or the one it is spoken to in.
    private func request(_ method: String, _ params: [String: Any], until deadline: Date, starting: Bool = false,
                         era given: MCPClientDialect.Era? = nil) -> Result<[String: Any], Failure> {
        let waiter = Waiter()
        lock.lock()
        if let ended {
            lock.unlock()
            return .failure(Failure(ended))
        }
        let id = nextID
        nextID += 1
        pending[id] = waiter
        let era = given ?? self.era
        lock.unlock()
        let message = MCPClientDialect.request(method: method, params: params, id: id, era: era, clientVersion: clientVersion)
        guard send(message, until: deadline) else {
            lock.lock()
            pending[id] = nil
            let why = ended ?? "\(name) stopped reading what Next Term sends it."
            lock.unlock()
            return .failure(Failure(why))
        }
        if waiter.done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
            lock.lock()
            let late = pending.removeValue(forKey: id) == nil
            let noise = garbageNote
            lock.unlock()
            if !late {
                if !starting { notify("notifications/cancelled", ["requestId": id, "reason": "Next Term stopped waiting"]) }
                let what = starting ? "start" : "call"
                return .failure(Failure("\(name) didn't answer Next Term's \(what) in time" + (noise.map { "; " + $0 } ?? ".")))
            }
            waiter.done.wait() // answered as the wait ran out
        }
        if let failure = waiter.failure { return .failure(Failure(failure)) }
        return .success(waiter.answer ?? [:])
    }

    /// A notification, or an answer to the server's own request: given a second to be written.
    private func notify(_ method: String, _ params: [String: Any]? = nil) {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { message["params"] = params }
        _ = send(message, until: Date().addingTimeInterval(1))
    }

    /// Writes one message: false when it couldn't be written by `deadline` (the server is gone, stopped, or not reading).
    /// Half a message is no message: the server is stopped, since what it reads next would be garbled.
    private func send(_ message: [String: Any], until deadline: Date) -> Bool {
        guard JSONSerialization.isValidJSONObject(message),
              var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return false }
        data.append(0x0A)
        guard writing.lock(before: deadline) else { return false } // another write waits for room until its own
        lock.lock()
        let fd = input
        lock.unlock()
        guard fd >= 0 else { writing.unlock(); return false }
        let (sent, partly) = data.withUnsafeBytes { raw -> (Bool, Bool) in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0, errno == EINTR { continue }
                if written < 0, errno == EAGAIN {
                    // The pipe is full: wait for room a slice at a time, so a stop meanwhile (`input` no longer this
                    // descriptor) ends the wait at once.
                    let left = deadline.timeIntervalSinceNow
                    lock.lock()
                    let open = input == fd
                    lock.unlock()
                    guard left > 0, open else { return (false, offset > 0) }
                    var room = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&room, 1, Int32(min(left, 0.1) * 1000) + 1)
                    continue
                }
                if written <= 0 { return (false, offset > 0) }
                offset += written
            }
            return (true, false)
        }
        writing.unlock()
        if partly {
            lock.lock()
            let same = input == fd
            lock.unlock()
            if same { stop(because: "\(name) stopped reading what Next Term sends it, so Next Term stopped it.") }
        }
        return sent
    }

    /// Closes the descriptor `input` was, once no write is using it: a number closed under a write could be another
    /// server's pipe by the time the write goes on.
    private func closeInput(_ fd: Int32) {
        guard fd >= 0 else { return }
        writing.lock()
        close(fd)
        writing.unlock()
    }

    /// Its stdout, line by line, until it closes.
    private func read(_ handle: FileHandle, of child: Process, exited: DispatchSemaphore) {
        let fd = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65536)
        var line = Data()
        var why: String?
        reading: while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            var start = 0
            for index in 0..<count where buffer[index] == 0x0A {
                line.append(contentsOf: buffer[start..<index])
                received(line)
                line.removeAll(keepingCapacity: true)
                start = index + 1
            }
            line.append(contentsOf: buffer[start..<count])
            if line.count > limits.message {
                let most = ByteCountFormatter.string(fromByteCount: Int64(limits.message), countStyle: .binary)
                why = "\(name) sent a message over the \(most) Next Term reads, so Next Term stopped it."
                kill(child.processIdentifier, SIGKILL)
                break reading
            }
        }
        try? handle.close()
        if why == nil {
            _ = exited.wait(timeout: .now() + 2)
            let status = child.isRunning ? nil : child.terminationStatus
            let reason = child.isRunning ? nil : child.terminationReason
            lock.lock()
            let said = String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            lock.unlock()
            var text = "\(name) stopped"
            if let status { text += reason == .uncaughtSignal ? " (signal \(status))" : " (exit status \(status))" }
            if !said.isEmpty { text += ". The last it wrote to stderr: " + MCPRedaction.redact(String(said.suffix(600))).text }
            why = text + "."
        }
        end(why ?? "\(name) stopped.", child: child)
    }

    /// The last 4 KB of its stderr, for why it stopped.
    private func readErrors(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            lock.lock()
            stderrTail.append(contentsOf: buffer[0..<count])
            if stderrTail.count > 4096 { stderrTail = stderrTail.suffix(4096) }
            lock.unlock()
        }
        try? handle.close()
    }

    private func received(_ line: Data) {
        let trimmed = line.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
        guard !trimmed.isEmpty else { return }
        guard let message = (try? JSONSerialization.jsonObject(with: trimmed)) as? [String: Any] else {
            lock.lock()
            garbage += 1
            if firstGarbage == nil { firstGarbage = MCPRedaction.redact(String(decoding: trimmed.prefix(160), as: UTF8.self)).text }
            lock.unlock()
            return
        }
        if let method = message["method"] as? String {
            // A request of its own: Next Term offers no capability a server may ask of it, so only a ping is answered.
            // A server of 2026-07-28 has no requests of its own to make outside a call (MRTR): none is answered.
            guard let id = message["id"], !(id is NSNull) else { return }
            lock.lock()
            let modern = era?.isModern == true
            lock.unlock()
            if modern { return }
            let soon = Date().addingTimeInterval(1)
            if method == "ping" { _ = send(["jsonrpc": "2.0", "id": id, "result": [String: Any]()], until: soon) }
            else { _ = send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Next Term doesn't offer \(method)"]], until: soon) }
            return
        }
        guard let id = (message["id"] as? NSNumber)?.intValue else { return }
        lock.lock()
        let waiter = pending.removeValue(forKey: id)
        lock.unlock()
        waiter?.answer = message
        waiter?.done.signal()
    }

    /// It stopped: every need waiting is told why, and so is each one until the next start.
    private func end(_ why: String, child: Process) {
        lock.lock()
        // Stopped by Next Term (`stop`, no process now): its needs are told, and why it was stopped stays. A later run's
        // process: nothing of this one's is left to tell.
        guard process === child || process == nil else { lock.unlock(); return }
        if process === child {
            // It ended by itself. Once started (`listed`; a start that fails is counted by `tools`): soon after its
            // start, one more failure; after a run that lasted, the count starts again.
            if listed != nil, let startedAt {
                if Date().timeIntervalSince(startedAt) < limits.steady { failed() } else { cleared() }
            }
            ended = why
            lastFailure = why
            listed = nil
            era = nil
            process = nil
        }
        let waiting = pending
        pending = [:]
        let fd = input
        input = -1
        lock.unlock()
        closeInput(fd)
        for waiter in waiting.values {
            waiter.failure = why
            waiter.done.signal()
        }
    }

    /// What it wrote that isn't MCP, for a message about a wait that ran out (call with `lock` held).
    private var garbageNote: String? {
        guard garbage > 0, let firstGarbage else { return nil }
        let lines = garbage == 1 ? "a line" : "\(garbage) lines"
        return "it wrote \(lines) to its output that \(garbage == 1 ? "isn't" : "aren't") MCP, the first: \(firstGarbage)"
    }
}
