import Foundation

/// The words both eras of MCP put on the wire, shared by Next Term's door (RemoteAccessModern) and the hub's clients
/// (MCPClientDialect): the versions, the `_meta` keys and error codes of 2026-07-28, its header names, and the
/// `=?base64?…?=` form a header value takes when it can't go as it is. Nothing here decides anything; it only names.
///
/// The earlier versions stay MCPServer.supportedVersions, which Next Term's own servers answer `initialize` with, so
/// they never claim 2026-07-28 by accident: the stateless one is only ever here.
public enum MCPWire {
    /// The stateless versions (no `initialize`), newest first.
    public static let modernVersions = ["2026-07-28"]
    /// The versions agreed at `initialize`, newest first: MCPServer's own list.
    public static var legacyVersions: [String] { MCPServer.supportedVersions }
    /// Every version Next Term speaks, newest first.
    public static var allVersions: [String] { modernVersions + legacyVersions }

    // MARK: _meta keys

    public static let protocolVersionKey = "io.modelcontextprotocol/protocolVersion"
    public static let clientCapabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    public static let clientInfoKey = "io.modelcontextprotocol/clientInfo"
    public static let serverInfoKey = "io.modelcontextprotocol/serverInfo"

    // MARK: error codes

    /// A header disagrees with the body (or an `Mcp-Param-*` header is wrong).
    public static let headerMismatch = -32020
    /// The request needs a client capability the client didn't declare.
    public static let missingCapability = -32021
    /// A version the server doesn't speak; `data.supported` names the ones it does.
    public static let unsupportedVersion = -32022
    public static let methodNotFound = -32601

    // MARK: headers

    public static let protocolVersionHeader = "MCP-Protocol-Version"
    public static let methodHeader = "Mcp-Method"
    public static let nameHeader = "Mcp-Name"
    public static let sessionHeader = "Mcp-Session-Id"
    public static let paramHeaderPrefix = "Mcp-Param-"

    /// Whether a header is one the transport sets itself, in any case: a user's header by that name never goes out
    /// on a 2026-07-28 request.
    public static func reservedHeader(_ name: String) -> Bool {
        let lower = name.lowercased()
        return [sessionHeader, protocolVersionHeader, methodHeader, nameHeader].contains { $0.lowercased() == lower }
            || lower.hasPrefix(paramHeaderPrefix.lowercased())
    }

    // MARK: header values

    private static let sentinelStart = "=?base64?"
    private static let sentinelEnd = "?="

    /// Whether a value can go in a header as it is: printable ASCII, with no space or tab at either end, and not
    /// itself looking like an encoded value (which would be read back as one).
    public static func isHeaderSafe(_ value: String) -> Bool {
        guard value.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return false }
        if value.first == " " || value.last == " " { return false }
        return !(value.hasPrefix(sentinelStart) && value.hasSuffix(sentinelEnd))
    }

    /// A value as a header carries it: as it is when it's safe, else `=?base64?…?=` around its UTF-8 in base64.
    public static func encodeHeaderValue(_ value: String) -> String {
        isHeaderSafe(value) ? value : sentinelStart + Data(value.utf8).base64EncodedString() + sentinelEnd
    }

    /// A header's value as sent: plain, or `=?base64?…?=` for a value that isn't plain ASCII. One that doesn't decode
    /// is taken as it is.
    public static func decodeHeaderValue(_ header: String) -> String {
        guard header.hasPrefix(sentinelStart), header.hasSuffix(sentinelEnd), header.count > 11 else { return header }
        let inner = String(header.dropFirst(9).dropLast(2))
        guard let data = Data(base64Encoded: inner), let text = String(data: data, encoding: .utf8) else { return header }
        return text
    }

    // MARK: messages

    /// A JSON-RPC error message, with its `data` when there is one; a missing id goes as null.
    public static func error(id: Any?, code: Int, message text: String, data: [String: Any]? = nil) -> Data {
        var error: [String: Any] = ["code": code, "message": text]
        if let data { error["data"] = data }
        var message: [String: Any] = ["jsonrpc": "2.0", "error": error]
        message["id"] = id ?? NSNull()
        return encode(message)
    }

    /// A message as JSON, slashes as they are; `{}` for one that can't be.
    public static func encode(_ message: [String: Any]) -> Data {
        guard JSONSerialization.isValidJSONObject(message) else { return Data("{}".utf8) }
        let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        return data ?? Data("{}".utf8)
    }
}
