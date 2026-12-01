import Foundation
import Testing
@testable import NextTermCore

/// The hub clients' era rules (MCPClientDialect): what a modern request carries, checked against Next Term's own door
/// (RemoteAccessModern.era); which answers to `initialize` and `server/discover` mean which era; and how an answer is
/// read, MRTR's included.
@Suite struct MCPClientDialectTests {
    typealias Dialect = MCPClientDialect
    let modern = Dialect.Era.modern(version: "2026-07-28")

    func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    func header(_ headers: [String: String], _ name: String) -> String? {
        headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }

    /// What the door makes of a request built for `era`.
    func doorEra(_ method: String, _ params: [String: Any], era: Dialect.Era,
                 change: (inout [String: Any], inout [String: String]) -> Void = { _, _ in }) -> RemoteAccessModern.Era {
        var message = Dialect.request(method: method, params: params, id: 4, era: era, clientVersion: "1.2.3")
        var headers = Dialect.httpHeaders(message: message, era: era)
        change(&message, &headers)
        return RemoteAccessModern.era(MCPWire.encode(message), version: header(headers, "mcp-protocol-version"),
                                      method: header(headers, "mcp-method"), name: header(headers, "mcp-name"))
    }

    // MARK: requests

    @Test func everyModernRequestPassesTheDoorsCheck() {
        let cases: [(String, [String: Any])] = [
            ("tools/list", [:]), ("tools/list", ["cursor": "next"]),
            ("tools/call", ["name": "list_tabs", "arguments": [String: Any]()]),
            ("tools/call", ["name": "héllo", "arguments": ["say": "hi"]]),
            ("server/discover", [:]),
        ]
        for (method, params) in cases {
            #expect(doorEra(method, params, era: modern) == .modern(method: method), "\(method) \(params)")
        }
        let headers = Dialect.httpHeaders(message: Dialect.request(method: "tools/call", params: ["name": "héllo"], id: 1,
                                                                   era: modern, clientVersion: "1"), era: modern)
        #expect(header(headers, "mcp-name") == "=?base64?" + Data("héllo".utf8).base64EncodedString() + "?=")
    }

    @Test func aHeaderThatDisagreesWithMetaIsRefused() {
        let changes: [(inout [String: Any], inout [String: String]) -> Void] = [
            { _, headers in headers[MCPWire.protocolVersionHeader] = "2025-11-25" },
            { _, headers in headers[MCPWire.methodHeader] = "tools/list" },
            { _, headers in headers[MCPWire.nameHeader] = "read_tab" },
        ]
        for change in changes {
            guard case .refused = doorEra("tools/call", ["name": "list_tabs"], era: modern, change: change) else {
                Issue.record("not refused"); continue
            }
        }
    }

    @Test func aModernRequestCarriesMetaAndKeepsTheCallersOwn() throws {
        let message = Dialect.request(method: "tools/call", params: ["name": "x", "_meta": ["progressToken": 9]], id: 2,
                                      era: modern, clientVersion: "1.2.3")
        let params = try #require(message["params"] as? [String: Any])
        let meta = try #require(params["_meta"] as? [String: Any])
        #expect(meta["progressToken"] as? Int == 9)
        #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == "2026-07-28")
        #expect((meta["io.modelcontextprotocol/clientCapabilities"] as? [String: Any])?.isEmpty == true)
        let info = try #require(meta["io.modelcontextprotocol/clientInfo"] as? [String: Any])
        #expect(info["name"] as? String == "next-term" && info["title"] as? String == "Next Term" && info["version"] as? String == "1.2.3")
        #expect(message["id"] as? Int == 2 && message["method"] as? String == "tools/call")
    }

