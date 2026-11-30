import Foundation
import Testing
@testable import NextTermCore

/// One reading of a request's URLError for everything that reaches a server (NetworkFailure), and the answers its
/// three users keep: the MCP hub tries again unless the user must act, a sign-in resends only what never left this
/// Mac, and Test Connection words it.
@Suite struct NetworkFailureTests {
    @Test func eachCodeIsReadOnce() {
        let table: [(URLError.Code, NetworkFailure)] = [
            (.cannotFindHost, .noSuchHost), (.dnsLookupFailed, .noSuchHost), (.timedOut, .timedOut),
            (.cannotConnectToHost, .cannotConnect), (.notConnectedToInternet, .offline), (.networkConnectionLost, .dropped),
            (.serverCertificateUntrusted, .certificate), (.serverCertificateHasBadDate, .certificate),
            (.serverCertificateNotYetValid, .certificate), (.serverCertificateHasUnknownRoot, .certificate),
            (.clientCertificateRejected, .clientCertificate), (.clientCertificateRequired, .clientCertificate),
            (.secureConnectionFailed, .handshake), (.badURL, .badAddress), (.unsupportedURL, .badAddress),
            (.appTransportSecurityRequiresSecureConnection, .badAddress), (.cancelled, .other), (.badServerResponse, .other),
        ]
        for (code, expected) in table { #expect(NetworkFailure(code) == expected, "\(code)") }
        #expect(NetworkFailure(URLError(.timedOut) as Error) == .timedOut)
        #expect(NetworkFailure(CocoaError(.fileNoSuchFile)) == nil)
        #expect(NetworkFailure(nil as Error?) == nil)
    }

    /// Only a certificate the server sent or wants stops the retries: a handshake that failed otherwise may be a
    /// connection dropped mid-handshake.
    @Test func onlyCertificatesNeedTheUser() {
        let all: [NetworkFailure] = [.noSuchHost, .timedOut, .cannotConnect, .offline, .dropped, .certificate, .clientCertificate,
                                     .handshake, .badAddress, .other]
        #expect(all.filter(\.needsUser) == [.certificate, .clientCertificate])
        #expect(all.filter(\.beforeSending) == [.noSuchHost, .cannotConnect, .offline, .badAddress])
    }

    /// The sign-in's resend rule and Test Connection's words are what they were before they shared the table.
    @Test func itsUsersAnswerAsBefore() {
        let unsentBefore: Set<URLError.Code> = [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet,
                                               .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection]
        let codes: [URLError.Code] = Array(unsentBefore) + [.timedOut, .networkConnectionLost, .secureConnectionFailed,
                                                             .serverCertificateUntrusted, .cancelled, .badServerResponse]
        for code in codes { #expect(NetworkFailure(code).beforeSending == unsentBefore.contains(code), "\(code)") }
        typealias Test = RemoteAccessConnectionTest
        let words: [(URLError.Code, Test.Failure)] = [
            (.cannotFindHost, .noSuchHost), (.dnsLookupFailed, .noSuchHost), (.timedOut, .timedOut),
            (.cannotConnectToHost, .cannotConnect), (.networkConnectionLost, .cannotConnect), (.notConnectedToInternet, .cannotConnect),
            (.serverCertificateUntrusted, .certificate), (.serverCertificateHasBadDate, .certificate),
            (.serverCertificateNotYetValid, .certificate), (.serverCertificateHasUnknownRoot, .certificate),
            (.secureConnectionFailed, .certificate), (.clientCertificateRejected, .certificate), (.badURL, .other), (.cancelled, .other),
        ]
        for (code, expected) in words { #expect(Test.failure(code) == expected, "\(code)") }
    }
}
