import Foundation

/// How the hub's clients speak to an MCP server of either era: the one place every era rule is decided, so the HTTP
/// client (MCPHubRemote) and the local one (MCPHubUpstream) only ask it and never drift apart. Pure: no state, no I/O.
///
/// - **Legacy first.** A server is started as before, with `initialize`, and only when it refuses that is it asked
///   `server/discover` (2026-07-28). MCP's stdio transport suggests the other order; it isn't taken, on purpose: every
///   server that works today then sees the same bytes as before, a dual-era server stays on the earlier era (which
///   isn't deprecated), and no probe is ever sent into a local process that ignores a method it doesn't know and
///   would hold the start until it times out.
/// - **What a refusal is** (`afterInitialize`): HTTP 400, 404 or 405, a JSON-RPC error, or a 2026-07-28 version in the
///   answer. A refused key (401, 403), a failing server (5xx), no answer, or an answer that isn't MCP's never is, so
///   sign-in, reconnect and backoff stay as they are.
/// - **What discover says** (`afterDiscover`): a version both sides speak, from its result or from an
///   `UnsupportedProtocolVersionError`. A -32020 or -32021 to Next Term's own probe is no proof of 2026-07-28 (servers
///   of the earlier era use those codes for their own errors); anything that isn't proof keeps the start's own failure.
/// - **Every 2026-07-28 request** carries its version, Next Term's identity and its capabilities (none) in `_meta`, and
///   over HTTP the `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` headers, which a user's header can't replace.
/// - **Answers.** No `resultType` is a complete result. Input the server needs from the user isn't passed on (that
///   would be a prompt on the Mac): it is a sentence for the agent. An answer that only asks to be asked again
///   (`requestState` alone) is, up to three times.
/// - **Parameters as headers** (2026-07-28 over HTTP). A parameter marked `x-mcp-header` goes as `Mcp-Param-<name>` too;
///   a tool whose marks break MCP's rules is left out, as MCP says.
/// - **List life.** A 2026-07-28 tool list is kept as long as its `ttlMs` says, but never under ten seconds.
public enum MCPClientDialect {
    /// The era a server is spoken to in, and the version.
    public enum Era: Equatable, Sendable {
        /// Started with `initialize`: the version it agreed.
        case legacy(version: String)
        /// 2026-07-28 or later, with no session: the version every request names.
        case modern(version: String)

        public var version: String {
            switch self {
            case .legacy(let version), .modern(let version): version
            }
        }

        public var isModern: Bool {
            if case .modern = self { return true }
            return false
        }
    }

    /// What came back to a request, as the transport heard it.
    public enum Reply {
        /// A JSON-RPC message: a 2xx HTTP answer's, or a local server's line.
        case message([String: Any])
        /// An HTTP answer that isn't 2xx: its status and body.
        case status(Int, body: Data)
        /// No answer: not reached, too late, a dropped connection, a process that ended.
        case none
    }

    /// What an answer to `initialize` means.
    public enum Start: Equatable, Sendable {
        /// Spoken to as before, in this version.
        case legacy(version: String)
        /// Refused: ask `server/discover`.
        case tryModern
        /// Neither: the start fails as it did before this.
        case fail
    }

    /// What an answer to `server/discover` means.
    public enum Discovered: Equatable, Sendable {
        case modern(version: String)
        /// The start fails: with this sentence when the server named versions Next Term doesn't speak, else with the
        /// start's own failure.
        case fail(sentence: String?)
    }

    /// A request's answer, read.
    public enum Answer {
        /// Its result, done.
        case complete([String: Any])
        /// The server needs more before it finishes: what it asks for (each one's method, such as `elicitation/create`)
        /// and the state to send back, exactly as it came.
        case inputRequired(asks: [String], state: Any?)
        case error(code: Int, message: String, data: Any?)
        /// A `resultType` Next Term doesn't know.
        case other(type: String)
        /// No result and no error.
        case notMCP
    }

    /// How many times a server may ask for the same request again with only its state.
    public static let mrtrRounds = 3

    // MARK: requests

