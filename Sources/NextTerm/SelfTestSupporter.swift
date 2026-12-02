#if DEBUG
import AppKit
import CryptoKit
import NextTermCore

/// The supporter program (plan 051), dormant and then switched on with a key made here: no Support section and no card
/// while it is off; with it on, Settings › General › Support, the card over the window and its Skip, a license pasted
/// in, About's mark, and the card held back for a supporter.
extension SelfTest {
    static func supporterChecks(_ c: TerminalWindowController) async {
        guard let window = c.window else { return check(false, "Supporter: a window to start from") }
        guard await bringToFront(window) else { return note("Supporter: skipped, " + notFrontmost(window)) }
        let supporter = Supporter.shared
        supporter.busyOverride = (agentWorking: false, sinceKey: 60)
        defer {
            SupporterProgram.testConfiguration = nil
            supporter.busyOverride = nil
            supporter.closeCard()
            supporter.remove()
        }
        let day: TimeInterval = 24 * 3600
        supporter.firstLaunch = Date().addingTimeInterval(-16 * day)
        supporter.lastShown = nil
        supporter.launchedAt = ProcessInfo.processInfo.systemUptime - 3600

        // Dormant: the placeholder key, no checkout.
        SupporterProgram.testConfiguration = nil
        check(!SupporterProgram.isLive, "Supporter: dormant with the placeholder key and no checkout")
        check(GeneralSettingsView().supportSection == nil, "Supporter: no Support section in Settings while dormant")
        supporter.consider()
        check(supporter.card == nil, "Supporter: no reminder card while dormant")
        check(supporter.aboutCredits == nil, "Supporter: nothing in About while dormant")

        // Live, with a key made here.
        let key = Curve25519.Signing.PrivateKey()
        SupporterProgram.testConfiguration = SupporterProgram.Configuration(
            publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
            checkoutURL: URL(string: "https://example.com/checkout"), serverURL: URL(string: "https://example.com"))
        check(SupporterProgram.isLive, "Supporter: live with a real key and a checkout")
        let general = GeneralSettingsView()
        let section = general.supportSection
        check(section != nil, "Supporter: Settings › General shows Support")
        check(section?.statusLine.stringValue.contains("Not a supporter yet") == true, "Supporter: its status line says not yet",
              section?.statusLine.stringValue ?? "none")

        // The card: over the window, never key, and Skip closes it for 30 days.
        supporter.consider()
        let card = supporter.card
        check(await wait(3) { card?.isVisible == true }, "Supporter: the reminder card shows over the window")
        check(card?.parent === window, "Supporter: the card is the window's child, moving with it")
        check(card.map { !$0.isKeyWindow && !$0.canBecomeKey } ?? false, "Supporter: the card never takes the keyboard")
        check(card?.skipButton.title == "Skip" && card?.supportButton.title == "Support Next Term",
              "Supporter: the card has Support Next Term and Skip")
        supporter.lastShown = Date().addingTimeInterval(-40 * day) // so only Skip itself can make it recent again
        card?.skipButton.performClick(nil)
        check(await wait(3) { supporter.card == nil && card?.isVisible != true }, "Supporter: Skip closes the card")
        check(supporter.lastShown.map { abs($0.timeIntervalSinceNow) < 60 } ?? false, "Supporter: Skip is recorded")
        supporter.consider()
        check(supporter.card == nil, "Supporter: no card again within 30 days")

        // Held back while an agent works or the user types.
        supporter.lastShown = Date().addingTimeInterval(-31 * day)
        supporter.busyOverride = (agentWorking: true, sinceKey: 60)
        supporter.consider()
        check(supporter.card == nil, "Supporter: no card while an agent works")
        supporter.busyOverride = (agentWorking: false, sinceKey: 2)
        supporter.consider()
        check(supporter.card == nil, "Supporter: no card while the user types")
        supporter.busyOverride = (agentWorking: false, sinceKey: 60)

        // A license pasted in: kept 0600, the status says thank you, About says Supporter, and the card stays away.
        let license = SupporterLicense(id: "lic_selftest", kind: .treat, issued: Date(), expires: nil)
        guard let text = try? SupporterLicense.sign(license, with: key), let section else {
            return check(false, "Supporter: a license to paste")
        }
        section.licenseField.stringValue = "not a license"
        section.addClicked()
        check(section.problemShown && supporter.licenseText == nil, "Supporter: a bad paste is refused, with a line why")
        section.licenseField.stringValue = text
        section.addClicked()
        check(supporter.status == .active(until: nil), "Supporter: the pasted license is kept and checks out")
        check(section.statusLine.stringValue.hasPrefix("Supporter, thank you"), "Supporter: the status line thanks them",
              section.statusLine.stringValue)
        if let folder = supporter.folder {
            let path = folder.appendingPathComponent(Supporter.fileName).path
            let mode = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
            check(mode == 0o600, "Supporter: the license file is 0600", String(describing: mode))
        }
        check(!section.problemShown, "Supporter: a good license clears the problem line")
        check(supporter.aboutCredits?.string.hasSuffix("Thank you.") == true
              && supporter.aboutCredits?.string.contains("Supporter since") == true, "Supporter: About shows Supporter since …")

        // An ended license, or one that stops before the treat kept, never takes its place.
        let old = SupporterLicense(id: "lic_old", kind: .monthly, issued: Date().addingTimeInterval(-90 * day),
                                   expires: Date().addingTimeInterval(-60 * day))
        let monthly = SupporterLicense(id: "lic_month", kind: .monthly, issued: Date(), expires: Date().addingTimeInterval(30 * day))
        if let oldText = try? SupporterLicense.sign(old, with: key), let monthlyText = try? SupporterLicense.sign(monthly, with: key) {
            check(supporter.add(oldText) == .failure(.ended) && supporter.status == .active(until: nil),
                  "Supporter: an ended license is refused and the treat stays")
            check(supporter.add(monthlyText) == .failure(.shorterThanKept) && supporter.status == .active(until: nil),
                  "Supporter: a monthly never takes a treat's place")
        }
        supporter.consider()
        check(supporter.card == nil, "Supporter: no card for a supporter")

        // Switched off again: nothing shows, the kept license notwithstanding.
        SupporterProgram.testConfiguration = nil
        check(GeneralSettingsView().supportSection == nil && supporter.aboutCredits == nil,
              "Supporter: switched off, Settings and About show nothing again")
    }
}
#endif
