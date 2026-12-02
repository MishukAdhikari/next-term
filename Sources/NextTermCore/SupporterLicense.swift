import CryptoKit
import Foundation

/// Next Term is free and MIT. Supporters pay monthly, yearly or once ("a treat"), and their license turns the monthly
/// reminder off and shows "Supporter" in About. Paying unlocks no feature, and nothing ever stops working (plan 051).
///
/// The program is dormant until it is live: the license public key is still the placeholder, and no checkout is set up.
/// While `isLive` is false the app shows no reminder, no Support section in Settings, nothing in About, and a
/// nextterm://license link answers that support isn't open yet.
public enum SupporterProgram {
    /// Stands for the license public key until the owner makes the key pair; its private half lives only on the license
    /// server (never the release signing key). Replace `publicKey` with the real base64 key to go live.
    public static let placeholderPublicKey = "PLACEHOLDER-SUPPORTER-LICENSE-PUBLIC-KEY"

    /// The license public key: a raw 32-byte Ed25519 (Curve25519 signing) key, base64.
    public static let publicKey = placeholderPublicKey

    /// Where Support Next Term opens the checkout in the browser. None until the store's checkout page exists.
    public static let checkoutURL: URL? = nil

    /// The license server (plan 051 U8): its restore page and the weekly refresh. None until it exists.
    public static let serverURL: URL? = nil

    /// The configuration the app runs with: the compiled-in one, or the self-test's own in a debug build.
    public struct Configuration: Sendable {
        public var publicKey: String
        public var checkoutURL: URL?
        public var serverURL: URL?

        public init(publicKey: String, checkoutURL: URL?, serverURL: URL?) {
            self.publicKey = publicKey
            self.checkoutURL = checkoutURL
            self.serverURL = serverURL
        }

        /// The program shows itself only with a real key and a checkout to send people to.
        public var isLive: Bool {
            guard publicKey != SupporterProgram.placeholderPublicKey, verifyingKey != nil else { return false }
            guard let checkoutURL, checkoutURL.scheme?.lowercased() == "https", checkoutURL.host != nil else { return false }
            return true
        }

        /// The key licenses are checked against, or nil for the placeholder or a key that isn't one.
        public var verifyingKey: Curve25519.Signing.PublicKey? {
            guard let raw = Data(base64Encoded: publicKey), raw.count == 32 else { return nil }
            return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        }

        /// The license server, only over https: the refresh and the restore page are never fetched in the clear.
        var secureServerURL: URL? {
            guard let serverURL, serverURL.scheme?.lowercased() == "https", serverURL.host != nil else { return nil }
            return serverURL
        }

        /// The page where a supporter enters the purchase email and gets a link back that adds the license.
        public var restoreURL: URL? { secureServerURL?.appendingPathComponent("license/restore") }

        /// A fresh copy of a subscription's license: only its id is sent (KTD4).
        public func refreshURL(id: String) -> URL? {
            guard let serverURL = secureServerURL else { return nil }
            var parts = URLComponents(url: serverURL.appendingPathComponent("license/refresh"), resolvingAgainstBaseURL: false)
            parts?.queryItems = [URLQueryItem(name: "id", value: id)]
            return parts?.url
        }
    }

    public static let compiled = Configuration(publicKey: publicKey, checkoutURL: checkoutURL, serverURL: serverURL)

    #if DEBUG
    /// The self-test's own key and checkout, to see the program as it will be once live. Debug builds only.
    nonisolated(unsafe) public static var testConfiguration: Configuration?
    #endif

    public static var current: Configuration {
        #if DEBUG
        if let testConfiguration { return testConfiguration }
        #endif
        return compiled
    }

    /// The one switch: the reminder, the Support section, About's mark and the link all follow it.
    public static var isLive: Bool { current.isLive }
}