    /// A request as it goes out. Legacy (and no era yet, for `initialize`): the envelope as it always was. Modern: the
    /// same, with the version, Next Term's identity and its capabilities added to the params' `_meta`, keeping the
    /// caller's own `_meta` keys.
    public static func request(method: String, params: [String: Any], id: Int, era: Era?, clientVersion: String) -> [String: Any] {
        var params = params
        if case .modern(let version) = era {
            var meta = params["_meta"] as? [String: Any] ?? [:]
            meta[MCPWire.protocolVersionKey] = version
            meta[MCPWire.clientCapabilitiesKey] = [String: Any]()
            meta[MCPWire.clientInfoKey] = clientInfo(clientVersion)
            params["_meta"] = meta
        }
        return ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    /// Who Next Term is, as `initialize` and `_meta` say it.
    public static func clientInfo(_ clientVersion: String) -> [String: Any] {
        ["name": MCPServer.name, "title": "Next Term", "version": clientVersion]
    }

    /// The transport's own headers for one HTTP message. None before an era (`initialize`); legacy, the version;
    /// modern, the version, the method, the name of the tool, resource or prompt it's for, and each `mirrored`
    /// parameter as `Mcp-Param-<name>`, given plain and encoded here. A value that can't go as it is goes as
    /// `=?base64?…?=`.
    public static func httpHeaders(message: [String: Any], era: Era?, mirrored: [String: String] = [:]) -> [String: String] {
        guard let era else { return [:] }
        var headers = [MCPWire.protocolVersionHeader: era.version]
        guard era.isModern, let method = message["method"] as? String else { return headers }
        headers[MCPWire.methodHeader] = method
        let params = message["params"] as? [String: Any] ?? [:]
        let named: Any? = switch method {
        case "tools/call", "prompts/get": params["name"]
        case "resources/read": params["uri"]
        default: nil
        }
        if let named = named as? String { headers[MCPWire.nameHeader] = MCPWire.encodeHeaderValue(named) }
        for (name, value) in mirrored { headers[MCPWire.paramHeaderPrefix + name] = MCPWire.encodeHeaderValue(value) }
        return headers
    }

    /// A server's own headers without any the transport sets itself (MCPWire.reservedHeader), for a modern request.
    public static func stripReserved(_ headers: [String: String]) -> [String: String] {
        headers.filter { !MCPWire.reservedHeader($0.key) }
    }

    // MARK: the start

    /// What the answer to `initialize` means (see the type's notes).
    public static func afterInitialize(_ reply: Reply) -> Start {
        switch reply {
        case .none: return .fail
        case .status(let status, _): return [400, 404, 405].contains(status) ? .tryModern : .fail
        case .message(let message):
            if message["error"] != nil { return .tryModern }
            guard let result = message["result"] as? [String: Any], let version = result["protocolVersion"] as? String else {
                return .fail
            }
            if MCPWire.legacyVersions.contains(version) { return .legacy(version: version) }
            return MCPWire.modernVersions.contains(version) ? .tryModern : .fail
        }
    }

    /// What the answer to `server/discover` means (see the type's notes). `name`: the server's, for the sentence.
    public static func afterDiscover(_ reply: Reply, name: String) -> Discovered {
        let message: [String: Any]
        switch reply {
        case .none: return .fail(sentence: nil)
        case .message(let found): message = found
        case .status(_, let body):
            guard let found = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return .fail(sentence: nil) }
            message = found
        }
        let named: [String]
        if let result = message["result"] as? [String: Any] {
            if let type = result["resultType"] as? String, type != "complete" { return .fail(sentence: nil) }
            named = result["supportedVersions"] as? [String] ?? []
        } else if let error = message["error"] as? [String: Any], error["code"] as? Int == MCPWire.unsupportedVersion {
            named = (error["data"] as? [String: Any])?["supported"] as? [String] ?? []
        } else {
            return .fail(sentence: nil)
        }
        if let version = MCPWire.modernVersions.first(where: named.contains) { return .modern(version: version) }
        // Only versions Next Term doesn't speak are a mismatch to tell; one it does speak isn't, and keeps the start's own
        // failure.
        guard !named.isEmpty, !named.contains(where: MCPWire.allVersions.contains) else { return .fail(sentence: nil) }
        return .fail(sentence: versionSentence(name: name, theirs: named))
    }

