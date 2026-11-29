import Foundation

/// Why a remote tab's ssh could not connect, read from its last words on the screen. A refusal (the login, the
/// host key, Tailscale's SSH policy) gets the same answer however often it is asked, so the tab stops and says what
/// to change; a network failure may pass (the host booting, the Wi-Fi coming back), so a tab may try again by itself.
/// Anything else is unknown: the tab waits for the user's Return rather than asking the host again and again.
public enum SSHFailure: Equatable, Sendable {
    case hostKey
    case login
    case tailnetPolicy
    case network

    /// Tailscale SSH's refusal, as its server prints it before it closes the connection.
    public static let tailnetPolicyRefusal = "tailscale: tailnet policy does not permit you to SSH to this node"

    /// The failure ssh's last lines show, a refusal before the network (a refused login ends with the host closing
    /// the connection too). Rows are joined without spaces, so a phrase that wrapped at the tab's edge is found.
    public static func classify(_ lines: [String]) -> SSHFailure? {
        let text = lines.joined().replacingOccurrences(of: " ", with: "").lowercased()
        func has(_ phrase: String) -> Bool { text.contains(phrase.replacingOccurrences(of: " ", with: "").lowercased()) }
        if has("REMOTE HOST IDENTIFICATION HAS CHANGED") || has("Host key verification failed") { return .hostKey }
        if has("tailnet policy does not permit you to SSH") { return .tailnetPolicy }
        if has("Permission denied") || has("Too many authentication failures") || has("No more authentication methods")
            || has("Authentication failed") {
            return .login
        }
        let network = [
            "timed out", "Connection refused", "Network is unreachable", "No route to host", "Host is down",
            "Could not resolve hostname", "Connection reset by peer", "Connection closed by", "kex_exchange_identification",
        ]
        if network.contains(where: has) { return .network }
        return nil
    }

    /// Whether a tab that never connected may try again by itself.
    public var retriesByItself: Bool { self == .network }

    /// What the tab says before "Return tries again", for a refusal.
    public func message(host: String) -> String? {
        switch self {
        case .hostKey:
            return "The host key could not be verified."
        case .login:
            return "ssh could not log in. If your key is in an agent your shell sets up, Next Term uses the SSH_AUTH_SOCK "
                + "your login shell exports; otherwise set IdentityAgent in ~/.ssh/config."
        case .tailnetPolicy:
            return "Tailscale\u{2019}s SSH rules don\u{2019}t let you log in to \(host). Allow it in your tailnet\u{2019}s "
                + "access controls (or turn off Tailscale SSH there to use the host\u{2019}s own ssh)."
        case .network:
            return nil
        }
    }
}
