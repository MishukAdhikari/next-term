import Testing
@testable import NextTermCore

/// What ssh's last words on a remote tab say about a failed connection: a refusal stops the tab's own retries, a
/// network failure lets a tab that never connected try again, and anything else waits for the user's Return.
@Suite struct SSHFailureTests {
    @Test func tailscalesPolicyRefusalStopsRetrying() {
        let screen = [
            "Warning: Permanently added 'herdr-box' (ED25519) to the list of known hosts.",
            "tailscale: tailnet policy does not permit you to SSH to this node",
            "Connection closed by 100.70.87.70 port 22",
        ]
        let failure = SSHFailure.classify(screen)
        #expect(failure == .tailnetPolicy, "a Tailscale SSH policy refusal is not the network")
        #expect(failure?.retriesByItself == false)
        #expect(failure?.message(host: "herdr-box")?.contains("Tailscale") == true)
    }

    @Test func aRefusalThatWrappedAtTheTabsEdgeIsStillFound() {
        let screen = ["tailscale: tailnet policy does not permit you to SSH to th", "is node"]
        #expect(SSHFailure.classify(screen) == .tailnetPolicy)
    }

    @Test func loginAndHostKeyRefusalsStopRetrying() {
        #expect(SSHFailure.classify(["deploy@203.0.113.5: Permission denied (publickey,password)."]) == .login)
        #expect(SSHFailure.classify(["Received disconnect from 203.0.113.5 port 22:2: Too many authentication failures"]) == .login)
        #expect(SSHFailure.classify(["@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @"]) == .hostKey)
        #expect(SSHFailure.classify(["Host key verification failed."]) == .hostKey)
        for failure in [SSHFailure.login, .hostKey, .tailnetPolicy] {
            #expect(!failure.retriesByItself && failure.message(host: "web-1") != nil)
        }
    }

    @Test func networkFailuresRetryByThemselves() {
        let lines = [
            "ssh: connect to host web-1 port 22: Operation timed out",
            "ssh: connect to host web-1 port 22: Connection timed out",
            "ssh: connect to host web-1 port 22: Connection refused",
            "ssh: connect to host web-1 port 22: Network is unreachable",
            "ssh: connect to host web-1 port 22: No route to host",
            "ssh: connect to host web-1 port 22: Host is down",
            "ssh: Could not resolve hostname web-1: nodename nor servname provided, or not known",
            "kex_exchange_identification: read: Connection reset by peer",
            "Connection closed by 203.0.113.5 port 22",
        ]
        for line in lines {
            #expect(SSHFailure.classify([line]) == .network, "\(line)")
            #expect(SSHFailure.network.retriesByItself && SSHFailure.network.message(host: "web-1") == nil)
        }
    }

    @Test func aRefusalOutranksTheCloseThatFollowsIt() {
        let screen = ["deploy@web-1: Permission denied (publickey).", "Connection closed by 203.0.113.5 port 22"]
        #expect(SSHFailure.classify(screen) == .login)
    }

    @Test func anythingElseIsUnknown() {
        #expect(SSHFailure.classify([]) == nil)
        #expect(SSHFailure.classify(["ProxyCommand failed: bastion said no"]) == nil)
    }
}