    /// Whether a refusal to a modern request looks like a server that speaks only the earlier era now: a 400 with no
    /// JSON-RPC error in it, or with one an earlier-era server gives a request with no session (-32600, or a code of
    /// its own from -32000 to -32099 that isn't one of 2026-07-28's), or a 404 that isn't "no such method". The
    /// connection is then started again from `initialize`, once. Any other JSON-RPC error (bad params, say) is the
    /// server refusing the request itself, in the era it was asked in.
    public static func staleModern(status: Int, body: Data) -> Bool {
        let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let code = message?["jsonrpc"] as? String == "2.0" ? (message?["error"] as? [String: Any])?["code"] as? Int : nil
        switch status {
        case 400:
            guard let code else { return true }
            let modern = [MCPWire.headerMismatch, MCPWire.missingCapability, MCPWire.unsupportedVersion]
            return code == -32600 || ((-32099)...(-32000)).contains(code) && !modern.contains(code)
        case 404: return code != MCPWire.methodNotFound
        default: return false
        }
    }

    // MARK: answers

    /// A request's answer, read: an error, or its result by `resultType` (none is `complete`).
    public static func read(answer: [String: Any]) -> Answer {
        if let error = answer["error"] as? [String: Any] {
            return .error(code: error["code"] as? Int ?? 0, message: error["message"] as? String ?? "no message", data: error["data"])
        }
        guard let result = answer["result"] as? [String: Any] else { return .notMCP }
        switch result["resultType"] as? String ?? "complete" {
        case "complete": return .complete(result)
        case "input_required": return .inputRequired(asks: asks(result["inputRequests"]), state: result["requestState"])
        case let type: return .other(type: type)
        }
    }

    /// What a `tools/call` answer comes to.
    public enum Outcome {
        /// The tool's result, complete.
        case done([String: Any])
        /// Send the call again with these params (a 2026-07-28 server asked only to be asked again).
        case again([String: Any])
        /// A sentence for the agent.
        case failed(String)
    }

    /// What a `tools/call` answer comes to, for `name`'s `tool`, sent with `params` after `round` times asked again. The
    /// earlier era's answers are read as they always were: an error is said, and any result is the tool's. Only a
    /// 2026-07-28 server's are read by `resultType`, with MRTR and the -32021 sentence.
    public static func outcome(of answer: [String: Any], era: Era?, name: String, tool: String,
                               params: [String: Any], round: Int) -> Outcome {
        guard era?.isModern == true else {
            if let error = answer["error"] as? [String: Any] {
                return .failed("\(name) answered \(tool) with an error: \(error["message"] as? String ?? "no message")")
            }
            guard let result = answer["result"] as? [String: Any] else { return .failed(notResultSentence(name: name, tool: tool)) }
            return .done(result)
        }
        switch read(answer: answer) {
        case .complete(let result): return .done(result)
        case .error(let code, let message, _):
            if code == MCPWire.missingCapability { return .failed(capabilitySentence(name: name, tool: tool, message: message)) }
            return .failed("\(name) answered \(tool) with an error: \(message)")
        case .notMCP: return .failed(notResultSentence(name: name, tool: tool))
        case .other(let type): return .failed(unknownTypeSentence(name: name, tool: tool, type: type))
        case .inputRequired(let asks, let state):
            if let again = mrtrRetry(params: params, asks: asks, state: state, round: round) { return .again(again) }
            return .failed(asks.isEmpty ? roundsSentence(name: name, tool: tool) : inputSentence(name: name, tool: tool, asks: asks))
        }
    }

    /// What an HTTP refusal of a `tools/call` is said as instead of the transport's own sentence: a 2026-07-28 server's
    /// -32021 as the capability sentence; nil for everything else, and for every refusal in the earlier era (whose
    /// servers use that code for their own errors).
    public static func callRefusal(status: Int, body: Data, era: Era?, name: String, tool: String) -> String? {
        guard era?.isModern == true,
              case .error(MCPWire.missingCapability, let message, _) = read(answer: object(body)) else { return nil }
        return capabilitySentence(name: name, tool: tool, message: message)
    }

    /// Whether an HTTP refusal of a `tools/call` is a 2026-07-28 server's -32020 (its `Mcp-Param-*` headers don't match
    /// the arguments, as when its tool list changed): the list is asked for again and the call sent once more.
    public static func wantsRelist(status: Int, body: Data, era: Era?) -> Bool {
        guard era?.isModern == true, status == 400, case .error(MCPWire.headerMismatch, _, _) = read(answer: object(body)) else {
            return false
        }
        return true
    }