/// A supporter license: base64url(JSON payload) "." base64url(Ed25519 signature of the payload's JSON bytes), checked
/// offline against the compiled-in public key (KTD2). No account, nothing sent.
///
/// The payload: `{"v":1,"id":"…","kind":"monthly"|"yearly"|"treat","issued":"<ISO 8601>","expires":"<ISO 8601>"}`;
/// `expires` is required for monthly and yearly, and absent for a treat, which never expires. An optional `since`
/// (ISO 8601) is when the supporter first supported, kept across renewals; `issued` stands in without it.
public struct SupporterLicense: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case monthly, yearly, treat

        public var isSubscription: Bool { self != .treat }
    }

    public let id: String
    public let kind: Kind
    public let issued: Date
    public let expires: Date?
    /// When the supporter first supported: About's "Supporter since …".
    public let since: Date

    /// A subscription is honoured this long past `expires`: renewal lag, a Mac that was offline (KTD3).
    public static let grace: TimeInterval = 14 * 24 * 3600

    public enum Problem: Error, Equatable, Sendable {
        /// Not two base64url parts joined by a dot, or a payload that isn't the JSON a license has.
        case malformed
        /// The signature doesn't match the key: not made by the license server, or changed since.
        case badSignature
        /// No key to check it with (the placeholder).
        case noKey
        /// It checks out, but it has ended: keeping it would bring the reminder back.
        case ended
        /// It checks out, but the license already kept lasts longer: an old copy, or a treat's place taken.
        case shorterThanKept
    }

    public enum Status: Equatable, Sendable {
        /// No license.
        case none
        /// A license that doesn't check out.
        case invalid
        /// Supporting: until `expires` (nil for a treat).
        case active(until: Date?)
        /// Past `expires`, within the grace: still supporting until then.
        case grace(until: Date)
        /// Past the grace: back to free, reminder included.
        case expired

        /// The reminder stays off.
        public var silencesReminder: Bool {
            switch self {
            case .active, .grace: return true
            case .none, .invalid, .expired: return false
            }
        }
    }

    public init(id: String, kind: Kind, issued: Date, expires: Date?, since: Date? = nil) {
        self.id = id
        self.kind = kind
        self.issued = issued
        self.expires = expires
        self.since = since ?? issued
    }

    private struct Payload: Codable {
        var v: Int
        var id: String
        var kind: Kind
        var issued: Date
        var expires: Date?
        var since: Date?
    }

    /// The license in `text`, its signature checked with `key`. Whitespace around it (a pasted line) is ignored.
    public static func verify(_ text: String, key: Curve25519.Signing.PublicKey?) -> Result<SupporterLicense, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts: [Substring] = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let payload = base64URLDecode(String(parts[0])),
              let signature = base64URLDecode(String(parts[1])) else { return .failure(.malformed) }
        guard let key else { return .failure(.noKey) }
        guard key.isValidSignature(signature, for: payload) else { return .failure(.badSignature) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(Payload.self, from: payload), decoded.v == 1,
              !decoded.id.isEmpty, decoded.id.count <= 200 else { return .failure(.malformed) }
        if decoded.kind.isSubscription && decoded.expires == nil { return .failure(.malformed) }
        let expires: Date? = decoded.kind == .treat ? nil : decoded.expires
        return .success(SupporterLicense(id: decoded.id, kind: decoded.kind, issued: decoded.issued, expires: expires, since: decoded.since))
    }

    /// The license in `text` with the program's own key.
    public static func verify(_ text: String) -> Result<SupporterLicense, Problem> {
        verify(text, key: SupporterProgram.current.verifyingKey)
    }

    /// Where this license stands at `date`.
    public func status(at date: Date) -> Status {
        guard let expires else { return .active(until: nil) }
        if date < expires { return .active(until: expires) }
        let graceEnds = expires.addingTimeInterval(Self.grace)
        return date < graceEnds ? .grace(until: graceEnds) : .expired
    }

    /// How long this license keeps the reminder off: a treat for good, a subscription to the end of its grace.
    public var lastsUntil: Date { expires.map { $0.addingTimeInterval(Self.grace) } ?? .distantFuture }

    /// Why this license may not take the place of `kept` at `date`, or nil when it may: never one that has ended, and
    /// never one that stops before the kept one would (an old restore link, an earlier copy of a subscription, a monthly
    /// pasted over a treat). The same license again is fine.
    public func refusal(replacing kept: SupporterLicense?, at date: Date) -> Problem? {
        if status(at: date) == .expired { return .ended }
        if let kept, lastsUntil < kept.lastsUntil { return .shorterThanKept }
        return nil
    }

    /// A weekly refresh's answer, kept only when it checks out, is the same subscription (`kept.id`) and lasts at least
    /// as long as the copy kept: a stale or replayed copy never takes a renewal's place.
    public static func refreshed(_ text: String, kept: SupporterLicense, key: Curve25519.Signing.PublicKey?, at date: Date) -> SupporterLicense? {
        guard case .success(let fresh) = verify(text, key: key), fresh.id == kept.id,
              fresh.refusal(replacing: kept, at: date) == nil else { return nil }
        return fresh
    }

    /// Where the license text in `text` (nil: none kept) stands at `date`.
    public static func status(of text: String?, key: Curve25519.Signing.PublicKey?, at date: Date) -> Status {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }
        switch verify(text, key: key) {
        case .success(let license): return license.status(at: date)
        case .failure: return .invalid
        }
    }

    /// The text of a license for `payload`, signed with `key`: how the license server makes one, and the tests.
    public static func sign(_ license: SupporterLicense, with key: Curve25519.Signing.PrivateKey) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(Payload(v: 1, id: license.id, kind: license.kind, issued: license.issued, expires: license.expires,
                                                    since: license.since == license.issued ? nil : license.since))
        let signature = try key.signature(for: payload)
        return base64URLEncode(payload) + "." + base64URLEncode(signature)
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ text: String) -> Data? {
        guard !text.isEmpty, text.allSatisfy({ (c: Character) -> Bool in c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_") })
        else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let pad = (4 - base64.count % 4) % 4
        base64 += String(repeating: "=", count: pad)
        return Data(base64Encoded: base64)
    }

    /// The words Settings and About show for a status: plain and short.
    public static func describe(_ status: Status, kind: Kind?, formatter: (Date) -> String) -> String {
        switch status {
        case .none: return "Not a supporter yet. Next Term stays free either way."
        case .invalid: return "That license didn\u{2019}t check out. Paste it again, or remove it."
        case .active(let until):
            guard let until else { return "Supporter, thank you. Your treat keeps the reminder off for good." }
            let plan = kind == .yearly ? "yearly" : "monthly"
            return "Supporter, thank you. Your \(plan) support renews by \(formatter(until))."
        case .grace(let until):
            return "Supporter, thank you. Your support is due for renewal; it stays on until \(formatter(until))."
        case .expired: return "Your support has ended. Thank you for it. Next Term stays free either way."
        }
    }
}
