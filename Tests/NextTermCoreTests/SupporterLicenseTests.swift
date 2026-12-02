import CryptoKit
import Foundation
import Testing
@testable import NextTermCore

/// Plan 051: the supporter license (U1), the reminder's decision (U2), the switch that keeps both dormant, the link,
/// and agents kept away from all of it (KTD6). Every key here is made by the test; none is the program's.
@Suite struct SupporterLicenseTests {
    let key = Curve25519.Signing.PrivateKey()
    let day: TimeInterval = 24 * 3600
    let issued = Date(timeIntervalSince1970: 1_800_000_000)

    func signed(_ kind: SupporterLicense.Kind, expires: Date?) throws -> String {
        try SupporterLicense.sign(SupporterLicense(id: "lic_123", kind: kind, issued: issued, expires: expires), with: key)
    }

    // MARK: U1

    @Test func aSignedLicenseReadsBack() throws {
        let expires = issued.addingTimeInterval(30 * day)
        let text = try signed(.monthly, expires: expires)
        let parts = text.split(separator: ".")
        #expect(parts.count == 2 && !text.contains("=") && !text.contains("+") && !text.contains("/"))
        let license = try SupporterLicense.verify("  \(text)\n", key: key.publicKey).get()
        #expect(license.id == "lic_123" && license.kind == .monthly)
        #expect(abs(license.expires!.timeIntervalSince(expires)) < 1 && abs(license.issued.timeIntervalSince(issued)) < 1)
    }

    @Test func sinceIsKeptAcrossRenewals() throws {
        let first = issued.addingTimeInterval(-400 * day)
        let renewed = SupporterLicense(id: "lic_9", kind: .yearly, issued: issued, expires: issued.addingTimeInterval(365 * day), since: first)
        let license = try SupporterLicense.verify(try SupporterLicense.sign(renewed, with: key), key: key.publicKey).get()
        #expect(abs(license.since.timeIntervalSince(first)) < 1)
        // Without it, the issue date stands in.
        #expect(try SupporterLicense.verify(try signed(.treat, expires: nil), key: key.publicKey).get().since == issued)
    }

    @Test func anotherKeyOrAChangedPayloadDoesNotCheckOut() throws {
        let text = try signed(.yearly, expires: issued.addingTimeInterval(365 * day))
        #expect(SupporterLicense.verify(text, key: Curve25519.Signing.PrivateKey().publicKey) == .failure(.badSignature))
        // The payload changed to a treat, the signature kept.
        let parts = text.split(separator: ".").map(String.init)
        let json = String(data: SupporterLicense.base64URLDecode(parts[0])!, encoding: .utf8)!
        let forged = SupporterLicense.base64URLEncode(Data(json.replacingOccurrences(of: "yearly", with: "treat").utf8))
        #expect(SupporterLicense.verify(forged + "." + parts[1], key: key.publicKey) == .failure(.badSignature))
        #expect(SupporterLicense.verify(text, key: nil) == .failure(.noKey))
    }

