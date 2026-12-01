import Foundation
import Testing
@testable import NextTermCore

/// A remote MCP server reached over Streamable HTTP (MCPHubRemote), against a fake one on this Mac (MCPHubFakeRemote):
/// sessions, version negotiation, JSON and event-stream answers, a key refused, redirects, limits and timeouts; and
/// where a server may be (MCPHubAddress): this Mac, or by https a domain on the internet or the user's own network, or
/// by http a Tailscale name; never link-local, reserved, or a private IP literal.
@Suite(.serialized) struct MCPHubRemoteTests {
    func endpoint(_ fake: MCPHubFakeRemote, key: String? = nil) -> MCPHubRemote.Endpoint {
        MCPHubRemote.Endpoint(url: fake.url, headers: key.map { ["Authorization": "Bearer \($0)"] } ?? [:], keyed: key != nil)
    }

    func soon(_ seconds: TimeInterval = 30) -> Date { Date().addingTimeInterval(seconds) }

    func text(_ result: [String: Any]) -> String {
        ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }

    // MARK: the transport

    @Test func listsAndCallsWithASessionAndTheNegotiatedVersion() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        #expect(remote.status == .notStarted)
        let tools = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(tools.compactMap { $0["name"] as? String } == ["echo", "big", "slow"])
        #expect(remote.status == .running(tools: 3))
        let result = try remote.call("echo", arguments: ["say": "hi"], endpoint: endpoint(fake), until: soon()).get()
        #expect(text(result) == "hello from remote")
        #expect((result["structuredContent"] as? [String: Any])?["said"] as? String == "hi")

