import Foundation
import Testing
@testable import NextTermCore

/// MCP's shared wire words (MCPWire): the versions of both eras, the reserved header names, and the `=?base64?…?=`
/// form of a header value, both ways.
@Suite struct MCPWireTests {
    @Test func theModernVersionIsNeverOneOfMCPServersOwn() {
        #expect(MCPWire.allVersions.first == "2026-07-28")
        #expect(MCPWire.legacyVersions == MCPServer.supportedVersions)
        #expect(!MCPWire.legacyVersions.contains { MCPWire.modernVersions.contains($0) })
        #expect(MCPWire.allVersions == MCPWire.modernVersions + MCPServer.supportedVersions)
        // The door names the same lists.
        #expect(RemoteAccessModern.versions == MCPWire.modernVersions && RemoteAccessModern.allVersions == MCPWire.allVersions)
    }

    @Test func aSafeValueGoesAsItIs() {
        for value in ["list_tabs", "eu-west-1", "a b", "x=?base64?", "?="] {
            #expect(MCPWire.isHeaderSafe(value) && MCPWire.encodeHeaderValue(value) == value)
            #expect(MCPWire.decodeHeaderValue(value) == value)
        }
    }

    @Test func anUnsafeValueGoesAsBase64AndComesBack() {
        for value in ["héllo", "Zürich", "東京", " lead", "trail ", "two\r\nlines", "tab\there", "=?base64?x?=", ""] {
            let encoded = MCPWire.encodeHeaderValue(value)
            if value.isEmpty { #expect(encoded == ""); continue }
            #expect(encoded.hasPrefix("=?base64?") && encoded.hasSuffix("?="), "\(value)")
            #expect(encoded.utf8.allSatisfy { (0x21...0x7E).contains($0) })
            #expect(MCPWire.decodeHeaderValue(encoded) == value)
        }
        #expect(MCPWire.encodeHeaderValue("héllo") == "=?base64?" + Data("héllo".utf8).base64EncodedString() + "?=")
        // One that only looks encoded is taken as it is.
        #expect(MCPWire.decodeHeaderValue("=?base64?!!!?=") == "=?base64?!!!?=")
    }

    @Test func reservedHeadersAreKnownInAnyCase() {
        for name in ["Mcp-Session-Id", "mcp-session-id", "MCP-PROTOCOL-VERSION", "mcp-method", "Mcp-Name",
                     "mcp-param-region", "MCP-Param-X"] {
            #expect(MCPWire.reservedHeader(name), "\(name)")
        }
        for name in ["Authorization", "X-Mcp-Method", "mcp-names", "Mcp-Para"] {
            #expect(!MCPWire.reservedHeader(name), "\(name)")
        }
    }

    @Test func anErrorCarriesItsCodeDataAndANullIDWhenThereIsNone() throws {
        let made = try #require(try JSONSerialization.jsonObject(with: MCPWire.error(id: nil, code: -32022, message: "no",
                                                                                     data: ["supported": ["a"]])) as? [String: Any])
        #expect(made["id"] is NSNull && made["jsonrpc"] as? String == "2.0")
        let error = try #require(made["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32022 && (error["data"] as? [String: Any])?["supported"] as? [String] == ["a"])
        // Slashes as they are, as the door has always written them.
        #expect(String(decoding: MCPWire.error(id: 3, code: 1, message: "a/b"), as: UTF8.self).contains("\"a/b\""))
    }
}
