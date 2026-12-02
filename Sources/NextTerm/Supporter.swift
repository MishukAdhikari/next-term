import AppKit
import NextTermCore

/// The supporter program in the app (plan 051 U3, U5, U7): the license kept in Application Support (0600), the
/// reminder's dates in the defaults, the reminder card shown by SupportReminder's decision on an hourly timer and when a
/// window comes forward, and a subscription's weekly refresh. Dormant while SupporterProgram.isLive is false: nothing
/// shows and nothing is fetched. No MCP tool or agent path reaches any of it (KTD6).
@MainActor
final class Supporter {
    static let shared = Supporter()

    /// The license was added, removed or refreshed, or the program switched on or off (the self-test).
    static let changed = Notification.Name("NextTermSupporterChanged")

    /// Where the license file goes: Next Term's folder in Application Support, or the plain self-test's own.
    var folder: URL?
    /// Where the first launch, the last reminder and the last refresh are kept.
    var defaults: UserDefaults
    /// The app's launch on the uptime clock: the reminder never shows at launch.
    var launchedAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    /// The facts the self-test stands in for: the busy signals read from the windows.
    var busyOverride: (agentWorking: Bool, sinceKey: TimeInterval)?
    private var timer: Timer?
    private(set) var card: SupportReminderCard?

    static let fileName = "supporter-license.txt"
    static let firstLaunchKey = "supporterFirstLaunch"
    static let lastShownKey = "supporterReminderLastShown"
    static let lastRefreshKey = "supporterLicenseLastRefresh"

    private init() {
        if SelfTest.mode == .plain {
            let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-supporter-\(getpid())", isDirectory: true)
            folder = temp
            let suite = "nextterm-selftest-supporter-\(getpid())"
            defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
        } else {
            folder = SelfTest.supportFolder
            defaults = SelfTest.keptDefaults ?? .standard
        }
    }

    // MARK: U3: storage

    private var fileURL: URL? { folder?.appendingPathComponent(Self.fileName) }

    /// The license text kept, if any.
    var licenseText: String? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The license kept, when it checks out.
    var license: SupporterLicense? {
        guard let licenseText, case .success(let license) = SupporterLicense.verify(licenseText) else { return nil }
        return license
    }

    var status: SupporterLicense.Status {
        SupporterLicense.status(of: licenseText, key: SupporterProgram.current.verifyingKey, at: Date())
    }