    @Test func malformedTextIsRefused() throws {
        for bad in ["", "abc", "a.b.c", ".", "abc.", "!!!.???", "aGVsbG8.aGVsbG8"] {
            if case .success = SupporterLicense.verify(bad, key: key.publicKey) { Issue.record("\(bad) read as a license") }
        }
        // Signed, but a subscription with no end date: not a license the server makes.
        let encoder = JSONEncoder()
        let payload = try encoder.encode(["v": "1"])
        let text = SupporterLicense.base64URLEncode(payload) + "." + SupporterLicense.base64URLEncode(try key.signature(for: payload))
        #expect(SupporterLicense.verify(text, key: key.publicKey) == .failure(.malformed))
        let noEnd = Data(#"{"v":1,"id":"x","kind":"monthly","issued":"2027-01-01T00:00:00Z"}"#.utf8)
        let noEndText = SupporterLicense.base64URLEncode(noEnd) + "." + SupporterLicense.base64URLEncode(try key.signature(for: noEnd))
        #expect(SupporterLicense.verify(noEndText, key: key.publicKey) == .failure(.malformed))
    }

    @Test func statusFollowsTheDateWithFourteenDaysOfGrace() throws {
        let expires = issued.addingTimeInterval(30 * day)
        let license = try SupporterLicense.verify(try signed(.monthly, expires: expires), key: key.publicKey).get()
        let end = license.expires!
        #expect(license.status(at: issued) == .active(until: end))
        #expect(license.status(at: end.addingTimeInterval(day)) == .grace(until: end.addingTimeInterval(14 * day)))
        #expect(license.status(at: end.addingTimeInterval(14 * day - 1)).silencesReminder)
        #expect(license.status(at: end.addingTimeInterval(14 * day)) == .expired)
        #expect(!SupporterLicense.Status.expired.silencesReminder)
    }

    @Test func aTreatNeverExpires() throws {
        // A treat's payload with an end date still never ends.
        let license = try SupporterLicense.verify(try signed(.treat, expires: issued), key: key.publicKey).get()
        #expect(license.expires == nil)
        #expect(license.status(at: issued.addingTimeInterval(3650 * day)) == .active(until: nil))
    }

    @Test func statusOfKeptText() throws {
        #expect(SupporterLicense.status(of: nil, key: key.publicKey, at: issued) == .none)
        #expect(SupporterLicense.status(of: " \n", key: key.publicKey, at: issued) == .none)
        #expect(SupporterLicense.status(of: "nonsense", key: key.publicKey, at: issued) == .invalid)
        let text = try signed(.treat, expires: nil)
        #expect(SupporterLicense.status(of: text, key: key.publicKey, at: issued) == .active(until: nil))
        #expect(SupporterLicense.status(of: text, key: nil, at: issued) == .invalid)
    }

    // MARK: the switch

    @Test func theProgramIsDormantWithThePlaceholderKey() {
        #expect(SupporterProgram.publicKey == SupporterProgram.placeholderPublicKey)
        #expect(!SupporterProgram.compiled.isLive)
        #expect(SupporterProgram.compiled.verifyingKey == nil)
        let real = key.publicKey.rawRepresentation.base64EncodedString()
        let checkout = URL(string: "https://example.com/checkout")
        // A real key alone, or a checkout alone, is not enough.
        #expect(!SupporterProgram.Configuration(publicKey: real, checkoutURL: nil, serverURL: nil).isLive)
        #expect(!SupporterProgram.Configuration(publicKey: SupporterProgram.placeholderPublicKey, checkoutURL: checkout, serverURL: nil).isLive)
        #expect(!SupporterProgram.Configuration(publicKey: "c2hvcnQ=", checkoutURL: checkout, serverURL: nil).isLive)
        #expect(!SupporterProgram.Configuration(publicKey: real, checkoutURL: URL(string: "http://example.com/x"), serverURL: nil).isLive)
        let live = SupporterProgram.Configuration(publicKey: real, checkoutURL: checkout, serverURL: URL(string: "https://example.com"))
        #expect(live.isLive)
        #expect(live.refreshURL(id: "lic_1")?.absoluteString == "https://example.com/license/refresh?id=lic_1")
        #expect(live.restoreURL?.absoluteString == "https://example.com/license/restore")
        #expect(SupporterProgram.Configuration(publicKey: real, checkoutURL: checkout, serverURL: nil).refreshURL(id: "x") == nil)
        // The license server is reached only over https.
        let plain = SupporterProgram.Configuration(publicKey: real, checkoutURL: checkout, serverURL: URL(string: "http://example.com"))
        #expect(plain.refreshURL(id: "x") == nil && plain.restoreURL == nil)
        // While dormant, the reminder never shows, whatever else is true.
        #expect(SupportReminder.wait(facts(isLive: SupporterProgram.compiled.isLive)) == .notLive)
    }

    // MARK: U2

    func facts(isLive: Bool = true, now: TimeInterval = 100, first: TimeInterval? = 0, last: TimeInterval? = nil,
               license: SupporterLicense.Status = .none, working: Bool = false, sinceKey: TimeInterval = 60,
               sinceLaunch: TimeInterval = 3600, restoring: Bool = false) -> SupportReminder.Facts {
        SupportReminder.Facts(isLive: isLive, now: issued.addingTimeInterval(now * day), firstLaunch: first.map { issued.addingTimeInterval($0 * day) },
                              lastShown: last.map { issued.addingTimeInterval($0 * day) }, license: license, agentWorking: working,
                              sinceKey: sinceKey, sinceLaunch: sinceLaunch, restoring: restoring)
    }

    @Test func theReminderShowsOnlyWhenNothingHoldsItBack() {
        #expect(SupportReminder.wait(facts()) == nil)
        #expect(SupportReminder.wait(facts(isLive: false)) == .notLive)
        #expect(SupportReminder.wait(facts(license: .active(until: nil))) == .supporter)
        #expect(SupportReminder.wait(facts(license: .grace(until: issued))) == .supporter)
        #expect(SupportReminder.wait(facts(license: .expired)) == nil)
        #expect(SupportReminder.wait(facts(license: .invalid)) == nil)
        #expect(SupportReminder.wait(facts(working: true)) == .agentWorking)
        #expect(SupportReminder.wait(facts(sinceKey: 9)) == .typing)
        #expect(SupportReminder.wait(facts(sinceKey: 10)) == nil)
        #expect(SupportReminder.wait(facts(sinceLaunch: 60)) == .atLaunch)
        #expect(SupportReminder.wait(facts(restoring: true)) == .restoring)
    }

    @Test func neverInTheFirstFifteenDays() {
        #expect(SupportReminder.wait(facts(now: 14.9, first: 0)) == .firstDays)
        #expect(SupportReminder.wait(facts(now: 15, first: 0)) == nil)
        #expect(SupportReminder.wait(facts(first: nil)) == .firstDays)
    }

    @Test func neverInTheFirstTenMinutesOrDuringARestore() {
        #expect(SupportReminder.wait(facts(sinceLaunch: 10 * 60 - 1)) == .atLaunch)
        #expect(SupportReminder.wait(facts(sinceLaunch: 10 * 60)) == nil)
        #expect(SupportReminder.wait(facts(restoring: true)) == .restoring)
    }

    @Test func theFirstLaunchCountsFromFirstUse() {
        let now = issued.addingTimeInterval(100 * day)
        let earlier = issued.addingTimeInterval(10 * day)
        #expect(SupportReminder.firstLaunch(stored: nil, folderCreated: nil, now: now) == now)
        // Someone who used an earlier version: the Application Support folder's day, when that is earlier.
        #expect(SupportReminder.firstLaunch(stored: nil, folderCreated: earlier, now: now) == earlier)
        #expect(SupportReminder.firstLaunch(stored: nil, folderCreated: now.addingTimeInterval(day), now: now) == now)
        // What is on record stays, never later than now.
        #expect(SupportReminder.firstLaunch(stored: earlier, folderCreated: issued, now: now) == earlier)
        #expect(SupportReminder.firstLaunch(stored: now.addingTimeInterval(400 * day), folderCreated: nil, now: now) == now)
    }

    @Test func atMostOnceInThirtyDaysFromTheLastShowOrSkip() {
        #expect(SupportReminder.wait(facts(now: 100, last: 71)) == .recentlyShown)
        #expect(SupportReminder.wait(facts(now: 100, last: 70)) == nil)
        // A last show after now (a clock that was ahead, set right) counts as now: the app keeps it so, so it neither
        // shows at once nor holds back for ever.
        #expect(SupportReminder.wait(facts(now: 100, last: 200)) == .recentlyShown)
        #expect(SupportReminder.wait(facts(now: 100, first: 300)) == .firstDays)
    }

    @Test func anEndedOrShorterLicenseNeverReplacesTheKeptOne() {
        let now = issued.addingTimeInterval(100 * day)
        let treat = SupporterLicense(id: "t", kind: .treat, issued: issued, expires: nil)
        let yearly = SupporterLicense(id: "y", kind: .yearly, issued: issued, expires: issued.addingTimeInterval(365 * day))
        let ended = SupporterLicense(id: "m", kind: .monthly, issued: issued, expires: issued.addingTimeInterval(30 * day))
        let monthly = SupporterLicense(id: "m2", kind: .monthly, issued: now, expires: now.addingTimeInterval(30 * day))
        #expect(ended.refusal(replacing: nil, at: now) == .ended)
        #expect(ended.refusal(replacing: yearly, at: now) == .ended)
        #expect(monthly.refusal(replacing: yearly, at: now) == .shorterThanKept)
        #expect(monthly.refusal(replacing: treat, at: now) == .shorterThanKept)
        #expect(yearly.refusal(replacing: treat, at: now) == .shorterThanKept)
        #expect(treat.refusal(replacing: yearly, at: now) == nil)
        #expect(yearly.refusal(replacing: monthly, at: now) == nil)
        #expect(yearly.refusal(replacing: yearly, at: now) == nil)
        #expect(monthly.refusal(replacing: nil, at: now) == nil)
        // In its grace it still counts.
        let inGrace = SupporterLicense(id: "g", kind: .monthly, issued: issued, expires: now.addingTimeInterval(-day))
        #expect(inGrace.refusal(replacing: nil, at: now) == nil)
    }

    @Test func aRefreshKeepsOnlyTheSameSubscriptionNoOlder() throws {
        let now = issued.addingTimeInterval(20 * day)
        let kept = SupporterLicense(id: "lic_123", kind: .monthly, issued: issued, expires: issued.addingTimeInterval(30 * day))
        let renewed = try signed(.monthly, expires: issued.addingTimeInterval(60 * day))
        let stale = try signed(.monthly, expires: issued.addingTimeInterval(25 * day))
        let other = try SupporterLicense.sign(SupporterLicense(id: "lic_other", kind: .monthly, issued: issued,
                                                               expires: issued.addingTimeInterval(90 * day)), with: key)
        let foreign = try SupporterLicense.sign(SupporterLicense(id: "lic_123", kind: .monthly, issued: issued,
                                                                 expires: issued.addingTimeInterval(90 * day)),
                                                with: Curve25519.Signing.PrivateKey())
        #expect(SupporterLicense.refreshed(renewed, kept: kept, key: key.publicKey, at: now)?.expires == issued.addingTimeInterval(60 * day))
        #expect(SupporterLicense.refreshed(stale, kept: kept, key: key.publicKey, at: now) == nil)
        #expect(SupporterLicense.refreshed(other, kept: kept, key: key.publicKey, at: now) == nil)
        #expect(SupporterLicense.refreshed(foreign, kept: kept, key: key.publicKey, at: now) == nil)
        #expect(SupporterLicense.refreshed("garbage", kept: kept, key: key.publicKey, at: now) == nil)
    }

    @Test func aSubscriptionRefreshesWeekly() throws {
        let monthly = SupporterLicense(id: "a", kind: .monthly, issued: issued, expires: issued)
        let treat = SupporterLicense(id: "b", kind: .treat, issued: issued, expires: nil)
        #expect(SupportReminder.refreshDue(monthly, lastRefresh: nil, now: issued))
        #expect(!SupportReminder.refreshDue(monthly, lastRefresh: issued, now: issued.addingTimeInterval(6 * day)))
        #expect(SupportReminder.refreshDue(monthly, lastRefresh: issued, now: issued.addingTimeInterval(7 * day)))
        #expect(!SupportReminder.refreshDue(treat, lastRefresh: nil, now: issued))
        #expect(!SupportReminder.refreshDue(nil, lastRefresh: nil, now: issued))
    }

    @Test func theCardNeverPromisesFeatures() {
        let words = (SupportReminder.title + SupportReminder.message).lowercased()
        for promise in ["unlock", "premium", "pro ", "feature"] { #expect(!words.contains(promise)) }
        #expect(SupportReminder.skipButton == "Skip")
    }

    // MARK: U7: the link

    @Test func aLicenseLinkReads() throws {
        let text = try signed(.treat, expires: nil)
        #expect(NextTermLink.parse(URL(string: "nextterm://license?key=" + text)!) == .success(.license(key: text)))
        if case .success = NextTermLink.parse(URL(string: "nextterm://license")!) { Issue.record("a link with no key read") }
        if case .success = NextTermLink.parse(URL(string: "nextterm://license?key=")!) { Issue.record("an empty key read") }
    }

    // MARK: KTD6: agents can't touch it

    /// No MCP tool reads, enters or dismisses a license or the reminder: Next Term's tools, prompts and instructions
    /// never mention them.
    @Test func theMCPCatalogueMentionsNeitherTheLicenseNorTheReminder() throws {
        func answer(_ method: String, instructions: String = MCPServer.instructions) -> [String: Any] {
            MCPServer.respond(to: ["jsonrpc": "2.0", "id": 1, "method": method, "params": ["protocolVersion": "2025-06-18"]],
                              version: "0.0.0", instructions: instructions) { _, _ in MCPServer.CallResult(text: "") } ?? [:]
        }
        let answers: [[String: Any]] = [
            answer("initialize"),
            answer("initialize", instructions: MCPServer.instructions(inTab: true, offeringTabs: true)),
            answer("tools/list"),
            answer("prompts/list"),
        ]
        let data = try JSONSerialization.data(withJSONObject: answers, options: [.sortedKeys])
        let text = String(decoding: data, as: UTF8.self).lowercased()
        #expect(text.contains("list_tabs")) // the catalogue is there
        for word in ["license", "supporter", "support next term", "support reminder", "nextterm://license"] {
            #expect(!text.contains(word), "the MCP catalogue mentions \(word)")
        }
    }
}