    static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// The methods an `inputRequests` asks for, sorted: a map of requests by key, or a list.
    static func asks(_ requests: Any?) -> [String] {
        let each: [Any] = (requests as? [String: Any]).map { Array($0.values) } ?? requests as? [Any] ?? []
        return each.map { (($0 as? [String: Any])?["method"] as? String) ?? "input" }.sorted()
    }

    /// The params to ask again with after an `input_required` that asks for nothing but to be asked again: the same,
    /// with its `requestState` as it came. Nil when it asks for input Next Term doesn't pass on, or after `mrtrRounds`
    /// (`round`: how many times it was asked again already).
    public static func mrtrRetry(params: [String: Any], asks: [String], state: Any?, round: Int) -> [String: Any]? {
        guard asks.isEmpty, round < mrtrRounds else { return nil }
        var again = params
        again["requestState"] = state
        return again
    }

    // MARK: parameters as headers

    /// One tool parameter a 2026-07-28 server wants mirrored as a header (`x-mcp-header` in its input schema): the
    /// header's name after `Mcp-Param-`, and where the value is in the arguments (property names from the top).
    public struct HeaderParam: Equatable, Sendable {
        public let header: String
        public let path: [String]

        public init(header: String, path: [String]) {
            self.header = header
            self.path = path
        }
    }

    /// What a tool's `x-mcp-header` annotations say: the parameters to mirror (none for most tools), or why they
    /// can't be, in which case a client must leave the tool out.
    public enum HeaderParams: Equatable, Sendable {
        case valid([HeaderParam])
        case invalid(reason: String)
    }

    /// The schema words under which a parameter is no longer one plain argument (a list's item, one of several
    /// shapes, a condition, a reference): an `x-mcp-header` there can't be mirrored.
    private static let indirect: Set<String> = [
        "items", "prefixItems", "contains", "additionalProperties", "patternProperties", "propertyNames",
        "unevaluatedItems", "unevaluatedProperties", "dependentSchemas", "oneOf", "anyOf", "allOf", "not",
        "if", "then", "else", "$defs", "definitions",
    ]

    /// The parameters a tool's input schema marks with `x-mcp-header`. Only one reached from the top through
    /// `properties` alone counts (an object's property inside another's is fine); its name must be an HTTP token
    /// (RFC 9110), not empty and not used twice in any case; its type `string`, `integer` or `boolean`. Any other
    /// mark (on a number, an object or a list, under `items`, `oneOf`, `anyOf`, `allOf`, `not`, `if`/`then`/`else`
    /// or beside a `$ref`) makes the tool invalid.
    public static func headerParams(schema: Any?) -> HeaderParams {
        var found: [HeaderParam] = []
        var problem: String?
        func walk(_ node: Any?, path: [String], direct: Bool) {
            guard problem == nil else { return }
            if let list = node as? [Any] { list.forEach { walk($0, path: path, direct: false) }; return }
            guard let schema = node as? [String: Any] else { return }
            if let mark = schema["x-mcp-header"] {
                if let reason = invalid(mark, schema: schema, path: path, direct: direct, found: found) { problem = reason; return }
                found.append(HeaderParam(header: mark as? String ?? "", path: path))
            }
            if let properties = schema["properties"] as? [String: Any] {
                for (name, property) in properties.sorted(by: { $0.key < $1.key }) {
                    walk(property, path: path + [name], direct: direct)
                }
            }
            for (word, under) in schema where indirect.contains(word) {
                if word == "patternProperties" || word == "$defs" || word == "definitions" || word == "dependentSchemas",
                   let named = under as? [String: Any] {
                    named.values.forEach { walk($0, path: path, direct: false) }
                } else {
                    walk(under, path: path, direct: false)
                }
            }
        }
        walk(schema, path: [], direct: true)
        if let problem { return .invalid(reason: problem) }
        return .valid(found)
    }

