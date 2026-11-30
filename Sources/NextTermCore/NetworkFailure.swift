import Foundation

/// What a request that got no answer says of the network, read from its URLError in one place for everything that
/// reaches a server: the MCP hub's remote servers, their sign-ins, and Remote access's Test Connection. Each asks it
/// its own question: whether to try again on its own (`needsUser`), whether the request can have reached the server
/// (`beforeSending`), and how to word it (the case).
public enum NetworkFailure: Equatable, Sendable {
    /// The name doesn't resolve.
    case noSuchHost
    /// No answer in time.
    case timedOut
    /// Nothing listens there, or the route to it is refused.
    case cannotConnect
    /// This Mac has no network.
    case offline
    /// A connection dropped before its answer: a kept-alive one closed, a wake, a Wi-Fi or VPN switch.
    case dropped
    /// The server's certificate isn't one to trust: untrusted, expired, not yet valid, or with an unknown root.
    case certificate
    /// The server wants a client certificate, or refused the one sent.
    case clientCertificate
    /// The TLS handshake failed otherwise: the address doesn't speak TLS, or the connection dropped mid-handshake,
    /// which may mend by itself.
    case handshake
    /// The URL itself can't be used.
    case badAddress
    case other

    public init(_ code: URLError.Code) {
        switch code {
        case .cannotFindHost, .dnsLookupFailed: self = .noSuchHost
        case .timedOut: self = .timedOut
        case .cannotConnectToHost: self = .cannotConnect
        case .notConnectedToInternet: self = .offline
        case .networkConnectionLost: self = .dropped
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            self = .certificate
        case .clientCertificateRejected, .clientCertificateRequired: self = .clientCertificate
        case .secureConnectionFailed: self = .handshake
        case .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection: self = .badAddress
        default: self = .other
        }
    }

    /// Nil for an error that isn't URLSession's (or no error).
    public init?(_ error: Error?) {
        guard let code = (error as? URLError)?.code else { return nil }
        self.init(code)
    }

    /// The server was reached and refused for its certificate, or wants one from Next Term: trying again gets the same
    /// answer until someone changes the server or the URL, so nothing tries again unasked.
    public var needsUser: Bool {
        self == .certificate || self == .clientCertificate
    }

    /// Refused before anything was sent (no name, nothing listening, no network, an unusable URL): a request that
    /// sent no bytes either never reached the server.
    public var beforeSending: Bool {
        [.noSuchHost, .cannotConnect, .offline, .badAddress].contains(self)
    }
}