        let seen = fake.seen
        #expect(seen.map(\.method) == ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        // Next Term offers its newest version, then sends the one spoken, with the session's id, on every request after.
        #expect(seen[0].body.contains(#""protocolVersion":"\#(MCPServer.supportedVersions[0])""#))
        #expect(seen[0].headers["mcp-session-id"] == nil && seen[0].headers["mcp-protocol-version"] == nil)
        #expect(seen[0].headers["accept"] == "application/json, text/event-stream")
        let id = try #require(seen[1].headers["mcp-session-id"])
        for later in seen.dropFirst() {
            #expect(later.headers["mcp-session-id"] == id)
            #expect(later.headers["mcp-protocol-version"] == MCPServer.supportedVersions[0])
        }
        // The list is kept: a second ask doesn't reach the server.
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(fake.seen.count == seen.count)
    }

    /// Runs `body` while twice as many GCD threads as this Mac has CPUs spin at user-initiated QoS (at most 10 seconds),
    /// so GCD has no CPU free for a concurrent queue at that QoS or below: what a parallel test run's busiest moment, or
    /// a busy app, does. The spinning ends as soon as `body` returns.
    func whileGCDIsBusy(_ body: () -> Void) {
        final class Stop: @unchecked Sendable {
            private let lock = NSLock()
            private var stopped = false
            var isSet: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
            func set() { lock.lock(); stopped = true; lock.unlock() }
        }
        let stop = Stop(), group = DispatchGroup(), spinning = DispatchSemaphore(value: 0)
        let count = ProcessInfo.processInfo.activeProcessorCount * 2
        for _ in 0..<count {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                spinning.signal()
                let end = Date().addingTimeInterval(10)
                while !stop.isSet, Date() < end {}
            }
        }
        // As many as GCD admits are spinning once a CPU's worth has started.
        for _ in 0..<ProcessInfo.processInfo.activeProcessorCount { _ = spinning.wait(timeout: .now() + 2) }
        body()
        stop.set()
        group.wait()
    }

    /// An answer that has arrived is read at once even while the process is busy: the session's delegate runs on a
    /// queue GCD always gives a thread (MCPHubRemote.delegateQueue). On an OperationQueue's own queue it waited for a
    /// free CPU, 18 to 30 seconds in a parallel test run, and the start timed out with its answer already in.
    /// A connection dropped before any answer is tried once more for a start or a list, never for a tool's call, which
    /// might have run.
    @Test func aDroppedConnectionIsTriedAgainExceptForACall() throws {
        let fake = try MCPHubFakeRemote()
        fake.dropOnce = ["initialize", "tools/list"]
        let remote = MCPHubRemote(name: "flaky", clientVersion: "1.0")
        #expect(try remote.tools(endpoint(fake), until: soon(10)).get().count == 3)
        #expect(fake.seen.filter { $0.method == "initialize" }.count == 2 && fake.seen.filter { $0.method == "tools/list" }.count == 2)
        fake.dropOnce = ["tools/call"]
        let calls = fake.seen.filter { $0.method == "tools/call" }.count
        _ = remote.call("echo", arguments: ["text": "hi"], endpoint: endpoint(fake), until: soon(10))
        #expect(fake.seen.filter { $0.method == "tools/call" }.count == calls + 1)
    }

    @Test func anAnswerIsReadWhileTheProcessIsBusy() throws {
        let fake = try MCPHubFakeRemote()
        let remote = MCPHubRemote(name: "busy", clientVersion: "1.0")
        var result: Result<[[String: Any]], MCPHubRemote.Failure>?
        var took: TimeInterval = 0
        whileGCDIsBusy {
            let started = Date()
            result = remote.tools(endpoint(fake), until: soon(5))
            took = Date().timeIntervalSince(started)
        }
        #expect(try result?.get().count == 3)
        #expect(took < 3)

        // A sign-in's requests the same way.
        var status: Int?
        whileGCDIsBusy {
            let started = Date()
            status = try? MCPHubOAuthHTTP(server: fake.url).fetch(.init(get: fake.url), seconds: 5).get().status
            took = Date().timeIntervalSince(started)
        }
        #expect(status == 405)
        #expect(took < 3)
    }

    @Test func anOlderVersionIsSpokenAndAnUnknownOneRefused() throws {
        let fake = try MCPHubFakeRemote()
        fake.version = "2025-03-26"
        let remote = MCPHubRemote(name: "old", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(fake.seen.last?.headers["mcp-protocol-version"] == "2025-03-26")

        let odd = try MCPHubFakeRemote()
        odd.version = "1999-01-01"
        let failure = MCPHubRemote(name: "odd", clientVersion: "1.0").tools(endpoint(odd), until: soon())
        guard case .failure(let why) = failure else { Issue.record("an unknown version was spoken"); return }
        #expect(why.text.hasPrefix("odd answered with MCP version 1999-01-01, and Next Term speaks 2025-11-25"))
    }

    /// The server ended the session (a 404 to its id): a new one is started, and the call asked once more.
    @Test func anEndedSessionStartsANewOne() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        let first = fake.seen.last?.headers["mcp-session-id"]
        fake.endSessions()
        let result = try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()
        #expect(text(result) == "hello from remote")
        let methods = fake.seen.map(\.method)
        #expect(methods.suffix(4) == ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        #expect(fake.seen.last?.headers["mcp-session-id"] != first)
    }

    /// An answer as an event stream: the server's notification is passed over, its ping answered, the answer found by id.
    @Test func anEventStreamAnswerIsRead() throws {
        let fake = try MCPHubFakeRemote()
        fake.stream = true
        let remote = MCPHubRemote(name: "streamy", clientVersion: "1.0")
        let result = try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()
        #expect(text(result) == "hello from remote")
        // The ping's answer is its own POST, sent beside the call's: on a busy machine (CI) it can land seconds after the
        // call returned, so it is waited for up to 15 s; one that never comes still fails.
        let answered = (0..<300).contains { _ in
            if fake.seen.contains(where: { $0.method == "(answer)" && $0.body.contains("server-1") }) { return true }
            Thread.sleep(forTimeInterval: 0.05)
            return false
        }
        #expect(answered)
    }

    /// A server's ping in an event stream is answered while the process is busy: the answer goes from a queue GCD
    /// always gives a thread (MCPHubRemote.answering), where a utility global queue held it past any server's patience.
    @Test func aPingIsAnsweredWhileTheProcessIsBusy() throws {
        let fake = try MCPHubFakeRemote()
        fake.stream = true
        let remote = MCPHubRemote(name: "streamy", clientVersion: "1.0")
        var answered = false
        whileGCDIsBusy {
            _ = remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon(5))
            answered = (0..<60).contains { _ in
                if fake.seen.contains(where: { $0.method == "(answer)" && $0.body.contains("server-1") }) { return true }
                Thread.sleep(forTimeInterval: 0.05)
                return false
            }
        }
        #expect(answered)
    }

    /// A server reached whose certificate or secure connection is refused is said as that, never as out of reach:
    /// out of reach is tried again on its own (MCPHubReconnectControl), and a bad certificate stays bad until fixed.
    @Test func aRefusedCertificateIsNotOutOfReach() {
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        let url = URL(string: "https://mcp.example.com/mcp?key=s3cret")!
        func failure(_ code: URLError.Code) -> MCPHubRemote.Failure { remote.noAnswer(URLError(code), url: url) }
        for code: URLError.Code in [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                                    .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired] {
            let said = failure(code)
            #expect(said.kind == .other, "\(code)")
            #expect(said.text.contains("doesn't keep trying") && !said.text.contains("can't be reached") && !said.text.contains("s3cret"), "\(said.text)")
        }
        #expect(failure(.serverCertificateHasBadDate).text.contains("certificate at https://mcp.example.com/mcp isn't one Next Term can trust"))
        #expect(failure(.clientCertificateRequired).text.contains("client certificate") && !failure(.clientCertificateRequired).text.contains("fix the server's certificate"))
        // A handshake that failed otherwise may be a connection dropped mid-handshake (a wake, a Wi-Fi switch).
        for code: URLError.Code in [.secureConnectionFailed, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .networkConnectionLost, .timedOut] {
            #expect(failure(code).kind == .unreachable, "\(code)")
            #expect(failure(code).text.contains("can't be reached"))
        }
        #expect(remote.noAnswer(nil, url: url).kind == .unreachable)
    }

    /// Against a real socket: https to a port that answers the handshake with plain text fails it at once, as a
    /// connection dropped mid-handshake does: out of reach, tried again on its own, never said as a certificate.
    @Test func aHandshakeThatFailsIsOutOfReach() throws {
        let fake = try MCPHubFakeRemote()
        fake.plainTextOnly = true
        let remote = MCPHubRemote(name: "plain", clientVersion: "1.0")
        let url = URL(string: "https://127.0.0.1:\(fake.port)/mcp")!
        let tried = remote.tools(MCPHubRemote.Endpoint(url: url, headers: [:], keyed: false), until: soon(10))
        guard case .failure(let failure) = tried else { Issue.record("an https start to a plain-text port succeeded"); return }
        #expect(failure.kind == .unreachable, "\(failure.text)")
        #expect(failure.text.contains("can't be reached"), "a refused handshake, not a wait that ran out: \(failure.text)")
        #expect(!failure.text.contains("certificate") && !failure.text.contains("doesn't keep trying"), "\(failure.text)")
    }

    // MARK: keys

    @Test func aRefusedKeySaysToCheckItInSettings() throws {
        let fake = try MCPHubFakeRemote()
        fake.bearer = "right"
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        guard case .failure(let wrong) = remote.tools(endpoint(fake, key: "wrong"), until: soon()) else {
            Issue.record("a wrong key was taken"); return
        }
        #expect(wrong.text.hasPrefix("linear refused the key Next Term sent (HTTP 401). Ask the user to check linear's key in Next Term › Settings › MCP Servers"))
        guard case .unauthorized(401, let challenge?) = wrong.kind else { Issue.record("not unauthorized: \(wrong.kind)"); return }
        #expect(challenge.contains("resource_metadata")) // where signing in will start
        if case .failed(let why) = remote.status { #expect(why == wrong.text) } else { Issue.record("status: \(remote.status)") }

        guard case .failure(let none) = remote.tools(endpoint(fake), until: soon()) else { Issue.record("no key was taken"); return }
        #expect(none.text.contains("asks for a key or a sign-in (HTTP 401), and Next Term sends none"))
        #expect(none.text.contains("Settings › MCP Servers"))

        let ok = try remote.tools(endpoint(fake, key: "right"), until: soon()).get()
        #expect(ok.count == 3)
        #expect(fake.seen.last?.headers["authorization"] == "Bearer right")
    }

    @Test func theServersOwnHeadersNeverReplaceTheTransports() throws {
        let fake = try MCPHubFakeRemote()
        var given = endpoint(fake)
        given.headers = ["Accept": "text/html", "MCP-Protocol-Version": "1999-01-01", "X-Team": "core"]
        _ = try MCPHubRemote(name: "x", clientVersion: "1.0").tools(given, until: soon()).get()
        let last = try #require(fake.seen.last)
        #expect(last.headers["accept"] == "application/json, text/event-stream")
        #expect(last.headers["mcp-protocol-version"] == MCPServer.supportedVersions[0])
        #expect(last.headers["x-team"] == "core")
    }

    // MARK: where

    @Test func noRedirectToAnotherServer() throws {
        let fake = try MCPHubFakeRemote()
        fake.redirect = "https://elsewhere.example/mcp"
        guard case .failure(let why) = MCPHubRemote(name: "moved", clientVersion: "1.0").tools(endpoint(fake), until: soon()) else {
            Issue.record("a redirect was followed"); return
        }
        #expect(why.text.hasPrefix("moved redirected Next Term to https://elsewhere.example/mcp. Next Term follows no redirect to another server"))
        #expect(fake.seen.count == 1)
    }

    @Test func aCloudflareAccessLoginIsNamedAndNotFollowed() throws {
        let fake = try MCPHubFakeRemote()
        fake.redirect = "https://team.cloudflareaccess.com/cdn-cgi/access/login/mcp.example.com?redirect_url=%2Fmcp"
        guard case .failure(let why) = MCPHubRemote(name: "tunnel", clientVersion: "1.0").tools(endpoint(fake), until: soon()) else {
            Issue.record("a Cloudflare Access login was followed"); return
        }
        #expect(why.text.hasPrefix("tunnel is behind Cloudflare Access"))
        #expect(why.text.contains("CF-Access-Client-Id and CF-Access-Client-Secret"))
        #expect(fake.seen.count == 1)
    }

    @Test func aCloudflareAccessServiceTokenGoesAsTwoFilledHeaders() throws {
        let fake = try MCPHubFakeRemote()
        let server = MCPHubServer.remote("tunnel", url: fake.url.absoluteString, headers: [
            "CF-Access-Client-Id": "${secret:CF_ACCESS_CLIENT_ID}", "CF-Access-Client-Secret": "${secret:CF_ACCESS_CLIENT_SECRET}"])
        let made = try MCPHubRemote.endpoint(for: server, values: ["CF_ACCESS_CLIENT_ID": "abc.access", "CF_ACCESS_CLIENT_SECRET": "s3cret"]).get()
        #expect(made.keyed)
        _ = try MCPHubRemote(name: "tunnel", clientVersion: "1.0").tools(made, until: soon()).get()
        let last = try #require(fake.seen.last)
        #expect(last.headers["cf-access-client-id"] == "abc.access" && last.headers["cf-access-client-secret"] == "s3cret")
    }

    @Test func aRedirectToAnotherPortIsRefused() throws {
        let fake = try MCPHubFakeRemote()
        let target = try MCPHubFakeRemote()
        // Another port is another server: refused.
        fake.redirect = target.url.absoluteString
        guard case .failure = MCPHubRemote(name: "a", clientVersion: "1.0").tools(endpoint(fake), until: soon()) else {
            Issue.record("a redirect to another port was followed"); return
        }
        #expect(target.seen.isEmpty)
    }

    @Test func addresses() {
        func kind(_ text: String) -> MCPHubAddress.Kind? { MCPHubAddress.bytes(text).map(MCPHubAddress.kind) }
        for loopback in ["127.0.0.1", "127.8.9.10", "::1", "[::1]", "::ffff:127.0.0.1"] { #expect(kind(loopback) == .loopback, "\(loopback)") }
        for own in ["10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "100.64.0.1", "100.127.255.254", "fc00::1",
                    "fd12:3456::1", "fd7a:115c:a1e0::1", "::ffff:10.0.0.1", "64:ff9b::a00:1"] {
            #expect(kind(own) == .private, "\(own)")
        }
        for never in ["169.254.169.254", "169.254.0.1", "0.0.0.0", "0.1.2.3", "224.0.0.1", "240.0.0.1", "255.255.255.255",
                      "192.0.2.1", "198.18.0.1", "fe80::1", "fec0::1", "ff02::1", "::", "2001:db8::1", "::ffff:169.254.169.254"] {
            #expect(kind(never) == .never, "\(never)")
        }
        for open in ["1.1.1.1", "8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:4700::1111", "::ffff:8.8.8.8"] {
            #expect(kind(open) == .public, "\(open)")
        }
        #expect(MCPHubAddress.bytes("example.com") == nil)
        #expect(MCPHubAddress.connected("fe80::1%en0").map(MCPHubAddress.kind) == .never)
        for tailscale in ["100.64.0.1", "100.101.102.103", "fd7a:115c:a1e0::1", "fd7a:115c:a1e0:ab12::42", "::ffff:100.100.1.1"] {
            #expect(MCPHubAddress.isTailscale(MCPHubAddress.bytes(tailscale)!), "\(tailscale)")
        }
        for other in ["100.128.0.1", "10.0.0.1", "fd7a:115c:a1e1::1", "fd00::1", "1.1.1.1"] {
            #expect(!MCPHubAddress.isTailscale(MCPHubAddress.bytes(other)!), "\(other)")
        }
        #expect(MCPHubAddress.isTailscaleName("box.tail1234.ts.net") && MCPHubAddress.isTailscaleName("BOX.tail1234.ts.net."))
        #expect(!MCPHubAddress.isTailscaleName("ts.net") && !MCPHubAddress.isTailscaleName(".ts.net") && !MCPHubAddress.isTailscaleName("evil-ts.net"))
    }

    func address(_ text: String) -> [UInt8] { MCPHubAddress.bytes(text)! }
    func reason(_ url: String, _ addresses: [String]) -> String? {
        MCPHubAddress.reason(url: URL(string: url)!, addresses: addresses.map(address), name: "x")
    }

    @Test func thisMacAndTheInternet() {
        #expect(reason("https://mcp.example.com/mcp", ["1.1.1.1"]) == nil)
        #expect(reason("https://1.1.1.1/mcp", ["1.1.1.1"]) == nil)
        #expect(reason("http://localhost:3000/mcp", ["127.0.0.1"]) == nil)
        #expect(reason("http://[::1]:3000/mcp", ["::1"]) == nil)
        #expect(reason("http://localhost/mcp", ["1.1.1.1"])?.contains("should be this Mac") == true)
        #expect(reason("https://mcp.example.com/mcp", [])?.contains("has no address") == true)
        // Another name that resolves to this Mac: refused, so a rebinding can't reach this Mac's own servers.
        #expect(reason("https://mcp.example.com/mcp", ["127.0.0.1"])?.contains("use localhost") == true)
    }

    @Test func httpsToADomainMayBeInTheUsersOwnNetwork() {
        for own in ["10.0.0.5", "192.168.1.10", "172.20.0.2", "100.101.102.103", "fd12::5", "fd7a:115c:a1e0::9"] {
            #expect(reason("https://mcp.home.example.com/mcp", [own]) == nil, "\(own)")
        }
        #expect(reason("https://mcp.example.com/mcp", ["1.1.1.1", "192.168.1.10"]) == nil)
        #expect(reason("https://box.tail1234.ts.net/mcp", ["100.101.102.103"]) == nil)
    }

    @Test func linkLocalAndReservedAreNeverReached() {
        for never in ["169.254.169.254", "fe80::1", "0.0.0.0", "224.0.0.1", "240.0.0.1", "192.0.2.1", "::", "::ffff:169.254.169.254"] {
            #expect(reason("https://mcp.example.com/mcp", [never])?.contains("link-local or reserved") == true, "\(never)")
            #expect(reason("https://mcp.example.com/mcp", ["1.1.1.1", never])?.contains("link-local or reserved") == true, "\(never)")
        }
        #expect(reason("https://169.254.169.254/latest/meta-data", ["169.254.169.254"])?.contains("private network") == true)
    }

    @Test func aPrivateIPLiteralIsRefusedWithTheDomainRecommended() {
        for literal in ["https://10.0.0.5/mcp", "https://192.168.1.10/", "https://[fd12::5]/mcp", "https://100.101.102.103/mcp",
                        "http://10.0.0.5/mcp", "http://100.101.102.103/mcp"] {
            let why = reason(literal, [URL(string: literal)!.host!])
            #expect(why?.contains("names an address in a private network") == true, "\(literal)")
            #expect(why?.contains("own domain over https") == true, "\(literal)")
        }
        #expect(MCPHubRules.urlReason("https://10.0.0.5/mcp")?.contains("own domain over https") == true)
    }

    @Test func httpBeyondThisMacIsATailscaleNameOnTailscalesAddresses() {
        #expect(reason("http://box.tail1234.ts.net:8080/mcp", ["100.101.102.103"]) == nil)
        #expect(reason("http://box.tail1234.ts.net/mcp", ["100.101.102.103", "fd7a:115c:a1e0::9"]) == nil)
        // A Tailscale name that resolves outside Tailscale's ranges: refused, even inside the user's network.
        for outside in ["192.168.1.10", "1.1.1.1", "100.128.0.1", "fd00::1"] {
            #expect(reason("http://box.tail1234.ts.net/mcp", [outside])?.contains("resolves outside Tailscale") == true, "\(outside)")
        }
        #expect(reason("http://box.tail1234.ts.net/mcp", ["100.101.102.103", "1.1.1.1"])?.contains("resolves outside Tailscale") == true)
        #expect(reason("http://box.tail1234.ts.net/mcp", ["169.254.169.254"])?.contains("link-local or reserved") == true)
        // Any other http: refused, whatever it resolves to, with the way to do it.
        for other in ["http://nas.local/mcp", "http://mcp.home.example.com/mcp", "http://example.com/mcp", "http://1.1.1.1/mcp"] {
            let why = reason(other, ["192.168.1.10"])
            #expect(why?.contains("http:// to another machine") == true, "\(other)")
            #expect(why?.contains(MCPHubAddress.recommendation) == true, "\(other)")
        }
    }

    @Test func theConnectedAddressIsHeldToTheSameRule() {
        // What the connection used is checked as one address under the same rule: a private one for an https domain
        // passes, link-local or loopback never does, and http to a Tailscale name must stay on Tailscale.
        func used(_ url: String, _ text: String) -> String? {
            MCPHubAddress.connected(text).flatMap { MCPHubAddress.reason(url: URL(string: url)!, addresses: [$0], name: "x") }
        }
        #expect(used("https://mcp.home.example.com/mcp", "192.168.1.10") == nil)
        #expect(used("https://mcp.home.example.com/mcp", "fd12::5%en0") == nil)
        #expect(used("https://mcp.example.com/mcp", "fe80::1%en0")?.contains("link-local or reserved") == true)
        #expect(used("https://mcp.example.com/mcp", "127.0.0.1") != nil)
        #expect(used("http://box.tail1234.ts.net/mcp", "100.101.102.103") == nil)
        #expect(used("http://box.tail1234.ts.net/mcp", "192.168.1.10")?.contains("resolves outside Tailscale") == true)
        #expect(used("http://localhost:3000/mcp", "127.0.0.1") == nil)
    }

    @Test func aPrivateAddressIsNeverPosted() {
        let remote = MCPHubRemote(name: "lan", clientVersion: "1.0")
        let given = MCPHubRemote.Endpoint(url: URL(string: "https://10.9.9.9/mcp")!, headers: ["Authorization": "Bearer k"], keyed: true)
        guard case .failure(let why) = remote.tools(given, until: soon(2)) else { Issue.record("a private address was reached"); return }
        #expect(why.text.contains("private network"))
    }

    @Test func cloudflareAccessIsNamed() {
        #expect(MCPHubRemote.isCloudflareAccess(to: URL(string: "https://team.cloudflareaccess.com/cdn-cgi/access/login/mcp.example.com")))
        #expect(MCPHubRemote.isCloudflareAccess(to: URL(string: "https://mcp.example.com/cdn-cgi/access/login")))
        #expect(MCPHubRemote.isCloudflareAccess(headers: ["cf-access-domain": "mcp.example.com"]))
        #expect(MCPHubRemote.isCloudflareAccess(headers: ["www-authenticate": "Cloudflare-Access domain=\"x\""]))
        #expect(MCPHubRemote.isCloudflareAccess(body: Data("<a href=\"https://team.cloudflareaccess.com/login\">".utf8)))
        #expect(!MCPHubRemote.isCloudflareAccess(headers: ["www-authenticate": "Bearer realm=\"x\""], body: Data("no".utf8),
                                                 to: URL(string: "https://evil-cloudflareaccess.com/")))
        let none = MCPHubRemote.cloudflareAccess("app", status: 403, sent: [:])
        #expect(none.contains("behind Cloudflare Access") && none.contains("CF-Access-Client-Id and CF-Access-Client-Secret") && none.contains("HTTP 403"))
        let sent = MCPHubRemote.cloudflareAccess("app", status: 403, sent: ["CF-Access-Client-Id": "id.access", "CF-Access-Client-Secret": "s"])
        #expect(sent.contains("refused the service token") && !sent.contains("id.access"))
    }

    // MARK: limits

    @Test func aSlowCallEndsAtItsDeadline() throws {
        let fake = try MCPHubFakeRemote()
        fake.slowSeconds = 3
        let remote = MCPHubRemote(name: "slowpoke", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        let began = Date()
        guard case .failure(let why) = remote.call("slow", arguments: [:], endpoint: endpoint(fake), until: soon(0.6)) else {
            Issue.record("a slow call answered in time"); return
        }
        #expect(why.text == "slowpoke didn't answer Next Term's call in time.")
        #expect(Date().timeIntervalSince(began) < 2)
    }

    @Test func anAnswerOverTheLimitIsRefused() throws {
        let fake = try MCPHubFakeRemote()
        let remote = MCPHubRemote(name: "huge", limits: .init(message: 100_000), clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        guard case .failure(let why) = remote.call("big", arguments: [:], endpoint: endpoint(fake), until: soon()) else {
            Issue.record("an answer over the limit was read"); return
        }
        #expect(why.text.hasPrefix("huge sent an answer over the"))
    }

    @Test func nothingListeningSaysItCantBeReached() {
        let remote = MCPHubRemote(name: "gone", clientVersion: "1.0")
        let given = MCPHubRemote.Endpoint(url: URL(string: "http://127.0.0.1:9/mcp?key=abc")!)
        guard case .failure(let why) = remote.tools(given, until: soon(5)) else { Issue.record("reached nothing"); return }
        #expect(why.text.hasPrefix("gone can't be reached at http://127.0.0.1:9/mcp"))
        #expect(!why.text.contains("abc")) // a URL's query may hold a key: never in a sentence
    }

    // MARK: keys filled in by the app

    @Test func keysAreFilledInOnlyForTheNeed() throws {
        let server = MCPHubServer.remote("linear", url: "https://mcp.example.com/mcp?team=${secret:TEAM}",
                                         headers: ["Authorization": "Bearer ${secret:LINEAR_API_KEY}", "X-Plain": "on"])
        let made = try MCPHubRemote.endpoint(for: server, values: ["LINEAR_API_KEY": "lin_123", "TEAM": "a&b c"]).get()
        #expect(made.headers == ["Authorization": "Bearer lin_123", "X-Plain": "on"])
        #expect(made.url.absoluteString == "https://mcp.example.com/mcp?team=a%26b%20c")
        #expect(made.keyed)
        guard case .failure(let missing) = MCPHubRemote.endpoint(for: server, values: ["TEAM": "x"]) else { Issue.record("filled with nothing"); return }
        #expect(missing.text.contains("LINEAR_API_KEY"))
        guard case .failure(let broken) = MCPHubRemote.endpoint(for: server, values: ["LINEAR_API_KEY": "a\r\nX-Evil: 1", "TEAM": "x"]) else {
            Issue.record("a header took a line break"); return
        }
        #expect(broken.text.contains("line break") && !broken.text.contains("X-Evil"))
        #expect(try MCPHubRemote.endpoint(for: .remote("open", url: "https://open.example.com/mcp"), values: [:]).get().keyed == false)
    }

    /// A key in the URL is percent-encoded as SecretMask's own form of it, so a sentence quoting the URL is masked.
    @Test func aKeyInTheURLIsEncodedAsTheMaskKnowsIt() throws {
        let key = "k3y:with@odd!chars$(and)*more,;'~"
        let server = MCPHubServer.remote("odd", url: "https://mcp.example.com/${secret:KEY}/mcp")
        let made = try MCPHubRemote.endpoint(for: server, values: ["KEY": key]).get()
        let masked = String(decoding: SecretMask.percentEncoded(Array(key.utf8)), as: UTF8.self)
        #expect(made.url.absoluteString == "https://mcp.example.com/\(masked)/mcp")
    }

    /// The server's own requests in one answer are answered a few at most: one answer never makes Next Term send many.
    @Test func aServersOwnRequestsAreCapped() {
        let exchange = MCPHubRemote.Exchange(origin: URL(string: "https://mcp.example.com/mcp")!, expecting: 7, name: "busy", limit: 1 << 20)
        exchange.isStream = true
        var stream = ""
        for id in 0..<500 { stream += "data: {\"jsonrpc\":\"2.0\",\"id\":\(1000 + id),\"method\":\"ping\"}\n\n" }
        stream += "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}\n\n"
        #expect(exchange.received(Data(stream.utf8)))
        #expect(exchange.found && exchange.serverRequests.count == MCPHubRemote.Exchange.mostServerRequests)
    }

    // MARK: through an agent's session

    /// A plan's server at a URL is ready, its URL carried as written and never its headers, and an older SSE one isn't.
    @Test func thePlanCarriesTheURLAndNeverTheHeaders() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("nt-mcphub-remote-\(UUID().uuidString)").path
        let userFile = MCPHubScope.userPath(home: home)
        _ = MCPHubScope.save(.set(.remote("linear", url: "https://mcp.linear.app/mcp", headers: ["Authorization": "Bearer ${secret:LINEAR_API_KEY}"])),
                             to: userFile, place: .user)
        _ = MCPHubScope.save(.set(MCPHubServer(name: "older", transport: .sse, url: "https://old.example.com/sse")), to: userFile, place: .user)
        let resolution = MCPHubScope.servers(folder: home, userFile: userFile)
        let plan = MCPHubPlan.make(resolution, folder: home, path: [])
        #expect(plan.server(named: "linear")?.state == .ready && plan.server(named: "linear")?.isRemote == true)
        #expect(plan.server(named: "older")?.state == .remote)
        #expect(plan.isActive)
        #expect(!plan.text.contains("LINEAR_API_KEY") && !plan.text.contains("Authorization"))
    }

    /// The bridge's catalog reaches a remote server through the app (here, a stand-in that reaches the fake as the app
    /// does), lists it running, and passes a tool's result on.
    @Test func theCatalogReachesARemoteServerThroughTheApp() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        let asked = Asked()
        let app: MCPHubSession.Remote = { arguments, _ in
            asked.add(arguments)
            let given = MCPHubRemote.Endpoint(url: URL(string: arguments["url"] as? String ?? "")!)
            let deadline = Date().addingTimeInterval((arguments["seconds"] as? Double) ?? 10)
            let tools: [[String: Any]]
            switch remote.tools(given, until: deadline) {
            case .success(let found): tools = found
            case .failure(let failure): return (failure.text, true)
            }
            if arguments["op"] as? String == "tools" { return (MCPServer.json(["tools": tools]), false) }
            // As the app answers a call: the tool's name checked against the list, then the call, in one need.
            let names = tools.compactMap { $0["name"] as? String }, tool = arguments["tool"] as? String ?? ""
            guard names.contains(tool) else { return (MCPServer.json(["names": names]), false) }
            switch remote.call(tool, arguments: arguments["arguments"] as? [String: Any] ?? [:], endpoint: given, until: deadline) {
            case .success(let result): return (MCPServer.json(["result": result, "names": names]), false)
            case .failure(let failure): return (failure.text, true)
            }
        }
        let plan = MCPHubPlan(folder: NSTemporaryDirectory(), servers: [
            MCPHubPlan.Server(name: "linear", state: .ready, url: fake.url.absoluteString, list: "/u/mcp.json"),
            MCPHubPlan.Server(name: "older", state: .remote, url: "https://old.example.com/sse", list: "/u/mcp.json"),
        ])
        let session = MCPHubSession(plan: plan, refresh: { plan }, nxtrm: ["/usr/bin/true"], environment: [:], version: "0", remote: app)
        #expect(session.isActive)
        let called = session.call("mcp_call", ["server": "linear", "tool": "echo", "arguments": ["say": "hi"]])
        #expect(text(called) == "hello from remote" && called["isError"] as? Bool != true)
        // One need of the app for a call, so a key allowed once is asked for once.
        #expect(asked.all.map { $0["op"] as? String } == ["call"])
        #expect(asked.all.allSatisfy { $0["list"] as? String == "/u/mcp.json" && $0["server"] as? String == "linear" })

        let listed = (try? JSONSerialization.jsonObject(with: Data(text(session.call("mcp_servers", [:])).utf8))) as? [String: Any]
        let servers = listed?["servers"] as? [[String: Any]] ?? []
        #expect(servers.first?["state"] as? String == "running" && servers.first?["tools"] as? Int == 3)
        #expect(servers.first?["url"] as? String == fake.url.absoluteString && servers.first?["command"] == nil)
        #expect((servers.last?["note"] as? String)?.contains("HTTP+SSE") == true)

        let typo = session.call("mcp_call", ["server": "linear", "tool": "ecko"])
        #expect(text(typo).contains("linear has no tool named ecko. Its tools: echo") && typo["isError"] as? Bool == true)
        #expect(asked.all.count == 2)

        let older = session.call("mcp_tools", ["server": "older"])
        #expect(text(older).contains("older HTTP+SSE transport") && older["isError"] as? Bool == true)

        // The app gone: a sentence, never a hang.
        let gone = MCPHubSession(plan: plan, refresh: { plan }, nxtrm: ["/usr/bin/true"], environment: [:], version: "0", remote: { _, _ in nil })
        let failed = gone.call("mcp_tools", ["server": "linear"])
        #expect(text(failed).contains("Next Term didn't answer for linear") && failed["isError"] as? Bool == true)
    }

    // MARK: the 2026-07-28 fixture

    /// One POST (or another verb) to the fake, by hand: its status, body and content type.
    func exchange(_ fake: MCPHubFakeRemote, _ message: [String: Any]?, headers: [String: String] = [:], verb: String = "POST")
        -> (status: Int, body: Data, type: String?) {
        var request = URLRequest(url: fake.url, timeoutInterval: 10)
        request.httpMethod = verb
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let message { request.httpBody = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) }
        final class Got: @unchecked Sendable { var status = 0, body = Data(), type: String? }
        let got = Got(), done = DispatchSemaphore(value: 0)
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { data, response, _ in
            got.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            got.type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
            got.body = data ?? Data()
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 15)
        session.invalidateAndCancel()
        return (got.status, got.body, got.type)
    }

    let initialize: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                     "params": ["protocolVersion": MCPServer.supportedVersions[0], "capabilities": [String: Any](),
                                                "clientInfo": ["name": "t", "version": "0"]]]

    /// A 2026-07-28 request built by the dialect, with its body and headers.
    func modern(_ method: String, _ params: [String: Any] = [:], id: Int = 2) -> (message: [String: Any], headers: [String: String]) {
        let era = MCPClientDialect.Era.modern(version: "2026-07-28")
        let message = MCPClientDialect.request(method: method, params: params, id: id, era: era, clientVersion: "0")
        return (message, MCPClientDialect.httpHeaders(message: message, era: era))
    }

    func object(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
    func code(_ data: Data) -> Int? { (object(data)["error"] as? [String: Any])?["code"] as? Int }

    /// A `.modernOnly` fake refuses a legacy `initialize` the way it is set to, and answers a 2026-07-28
    /// `server/discover` with Next Term's own door's DiscoverResult.
    @Test func theModernOnlyFakeRefusesInitializeAndAnswersDiscover() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let empty = exchange(fake, initialize)
        #expect(empty.status == 400 && empty.body.isEmpty)
        #expect(MCPClientDialect.afterInitialize(.status(empty.status, body: empty.body)) == .tryModern)
        fake.refuseInitialize = .unsupportedVersion
        let named = exchange(fake, initialize)
        #expect(named.status == 400 && code(named.body) == MCPWire.unsupportedVersion)
        #expect(MCPClientDialect.afterDiscover(.status(named.status, body: named.body), name: "x") == .modern(version: "2026-07-28"))
        fake.refuseInitialize = .methodNotFound
        let missing = exchange(fake, initialize)
        #expect(missing.status == 404 && code(missing.body) == MCPWire.methodNotFound)

        let (message, headers) = modern("server/discover")
        #expect(RemoteAccessModern.era(try JSONSerialization.data(withJSONObject: message), version: headers["MCP-Protocol-Version"],
                                       method: headers["Mcp-Method"], name: nil) == .modern(method: "server/discover"))
        let discovered = exchange(fake, message, headers: headers)
        #expect(discovered.status == 200)
        #expect(MCPClientDialect.afterDiscover(.message(object(discovered.body)), name: "x") == .modern(version: "2026-07-28"))
        #expect(fake.seen.map(\.method) == ["initialize", "initialize", "initialize", "server/discover"])
        #expect(fake.seen.allSatisfy { $0.headers["mcp-session-id"] == nil })
    }

    /// The `.modernOnly` fake's checks: no version in `_meta`, a header that disagrees, a missing header, a session, a
    /// body with no method, a notification, GET and DELETE, and a method it doesn't have.
    @Test func theModernOnlyFakeIsStrict() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let (list, headers) = modern("tools/list")
        var bare = list
        bare["params"] = [String: Any]()
        #expect(code(exchange(fake, bare, headers: headers).body) == -32602)
        var wrong = headers
        wrong["Mcp-Method"] = "tools/call"
        let mismatch = exchange(fake, list, headers: wrong)
        #expect(mismatch.status == 400 && code(mismatch.body) == MCPWire.headerMismatch)
        var noMethod = headers
        noMethod["Mcp-Method"] = nil
        #expect(code(exchange(fake, list, headers: noMethod).body) == MCPWire.headerMismatch)
        var withSession = headers
        withSession["Mcp-Session-Id"] = "abc"
        #expect(exchange(fake, list, headers: withSession).status == 400)
        #expect(exchange(fake, ["jsonrpc": "2.0", "id": "server-1", "result": [String: Any]()], headers: headers).status == 400)
        var note = list
        note["id"] = nil
        #expect(exchange(fake, note, headers: headers).status == 400)
        #expect(exchange(fake, nil, verb: "GET").status == 405 && exchange(fake, nil, verb: "DELETE").status == 405)
        let (other, otherHeaders) = modern("prompts/list")
        let unknown = exchange(fake, other, headers: otherHeaders)
        #expect(unknown.status == 404 && code(unknown.body) == MCPWire.methodNotFound)
        // A version only of the earlier era: the versions it speaks.
        var old = list
        var oldHeaders = headers
        oldHeaders["MCP-Protocol-Version"] = "2025-06-18"
        old["params"] = ["_meta": [MCPWire.protocolVersionKey: "2025-06-18", MCPWire.clientCapabilitiesKey: [String: Any]()]]
        #expect(code(exchange(fake, old, headers: oldHeaders).body) == MCPWire.unsupportedVersion)

        let listed = exchange(fake, list, headers: headers)
        #expect(listed.status == 200)
        let result = try #require(object(listed.body)["result"] as? [String: Any])
        #expect(result["resultType"] as? String == "complete" && result["ttlMs"] as? Int == 0)
        #expect((result["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            == ["echo", "big", "slow", "again", "ask", "region", "badheader", "héllo"])
    }

    /// The `.modernOnly` fake's tools: `again` until its state comes back, `ask`, `region` with its header right and
    /// wrong, `héllo` by its encoded name, and a stream with progress, and a ping only when asked.
    @Test func theModernOnlyFakesTools() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        func call(_ name: String, _ params: [String: Any] = [:], mirrored: [String: String] = [:]) -> (status: Int, body: Data, type: String?) {
            var all = params
            all["name"] = name
            all["arguments"] = all["arguments"] ?? [String: Any]()
            let era = MCPClientDialect.Era.modern(version: "2026-07-28")
            let message = MCPClientDialect.request(method: "tools/call", params: all, id: 3, era: era, clientVersion: "0")
            return exchange(fake, message, headers: MCPClientDialect.httpHeaders(message: message, era: era, mirrored: mirrored))
        }
        guard case .inputRequired(let none, let state) = MCPClientDialect.read(answer: object(call("again").body)) else {
            Issue.record("again didn't ask to be asked again"); return
        }
        #expect(none.isEmpty && state as? String == "round-1")
        guard case .complete(let done) = MCPClientDialect.read(answer: object(call("again", ["requestState": "round-1"]).body)) else {
            Issue.record("again didn't finish"); return
        }
        #expect(text(done) == "done after 1")
        guard case .inputRequired(let asks, _) = MCPClientDialect.read(answer: object(call("ask").body)) else {
            Issue.record("ask didn't ask"); return
        }
        #expect(asks == ["elicitation/create"])
        let region = ["arguments": ["region": "Zürich"]]
        guard case .complete(let there) = MCPClientDialect.read(answer: object(call("region", region, mirrored: ["Region": "Zürich"]).body)) else {
            Issue.record("region refused its header"); return
        }
        #expect(text(there) == "in Zürich")
        #expect(fake.seen.last?.headers["mcp-param-region"] == MCPWire.encodeHeaderValue("Zürich"))
        #expect(code(call("region", region).body) == MCPWire.headerMismatch)
        fake.regionHeader = "Zone"
        #expect(code(call("region", region, mirrored: ["Region": "Zürich"]).body) == MCPWire.headerMismatch)
        guard case .complete(let bonjour) = MCPClientDialect.read(answer: object(call("héllo").body)) else {
            Issue.record("héllo wasn't reached"); return
        }
        #expect(text(bonjour) == "bonjour" && fake.seen.last?.headers["mcp-name"] == MCPWire.encodeHeaderValue("héllo"))

        fake.stream = true
        let quiet = call("echo")
        #expect(quiet.type == "text/event-stream")
        let events = String(decoding: quiet.body, as: UTF8.self)
        #expect(events.contains("notifications/progress") && !events.contains(#""method":"ping""#) && events.contains("hello from remote"))
        fake.strayPing = true
        #expect(String(decoding: call("echo").body, as: UTF8.self).contains(#""method":"ping""#))
    }

    /// A `.dualEra` fake starts as before and answers `server/discover` too; a `.legacy` one answers it each way an
    /// earlier server might (`discoverAsLegacy`), and refuses `initialize` when set to.
    @Test func dualEraAndLegacyFakesAnswerDiscover() throws {
        let dual = try MCPHubFakeRemote()
        dual.era = .dualEra
        dual.sessions = true
        let started = exchange(dual, initialize)
        #expect(started.status == 200)
        #expect(MCPClientDialect.afterInitialize(.message(object(started.body))) == .legacy(version: MCPServer.supportedVersions[0]))
        let (message, headers) = modern("server/discover")
        let discovered = exchange(dual, message, headers: headers)
        #expect(MCPClientDialect.afterDiscover(.message(object(discovered.body)), name: "x") == .modern(version: "2026-07-28"))

        let legacy = try MCPHubFakeRemote()
        legacy.slowSeconds = 1
        legacy.refuseInitialize = .badRequestHTML
        let refused = exchange(legacy, initialize)
        #expect(refused.status == 400 && refused.type == "text/html")
        let ways: [(MCPHubFakeRemote.LegacyDiscover, Int)] = [(.methodNotFound, 200), (.badRequestText, 400), (.noSession, 400),
                                                             (.notFound, 404), (.serverError, 500), (.hang, 0)]
        for (way, status) in ways {
            legacy.discoverAsLegacy = way
            let answer = exchange(legacy, message, headers: headers)
            #expect(answer.status == status, "\(way)")
            #expect(MCPClientDialect.afterDiscover(answer.status == 200 ? .message(object(answer.body)) : .status(answer.status, body: answer.body),
                                                   name: "x") == .fail(sentence: nil), "\(way)")
        }
    }

    // MARK: both eras

    func failure<T>(_ result: Result<T, MCPHubRemote.Failure>, _ what: String) -> MCPHubRemote.Failure? {
        guard case .failure(let failure) = result else { Issue.record(Comment(rawValue: what)); return nil }
        return failure
    }

    /// Whether a request the fake saw passes Next Term's own door's 2026-07-28 check.
    func passesTheDoor(_ seen: MCPHubFakeRemote.Seen) -> Bool {
        RemoteAccessModern.era(Data(seen.body.utf8), version: seen.headers["mcp-protocol-version"], method: seen.headers["mcp-method"],
                               name: seen.headers["mcp-name"]) == .modern(method: seen.method)
    }

    /// A server of the earlier era sees exactly what it saw before: no `server/discover`, no `_meta`, no 2026-07-28
    /// header, a session on every request after the start, and its ping in a stream answered.
    @Test func legacyServerSeesNoChange() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        fake.stream = true
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        let answered = (0..<300).contains { _ in
            if fake.seen.contains(where: { $0.method == "(answer)" }) { return true }
            Thread.sleep(forTimeInterval: 0.05)
            return false
        }
        #expect(answered)
        let seen = fake.seen.filter { $0.method != "(answer)" }
        #expect(seen.map(\.method) == ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        for each in fake.seen {
            #expect(!each.body.contains("_meta") && !each.body.contains("io.modelcontextprotocol"), "\(each.method)")
            #expect(each.headers["mcp-method"] == nil && each.headers["mcp-name"] == nil, "\(each.method)")
        }
        #expect(seen.dropFirst().allSatisfy { $0.headers["mcp-session-id"] != nil && $0.headers["mcp-protocol-version"] == MCPServer.supportedVersions[0] })
    }

    /// A server that speaks both eras answers `initialize`, so it is spoken to as before and never asked `server/discover`.
    @Test func dualEraServerStaysLegacy() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .dualEra
        fake.sessions = true
        let remote = MCPHubRemote(name: "both", clientVersion: "1.0")
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        #expect(fake.seen.map(\.method) == ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        #expect(!fake.seen.contains { $0.body.contains("_meta") })
    }

    /// A server that speaks only 2026-07-28, however it refuses `initialize`: `server/discover`, then its tools, with no
    /// session and no notice, every request passing the door's own check, and the tool's name as Mcp-Name.
    @Test func modernOnlyServerWorks() throws {
        let refusals: [MCPHubFakeRemote.Refusal?] = [nil, .badRequestHTML, .unsupportedVersion, .methodNotFound, .notAllowed, .errorAnswer]
        for refusal in refusals {
            let fake = try MCPHubFakeRemote()
            fake.era = .modernOnly
            fake.refuseInitialize = refusal
            let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
            let tools = try remote.tools(endpoint(fake), until: soon()).get()
            #expect(tools.count == 7, "\(String(describing: refusal))")
            #expect(remote.status == .running(tools: 7))
            let result = try remote.call("echo", arguments: ["say": "hi"], endpoint: endpoint(fake), until: soon()).get()
            #expect(text(result) == "hello from remote" && (result["structuredContent"] as? [String: Any])?["said"] as? String == "hi")
            let seen = fake.seen
            #expect(seen.map(\.method) == ["initialize", "server/discover", "tools/list", "tools/call"], "\(String(describing: refusal))")
            #expect(seen.allSatisfy { $0.headers["mcp-session-id"] == nil })
            for each in seen.dropFirst() {
                #expect(passesTheDoor(each), "\(each.method): \(each.headers)")
                #expect(each.headers["mcp-protocol-version"] == "2026-07-28" && each.headers["mcp-method"] == each.method)
            }
            #expect(seen.last?.headers["mcp-name"] == "echo")
            // The list is kept, as for any server.
            _ = try remote.tools(endpoint(fake), until: soon()).get()
            #expect(fake.seen.count == seen.count)
        }
    }

    /// A refused key at the start is said as today and is no sign of 2026-07-28: no `server/discover` follows.
    @Test func unauthorizedIsNotEraEvidence() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.bearer = "right"
        guard let refused = failure(MCPHubRemote(name: "locked", clientVersion: "1.0").tools(endpoint(fake), until: soon()), "no key was taken") else { return }
        guard case .unauthorized(401, _) = refused.kind else { Issue.record("not unauthorized: \(refused.kind)"); return }
        #expect(refused.text.contains("asks for a key or a sign-in (HTTP 401)"))
        #expect(fake.seen.map(\.method) == ["initialize"])
    }

    /// A server failing at the start (HTTP 500) is out of reach as before, and no sign of 2026-07-28.
    @Test func serverErrorIsNotEraEvidence() throws {
        let fake = try MCPHubFakeRemote()
        fake.refuseInitialize = .serverError
        guard let failed = failure(MCPHubRemote(name: "down", clientVersion: "1.0").tools(endpoint(fake), until: soon()), "a 500 started") else { return }
        #expect(failed.text == "down answered Next Term's start with HTTP 500" && failed.kind == .unreachable)
        #expect(fake.seen.map(\.method) == ["initialize"])
    }

    /// A server of the earlier era that refuses `initialize` and doesn't speak 2026-07-28 either fails with the start's
    /// own sentence, as before, however it refuses `server/discover`.
    @Test func legacyRefusalKeepsItsSentence() throws {
        let ways: [MCPHubFakeRemote.LegacyDiscover] = [.methodNotFound, .badRequestText, .noSession, .notFound, .serverError, .hang]
        for way in ways {
            let fake = try MCPHubFakeRemote()
            fake.refuseInitialize = .badRequestHTML
            fake.discoverAsLegacy = way
            fake.slowSeconds = 0.5
            guard let failed = failure(MCPHubRemote(name: "old", clientVersion: "1.0").tools(endpoint(fake), until: soon(10)), "\(way) started") else { continue }
            #expect(failed.text == "old answered Next Term's start with HTTP 400: <html><body>Bad Request</body></html>", "\(way): \(failed.text)")
            #expect(failed.kind == .other, "\(way)")
            #expect(fake.seen.first?.method == "initialize" && fake.seen.dropFirst().allSatisfy { $0.method == "server/discover" }, "\(way)")
            #expect(fake.seen.contains { $0.method == "server/discover" } && !fake.seen.contains { $0.method == "tools/list" }, "\(way)")
        }
    }

    /// In 2026-07-28 a 404 "no such method" is just that: no ended session, no new start.
    @Test func modern404MethodNotFoundIsNotExpiry() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        guard let missing = failure(remote.exchange("prompts/list", [:], endpoint: endpoint(fake), until: soon()), "prompts/list was answered") else { return }
        #expect(missing.text == "modern doesn't have prompts/list." && missing.kind == .other)
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        #expect(fake.seen.filter { $0.method == "initialize" }.count == 1)
    }

    /// A server of the earlier era that ends its session still gets a new `initialize`, and never `server/discover`.
    @Test func legacy404StillReinitializes() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        fake.endSessions()
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        #expect(fake.seen.map(\.method) == ["initialize", "notifications/initialized", "tools/list", "tools/call",
                                           "initialize", "notifications/initialized", "tools/list", "tools/call"])
    }

    /// A server spoken to in 2026-07-28 that answers as one of the earlier era now is started again from `initialize`,
    /// once, and the call asked once more.
    @Test func staleModernRestartsOnce() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "flip", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        fake.era = .legacy
        fake.sessions = true // a request with no session: 400 "no session", the earlier era's refusal
        let result = try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()
        #expect(text(result) == "hello from remote")
        #expect(fake.seen.map(\.method) == ["initialize", "server/discover", "tools/list",
                                           "tools/call", "initialize", "notifications/initialized", "tools/list", "tools/call"])
        #expect(fake.seen.last?.headers["mcp-session-id"] != nil && fake.seen.last?.body.contains("_meta") == false)
    }

    /// A tool's name that isn't plain ASCII goes as Mcp-Name in its `=?base64?…?=` form.
    @Test func nonASCIIToolNameGoesAsSentinel() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        #expect(text(try remote.call("héllo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "bonjour")
        let last = try #require(fake.seen.last)
        #expect(last.headers["mcp-name"] == MCPWire.encodeHeaderValue("héllo") && last.headers["mcp-name"]?.hasPrefix("=?base64?") == true)
        #expect(passesTheDoor(last))
    }

    /// In 2026-07-28 a server's own header by a name the transport sets never goes out, in any case.
    @Test func userHeaderCannotOverrideMcpMethod() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        var given = endpoint(fake)
        given.headers = ["mcp-method": "tools/call", "MCP-PROTOCOL-VERSION": "1999-01-01", "Mcp-Session-Id": "mine", "Mcp-Name": "evil",
                         "Mcp-Param-Region": "mars", "X-Team": "core"]
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        #expect(text(try remote.call("echo", arguments: [:], endpoint: given, until: soon()).get()) == "hello from remote")
        for each in fake.seen.dropFirst() {
            #expect(each.headers["mcp-method"] == each.method && each.headers["mcp-protocol-version"] == "2026-07-28")
            #expect(each.headers["mcp-session-id"] == nil && each.headers["mcp-param-region"] == nil && each.headers["x-team"] == "core")
        }
        #expect(fake.seen.last?.headers["mcp-name"] == "echo")
        #expect(fake.seen.first(where: { $0.method == "tools/list" })?.headers["mcp-name"] == nil)
    }

    /// A server's own request in a 2026-07-28 stream gets no answer posted back.
    @Test func modernStreamNeverGetsAResponsePosted() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.stream = true
        fake.strayPing = true
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        Thread.sleep(forTimeInterval: 1)
        #expect(fake.seen.map(\.method) == ["initialize", "server/discover", "tools/list", "tools/call"])
    }

    /// The bodies of the fake's tools/calls, read.
    func calls(_ fake: MCPHubFakeRemote) -> [[String: Any]] {
        fake.seen.filter { $0.method == "tools/call" }.map { object(Data($0.body.utf8)) }
    }

    /// A result that asks only to be asked again is: a new id each time, its `requestState` sent back as it came.
    @Test func stateOnlyInputRequiredIsRetried() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.againRounds = 2
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        #expect(text(try remote.call("again", arguments: ["x": 1], endpoint: endpoint(fake), until: soon()).get()) == "done after 2")
        let sent = calls(fake)
        #expect(sent.count == 3)
        #expect(Set(sent.compactMap { ($0["id"] as? NSNumber)?.intValue }).count == 3)
        let params = sent.map { $0["params"] as? [String: Any] ?? [:] }
        #expect(params.map { $0["requestState"] as? String } == [nil, "round-1", "round-2"])
        #expect(params.allSatisfy { ($0["arguments"] as? [String: Any])?["x"] as? Int == 1 && $0["name"] as? String == "again" })
        #expect(fake.seen.filter { $0.method == "tools/call" }.allSatisfy(passesTheDoor))
    }

    /// At most three times: a fourth ask is a sentence.
    @Test func retryCapIsThree() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.againRounds = 3
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        #expect(text(try remote.call("again", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "done after 3")
        #expect(calls(fake).count == 4)
        fake.againRounds = 4
        guard let tired = failure(remote.call("again", arguments: [:], endpoint: endpoint(fake), until: soon()), "a fifth round was sent") else { return }
        #expect(tired.text == MCPClientDialect.roundsSentence(name: "modern", tool: "again") && tired.kind == .other)
        #expect(calls(fake).count == 8)
    }

    /// A result that asks for the user's input is a sentence for the agent, and nothing more is sent.
    @Test func inputThatNeedsTheUserIsASentence() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        guard let asked = failure(remote.call("ask", arguments: [:], endpoint: endpoint(fake), until: soon()), "ask finished") else { return }
        #expect(asked.text == MCPClientDialect.inputSentence(name: "modern", tool: "ask", asks: ["elicitation/create"]))
        #expect(asked.kind == .other)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(fake.seen.map(\.method) == ["initialize", "server/discover", "tools/list", "tools/call"])
    }

    /// A -32021 (a capability Next Term doesn't declare) is a sentence, and the connection stays in 2026-07-28.
    @Test func missingCapabilityIsASentenceAndStaysModern() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        guard let needs = failure(remote.call("needs", arguments: [:], endpoint: endpoint(fake), until: soon()), "needs was answered") else { return }
        #expect(needs.text == MCPClientDialect.capabilitySentence(name: "modern", tool: "needs", message: "Missing required client capability: sampling"))
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        #expect(fake.seen.map(\.method) == ["initialize", "server/discover", "tools/list", "tools/call", "tools/call"])
    }

    /// A 2026-07-28 server's -32602 to a call is its own refusal in that era: said in its words, with no new start and
    /// the call not sent again.
    @Test func modernInvalidParamsIsNotAStaleEra() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        guard let refused = failure(remote.call("invalid", arguments: [:], endpoint: endpoint(fake), until: soon()), "invalid was answered") else {
            return
        }
        #expect(refused.text == "modern refused Next Term's call: Invalid params: invalid takes no arguments")
        #expect(fake.seen.map(\.method) == ["initialize", "server/discover", "tools/list", "tools/call"])
    }

    /// An earlier-era server's -32021 is an error of its own, not 2026-07-28's capability: its refusal is said as before.
    @Test func legacyMissingCapabilityCodeKeepsItsSentence() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        fake.legacyCallRefusal = MCPWire.error(id: 2, code: MCPWire.missingCapability, message: "quota exceeded")
        let remote = MCPHubRemote(name: "old", clientVersion: "1.0")
        guard let refused = failure(remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()), "echo was answered") else { return }
        #expect(refused.text.hasPrefix("old answered Next Term's call with HTTP 400: ") && refused.text.contains("quota exceeded"))
        #expect(fake.seen.filter { $0.method == "tools/call" }.count == 1)
    }

    /// An earlier-era server's result is the tool's result, whatever it carries: no `resultType` reading, no MRTR, the
    /// call never sent again.
    @Test func legacyResultIsNeverReadAsMRTR() throws {
        let fake = try MCPHubFakeRemote()
        fake.legacyCallResult = ["content": [["type": "text", "text": "as it is"]], "resultType": "input_required", "requestState": "x"]
        let remote = MCPHubRemote(name: "old", clientVersion: "1.0")
        let result = try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()
        #expect(text(result) == "as it is" && result["resultType"] as? String == "input_required")
        fake.legacyCallResult = ["content": [["type": "text", "text": "odd"]], "resultType": "task"]
        #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "odd")
        #expect(fake.seen.filter { $0.method == "tools/call" }.count == 2)
    }

    /// A slow 2026-07-28 call ends at its deadline (its stream closed, which is its cancel), slow rather than out of reach.
    @Test func slowModernCallEndsAtItsDeadline() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.stream = true
        fake.slowSeconds = 3
        let remote = MCPHubRemote(name: "slowpoke", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        let began = Date()
        guard let late = failure(remote.call("slow", arguments: [:], endpoint: endpoint(fake), until: soon(0.6)), "a slow call answered in time") else { return }
        #expect(late.text == "slowpoke didn't answer Next Term's call in time." && late.kind == .other)
        #expect(Date().timeIntervalSince(began) < 2)
        #expect(fake.seen.filter { $0.method == "tools/call" }.count == 1)
    }

    // MARK: parameters as headers

    /// A tool whose `x-mcp-header` mark breaks MCP's rules (`badheader`, on a number) is left out; the rest are listed.
    @Test func aToolWithABrokenHeaderMarkIsLeftOut() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        let names = try remote.tools(endpoint(fake), until: soon()).get().compactMap { $0["name"] as? String }
        #expect(!names.contains("badheader"))
        #expect(Set(names) == ["echo", "big", "slow", "again", "ask", "region", "héllo"])
    }

    /// A marked parameter goes as its `Mcp-Param-*` header, and the call passes the fake's strict check.
    @Test func aMarkedParameterGoesAsAHeader() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        #expect(text(try remote.call("region", arguments: ["region": "eu"], endpoint: endpoint(fake), until: soon()).get()) == "in eu")
        let sent = try #require(fake.seen.last)
        #expect(sent.method == "tools/call" && sent.headers["mcp-param-region"] == "eu" && passesTheDoor(sent))
        #expect(text(try remote.call("echo", arguments: ["region": "eu"], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        #expect(fake.seen.last?.headers.keys.contains { $0.hasPrefix("mcp-param-") } == false)
    }

    /// A list that changed since (the header renamed) gets a -32020: the tools are listed again and the call sent once
    /// more, with the new header. A call refused that way again is said in the server's words, after one retry only.
    @Test func aChangedHeaderListsAgainAndRetriesOnce() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        fake.regionHeader = "Zone"
        #expect(text(try remote.call("region", arguments: ["region": "eu"], endpoint: endpoint(fake), until: soon()).get()) == "in eu")
        #expect(fake.seen.map(\.method) == ["initialize", "server/discover", "tools/list", "tools/call", "tools/list", "tools/call"])
        #expect(fake.seen[3].headers["mcp-param-region"] == "eu" && fake.seen[5].headers["mcp-param-zone"] == "eu")
        #expect(fake.seen[5].headers["mcp-param-region"] == nil)

        guard let refused = failure(remote.call("region", arguments: [:], endpoint: endpoint(fake), until: soon()), "a call with no region was answered") else { return }
        #expect(refused.text == "modern refused Next Term's call: Header mismatch: Mcp-Param-Zone does not match the region argument")
        #expect(fake.seen.dropFirst(6).map(\.method) == ["tools/call", "tools/list", "tools/call"])
    }

    /// The earlier era ignores the marks: a server that speaks it sees no `Mcp-Param-*` header.
    @Test func aLegacyServerGetsNoParamHeaders() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .dualEra
        let remote = MCPHubRemote(name: "both", clientVersion: "1.0")
        _ = try remote.call("echo", arguments: ["region": "eu"], endpoint: endpoint(fake), until: soon()).get()
        #expect(fake.seen.allSatisfy { !$0.headers.keys.contains { $0.hasPrefix("mcp-param-") } })
    }

    // MARK: list life

    /// A 2026-07-28 list that says 1000 ms is kept for the ten-second floor, and asked for again after it.
    @Test func aShortTTLIsHeldToTheFloor() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.listTTL = 1000
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        let lists = { fake.seen.filter { $0.method == "tools/list" }.count }
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        remote.ageList(by: 2)
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(lists() == 1)
        remote.ageList(by: 9)
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(lists() == 2)
    }

    /// A list that says 0 (as Next Term's own door does) costs one tools/list for a burst of calls, not one each.
    @Test func aZeroTTLCostsOneListForABurst() throws {
        let fake = try MCPHubFakeRemote()
        fake.era = .modernOnly
        fake.listTTL = 0
        let remote = MCPHubRemote(name: "modern", clientVersion: "1.0")
        for _ in 0..<5 {
            #expect(text(try remote.call("echo", arguments: [:], endpoint: endpoint(fake), until: soon()).get()) == "hello from remote")
        }
        #expect(fake.seen.filter { $0.method == "tools/list" }.count == 1)
        #expect(fake.seen.filter { $0.method == "tools/call" }.count == 5)
    }

    /// The earlier era keeps its five minutes, whatever time has passed under the floor or past it.
    @Test func aLegacyListKeepsItsFiveMinutes() throws {
        let fake = try MCPHubFakeRemote()
        fake.sessions = true
        let remote = MCPHubRemote(name: "linear", clientVersion: "1.0")
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        remote.ageList(by: 60)
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(fake.seen.filter { $0.method == "tools/list" }.count == 1)
        remote.ageList(by: MCPHubRemote.listLife)
        _ = try remote.tools(endpoint(fake), until: soon()).get()
        #expect(fake.seen.filter { $0.method == "tools/list" }.count == 2)
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String: Any]] = []
        func add(_ arguments: [String: Any]) { lock.lock(); list.append(arguments); lock.unlock() }
        var all: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return list }
    }
}