    /// Why one `x-mcp-header` mark can't be mirrored, or nil when it can.
    private static func invalid(_ mark: Any, schema: [String: Any], path: [String], direct: Bool, found: [HeaderParam]) -> String? {
        let at = path.isEmpty ? "the input" : path.joined(separator: ".")
        guard let name = mark as? String, !name.isEmpty else { return "\(at): its x-mcp-header has no name" }
        guard name.unicodeScalars.allSatisfy(isTokenCharacter) else { return "\(at): x-mcp-header \"\(name)\" isn't an HTTP header name" }
        guard direct, !path.isEmpty, schema["$ref"] == nil else { return "\(at): x-mcp-header \"\(name)\" isn't on a plain parameter" }
        guard let type = schema["type"] as? String, ["string", "integer", "boolean"].contains(type) else {
            return "\(at): x-mcp-header \"\(name)\" is on a value that isn't a string, an integer or a boolean"
        }
        if found.contains(where: { $0.header.lowercased() == name.lowercased() }) { return "\(at): x-mcp-header \"\(name)\" is used twice" }
        return nil
    }

    /// RFC 9110's `tchar`: a letter, a digit, or one of !#$%&'*+-.^_`|~. No space, CR or LF.
    private static func isTokenCharacter(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        if ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) { return true }
        return "!#$%&'*+-.^_`|~".unicodeScalars.contains(scalar)
    }

    /// The header values for a call's `arguments`, by header name (`Mcp-Param-` left off), plain: httpHeaders encodes
    /// each one that can't go as it is. A string goes as it is, a boolean as `true` or `false`, an integer in
    /// decimal (42.0 as 42); a number with a fraction or beyond ±(2^53 − 1), a null and a missing value go as none.
    public static func mirror(arguments: [String: Any], params: [HeaderParam]) -> [String: String] {
        var headers: [String: String] = [:]
        for param in params {
            var value: Any? = arguments
            for name in param.path { value = (value as? [String: Any])?[name] }
            if let text = headerText(value) { headers[param.header] = text }
        }
        return headers
    }

    /// One argument's value as a header's text, or nil when it goes as none.
    static func headerText(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        let double = number.doubleValue
        let most = 9_007_199_254_740_991.0
        guard double.rounded() == double, abs(double) <= most else { return nil }
        return String(Int64(double))
    }

    // MARK: list life

    /// The shortest a 2026-07-28 tool list is kept, whatever its `ttlMs` says.
    public static let ttlFloor: TimeInterval = 10

    /// How long a list result says it may be kept (`ttlMs`), in seconds: nil when it doesn't say, 0 for less than 0.
    public static func ttl(_ result: [String: Any]) -> TimeInterval? {
        guard let number = result["ttlMs"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return max(0, number.doubleValue) / 1000
    }

    /// How long a tool list is used before it is asked for again: `standard`, or less when a 2026-07-28 server's
    /// `ttlMs` says so, but never under `ttlFloor`. MCP asks a client to keep to `ttlMs`; the floor softens that on
    /// purpose, so a server that says 0 (as Next Term's own door does) doesn't cost a tools/list on every call.
    public static func listLife(ttl: TimeInterval?, standard: TimeInterval) -> TimeInterval {
        guard let ttl else { return standard }
        return min(standard, max(ttl, ttlFloor))
    }

    // MARK: sentences

    /// Versions named on both sides and none shared.
    public static func versionSentence(name: String, theirs: [String]) -> String {
        "\(name) speaks MCP \(theirs.joined(separator: ", ")), and Next Term speaks \(MCPWire.allVersions.joined(separator: ", "))."
    }

    /// Input the server asked for that Next Term doesn't pass on.
    public static func inputSentence(name: String, tool: String, asks: [String]) -> String {
        let what = Array(Set(asks)).sorted().joined(separator: ", ")
        return "\(name) asked for input before it would finish \(tool) (\(what)), and Next Term doesn't pass that on."
    }

    /// A -32021: the server needs a capability Next Term doesn't offer.
    public static func capabilitySentence(name: String, tool: String, message: String) -> String {
        "\(name) needs something of Next Term that it doesn't offer, for \(tool): \(message)"
    }

    /// A `resultType` Next Term doesn't know.
    public static func unknownTypeSentence(name: String, tool: String, type: String) -> String {
        "\(name) answered \(tool) with a kind of result Next Term doesn't know (\(type))."
    }

    /// An answer with neither a result nor an error.
    public static func notResultSentence(name: String, tool: String) -> String {
        "\(name) answered \(tool) with something that isn't a tool's result."
    }

    /// A server that asked to be asked again more than `mrtrRounds` times.
    public static func roundsSentence(name: String, tool: String) -> String {
        "\(name) asked Next Term to send \(tool) again more than \(mrtrRounds) times."
    }
}