    /// Keeps `text` as the license once it checks out; the kept one is left as it was otherwise.
    @discardableResult
    func add(_ text: String) -> Result<SupporterLicense, SupporterLicense.Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let checked = SupporterLicense.verify(trimmed)
        guard case .success = checked else { return checked }
        guard write(trimmed) else { return .failure(.malformed) }
        defaults.set(Date(), forKey: Self.lastRefreshKey)
        closeCard()
        NotificationCenter.default.post(name: Self.changed, object: self)
        return checked
    }

    func remove() {
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Only the user can read it: 0600, in a folder made 0700 when it is new.
    private func write(_ text: String) -> Bool {
        guard let folder, let fileURL else { return false }
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            guard (try? manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])) != nil else { return false }
        }
        let temp = folder.appendingPathComponent(".\(Self.fileName).\(UUID().uuidString)")
        guard manager.createFile(atPath: temp.path, contents: Data((text + "\n").utf8), attributes: [.posixPermissions: 0o600])
        else { return false }
        if rename(temp.path, fileURL.path) != 0 {
            try? manager.removeItem(at: temp)
            return false
        }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        return true
    }

    private func date(_ key: String) -> Date? { defaults.object(forKey: key) as? Date }

    var firstLaunch: Date? {
        get { date(Self.firstLaunchKey) }
        set { defaults.set(newValue, forKey: Self.firstLaunchKey) }
    }

    var lastShown: Date? {
        get { date(Self.lastShownKey) }
        set { defaults.set(newValue, forKey: Self.lastShownKey) }
    }

    // MARK: U5: the reminder

    /// From the launch, outside the self-test: the first launch on record, an hourly look, and a look whenever a window
    /// comes forward; and a subscription's weekly refresh.
    func start() {
        if firstLaunch == nil { firstLaunch = Date() }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated {
                Supporter.shared.consider()
                Supporter.shared.refreshIfDue()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Supporter.shared.consider() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { MainActor.assumeIsolated { Supporter.shared.refreshIfDue() } }
    }

    /// The facts SupportReminder decides from, as they are now.
    func facts(now: Date = Date()) -> SupportReminder.Facts {
        let app: AppDelegate? = AppDelegate.shared
        let tabs: [TerminalTab] = (app?.controllers ?? []).filter { !$0.hasClosed }.flatMap(\.tabs)
        let working: Bool = busyOverride?.agentWorking ?? tabs.contains { $0.status.state == .working }
        let sinceKey: TimeInterval = busyOverride?.sinceKey ?? UserKeys.since
        let sinceLaunch: TimeInterval = ProcessInfo.processInfo.systemUptime - launchedAt
        var afterUpdate = false
        switch SessionRestore.shared.found?.decision.kind {
        case .restore(.update)?, .safeMode(.update)?: afterUpdate = true
        default: break
        }
        // An update's restore, and a dialog or sheet the user is answering, both hold it back.
        let answering: Bool = NSApp.modalWindow != nil || NSApp.mainWindow?.attachedSheet != nil
        let restoring: Bool = (afterUpdate && sinceLaunch < 30 * 60) || answering
        return SupportReminder.Facts(isLive: SupporterProgram.isLive, now: now, firstLaunch: firstLaunch, lastShown: lastShown,
                                     license: status, agentWorking: working, sinceKey: sinceKey, sinceLaunch: sinceLaunch,
                                     restoring: restoring)
    }

    /// Shows the card over the user's window when the decision says so. Never modal, never takes the keyboard.
    func consider() {
        guard card == nil, SupportReminder.shows(facts()) else { return }
        guard NSApp.isActive,
              let controller = AppDelegate.shared.controllers.first(where: { !$0.hasClosed && $0.hasUsersKeyboard }),
              let window = controller.window, window.isVisible, !window.isMiniaturized else { return }
        show(over: window)
    }

    func show(over window: NSWindow) {
        closeCard()
        lastShown = Date() // counted from the showing, as from a Skip
        let card = SupportReminderCard(over: window)
        card.onSupport = { [weak self] in
            self?.closeCard()
            Supporter.openCheckout()
        }
        card.onAlready = { [weak self] in
            self?.closeCard()
            AppDelegate.shared.showSettings(tab: "general")
            NotificationCenter.default.post(name: GeneralSettingsView.showSupport, object: nil)
        }
        card.onSkip = { [weak self] in self?.skip() }
        self.card = card
        card.present()
    }

    func skip() {
        lastShown = Date()
        closeCard()
    }

    func closeCard() {
        card?.dismiss()
        card = nil
    }

    static func openCheckout() {
        guard let url = SupporterProgram.current.checkoutURL else { return }
        NSWorkspace.shared.open(url)
    }

    static func openRestore() {
        guard let url = SupporterProgram.current.restoreURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: U7: the weekly refresh

    /// A subscription's license, fetched fresh at most once a week: only its id goes out. Any failure is silent, and the
    /// license kept stays as it was.
    func refreshIfDue(now: Date = Date()) {
        guard SupporterProgram.isLive, let license,
              SupportReminder.refreshDue(license, lastRefresh: date(Self.lastRefreshKey), now: now),
              let url = SupporterProgram.current.refreshURL(id: license.id) else { return }
        defaults.set(now, forKey: Self.lastRefreshKey)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        let id = license.id
        URLSession.shared.dataTask(with: request) { data, response, _ in
            guard let data, (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8192 else { return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard case .success(let fresh) = SupporterLicense.verify(text), fresh.id == id else { return }
                    Supporter.shared.add(text)
                }
            }
        }.resume()
    }

    // MARK: U6: About

    /// About's credits: "Supporter since …" while the license holds, nothing otherwise.
    var aboutCredits: NSAttributedString? {
        guard SupporterProgram.isLive, status.silencesReminder, let license else { return nil }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let words = "Supporter since \(Self.day(license.since)). Thank you."
        return NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: style,
                                                              .foregroundColor: Theme.system(.label)])
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

extension AppDelegate {
    /// About Next Term: the standard panel, with "Supporter since …" under it for a supporter.
    @objc func showAbout(_ sender: Any?) {
        MainActor.assumeIsolated {
            if let credits = Supporter.shared.aboutCredits {
                NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
            } else {
                NSApp.orderFrontStandardAboutPanel(nil)
            }
        }
    }
}