    @Test func aLegacyRequestIsTheEnvelopeAsItWas() throws {
        let params: [String: Any] = ["cursor": "c2"]
        for era in [Dialect.Era.legacy(version: "2025-11-25"), nil] {
            let built = Dialect.request(method: "tools/list", params: params, id: 7, era: era, clientVersion: "1")
            let today: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "tools/list", "params": params]
            #expect(NSDictionary(dictionary: built).isEqual(to: today))
        }
        let legacy = Dialect.request(method: "tools/list", params: [:], id: 1, era: .legacy(version: "2025-11-25"), clientVersion: "1")
        #expect(Dialect.httpHeaders(message: legacy, era: .legacy(version: "2025-11-25")) == ["MCP-Protocol-Version": "2025-11-25"])
        #expect(Dialect.httpHeaders(message: legacy, era: nil).isEmpty)
    }

    @Test func modernHeadersNameTheMethodTheTargetAndEachMirroredParam() {
        func headers(_ method: String, _ params: [String: Any], mirrored: [String: String] = [:]) -> [String: String] {
            Dialect.httpHeaders(message: Dialect.request(method: method, params: params, id: 1, era: modern, clientVersion: "1"),
                                era: modern, mirrored: mirrored)
        }
        #expect(headers("tools/list", [:]) == ["MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "tools/list"])
        #expect(headers("resources/read", ["uri": "file:///a"])["Mcp-Name"] == "file:///a")
        #expect(headers("prompts/get", ["name": "p"])["Mcp-Name"] == "p")
        let call = headers("tools/call", ["name": "region"], mirrored: ["Region": "eu", "City": "Zürich"])
        #expect(call["Mcp-Param-Region"] == "eu" && call["Mcp-Param-City"] == MCPWire.encodeHeaderValue("Zürich"))
    }

    @Test func aUsersReservedHeadersAreLeftOut() {
        let user = ["Authorization": "Bearer k", "mcp-method": "tools/list", "MCP-Protocol-Version": "2025-06-18",
                    "Mcp-Session-Id": "s", "mcp-name": "x", "Mcp-Param-Region": "us", "X-Team": "a"]
        #expect(Dialect.stripReserved(user) == ["Authorization": "Bearer k", "X-Team": "a"])
    }

    // MARK: the start

    @Test func whatAnAnswerToInitializeMeans() {
        let refused: [Dialect.Reply] = [
            .status(400, body: Data()), .status(400, body: Data("<html>Bad Request</html>".utf8)),
            .status(404, body: MCPWire.error(id: 1, code: -32601, message: "Method not found")),
            .status(405, body: Data()),
            .message(json(#"{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}"#)),
            .message(json(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2026-07-28"}}"#)),
        ]
        for reply in refused { #expect(Dialect.afterInitialize(reply) == .tryModern, "\(reply)") }
        let notEvidence: [Dialect.Reply] = [
            .status(401, body: Data()), .status(403, body: Data()), .status(500, body: Data()), .status(502, body: Data()),
            .none, // too late, dropped, ended
            .message(json(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2099-01-01"}}"#)),
            .message(json(#"{"jsonrpc":"2.0","id":1,"result":{}}"#)), .message([:]),
        ]
        for reply in notEvidence { #expect(Dialect.afterInitialize(reply) == .fail, "\(reply)") }
        #expect(Dialect.afterInitialize(.message(json(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#)))
                == .legacy(version: "2025-06-18"))
    }

    @Test func whatAnAnswerToDiscoverMeans() {
        let door = Dialect.Reply.message(json(String(decoding: RemoteAccessModern.discover(id: 1, instructions: "", serverVersion: "1"),
                                                     as: UTF8.self)))
        #expect(Dialect.afterDiscover(door, name: "linear") == .modern(version: "2026-07-28"))
        let mismatch = MCPWire.error(id: 1, code: -32022, message: "Unsupported protocol version",
                                     data: ["supported": ["2099-01-01", "2026-07-28"], "requested": "x"])
        #expect(Dialect.afterDiscover(.status(400, body: mismatch), name: "linear") == .modern(version: "2026-07-28"))
        let unknown = MCPWire.error(id: 1, code: -32022, message: "Unsupported protocol version",
                                    data: ["supported": ["2024-10-07", "2099-01-01"]])
        #expect(Dialect.afterDiscover(.status(400, body: unknown), name: "linear")
                == .fail(sentence: "linear speaks MCP 2024-10-07, 2099-01-01, and Next Term speaks "
                         + MCPWire.allVersions.joined(separator: ", ") + "."))
        // A version Next Term speaks isn't a mismatch to tell: the start keeps its own failure.
        let legacyOnly = MCPWire.error(id: 1, code: -32022, message: "Unsupported protocol version",
                                       data: ["supported": ["2025-03-26"]])
        #expect(Dialect.afterDiscover(.status(400, body: legacyOnly), name: "linear") == .fail(sentence: nil))
        let discoveredLegacy = Dialect.Reply.message(json(#"{"jsonrpc":"2.0","id":1,"result":{"supportedVersions":["2025-06-18","2099-01-01"]}}"#))
        #expect(Dialect.afterDiscover(discoveredLegacy, name: "linear") == .fail(sentence: nil))
        let notProof: [Dialect.Reply] = [
            .status(400, body: MCPWire.error(id: 1, code: -32020, message: "Header mismatch")),
            .status(400, body: MCPWire.error(id: 1, code: -32021, message: "Missing capability")),
            .message(json(#"{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}"#)),
            .status(404, body: MCPWire.error(id: 1, code: -32601, message: "Method not found")),
            .status(400, body: Data("<html>no</html>".utf8)), .status(500, body: Data()), .none,
            .message(json(#"{"jsonrpc":"2.0","id":1,"result":{"resultType":"input_required","supportedVersions":["2026-07-28"]}}"#)),
        ]
        for reply in notProof { #expect(Dialect.afterDiscover(reply, name: "linear") == .fail(sentence: nil), "\(reply)") }
    }

    @Test func aLegacyShapedRefusalMeansTheModernEraIsStale() {
        #expect(Dialect.staleModern(status: 400, body: Data()))
        #expect(Dialect.staleModern(status: 400, body: Data("Bad Request: No valid session ID provided".utf8)))
        #expect(Dialect.staleModern(status: 400, body: MCPWire.error(id: nil, code: -32000, message: "No valid session ID")))
        #expect(Dialect.staleModern(status: 404, body: Data()))
        for code in [-32020, -32021, -32022, -32601] {
            #expect(!Dialect.staleModern(status: 400, body: MCPWire.error(id: 1, code: code, message: "m")), "\(code)")
        }
        // A JSON-RPC error a 2026-07-28 server gives a request it refuses is no sign of the earlier era.
        for code in [-32602, -32603, -32700, -31000] {
            #expect(!Dialect.staleModern(status: 400, body: MCPWire.error(id: 1, code: code, message: "m")), "\(code)")
        }
        // The earlier era's no-session refusals: -32600, and a code of its own from -32000 to -32099.
        for code in [-32600, -32001, -32099] {
            #expect(Dialect.staleModern(status: 400, body: MCPWire.error(id: nil, code: code, message: "Bad Request: Missing session ID")), "\(code)")
        }
        #expect(Dialect.staleModern(status: 400, body: Data(#"{"error":{"code":-32602,"message":"not JSON-RPC"}}"#.utf8)))
        #expect(!Dialect.staleModern(status: 404, body: MCPWire.error(id: 1, code: -32601, message: "Method not found")))
        #expect(!Dialect.staleModern(status: 500, body: Data()) && !Dialect.staleModern(status: 401, body: Data()))
    }

    // MARK: answers

    @Test func noResultTypeIsComplete() {
        guard case .complete(let result) = Dialect.read(answer: json(#"{"id":1,"result":{"content":[]}}"#)) else {
            Issue.record("not complete"); return
        }
        #expect(result["content"] != nil)
        guard case .complete = Dialect.read(answer: json(#"{"id":1,"result":{"resultType":"complete"}}"#)) else {
            Issue.record("not complete"); return
        }
        guard case .other(let type) = Dialect.read(answer: json(#"{"id":1,"result":{"resultType":"task"}}"#)), type == "task" else {
            Issue.record("not other"); return
        }
        guard case .error(let code, let message, _) = Dialect.read(answer: json(#"{"id":1,"error":{"code":-32021,"message":"needs roots"}}"#)),
              code == -32021, message == "needs roots" else { Issue.record("not an error"); return }
        guard case .notMCP = Dialect.read(answer: [:]) else { Issue.record("not notMCP"); return }
    }

    @Test func inputTheUserWouldGiveIsASentence() {
        let answer = json(#"""
            {"id":1,"result":{"resultType":"input_required","requestState":"s1",
             "inputRequests":{"a":{"method":"elicitation/create","params":{}}}}}
            """#)
        guard case .inputRequired(let asks, let state) = Dialect.read(answer: answer) else { Issue.record("not input"); return }
        #expect(asks == ["elicitation/create"] && state as? String == "s1")
        #expect(Dialect.mrtrRetry(params: ["name": "ask"], asks: asks, state: state, round: 0) == nil)
        #expect(Dialect.inputSentence(name: "linear", tool: "ask", asks: asks)
                == "linear asked for input before it would finish ask (elicitation/create), and Next Term doesn't pass that on.")
        #expect(Dialect.asks([["method": "sampling/createMessage"], ["method": "elicitation/create"]])
                == ["elicitation/create", "sampling/createMessage"])
    }

    @Test func stateAloneIsSentBackExactlyUpToThreeTimes() throws {
        let state = "opaque/+=state==\u{e9}"
        let answer: [String: Any] = ["id": 1, "result": ["resultType": "input_required", "requestState": state]]
        guard case .inputRequired(let asks, let got) = Dialect.read(answer: answer) else { Issue.record("not input"); return }
        #expect(asks.isEmpty)
        let params: [String: Any] = ["name": "again", "arguments": ["n": 1]]
        for round in 0..<Dialect.mrtrRounds {
            let again = try #require(Dialect.mrtrRetry(params: params, asks: asks, state: got, round: round))
            #expect(again["requestState"] as? String == state && again["name"] as? String == "again")
            #expect((again["arguments"] as? [String: Any])?["n"] as? Int == 1)
        }
        #expect(Dialect.mrtrRetry(params: params, asks: asks, state: got, round: 3) == nil)
        // An object state goes back as it came too.
        let object: [String: Any] = ["step": 2, "token": "t"]
        let again = try #require(Dialect.mrtrRetry(params: [:], asks: [], state: object, round: 0))
        #expect(NSDictionary(dictionary: again["requestState"] as? [String: Any] ?? [:]).isEqual(to: object))
    }

    /// The earlier era's call answers are read as they always were; only 2026-07-28's by resultType.
    @Test func callOutcomeReadsTheEarlierEraAsBefore() {
        let legacy = Dialect.Era.legacy(version: "2025-11-25")
        let modern = Dialect.Era.modern(version: "2026-07-28")
        let asking: [String: Any] = ["id": 1, "result": ["resultType": "input_required", "requestState": "x", "content": []]]
        for era in [legacy, nil] as [Dialect.Era?] {
            guard case .done(let result) = Dialect.outcome(of: asking, era: era, name: "s", tool: "t", params: [:], round: 0) else {
                Issue.record("legacy input_required wasn't the tool's result"); continue
            }
            #expect(result["requestState"] as? String == "x")
            guard case .done = Dialect.outcome(of: ["id": 1, "result": ["resultType": "task"]], era: era, name: "s", tool: "t",
                                               params: [:], round: 0) else { Issue.record("legacy task wasn't done"); continue }
            guard case .failed(let said) = Dialect.outcome(of: json(#"{"id":1,"error":{"code":-32021,"message":"quota"}}"#), era: era,
                                                           name: "s", tool: "t", params: [:], round: 0) else { Issue.record("no error"); continue }
            #expect(said == "s answered t with an error: quota")
        }
        guard case .again(let again) = Dialect.outcome(of: asking, era: modern, name: "s", tool: "t", params: ["name": "t"], round: 0) else {
            Issue.record("modern state-only wasn't asked again"); return
        }
        #expect(again["requestState"] as? String == "x")
        guard case .failed(let said) = Dialect.outcome(of: json(#"{"id":1,"error":{"code":-32021,"message":"needs roots"}}"#), era: modern,
                                                       name: "s", tool: "t", params: [:], round: 0) else { Issue.record("no error"); return }
        #expect(said == Dialect.capabilitySentence(name: "s", tool: "t", message: "needs roots"))
        let refusal = MCPWire.error(id: 1, code: -32021, message: "quota")
        #expect(Dialect.callRefusal(status: 400, body: refusal, era: legacy, name: "s", tool: "t") == nil)
        #expect(Dialect.callRefusal(status: 400, body: refusal, era: modern, name: "s", tool: "t")
                == Dialect.capabilitySentence(name: "s", tool: "t", message: "quota"))
        let mismatch = MCPWire.error(id: 1, code: -32020, message: "Header mismatch")
        #expect(Dialect.wantsRelist(status: 400, body: mismatch, era: modern))
        #expect(!Dialect.wantsRelist(status: 400, body: mismatch, era: legacy) && !Dialect.wantsRelist(status: 404, body: mismatch, era: modern))
    }

    @Test func theSentencesNameTheServerAndTheTool() {
        #expect(Dialect.capabilitySentence(name: "linear", tool: "t", message: "needs roots").contains("linear"))
        #expect(Dialect.unknownTypeSentence(name: "linear", tool: "t", type: "task").contains("(task)"))
        #expect(Dialect.roundsSentence(name: "linear", tool: "t") == "linear asked Next Term to send t again more than 3 times.")
    }

    // MARK: parameters as headers

    func schema(_ properties: [String: Any]) -> [String: Any] { ["type": "object", "properties": properties] }

    func reason(_ schema: Any?) -> String? {
        if case .invalid(let reason) = Dialect.headerParams(schema: schema) { return reason }
        return nil
    }

    @Test func markedParametersAreFoundOnPlainPathsOnly() {
        let valid = schema([
            "region": ["type": "string", "x-mcp-header": "Region"],
            "dry": ["type": "boolean", "x-mcp-header": "Dry-Run"],
            "place": ["type": "object", "properties": ["zone": ["type": "integer", "x-mcp-header": "Zone"]]],
            "plain": ["type": "string"],
        ])
        #expect(Dialect.headerParams(schema: valid) == .valid([
            .init(header: "Dry-Run", path: ["dry"]), .init(header: "Zone", path: ["place", "zone"]), .init(header: "Region", path: ["region"]),
        ]))
        #expect(Dialect.headerParams(schema: ["type": "object"]) == .valid([]))
        #expect(Dialect.headerParams(schema: nil) == .valid([]))
    }

    @Test func eachBrokenMarkLeavesTheToolOut() {
        let string: [String: Any] = ["type": "string"]
        func marked(_ name: Any, _ base: [String: Any] = ["type": "string"]) -> [String: Any] {
            var each = base
            each["x-mcp-header"] = name
            return each
        }
        let broken: [(String, [String: Any])] = [
            ("empty name", schema(["a": marked("")])),
            ("not a string", schema(["a": marked(7)])),
            ("not a token", schema(["a": marked("Re gion")])),
            ("a colon", schema(["a": marked("Region:")])),
            ("CR/LF", schema(["a": marked("Re\r\ngion")])),
            ("not ASCII", schema(["a": marked("Régión")])),
            ("used twice in another case", schema(["a": marked("Region"), "b": marked("region")])),
            ("on a number", schema(["a": marked("Count", ["type": "number"])])),
            ("on an object", schema(["a": marked("Thing", ["type": "object"])])),
            ("on an array", schema(["a": marked("Things", ["type": "array"])])),
            ("with no type", schema(["a": marked("Thing", [:])])),
            ("on the input itself", marked("Whole", ["type": "object"])),
            ("under items", schema(["a": ["type": "array", "items": marked("Item")]])),
            ("under oneOf", schema(["a": ["oneOf": [marked("One"), string]]])),
            ("under anyOf", schema(["a": ["anyOf": [marked("Any")]]])),
            ("under allOf", ["allOf": [schema(["a": marked("All")])]]),
            ("under not", schema(["a": ["not": marked("Not")]])),
            ("under if", schema(["a": ["if": marked("If")]])),
            ("under then", schema(["a": ["then": marked("Then")]])),
            ("under else", schema(["a": ["else": marked("Else")]])),
            ("beside a $ref", schema(["a": marked("Ref", ["type": "string", "$ref": "#/$defs/r"])])),
            ("through a $ref", ["type": "object", "properties": ["a": ["$ref": "#/$defs/r"]], "$defs": ["r": marked("Ref")]]),
        ]
        for (what, schema) in broken {
            #expect(reason(schema) != nil, "\(what)")
        }
    }

    @Test func argumentsGoAsHeaderText() {
        let params: [Dialect.HeaderParam] = [
            .init(header: "A", path: ["a"]), .init(header: "B", path: ["b"]), .init(header: "C", path: ["c"]),
            .init(header: "D", path: ["d"]), .init(header: "E", path: ["e"]), .init(header: "F", path: ["f"]),
            .init(header: "G", path: ["g"]), .init(header: "Z", path: ["in", "z"]), .init(header: "Gone", path: ["gone"]),
        ]
        let arguments: [String: Any] = ["a": 42.0, "b": 1.5, "c": 1 << 60, "d": true, "e": NSNull(), "f": "Zürich", "g": 42,
                                        "in": ["z": false]]
        let headers = Dialect.mirror(arguments: arguments, params: params)
        #expect(headers == ["A": "42", "D": "true", "F": "Zürich", "G": "42", "Z": "false"])
        // As JSON from an agent brings them.
        let decoded = json(#"{"a": 42.0, "d": false, "g": -7, "b": 9007199254740993}"#)
        #expect(Dialect.mirror(arguments: decoded, params: params) == ["A": "42", "D": "false", "G": "-7"])
        // A value that isn't plain ASCII goes encoded.
        let message = Dialect.request(method: "tools/call", params: ["name": "region"], id: 1, era: modern, clientVersion: "1")
        #expect(header(Dialect.httpHeaders(message: message, era: modern, mirrored: headers), "mcp-param-f")
                == MCPWire.encodeHeaderValue("Zürich"))
    }

    // MARK: list life

    @Test func ttlMsIsReadAndHeldToTheFloor() {
        #expect(Dialect.ttl([:]) == nil)
        #expect(Dialect.ttl(["ttlMs": 1500]) == 1.5)
        #expect(Dialect.ttl(["ttlMs": -5]) == 0)
        #expect(Dialect.ttl(["ttlMs": "60000"]) == nil)
        #expect(Dialect.ttl(["ttlMs": true]) == nil)
        #expect(Dialect.listLife(ttl: nil, standard: 300) == 300)
        #expect(Dialect.listLife(ttl: 0, standard: 300) == Dialect.ttlFloor)
        #expect(Dialect.listLife(ttl: 1, standard: 300) == 10)
        #expect(Dialect.listLife(ttl: 60, standard: 300) == 60)
        #expect(Dialect.listLife(ttl: 3600, standard: 300) == 300)
    }
}
