import Foundation
import Testing
@testable import NextTermCore

/// The tunnel's supervision (U10), all pure: what each check, exit and tick reports to the status reducer and when
/// the child restarts; the child's output kept with the token masked; the watchdog's arguments; and what Test
/// Connection says.
@Suite struct RemoteAccessTunnelWatchTests {
    typealias Watch = RemoteAccessTunnelWatch
    typealias Config = RemoteAccessTunnelConfig
    typealias Output = RemoteAccessTunnelWatch.Output

    static let host = "mcp.example.com"
    static let port = 41234
    static let tailnetHost = "mac.tailnet-0000.ts.net"
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: helpers

    func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    func json(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
    }

    /// `/config` with these rules, then the 404 catch-all.
    func config(_ rules: [[String: Any]], version: Int = 3) -> Data {
        let all = rules + [["service": "http_status:404"]]
        return json(["version": version, "config": ["ingress": all]] as [String: Any])
    }

    func rule(_ host: String = host, _ service: String = "http://127.0.0.1:\(port)",
              origin: [String: Any] = [:]) -> [String: Any] {
        ["hostname": host, "service": service, "originRequest": origin]
    }

    /// cloudflared's own `/config` before the tunnel's routing arrives.
    var noRoutingYet: Data {
        json(["version": -1, "config": ["ingress": [["service": "http_status:503"]]]] as [String: Any])
    }

    var up: (status: Int, body: Data) { (200, json(["status": 200, "readyConnections": 4])) }
    var down: (status: Int, body: Data) { (503, json(["status": 503, "readyConnections": 0])) }

    func cloudflare(ready: (status: Int, body: Data)?, config: Data?) -> Watch.Check {
        .cloudflare(ready: ready, config: config)
    }

    /// A Funnel share in the foreground from this Mac's name to `target`.
    func share(_ target: String = "http://127.0.0.1:\(port)") -> Data {
        let key = "\(Self.tailnetHost):443"
        let session: [String: Any] = [
            "TCP": ["443": ["HTTPS": true]],
            "Web": [key: ["Handlers": ["/": ["Proxy": target]]]],
            "AllowFunnel": [key: true],
        ]
        return json(["Foreground": ["a1b2c3": session]])
    }

    func watch(_ kind: Config.Kind = .cloudflare, host: String? = host,
               limits: Watch.Limits = .standard) -> Watch {
        var watch = Watch(kind: kind, host: host, port: Self.port, limits: limits)
        _ = watch.started(at: Self.t0)
        return watch
    }

    // MARK: Cloudflare

