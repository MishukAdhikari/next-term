import Foundation

extension URLError {
    /// A server reached whose certificate or secure connection was refused, as opposed to one out of reach: no
    /// amount of trying again mends it until someone changes the certificate, the URL or the network in between.
    public enum TLSTrouble: Equatable, Sendable {
        /// Untrusted, expired, not yet valid, or with an unknown root.
        case certificate
        /// The server wants a client certificate, or refused the one sent.
        case clientCertificate
        /// The TLS handshake failed for another reason: the address doesn't speak TLS, or the connection dropped
        /// mid-handshake (a wake, a Wi-Fi or VPN switch), which may mend by itself.
        case secureConnection
    }

    public static func tlsTrouble(_ code: Code) -> TLSTrouble? {
        switch code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return .certificate
        case .clientCertificateRejected, .clientCertificateRequired:
            return .clientCertificate
        case .secureConnectionFailed:
            return .secureConnection
        default:
            return nil
        }
    }
}
