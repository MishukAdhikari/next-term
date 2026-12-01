#if DEBUG
import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A fake remote MCP server on this Mac, for the unit tests and the self-test (debug builds only): Streamable HTTP on
/// 127.0.0.1 at a port of its own, one request a connection. Its tools: `echo` (says hello, with `said` back), `big`
/// (300,000 characters) and `slow` (answers after `slowSeconds`). What it does otherwise is set on it:
///
/// - `bearer`: the key it wants as `Authorization: Bearer …`; any other gets a 401 with `keyChallenge` as its
///   WWW-Authenticate (an OAuth one naming resource metadata by default; nil sends none, as a server for keys only).
/// - `sessions`: it gives an Mcp-Session-Id at initialize and wants it on every request after; `endSessions()` forgets
///   them, so the next request gets a 404.
/// - `stream`: a tools/call is answered as an event stream, a notification and a ping of its own before the answer.
/// - `version`: the MCP version it answers (default: the one asked, when it is 2025-06-18 or newer, else 2025-06-18).
/// - `redirect`: every POST is answered 307 to this URL.
/// - `auth`: a fake authorization server (MCPHubFakeAuth) whose access tokens it takes, for its own URL only (the
///   token's audience); any other request gets a 401 naming the server's resource metadata. With `insufficientScopeFor`,
///   a call to that tool without the `files:write` scope gets a 403 `insufficient_scope`.
///
/// - `era`: which MCP it speaks. `.legacy` (the default) is all of the above. `.modernOnly` speaks only 2026-07-28: it
///   refuses `initialize` (`refuseInitialize`), answers `server/discover` as Next Term's own door does, checks every
///   POST as the door does (RemoteAccessModern.era) and more strictly (the `_meta` version and capabilities, the
///   `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` headers), keeps no session, answers GET and DELETE 405, a body
///   with no method or no id 400, and a method it doesn't have 404 -32601. Its streams carry progress and no ping,
///   unless `strayPing`. It also has `again`, `ask`, `region`, `badheader` and `héllo` (see `modernTools`).
///   `.dualEra` is `.legacy`, and serves a 2026-07-28 request (`server/discover`, or one with the version in `_meta`)
///   as `.modernOnly` does.
/// - `refuseInitialize`: how `initialize` is refused, in any era (`.modernOnly` refuses with an empty 400 when it's nil).
/// - `discoverAsLegacy`: how a `.legacy` fake answers `server/discover`, each the way a server of the earlier era might.
/// - `legacyCallResult`, `legacyCallRefusal`: a `.legacy` fake's `tools/call` answered with this result, or refused with
///   a 400 and this body, whatever the tool.
///
/// `seen` keeps each request's method and headers (names lowercased), for the tests to look at.
public final class MCPHubFakeRemote: @unchecked Sendable {
    public struct Seen: Sendable {
        public let method: String
        public let headers: [String: String]
        public let body: String
    }

    public var bearer: String?
    public var keyChallenge: String? = #"Bearer resource_metadata="http://127.0.0.1/.well-known/oauth-protected-resource""#
    public var sessions = false
    public var stream = false
    public var version: String?
    public var redirect: String?
    public var auth: MCPHubFakeAuth?
    public var insufficientScopeFor: String?
    public var slowSeconds: Double = 5
    /// Requests (by their JSON-RPC method) whose connection is dropped once, unanswered: a kept-alive connection a
    /// server or proxy closed.
    public var dropOnce: Set<String> = []
    /// Answers whatever comes first with a plain-text HTTP error and closes: an https request's handshake fails at
    /// once, as against a port that doesn't speak TLS.
    public var plainTextOnly = false

    public enum Era: Sendable { case legacy, modernOnly, dualEra }

    /// How `initialize` is refused.
    public enum Refusal: Sendable {
        /// 400 with no body.
        case badRequest
        /// 400 with an HTML page.
        case badRequestHTML
        /// 400 with an `UnsupportedProtocolVersionError` naming the 2026-07-28 versions.
        case unsupportedVersion
        /// 404 with a JSON-RPC -32601.
        case methodNotFound
        /// 405 with no body.
        case notAllowed
        /// 200 with a JSON-RPC -32601.
        case errorAnswer
        /// 500 with no body.
        case serverError
    }

    /// How a server of the earlier era answers `server/discover`, a method it doesn't know.
    public enum LegacyDiscover: Sendable {
        /// 200 with a JSON-RPC -32601.
        case methodNotFound
        /// 400 with a line of text.
        case badRequestText
        /// 400 with the JSON-RPC -32000 a session server sends a request with no session.
        case noSession
        /// 404 with no body.
        case notFound
        /// 500 with no body.
        case serverError
        /// No answer for `slowSeconds`, then the connection closed.
        case hang
    }