    @Test func readyWithTheDoorsRouteReportsReady() {
        var watch = watch()
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(10)) == [
            .report(.ready(host: Self.host)),
        ])
        #expect(watch.downSince == nil)
        #expect(watch.attempt == 0)
        #expect(watch.warnings.isEmpty)
    }

    @Test func nothingAnsweringYetIsNotReady() {
        var watch = watch()
        #expect(watch.checked(cloudflare(ready: nil, config: nil), at: at(10)) == [.report(.notReady)])
        #expect(watch.checked(cloudflare(ready: down, config: config([rule()])), at: at(20)) == [.report(.notReady)])
        #expect(watch.downSince == Self.t0, "down since the child started")
    }

    /// AE8: the route pointed at port 22 stops it within one check.
    @Test func aRouteToPort22StopsAtTheNextCheck() {
        var watch = watch()
        _ = watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(10))
        let moved = config([rule(Self.host, "http://127.0.0.1:22")])
        let message = Config.RouteStop.wrongService.message(host: Self.host, port: Self.port)
        #expect(watch.checked(cloudflare(ready: up, config: moved), at: at(20)) == [.report(.routeChanged(message))])
        #expect(watch.finished)
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(30)) == [])
        #expect(watch.exited(at: at(31)) == [], "the stop ends the child; that is no reason to restart")
        #expect(watch.tick(at: at(9999)) == [])
    }

    @Test func aRouteStopCountsWhileNotReadyToo() {
        var watch = watch()
        let bastion = config([rule(Self.host, "bastion")])
        let message = Config.RouteStop.otherService.message(host: Self.host, port: Self.port)
        #expect(watch.checked(cloudflare(ready: down, config: bastion), at: at(10)) == [
            .report(.routeChanged(message)),
        ])
    }

    @Test func withNoSavedHostTheConfigsHostnameIsReported() {
        var watch = watch(host: nil)
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(10)) == [
            .report(.ready(host: Self.host)),
        ])
    }

    /// Another hostname is reported as such, so the reducer stops and offers to use it (U10).
    @Test func anotherHostnameIsReportedForTheReducerToStop() {
        var watch = watch()
        let other = config([rule("other.example.com")])
        #expect(watch.checked(cloudflare(ready: up, config: other), at: at(10)) == [
            .report(.ready(host: "other.example.com")),
        ])
    }

    /// Once the user confirms the hostname (or Funnel's is saved), the watch names it: a second hostname then says
    /// to keep only it, and a stop names it, as with a host saved before the start.
    @Test func theConfirmedHostIsNamedFromThenOn() {
        var watch = watch(host: nil)
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(10)) == [
            .report(.ready(host: Self.host)),
        ])
        watch.use(host: Self.host)
        #expect(watch.host == Self.host)
        let two = config([rule(), rule("other.example.com")])
        let message = Config.RouteStop.otherRule.message(host: Self.host, port: Self.port)
        #expect(watch.checked(cloudflare(ready: up, config: two), at: at(20)) == [.report(.routeChanged(message))])
        var moved = self.watch(host: nil)
        moved.use(host: Self.host)
        let port22 = config([rule(Self.host, "http://127.0.0.1:22")])
        let wrong = Config.RouteStop.wrongService.message(host: Self.host, port: Self.port)
        #expect(moved.checked(cloudflare(ready: up, config: port22), at: at(10)) == [.report(.routeChanged(wrong))])
    }

    @Test func noRouteAtAllNamesTheSavedHost() {
        var watch = watch()
        let message = Config.RouteStop.noRule.message(host: Self.host, port: Self.port)
        #expect(watch.checked(cloudflare(ready: up, config: config([])), at: at(10)) == [
            .report(.routeChanged(message)),
        ])
        var first = self.watch(host: nil)
        let reported = first.checked(cloudflare(ready: up, config: config([])), at: at(10))
        guard case .report(.routeChanged(let text))? = reported.first else {
            Issue.record("a stop")
            return
        }
        #expect(reported.count == 1)
        #expect(text.contains("http://127.0.0.1:\(Self.port)"))
    }

    /// 2026-10-11: a tunnel connected to Cloudflare whose routing hasn't come after 2 minutes stops.
    @Test func waitingForRoutingWhileConnectedFailsAfterTwoMinutes() {
        var watch = watch()
        #expect(watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(10)) == [.report(.notReady)])
        #expect(watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(129)) == [.report(.notReady)])
        #expect(watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(130)) == [
            .report(.tunnelFailed(Config.noRoutes)),
        ])
        #expect(watch.finished)
    }

    @Test func theRoutingWaitCountsOnlyWhileConnected() {
        var watch = watch()
        _ = watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(10))
        _ = watch.checked(cloudflare(ready: down, config: noRoutingYet), at: at(100))
        _ = watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(110))
        #expect(watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(229)) == [.report(.notReady)])
        #expect(watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(230)) == [
            .report(.tunnelFailed(Config.noRoutes)),
        ])
    }

    @Test func routingThatArrivesInTimeIsReady() {
        var watch = watch()
        _ = watch.checked(cloudflare(ready: up, config: noRoutingYet), at: at(10))
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(60)) == [
            .report(.ready(host: Self.host)),
        ])
        #expect(watch.waitingSince == nil)
    }

    @Test func aRoutesWarningsAreKept() {
        var watch = watch()
        let odd = config([rule(origin: ["unknownSetting": "x"])])
        #expect(watch.checked(cloudflare(ready: up, config: odd), at: at(10)) == [.report(.ready(host: Self.host))])
        #expect(watch.warnings == [.unknownSettings(["unknownSetting"])])
    }

    // MARK: restarts (R32)

    @Test func anExitRestartsAfterOneSecondThenTwoThenFour() {
        var watch = watch()
        #expect(watch.exited(at: at(5)) == [.report(.notReady), .restart(after: 1)])
        #expect(!watch.running)
        _ = watch.started(at: at(6))
        #expect(watch.exited(at: at(7)) == [.report(.notReady), .restart(after: 2)])
        _ = watch.started(at: at(9))
        #expect(watch.exited(at: at(10)) == [.report(.notReady), .restart(after: 4)])
        _ = watch.started(at: at(14))
        _ = watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(20))
        #expect(watch.exited(at: at(30)) == [.report(.notReady), .restart(after: 1)], "ready again starts over")
    }

    // MARK: refused by Cloudflare or Tailscale

    /// cloudflared's own lines, as it printed them for a malformed token and for a tunnel Cloudflare doesn't know
    /// (2026.10.7), and as users report them for a revoked one.
    static let refusedLines = [
        "Provided Tunnel token is not valid.",
        "2026-11-30T20:35:30Z ERR Register tunnel error from server side error=\"Failed to get tunnel\" connIndex=0 event=0 ip=198.41.192.37",
        "2026-11-30T20:35:30Z ERR failed to serve incoming request error=\"Failed to get tunnel\"",
        "2026-11-30T20:37:01Z ERR initial tunnel connection failed error=\"Failed to get tunnel\"",
        "2026-11-30T20:35:30Z ERR Register tunnel error from server side error=\"Unauthorized: Failed to get tunnel\" connIndex=0",
        "2026-11-30T20:35:30Z ERR Register tunnel error from server side error=\"Unauthorized\" connIndex=0",
    ]

    @Test func cloudflaredsRefusalLinesAreKnownAndOthersAreNot() {
        #expect(Config.cloudflaredRefusal(Self.refusedLines[0]) == .invalidToken)
        for line in Self.refusedLines.dropFirst() { #expect(Config.cloudflaredRefusal(line) == .refused, "\(line)") }
        let others = [
            "2026-11-30T20:35:29Z INF Tunnel connection curve preferences: [X25519MLKEM768] connIndex=0",
            "2026-11-30T20:35:30Z INF Retrying connection in up to 4s connIndex=0 event=0",
            "2026-11-30T20:35:30Z ERR Failed to dial a quic connection error=\"failed to dial to edge with quic: timeout: no recent network activity\"",
            "2026-11-30T20:35:30Z ERR Serve tunnel error error=\"connection with edge closed\" connIndex=0",
            "2026-11-30T20:35:30Z INF Request to origin said error=\"Unauthorized\"",
            "2026-11-30T20:35:30Z ERR origin answered error=\"Failed to get tunnel information from the origin\"",
            "Failed to get tunnel",
            "",
        ]
        for line in others { #expect(Config.cloudflaredRefusal(line) == nil, "\(line)") }
        #expect(Config.cloudflaredRefusedProblem.contains("pasted wrong") && Config.cloudflaredRefusedProblem.contains("Settings \u{203A} Remote Access"))
    }

    @Test func aTokenCloudflaredCantReadStopsAtItsExit() {
        var watch = watch()
        _ = watch.cloudflared(.invalidToken, at: at(1))
        #expect(watch.exited(at: at(1)) == [.report(.tunnelFailed(Config.cloudflaredRefusedProblem))])
        #expect(watch.finished)
        #expect(watch.cloudflared(.refused, at: at(2)).isEmpty)
    }

    /// The edge refusing the tunnel restarts as any exit does, since an incident of Cloudflare's has said the same of
    /// a good token, and stops once it has refused for `Config.refusedFor` with no ready since, across restarts.
    @Test func theEdgeRefusingTheTunnelStopsOnceItHasForHalfAnHour() {
        var watch = watch()
        _ = watch.cloudflared(.refused, at: at(10))
        #expect(watch.exited(at: at(100)) == [.report(.notReady), .restart(after: 1)])
        var t: TimeInterval = 101
        while t < 10 + Config.refusedFor - 120 {
            _ = watch.started(at: at(t))
            #expect(watch.checked(cloudflare(ready: down, config: noRoutingYet), at: at(t + 5)).allSatisfy {
                if case .report(.tunnelFailed) = $0 { return false }
                return true
            })
            _ = watch.cloudflared(.refused, at: at(t + 6))
            #expect(watch.exited(at: at(t + 95)).contains { if case .restart = $0 { return true }; return false })
            t += 155
        }
        #expect(!watch.finished && watch.refusedSince == at(10))
        _ = watch.started(at: at(10 + Config.refusedFor))
        #expect(watch.exited(at: at(10 + Config.refusedFor + 1)) == [.report(.tunnelFailed(Config.cloudflaredRefusedProblem))])
        #expect(watch.finished)
    }

    @Test func aRefusedTunnelStillRunningStopsAtACheckOnceItHasForHalfAnHour() {
        var watch = watch()
        _ = watch.cloudflared(.refused, at: at(10))
        #expect(watch.checked(cloudflare(ready: down, config: noRoutingYet), at: at(100)) == [.report(.notReady)])
        #expect(watch.checked(cloudflare(ready: down, config: noRoutingYet), at: at(10 + Config.refusedFor)) == [
            .report(.tunnelFailed(Config.cloudflaredRefusedProblem)),
        ])
        #expect(watch.finished)
    }

    /// One connection of four refused while the tunnel is ready (a re-registration during a blip) is forgotten at
    /// the next ready check.
    @Test func aRefusalThatClearsUpIsForgottenOnceReady() {
        var watch = watch()
        _ = watch.cloudflared(.refused, at: at(10))
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(20)) == [.report(.ready(host: Self.host))])
        #expect(watch.refusedSince == nil)
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(10 + Config.refusedFor)) == [
            .report(.ready(host: Self.host)),
        ])
        #expect(watch.exited(at: at(4000)) == [.report(.notReady), .restart(after: 1)])
    }

    @Test func refusalsMeanNothingToTheOtherTunnels() {
        var watch = watch(.funnel)
        #expect(watch.cloudflared(.invalidToken, at: at(1)).isEmpty)
        #expect(watch.refusedSince == nil)
        #expect(watch.exited(at: at(2)) == [.report(.notReady), .restart(after: 1)])
    }

    @Test func funnelStopsBeforeARestartOnlyWhenTailscaleNeedsTheUser() {
        typealias Problem = Config.TailscaleProblem
        for problem in [Problem.notLoggedIn, .needsApproval, .noName, .port443Off] {
            let said = Config.funnelRestartProblem(.failure(problem))
            #expect(said?.hasPrefix(problem.message) == true && said?.hasSuffix(", then turn Remote access on again.") == true, "\(problem)")
            #expect(said?.contains(". Then") == false, "\(problem)")
        }
        for problem in [Problem.unreadable, .stopped, .notRunning, .noHTTPS, .funnelOff] {
            #expect(Config.funnelRestartProblem(.failure(problem)) == nil, "\(problem)")
        }
        #expect(Config.funnelRestartProblem(.success(Self.tailnetHost)) == nil)
        var watch = watch(.funnel)
        _ = watch.exited(at: at(1))
        let reason = Config.funnelRestartProblem(.failure(.notLoggedIn))!
        #expect(watch.restartRefused(reason, at: at(2)) == [.report(.tunnelFailed(reason))])
        #expect(watch.finished)
    }

    @Test func theRestartWaitsFollowTheScale() {
        var watch = watch(limits: Watch.Limits(restartScale: 0.25))
        #expect(watch.exited(at: at(5)) == [.report(.notReady), .restart(after: 0.25)])
        _ = watch.started(at: at(6))
        #expect(watch.exited(at: at(7)) == [.report(.notReady), .restart(after: 0.5)])
    }

    @Test func aCheckWhileNoChildRunsIsDropped() {
        var watch = watch()
        _ = watch.exited(at: at(5))
        #expect(watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(6)) == [])
        #expect(watch.exited(at: at(7)) == [], "one exit per start")
    }

    // MARK: ten minutes down (R32)

    @Test func tenMinutesDownTellsTheMacOncePerOutage() {
        var watch = watch()
        let notUp = cloudflare(ready: down, config: nil)
        #expect(watch.checked(notUp, at: at(300)) == [.report(.notReady)])
        #expect(watch.checked(notUp, at: at(600)) == [.report(.notReady), .report(.tunnelDown)])
        #expect(watch.checked(notUp, at: at(610)) == [.report(.notReady)])
        _ = watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(620))
        #expect(watch.checked(notUp, at: at(630)) == [.report(.notReady)])
        #expect(watch.checked(notUp, at: at(1229)) == [.report(.notReady)])
        #expect(watch.checked(notUp, at: at(1230)) == [.report(.notReady), .report(.tunnelDown)])
    }

    @Test func ticksBetweenRestartsCountTheTimeDown() {
        var watch = watch()
        _ = watch.checked(cloudflare(ready: up, config: config([rule()])), at: at(10))
        _ = watch.exited(at: at(20))
        #expect(watch.tick(at: at(619)) == [])
        #expect(watch.tick(at: at(620)) == [.report(.tunnelDown)])
        #expect(watch.tick(at: at(700)) == [])
        let quick = Watch.Limits(notifyAfter: 5)
        var short = self.watch(limits: quick)
        #expect(short.tick(at: at(5)) == [.report(.tunnelDown)])
    }

    // MARK: Funnel

    @Test func funnelReadyWithTheDoorsShareReportsTheMacsName() {
        var watch = watch(.funnel, host: nil)
        let check = Watch.Check.funnel(name: .success(Self.tailnetHost), share: share())
        #expect(watch.checked(check, at: at(10)) == [.report(.ready(host: Self.tailnetHost))])
    }

    @Test func funnelWithNoShareYetWaitsWithoutALimit() {
        var watch = watch(.funnel, host: Self.tailnetHost)
        let none = Watch.Check.funnel(name: .success(Self.tailnetHost), share: json([:] as [String: Any]))
        #expect(watch.checked(none, at: at(10)) == [.report(.notReady)])
        #expect(watch.checked(none, at: at(500)) == [.report(.notReady)])
        #expect(!watch.finished)
    }

    @Test func aFunnelShareToAnotherPortStops() {
        var watch = watch(.funnel, host: Self.tailnetHost)
        let moved = Watch.Check.funnel(name: .success(Self.tailnetHost), share: share("http://127.0.0.1:22"))
        let message = Config.RouteStop.wrongService.message(host: Self.tailnetHost, port: Self.port)
        #expect(watch.checked(moved, at: at(10)) == [.report(.routeChanged(message))])
    }

    @Test func tailscaleTroubleOrAnUnreadableShareIsNotReady() {
        var watch = watch(.funnel, host: Self.tailnetHost)
        let loggedOut = Watch.Check.funnel(name: .failure(.notLoggedIn), share: share())
        #expect(watch.checked(loggedOut, at: at(10)) == [.report(.notReady)])
        let garbled = Watch.Check.funnel(name: .success(Self.tailnetHost), share: Data("oops".utf8))
        #expect(watch.checked(garbled, at: at(20)) == [.report(.notReady)])
        let silent = Watch.Check.funnel(name: nil, share: nil)
        #expect(watch.checked(silent, at: at(30)) == [.report(.notReady)])
        #expect(!watch.finished)
    }

    // MARK: your own server over ssh (U15)

    static let web1 = RemoteHost(id: "a1b2c3d4e5f6", name: "web-1", destination: "deploy@203.0.113.5")
    static let server = Config.OwnServer(host: web1, port: 24567)

    func sshWatch(limits: Watch.Limits = .standard) -> Watch {
        var watch = Watch(kind: .ownServer, host: Self.host, port: Self.port, limits: limits, server: Self.server)
        _ = watch.started(at: Self.t0)
        return watch
    }

    @Test func theForwardHoldingAfterTheLoginIsReady() {
        var watch = sshWatch()
        #expect(watch.ssh(.loggedIn, at: at(1)) == [])
        #expect(watch.ssh(.forwardHolds, at: at(1)) == [.report(.ready(host: Self.host))])
        #expect(watch.downSince == nil)
        #expect(watch.exited(at: at(50)) == [.report(.notReady), .restart(after: 1)], "a drop restarts")
    }

    @Test func aForwardLineBeforeTheLoginIsNotReady() {
        var watch = sshWatch()
        #expect(watch.ssh(.forwardHolds, at: at(1)) == [], "a server's banner comes before the login")
        _ = watch.exited(at: at(2))
        _ = watch.started(at: at(3))
        #expect(watch.ssh(.forwardHolds, at: at(4)) == [], "each child logs in again")
    }

    @Test func anUnknownOrChangedHostKeyStopsAndSaysToConnectInATab() {
        var watch = sshWatch()
        #expect(watch.ssh(.hostKey, at: at(1)) == [])
        let message = Config.sshHostKeyProblem("web-1")
        #expect(watch.exited(at: at(1)) == [.report(.tunnelFailed(message))])
        #expect(watch.finished)
        #expect(watch.started(at: at(2)) == [] && watch.exited(at: at(3)) == [])
    }

    @Test func aTailnetPolicyRefusalStopsInsteadOfRestartingForever() {
        var watch = sshWatch()
        _ = watch.ssh(.refused, at: at(1))
        #expect(watch.exited(at: at(1)) == [.report(.tunnelFailed(Config.sshRefusedProblem("web-1")))])
        #expect(watch.finished)
    }

    @Test func aLoginThatNeedsTheUserOpensATabOnceThenStartsAgain() {
        var watch = sshWatch()
        _ = watch.ssh(.loginNeeded, at: at(1))
        #expect(watch.exited(at: at(1)) == [.report(.notReady), .openLoginTab(inFront: false)])
        #expect(!watch.finished)
        #expect(watch.tick(at: at(30)) == [])
        #expect(watch.loggedIn(at: at(40)) == [.restart(after: 0)])
        #expect(watch.loggedIn(at: at(41)) == [], "once per tab")
        _ = watch.started(at: at(41))
        _ = watch.ssh(.loggedIn, at: at(42))
        #expect(watch.ssh(.forwardHolds, at: at(42)) == [.report(.ready(host: Self.host))])
    }

    @Test func aLoginThatStillNeedsTheUserAfterTheTabStops() {
        var watch = sshWatch()
        _ = watch.ssh(.loginNeeded, at: at(1))
        _ = watch.exited(at: at(1))
        _ = watch.loggedIn(at: at(20))
        _ = watch.started(at: at(20))
        _ = watch.ssh(.loginNeeded, at: at(21))
        #expect(watch.exited(at: at(21)) == [.report(.tunnelFailed(Config.sshLoginProblem("web-1")))])
        #expect(watch.finished)
    }

    @Test func aLoginNeededAgainAfterItWasReadyOpensATabAgain() {
        var watch = sshWatch()
        _ = watch.ssh(.loginNeeded, at: at(1))
        _ = watch.exited(at: at(1))
        _ = watch.loggedIn(at: at(20))
        _ = watch.started(at: at(20))
        _ = watch.ssh(.loggedIn, at: at(21))
        _ = watch.ssh(.forwardHolds, at: at(21))
        _ = watch.exited(at: at(500))
        _ = watch.started(at: at(501))
        _ = watch.ssh(.loginNeeded, at: at(502))
        #expect(watch.exited(at: at(502)) == [.report(.notReady), .openLoginTab(inFront: false)])
    }

    @Test func aLoginTabThatEndsWithoutTheLoginStops() {
        var watch = sshWatch()
        _ = watch.ssh(.loginNeeded, at: at(1))
        _ = watch.exited(at: at(1))
        #expect(watch.loginEnded(at: at(30)) == [.report(.tunnelFailed(Config.sshLoginNeeded("web-1")))])
        #expect(watch.finished)
        var waiting = sshWatch()
        #expect(waiting.loginEnded(at: at(5)) == [], "nothing waits for a login")
        #expect(waiting.loggedIn(at: at(5)) == [])
    }

    @Test func aBusyServerPortWarnsAndKeepsTrying() {
        var watch = sshWatch()
        _ = watch.ssh(.loggedIn, at: at(1))
        _ = watch.ssh(.serverPortBusy, at: at(1))
        #expect(watch.exited(at: at(1)) == [.report(.notReady), .restart(after: 1)])
        #expect(watch.warnings == [.serverPortBusy(server: "web-1", port: 24567)])
        _ = watch.started(at: at(2))
        _ = watch.ssh(.loggedIn, at: at(3))
        _ = watch.ssh(.forwardHolds, at: at(3))
        #expect(watch.warnings.isEmpty, "gone once the forward holds")
    }

    @Test func sshLinesMeanNothingToTheOtherTunnels() {
        var watch = watch()
        #expect(watch.ssh(.loggedIn, at: at(1)) == [])
        #expect(watch.ssh(.forwardHolds, at: at(1)) == [])
        _ = watch.ssh(.hostKey, at: at(1))
        #expect(watch.exited(at: at(2)) == [.report(.notReady), .restart(after: 1)])
    }

    /// Only right after the user's own Turn On is the login tab put in front of them: a launch's start, a restart
    /// after the forward held, or one long after the click opens it in the background, where nothing typed in Next
    /// Term reaches it.
    @Test func theLoginTabIsInFrontOnlyRightAfterTheUsersTurnOn() {
        func needsLogin(_ watch: inout Watch, at seconds: TimeInterval) -> [Watch.Output] {
            _ = watch.ssh(.loginNeeded, at: at(seconds))
            return watch.exited(at: at(seconds))
        }
        var clicked = Watch(kind: .ownServer, host: Self.host, port: Self.port, server: Self.server, askedAt: Self.t0)
        _ = clicked.started(at: Self.t0)
        #expect(needsLogin(&clicked, at: 3) == [.report(.notReady), .openLoginTab(inFront: true)])

        var late = Watch(kind: .ownServer, host: Self.host, port: Self.port, server: Self.server, askedAt: Self.t0)
        _ = late.started(at: Self.t0)
        _ = late.exited(at: at(1))
        _ = late.started(at: at(Config.loginTabInFrontFor + 1))
        #expect(needsLogin(&late, at: Config.loginTabInFrontFor + 2) == [.report(.notReady),
                                                                          .openLoginTab(inFront: false)])

        var held = Watch(kind: .ownServer, host: Self.host, port: Self.port, server: Self.server, askedAt: Self.t0)
        _ = held.started(at: Self.t0)
        _ = held.ssh(.loggedIn, at: at(1))
        _ = held.ssh(.forwardHolds, at: at(1))
        _ = held.exited(at: at(20))
        _ = held.started(at: at(21))
        #expect(needsLogin(&held, at: 22) == [.report(.notReady), .openLoginTab(inFront: false)], "a drop")

        var launched = sshWatch()
        #expect(needsLogin(&launched, at: 1) == [.report(.notReady), .openLoginTab(inFront: false)])
    }

    /// A master connection a tab holds makes a new tab join it with no login, which gets the child no key: the
    /// login it needs can't happen in a tab, so it stops, saying so.
    @Test func aLoginNoTabCanHelpWithStops() {
        var watch = sshWatch()
        _ = watch.ssh(.loginNeeded, at: at(1))
        _ = watch.exited(at: at(1))
        #expect(watch.loginWontHelp(at: at(1)) == [.report(.tunnelFailed(Config.sshLoginProblem("web-1")))])
        #expect(watch.finished && !watch.awaitingLogin)
        var waiting = sshWatch()
        #expect(waiting.loginWontHelp(at: at(1)) == [], "nothing waits for a login")
    }

    @Test func sshDownForTenMinutesTellsTheMac() {
        var watch = sshWatch()
        _ = watch.ssh(.loginNeeded, at: at(1))
        _ = watch.exited(at: at(1))
        #expect(watch.tick(at: at(601)) == [.report(.tunnelDown)])
    }

    // MARK: the child's output

    @Test func outputKeepsTheLastTwentyCompleteLines() {
        var output = RemoteAccessTunnelOutput()
        for index in 1...25 { output.append(Data("line \(index)\n".utf8)) }
        #expect(output.lines.count == 20)
        #expect(output.lines.first == "line 6")
        #expect(output.lines.last == "line 25")
        output.append(Data("part".utf8))
        #expect(output.lines.last == "line 25", "a line shows once it ends")
        output.append(Data("ial\r\n".utf8))
        #expect(output.lines.last == "partial")
    }

    @Test func outputNeverShowsTheTokenInAnyForm() throws {
        let json = #"{"a":"0f1e2d3c4b5a69788796a5b4c3d2e1f0","s":"c2VjcmV0LXNlY3JldA==","t":"C2A9E5D4-1B3F-4E6A-9C8D-7F0E1A2B3C4D","e":"~~~???x"}"#
        let pasted = Data(json.utf8).base64EncodedString()
        guard case .success(let token) = Config.token(pasted) else {
            Issue.record("a token")
            return
        }
        let forms = Config.tokenForms(token)
        #expect(forms.count == 4)
        var output = RemoteAccessTunnelOutput(token: token)
        for form in forms { output.append(Data("INF token is \(form) here\n".utf8)) }
        output.append(Data("ERR GET https://user:hunter2@example.com failed\n".utf8))
        for line in output.lines {
            for form in forms { #expect(!line.contains(form)) }
        }
        #expect(output.lines.prefix(4).allSatisfy { $0 == "INF token is \(MCPRedaction.mask) here" })
        #expect(!(output.lines.last ?? "").contains("hunter2"))
    }

    /// Turn Off: the lines stay for Settings, but the token's forms and a line not ended yet, which may hold it,
    /// are dropped, so nothing of the token stays in memory once the switch is off.
    @Test func forgettingTheTokenKeepsOnlyTheMaskedLines() {
        let json = #"{"a":"0f1e2d3c","s":"c2VjcmV0","t":"C2A9E5D4-1B3F-4E6A-9C8D-7F0E1A2B3C4D"}"#
        guard case .success(let token) = Config.token(Data(json.utf8).base64EncodedString()) else {
            Issue.record("a token")
            return
        }
        var output = RemoteAccessTunnelOutput(token: token)
        #expect(output.mayHoldToken)
        output.append(Data("INF connected\n".utf8))
        output.append(Data("INF half a line".utf8))
        output.forgetToken()
        #expect(!output.mayHoldToken)
        #expect(output.lines == ["INF connected"])
        #expect(!RemoteAccessTunnelOutput().mayHoldToken)
        var partial = RemoteAccessTunnelOutput()
        partial.append(Data("no newline yet".utf8))
        #expect(partial.mayHoldToken, "a line not ended yet is held unmasked")
    }

    /// Funnel not enabled for the tailnet: `tailscale funnel` prints its own message with the link that enables it,
    /// and Settings shows those lines as they came (U10), while the watch waits with no limit.
    @Test func tailscalesOwnEnableMessageShowsWhole() {
        let link = "https://login.tailscale.com/f/funnel?node=nAbCdEf1CNTRL"
        var output = RemoteAccessTunnelOutput()
        output.append(Data("Funnel is not enabled on your tailnet.\nTo enable, visit:\n\n         \(link)\n\n".utf8))
        #expect(output.lines.contains("Funnel is not enabled on your tailnet."))
        #expect(output.lines.contains { $0.contains(link) })
        var watch = watch(.funnel, host: nil)
        let off = Watch.Check.funnel(name: .failure(.funnelOff), share: nil)
        #expect(watch.checked(off, at: at(10)) == [.report(.notReady)])
        #expect(watch.checked(off, at: at(300)) == [.report(.notReady)])
        #expect(!watch.finished)
    }

    @Test func aLongLineIsCut() {
        var output = RemoteAccessTunnelOutput()
        output.append(Data((String(repeating: "word ", count: 400) + "\n").utf8))
        #expect((output.lines.first ?? "").count <= RemoteAccessTunnelOutput.longestLine + 1)
        output.append(Data(String(repeating: "x y ", count: 10_000).utf8))
        #expect(output.lines.count == 2, "an endless line is kept cut, not held whole")
        #expect((output.lines.last ?? "").count <= RemoteAccessTunnelOutput.longestLine + 1)
    }

    // MARK: the watchdog's arguments

    static let targets = RemoteAccessGuardTargets(
        owner: 812, ownerStart: .init(seconds: 1_800_000_000, microseconds: 123_456),
        child: 4021, childStart: .init(seconds: 1_800_000_100, microseconds: 7))

    @Test func theWatchdogsArgumentsReadBackTheSame() {
        let arguments = Self.targets.arguments
        #expect(arguments == ["tunnel-guard", "812", "1800000000", "123456", "4021", "1800000100", "7"])
        #expect(RemoteAccessGuardTargets.parse(arguments) == Self.targets)
    }

    /// `nxtrm tunnel-guard` with anything else opens a file of that name, as `nxtrm mcp` does.
    @Test func anythingElseIsNotTheWatchdog() {
        let good = Self.targets.arguments
        var cases: [[String]] = [["tunnel-guard"], [], Array(good.dropLast()), good + ["1"]]
        for index in 1..<good.count {
            for bad in ["", "x", "-1", "+5", " 5", "0x10", "99999999999999999999"] {
                var changed = good
                changed[index] = bad
                cases.append(changed)
            }
        }
        var renamed = good
        renamed[0] = "tunnel-guards"
        cases.append(renamed)
        var zeroPid = good
        zeroPid[1] = "0"
        cases.append(zeroPid)
        var tooManyMicroseconds = good
        tooManyMicroseconds[3] = "1000000"
        cases.append(tooManyMicroseconds)
        for arguments in cases { #expect(RemoteAccessGuardTargets.parse(arguments) == nil, "\(arguments)") }
    }

    // MARK: Test Connection (R36)

    func metadata(_ host: String = host) -> Data {
        json(["resource": "https://\(host)/mcp", "authorization_servers": ["https://\(host)"]] as [String: Any])
    }

    func said(_ status: Int, _ body: Data = Data(), server: String? = nil,
              kind: Config.Kind = .cloudflare) -> String {
        let answer = RemoteAccessConnectionTest.Answer.response(status: status, body: body, server: server)
        return RemoteAccessConnectionTest.message(answer, kind: kind, host: Self.host)
    }

    @Test func testConnectionAsksForTheResourceMetadata() {
        let url = RemoteAccessConnectionTest.url(host: Self.host)
        #expect(url?.absoluteString == "https://mcp.example.com/.well-known/oauth-protected-resource")
    }

    @Test func reachingNextTermSaysThrough() {
        #expect(said(200, metadata()) == "Reached Next Term through mcp.example.com.")
        #expect(said(200, metadata(), kind: .ownServer) == "Reached Next Term through mcp.example.com.")
    }

    /// The Mac may reach its own ts.net name through the tailnet, so a pass doesn't prove the public relay.
    @Test func aFunnelPassSaysToCheckFromAPhone() {
        let text = said(200, metadata(), kind: .funnel)
        #expect(text == "Reached Next Term from this Mac. Check from a phone off Wi-Fi to test the public path.")
    }

    @Test func otherAnswersSayWhatCameBack() {
        #expect(said(403, server: "cloudflare") == "Cloudflare answered 403: check Bot Fight Mode.")
        #expect(said(403, kind: .advanced) == "mcp.example.com answered 403.")
        #expect(said(530, server: "cloudflare").hasPrefix("Cloudflare answered 530"))
        #expect(said(502).hasPrefix("Cloudflare answered 502"))
        #expect(said(421).contains("Host"))
        #expect(said(404).hasPrefix("mcp.example.com answered 404"))
        #expect(said(200, metadata("other.example.com")).contains("not as Next Term"))
        #expect(said(200, Data("<html>".utf8)).contains("not as Next Term"))
        #expect(said(500, kind: .funnel) == "mcp.example.com answered 500.")
        #expect(said(502, server: "Caddy", kind: .ownServer).contains("ssh forward"))
        #expect(said(504, kind: .ownServer).contains("ssh forward"))
        #expect(said(500, kind: .ownServer) == "mcp.example.com answered 500.")
    }

    @Test func noAnswerSaysWhy() {
        let test = RemoteAccessConnectionTest.self
        func failed(_ failure: RemoteAccessConnectionTest.Failure) -> String {
            test.message(.failed(failure), kind: .cloudflare, host: Self.host)
        }
        #expect(failed(.noSuchHost).contains("DNS"))
        #expect(failed(.timedOut) == "mcp.example.com didn't answer within 15 seconds.")
        #expect(failed(.cannotConnect) == "Couldn't connect to mcp.example.com.")
        #expect(failed(.certificate).contains("certificate"))
        #expect(failed(.other) == "Couldn't reach mcp.example.com.")
        #expect(test.failure(.cannotFindHost) == .noSuchHost)
        #expect(test.failure(.dnsLookupFailed) == .noSuchHost)
        #expect(test.failure(.timedOut) == .timedOut)
        #expect(test.failure(.cannotConnectToHost) == .cannotConnect)
        #expect(test.failure(.notConnectedToInternet) == .cannotConnect)
        #expect(test.failure(.serverCertificateUntrusted) == .certificate)
        #expect(test.failure(.secureConnectionFailed) == .certificate)
        #expect(test.failure(.badURL) == .other)
    }

    /// Nothing the network sent is shown: a body is read only for its resource.
    @Test func noMessageRepeatsWhatCameBack() {
        let body = Data("ntat_secret-from-the-wire".utf8)
        for status in [200, 400, 403, 404, 421, 500, 502, 530] {
            for kind in Config.Kind.allCases {
                #expect(!said(status, body, server: "evil-proxy", kind: kind).contains("ntat_"))
                #expect(!said(status, body, server: "evil-proxy", kind: kind).contains("evil"))
            }
        }
    }
}