    public var era: Era = .legacy
    public var refuseInitialize: Refusal?
    public var discoverAsLegacy: LegacyDiscover?
    public var legacyCallResult: [String: Any]?
    public var legacyCallRefusal: Data?
    /// A modern stream carries a ping of the server's own, which a 2026-07-28 client must not answer.
    public var strayPing = false
    /// The header `region`'s `region` argument is mirrored as (`Mcp-Param-<this>`); changed mid-run, the list says so
    /// and a call still sending the old one gets a -32020.
    public var regionHeader = "Region"
    /// The `ttlMs` a modern list carries.
    public var listTTL = 0
    /// How many times `again` asks to be asked again before it finishes.
    public var againRounds = 1

    private let lock = NSLock()
    private var listener: Int32 = -1
    public private(set) var port: UInt16 = 0
    private var known = Set<String>()
    private var seenList: [Seen] = []

    /// `port`: one to listen on again (a server that went away and came back); 0 for one the system picks.
    public init(port wanted: UInt16 = 0) throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = wanted.bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(listener, 16) == 0 else { close(listener); throw POSIXError(.EADDRINUSE) }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &size) }
        }
        port = UInt16(bigEndian: address.sin_port)
        let fd = listener
        let thread = Thread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { if errno == EINTR { continue } else { ListenerRetire.loopEnded(fd); return } }
                guard let self else { close(client); return }
                Thread { self.serve(client) }.start() // its own thread: a busy test run's queues never hold it up
            }
        }
        thread.start()
    }

    deinit { stop() }

    public var url: URL { URL(string: "http://127.0.0.1:\(port)/mcp")! }

    public func stop() {
        lock.lock()
        let fd = listener
        listener = -1
        lock.unlock()
        ListenerRetire.retire(fd)
    }

    public var seen: [Seen] {
        lock.lock()
        defer { lock.unlock() }
        return seenList
    }

    public func endSessions() {
        lock.lock()
        known = []
        lock.unlock()
    }

    // MARK: serving

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        if plainTextOnly {
            guard read(fd, &buffer, buffer.count) > 0 else { return }
            let answer = Array("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
            _ = write(fd, answer, answer.count)
            return
        }
        var head: [String] = []
        var bodyStart = 0
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { return }
            data.append(contentsOf: buffer[0..<count])
            if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                bodyStart = end.upperBound
                break
            }
        }
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        while data.count - bodyStart < length {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        let body = data.count > bodyStart ? Data(data[bodyStart...]) : Data()
        let verb = head.first?.split(separator: " ").first.map(String.init) ?? ""
        let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let method = verb == "POST" ? (message["method"] as? String ?? "(answer)") : verb
        lock.lock()
        seenList.append(Seen(method: method, headers: headers, body: String(decoding: body, as: UTF8.self)))
        lock.unlock()

        lock.lock()
        let drop = dropOnce.remove(method) != nil
        lock.unlock()
        if drop {
            // An abortive close: the client sees the connection lost, with no answer.
            var hard = linger(l_onoff: 1, l_linger: 0)
            setsockopt(fd, SOL_SOCKET, SO_LINGER, &hard, socklen_t(MemoryLayout<linger>.size))
            return
        }
        if let redirect { return send(fd, status: "307 Temporary Redirect", headers: ["Location": redirect], body: "") }
        if let auth {
            let sent = headers["authorization"].flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil } ?? ""
            let checked = auth.validate(sent, resource: url.absoluteString)
            guard checked.valid else {
                return send(fd, status: "401 Unauthorized",
                            headers: ["WWW-Authenticate": "Bearer resource_metadata=\"\(auth.resourceMetadata)\", scope=\"read write\""], body: "")
            }
            let tool = (message["params"] as? [String: Any])?["name"] as? String
            if method == "tools/call", let tool, tool == insufficientScopeFor, !checked.scope.split(separator: " ").contains("files:write") {
                return send(fd, status: "403 Forbidden",
                            headers: ["WWW-Authenticate": #"Bearer error="insufficient_scope", scope="files:write""#], body: "")
            }
        }
        if let bearer, headers["authorization"] != "Bearer \(bearer)" {
            return send(fd, status: "401 Unauthorized", headers: keyChallenge.map { ["WWW-Authenticate": $0] } ?? [:], body: "")
        }
        if isModern(message, method: method) { return serveModern(fd, verb: verb, headers: headers, body: body, message: message) }
        guard verb == "POST" else { return send(fd, status: verb == "DELETE" ? "200 OK" : "405 Method Not Allowed", headers: [:], body: "") }
        if method == "initialize", let refusal = refuseInitialize { return refuse(fd, refusal, id: message["id"]) }
        if method == "server/discover", era == .legacy, let discoverAsLegacy {
            return answerDiscover(fd, discoverAsLegacy, id: message["id"])
        }
        var extra: [String: String] = [:]
        if sessions {
            if method == "initialize" {
                let id = UUID().uuidString
                lock.lock()
                known.insert(id)
                lock.unlock()
                extra["Mcp-Session-Id"] = id
            } else {
                lock.lock()
                let isKnown = headers["mcp-session-id"].map { known.contains($0) } ?? false
                lock.unlock()
                guard headers["mcp-session-id"] != nil else { return send(fd, status: "400 Bad Request", headers: [:], body: "no session") }
                guard isKnown else { return send(fd, status: "404 Not Found", headers: [:], body: "") }
            }
        }
        guard let id = message["id"], message["method"] != nil else {
            return send(fd, status: "202 Accepted", headers: extra, body: "") // a notification, or an answer to its ping
        }
        let params = message["params"] as? [String: Any] ?? [:]
        let result: Any
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let answered = version ?? (["2025-11-25", "2025-06-18"].contains(asked) ? asked : "2025-06-18")
            result = ["protocolVersion": answered, "capabilities": ["tools": [String: Any]()],
                      "serverInfo": ["name": "fake-remote", "version": "1"]]
        case "tools/list":
            result = ["tools": [
                ["name": "echo", "description": "Says hello back", "inputSchema": ["type": "object"]],
                ["name": "big", "description": "A long answer", "inputSchema": ["type": "object"]],
                ["name": "slow", "description": "Answers late", "inputSchema": ["type": "object"]],
            ]]
        case "tools/call":
            if let legacyCallRefusal { return sendJSON(fd, status: "400 Bad Request", legacyCallRefusal) }
            result = legacyCallResult ?? call(params["name"] as? String, arguments: params["arguments"] as? [String: Any] ?? [:])
        default:
            return answer(fd, ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "no \(method)"]], extra: extra)
        }
        let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        if stream, method == "tools/call" {
            let events = [["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progress": 1]],
                          ["jsonrpc": "2.0", "id": "server-1", "method": "ping"], reply]
            let text = events.compactMap { try? JSONSerialization.data(withJSONObject: $0) }
                .map { "event: message\ndata: " + String(decoding: $0, as: UTF8.self) + "\n\n" }.joined()
            var all = extra
            all["Content-Type"] = "text/event-stream"
            return send(fd, status: "200 OK", headers: all, body: text)
        }
        answer(fd, reply, extra: extra)
    }

    /// The answer to one of the tools every era has.
    private func call(_ name: String?, arguments: [String: Any]) -> [String: Any] {
        switch name {
        case "echo":
            return ["content": [["type": "text", "text": "hello from remote"]], "structuredContent": ["said": arguments["say"] ?? ""]]
        case "big": return ["content": [["type": "text", "text": String(repeating: "a", count: 300_000)]]]
        case "slow":
            Thread.sleep(forTimeInterval: slowSeconds)
            return ["content": [["type": "text", "text": "late"]]]
        default: return ["content": [["type": "text", "text": "no such tool"]], "isError": true]
        }
    }

    // MARK: 2026-07-28

    /// The tools a `.modernOnly` fake adds: `again` (asks to be asked again with its `requestState`, `againRounds`
    /// times), `ask` (asks for the user's input, `elicitation/create`), `region` (its `region` argument mirrored as a
    /// header, `regionHeader`), `badheader` (a mirrored header on a number, which a client must leave out) and `héllo`
    /// (a name that isn't ASCII). A call to `needs`, which isn't listed, is refused with a -32021 (a client capability
    /// Next Term doesn't declare), and one to `invalid` with a -32602 (bad params).
    public var modernTools: [[String: Any]] {
        [
            ["name": "again", "description": "Asks to be asked again", "inputSchema": ["type": "object"]],
            ["name": "ask", "description": "Asks the user", "inputSchema": ["type": "object"]],
            ["name": "region", "description": "Runs in a region",
             "inputSchema": ["type": "object", "properties": ["region": ["type": "string", "x-mcp-header": regionHeader]]]],
            ["name": "badheader", "description": "A header on a number",
             "inputSchema": ["type": "object", "properties": ["count": ["type": "number", "x-mcp-header": "Count"]]]],
            ["name": "héllo", "description": "Says bonjour", "inputSchema": ["type": "object"]],
        ]
    }

    /// Whether a request goes to the 2026-07-28 server: always for `.modernOnly`; for `.dualEra`, `server/discover`
    /// and a request with the version in `_meta`.
    private func isModern(_ message: [String: Any], method: String) -> Bool {
        switch era {
        case .legacy: return false
        case .modernOnly: return true
        case .dualEra:
            let meta = (message["params"] as? [String: Any])?["_meta"] as? [String: Any]
            return method == "server/discover" || meta?[MCPWire.protocolVersionKey] != nil
        }
    }

    private func serveModern(_ fd: Int32, verb: String, headers: [String: String], body: Data, message: [String: Any]) {
        guard verb == "POST" else { return send(fd, status: "405 Method Not Allowed", headers: [:], body: "") }
        let id = message["id"]
        func refused(_ code: Int, _ text: String, status: String = "400 Bad Request") {
            sendJSON(fd, status: status, MCPWire.error(id: id, code: code, message: text))
        }
        if headers["mcp-session-id"] != nil { return refused(-32600, "Bad Request: this server keeps no sessions") }
        guard let method = message["method"] as? String else { return refused(-32600, "Bad Request: not a request") }
        if method == "initialize" { return refuse(fd, refuseInitialize ?? .badRequest, id: id) }
        guard id != nil else { return refused(-32600, "Bad Request: no notifications over HTTP") }
        let params = message["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any] ?? [:]
        guard meta[MCPWire.protocolVersionKey] is String else { return refused(-32602, "Invalid params: no protocol version in _meta") }
        guard meta[MCPWire.clientCapabilitiesKey] is [String: Any] else {
            return refused(-32602, "Invalid params: no client capabilities in _meta")
        }
        switch RemoteAccessModern.era(body, version: headers["mcp-protocol-version"], method: headers["mcp-method"], name: headers["mcp-name"]) {
        case .refused(let answer, _): return sendJSON(fd, status: "400 Bad Request", answer)
        case .legacy:
            return sendJSON(fd, status: "400 Bad Request",
                            MCPWire.error(id: id, code: MCPWire.unsupportedVersion, message: "Unsupported protocol version",
                                          data: ["supported": MCPWire.modernVersions, "requested": meta[MCPWire.protocolVersionKey] ?? ""]))
        case .modern: break
        }
        guard headers["mcp-protocol-version"] != nil, headers["mcp-method"] != nil else {
            return refused(MCPWire.headerMismatch, "Header mismatch: MCP-Protocol-Version and Mcp-Method are required")
        }
        let serverVersion = "1"
        switch method {
        case "server/discover":
            sendJSON(fd, status: "200 OK", RemoteAccessModern.discover(id: id!, instructions: "", serverVersion: serverVersion))
        case "tools/list":
            let tools = [
                ["name": "echo", "description": "Says hello back", "inputSchema": ["type": "object"]],
                ["name": "big", "description": "A long answer", "inputSchema": ["type": "object"]],
                ["name": "slow", "description": "Answers late", "inputSchema": ["type": "object"]],
            ] + modernTools
            var shaped = RemoteAccessModern.shape(MCPWire.encode(["jsonrpc": "2.0", "id": id!, "result": ["tools": tools]]),
                                                  method: method, serverVersion: serverVersion)
            if listTTL != 0, var reply = (try? JSONSerialization.jsonObject(with: shaped)) as? [String: Any],
               var result = reply["result"] as? [String: Any] {
                result["ttlMs"] = listTTL
                reply["result"] = result
                shaped = MCPWire.encode(reply)
            }
            sendJSON(fd, status: "200 OK", shaped)
        case "tools/call":
            guard let name = params["name"] as? String, headers["mcp-name"] != nil else {
                return refused(MCPWire.headerMismatch, "Header mismatch: Mcp-Name is required")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let result: [String: Any]
            switch name {
            case "again":
                let round = (params["requestState"] as? String).flatMap { Int($0.dropFirst("round-".count)) } ?? 0
                if round >= againRounds {
                    result = ["content": [["type": "text", "text": "done after \(round)"]], "resultType": "complete"]
                } else {
                    result = ["resultType": "input_required", "requestState": "round-\(round + 1)"]
                }
            case "ask":
                result = ["resultType": "input_required", "requestState": "asked",
                          "inputRequests": ["confirm": ["method": "elicitation/create",
                                                        "params": ["message": "Go on?", "requestedSchema": ["type": "object"]]]]]
            case "region":
                let sent = headers["mcp-param-" + regionHeader.lowercased()].map(MCPWire.decodeHeaderValue)
                guard let wanted = arguments["region"] as? String, sent == wanted else {
                    return refused(MCPWire.headerMismatch, "Header mismatch: Mcp-Param-\(regionHeader) does not match the region argument")
                }
                result = ["content": [["type": "text", "text": "in \(wanted)"]]]
            case "needs":
                return refused(MCPWire.missingCapability, "Missing required client capability: sampling")
            case "invalid":
                return refused(-32602, "Invalid params: invalid takes no arguments")
            case "badheader": result = ["content": [["type": "text", "text": "counted"]]]
            case "héllo": result = ["content": [["type": "text", "text": "bonjour"]]]
            default: result = call(name, arguments: arguments)
            }
            let reply = RemoteAccessModern.shape(MCPWire.encode(["jsonrpc": "2.0", "id": id!, "result": result]),
                                                 method: method, serverVersion: serverVersion)
            // shape marks every result complete: one that asks for more keeps its own resultType.
            let answer = result["resultType"] as? String == "input_required"
                ? MCPWire.encode(["jsonrpc": "2.0", "id": id!, "result": result]) : reply
            guard stream else { return sendJSON(fd, status: "200 OK", answer) }
            var events: [Data] = [MCPWire.encode(["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progress": 1]])]
            if strayPing { events.append(MCPWire.encode(["jsonrpc": "2.0", "id": "server-1", "method": "ping"])) }
            events.append(answer)
            let text = events.map { "event: message\ndata: " + String(decoding: $0, as: UTF8.self) + "\n\n" }.joined()
            send(fd, status: "200 OK", headers: ["Content-Type": "text/event-stream"], body: text)
        default:
            refused(MCPWire.methodNotFound, "Method not found: \(method)", status: "404 Not Found")
        }
    }

    private func refuse(_ fd: Int32, _ refusal: Refusal, id: Any?) {
        switch refusal {
        case .badRequest: send(fd, status: "400 Bad Request", headers: [:], body: "")
        case .badRequestHTML:
            send(fd, status: "400 Bad Request", headers: ["Content-Type": "text/html"], body: "<html><body>Bad Request</body></html>")
        case .unsupportedVersion:
            sendJSON(fd, status: "400 Bad Request", MCPWire.error(id: id, code: MCPWire.unsupportedVersion, message: "Unsupported protocol version",
                                                                 data: ["supported": MCPWire.modernVersions]))
        case .methodNotFound:
            sendJSON(fd, status: "404 Not Found", MCPWire.error(id: id, code: MCPWire.methodNotFound, message: "Method not found: initialize"))
        case .notAllowed: send(fd, status: "405 Method Not Allowed", headers: [:], body: "")
        case .errorAnswer:
            sendJSON(fd, status: "200 OK", MCPWire.error(id: id, code: MCPWire.methodNotFound, message: "Method not found: initialize"))
        case .serverError: send(fd, status: "500 Internal Server Error", headers: [:], body: "")
        }
    }

    private func answerDiscover(_ fd: Int32, _ way: LegacyDiscover, id: Any?) {
        switch way {
        case .methodNotFound: sendJSON(fd, status: "200 OK", MCPWire.error(id: id, code: MCPWire.methodNotFound, message: "no server/discover"))
        case .badRequestText: send(fd, status: "400 Bad Request", headers: ["Content-Type": "text/plain"], body: "Bad Request")
        case .noSession:
            sendJSON(fd, status: "400 Bad Request", MCPWire.error(id: nil, code: -32000, message: "Bad Request: No valid session ID provided"))
        case .notFound: send(fd, status: "404 Not Found", headers: [:], body: "")
        case .serverError: send(fd, status: "500 Internal Server Error", headers: [:], body: "")
        case .hang: Thread.sleep(forTimeInterval: slowSeconds)
        }
    }

    private func sendJSON(_ fd: Int32, status: String, _ data: Data) {
        send(fd, status: status, headers: ["Content-Type": "application/json"], body: String(decoding: data, as: UTF8.self))
    }

    private func answer(_ fd: Int32, _ message: [String: Any], extra: [String: String]) {
        let text = (try? JSONSerialization.data(withJSONObject: message)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        var all = extra
        all["Content-Type"] = "application/json"
        send(fd, status: "200 OK", headers: all, body: text)
    }

    private func send(_ fd: Int32, status: String, headers: [String: String], body: String) {
        var text = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n"
        for (key, value) in headers { text += "\(key): \(value)\r\n" }
        text += "\r\n" + body
        let data = Data(text.utf8)
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written <= 0 { break }
                offset += written
            }
        }
    }
}
#endif
