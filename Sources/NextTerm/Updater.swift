import AppKit
import CryptoKit
import NextTermCore

/// Updates from GitHub Releases: checks once a day at 11:00 or later, in the Mac's time zone (and on demand). A new version opens the
/// update window with its release notes (Skip This Version, Remind Me Later, Install Update…), and
/// a blue Update button stays at the top right of each window until it is installed or skipped. One
/// click downloads the new DMG and checks it as the installer (scripts/install.sh) does (the release's
/// SHA-256 signed with the Next Term release key, and the download matching it). The update sheet
/// (UpdateKeepSessions) then shows what happens to each tab: "Update Now" quits, puts the new app in place
/// of this one and starts it again; "When I Quit" puts it in place at the next quit, without starting it.
///
/// Only the latest-release endpoint is contacted, with no identifying data beyond the version in the
/// User-Agent. Downloads are accepted only over https from GitHub.
@MainActor
final class Updater {
    static let shared = Updater()
    // Constants, read from URLSession's callbacks too: not tied to the main actor.
    nonisolated static let repository = "MishukAdhikari/next-term"
    nonisolated static let feed = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    /// Redirects to the newest release's page; used when the API is rate-limited.
    nonisolated static let latestPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    /// Remind Me Later: how long before the automatic check opens the window for that version again.
    static let snooze: TimeInterval = 24 * 60 * 60

    private var timer: Timer?
    /// Wake, time-zone, clock and day-change observers: each moves the next 11:00.
    private var observers: [NSObjectProtocol] = []
    private var checking = false
    private var progress: UpdateProgressWindow?
    /// The download under way, for its window's Cancel (and Escape) to stop.
    private var downloadTask: Task<Void, Never>?
    /// A new app staged next to this one, swapped in when Next Term quits, with what the install script
    /// checks it and this app against before either is moved or opened.
    private var staged: (newApp: URL, version: AppVersion, requirement: String, oldRequirement: String)? { didSet { changed() } }
    /// A newer version a check found, until it is installed: the Update button offers it.
    private(set) var available: ReleaseInfo? { didSet { changed() } }
    /// The releases whose notes the window shows for `available`, newest first.
    private var availableNotes: [ReleaseInfo] = []
    /// The version `available` was compared with (this app's, or a test's).
    private var offeredTo: AppVersion?
    private var downloading = false { didSet { changed() } }
    private(set) var prompt: UpdateWindowController?

    /// What the Update button at the top right of each window says, if anything.
    enum Badge: Equatable { case update(AppVersion), relaunch(AppVersion) }
    var badge: Badge? {
        if let staged { return .relaunch(staged.version) }
        guard !downloading, let available, available.tag != skippedTag else { return nil }
        return .update(available.version)
    }

    private var skippedTag: String? { UserDefaults.standard.string(forKey: "skippedVersion") }

    /// Remind Me Later: the automatic check stays quiet about this version until the time is up.
    private func snoozed(_ release: ReleaseInfo) -> Bool {
        UserDefaults.standard.string(forKey: "updateRemindTag") == release.tag
            && Date().timeIntervalSince1970 < UserDefaults.standard.double(forKey: "updateRemindAfter")
    }

    private func changed() {
        AppDelegate.shared.controllers.forEach { $0.updateUpdateButton() }
    }

    var current: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
    }

    var automaticChecks: Bool {
        get { UserDefaults.standard.object(forKey: "checkForUpdates") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "checkForUpdates")
            if !observers.isEmpty { checkIfDue() } // turned on after 11:00: today's check runs now
        }
    }

    /// For testing the whole flow against a local feed (`-updateFeedURL file:///…/feed.json`). The release's
    /// files must still be signed with the release key, e.g. a real release's DMG, .sha256 and .sig.
    private var feedURL: URL {
        UserDefaults.standard.string(forKey: "updateFeedURL").flatMap(URL.init(string:)) ?? Self.feed
    }

    private var testing: Bool { UserDefaults.standard.string(forKey: "updateFeedURL") != nil }

    /// The recent releases, for the notes of every version since this one (`-updateReleasesURL` in tests;
    /// none when only the feed is overridden).
    private var releasesURL: URL? {
        if let url = UserDefaults.standard.string(forKey: "updateReleasesURL").flatMap(URL.init(string:)) { return url }
        return testing ? nil : URL(string: "https://api.github.com/repos/\(Self.repository)/releases?per_page=10")
    }

    /// Starts the daily check: at 11:00 or the first moment after it, in the Mac's time zone, in the
    /// background (UpdateSchedule). A development build, with no version, never checks. First, an install that
    /// failed at the last quit is told once.
    func start() {
        // An install that failed at the last quit says so once, after the launch has shown its windows (R18).
        DispatchQueue.main.async { UpdateKeepSessions.tellInstallResult() }
        guard current != nil, observers.isEmpty else { return }
        // Waking from sleep, a new time zone, the clock being set or a new day all move the next 11:00.
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        })
        let changes: [Notification.Name] = [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged]
        for name in changes {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkIfDue() }
            })
        }
        // A little after launch, so it never slows the first window.
        DispatchQueue.main.asyncAfter(deadline: .now() + (testing ? 1 : 20)) { [weak self] in self?.checkIfDue() }
    }

    /// Checks if today's check is due (it then sets the next time itself, once it ends), else sets the timer
    /// for the next time it could be.
    private func checkIfDue() {
        guard automaticChecks else { return stopTimer() }
        let success = date(forKey: "lastUpdateCheck"), failure = date(forKey: "lastUpdateFailure")
        if testing || UpdateSchedule.isDue(now: Date(), lastSuccess: success, lastFailure: failure, calendar: .current) {
            stopTimer()
            return check(userInitiated: false)
        }
        scheduleNext()
    }

    /// One timer, for the next 11:00 (or an hour after a failed check). It doesn't run while the Mac sleeps:
    /// waking looks again.
    private func scheduleNext() {
        stopTimer()
        guard automaticChecks, current != nil, !checking else { return }
        let success = date(forKey: "lastUpdateCheck"), failure = date(forKey: "lastUpdateFailure")
        let next = UpdateSchedule.next(after: Date(), lastSuccess: success, lastFailure: failure, calendar: .current)
        let timer = Timer(fire: max(next, Date().addingTimeInterval(1)), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func date(forKey key: String) -> Date? {
        let seconds = UserDefaults.standard.double(forKey: key)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    /// After an install that did not finish (R18): one check now, whatever the schedule says, so the Update button
    /// offers the update again. Nothing is staged after the relaunch, and this check only sets what the button offers: it
    /// opens no window and downloads nothing.
    func checkAgainQuietly() {
        check(userInitiated: false, quietly: true)
    }

    /// "Check for Updates…": says so either way. The daily check speaks only when there is something new. `quietly`: only
    /// the Update button changes.
    func check(userInitiated: Bool, quietly: Bool = false) {
        guard !checking else { return }
        guard let current else {
            if userInitiated { tell("This is a development build", "Updates are for the released app.") }
            return
        }
        checking = true
        var request = URLRequest(url: feedURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NextTerm/\(current)", forHTTPHeaderField: "User-Agent")
        let allowFiles = testing
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? (data != nil ? 200 : 0)
            let release = status == 200 ? data.flatMap { ReleaseInfo.parse($0, allowingFileURLs: allowFiles) } : nil
            let finish = { (release: ReleaseInfo?, failed: Bool) in
                DispatchQueue.main.async {
                    self.checking = false
                    // A failed check doesn't count as today's: the schedule tries again an hour later.
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: failed ? "lastUpdateFailure" : "lastUpdateCheck")
                    self.handle(release, current: current, userInitiated: userInitiated, failed: failed, quietly: quietly)
                    if !self.observers.isEmpty { self.scheduleNext() }
                }
            }
            guard status == 403 || status == 429, !allowFiles else { return finish(release, release == nil && status != 404) }
            // Rate-limited: the releases page names the newest tag by redirecting to it.
            var page = URLRequest(url: Self.latestPage, timeoutInterval: 15)
            page.httpMethod = "HEAD"
            URLSession.shared.dataTask(with: page) { _, response, _ in
                let final = (response as? HTTPURLResponse)?.url
                let fallback = final.flatMap { ReleaseInfo.fromLatestRedirect($0, repository: Self.repository) }
                finish(fallback, fallback == nil)
            }.resume()
        }.resume()
    }

    private func handle(_ release: ReleaseInfo?, current: AppVersion, userInitiated: Bool, failed: Bool, quietly: Bool = false) {
        guard let release, current < release.version else {
            if !failed { available = nil } // withdrawn, or this is the newest
            if userInitiated {
                failed ? tell("Could not check for updates", "GitHub did not answer. Try again later.")
                    : tell("Next Term is up to date", "Version \(current) is the newest.")
            }
            return
        }
        if staged?.version == release.version {
            if userInitiated { offerInstall(release.version, from: .check) }
            return
        }
        if quietly {
            if available?.tag != release.tag { availableNotes = [] }
            offeredTo = current
            available = release
            return
        }
        if testing, UserDefaults.standard.bool(forKey: "updateInstallWithoutAsking") {
            available = release
            return download(release)
        }
        offer(release, current: current, userInitiated: userInitiated)
    }

    /// Makes `release` the available update and, unless the automatic check should stay quiet about it
    /// (skipped, or Remind Me Later not yet up), opens the window. `notes` given: shown as they are.
    func offer(_ release: ReleaseInfo, current: AppVersion, userInitiated: Bool, notes: [ReleaseInfo]? = nil) {
        if available?.tag != release.tag { availableNotes = [] }
        offeredTo = current
        available = release
        if !userInitiated, release.tag == skippedTag || snoozed(release) { return }
        if let notes {
            availableNotes = notes
            return showWindow(takingFocus: userInitiated)
        }
        fetchNotes(for: release, current: current) { [weak self] notes in
            guard let self, self.available?.tag == release.tag else { return }
            self.availableNotes = notes
            self.showWindow(takingFocus: userInitiated)
        }
    }

    /// Forgets the available update (a test's, or one that was withdrawn), and stops waiting for its signature.
    func withdraw() {
        awaitingSignature?.timer.invalidate()
        awaitingSignature = nil
        prompt?.dismiss()
        prompt = nil
        availableNotes = []
        available = nil
    }

    /// The Update button: the window again (or, with an update ready, the update sheet).
    func showAvailable() {
        if let staged { return offerInstall(staged.version, from: .updateButton) }
        guard let available, let current = offeredTo else { return check(userInitiated: true) }
        if availableNotes.isEmpty {
            offer(available, current: current, userInitiated: true)
        } else {
            showWindow(takingFocus: true)
        }
    }

    private func showWindow(takingFocus: Bool) {
        guard let release = available, let current = offeredTo else { return }
        if let prompt, prompt.release.tag == release.tag {
            return prompt.present(over: prompt.window?.parent ?? Self.frontWindow, takingFocus: takingFocus)
        }
        prompt?.dismiss()
        let canInstall = release.dmgURL != nil && release.checksumURL != nil
        let controller = UpdateWindowController(release: release, notes: availableNotes.isEmpty ? [release] : availableNotes,
                                                current: current, canInstall: canInstall) { [weak self] choice in
            self?.answered(choice, for: release, canInstall: canInstall)
        }
        prompt = controller
        controller.present(over: Self.frontWindow, takingFocus: takingFocus)
    }

    private static var frontWindow: NSWindow? {
        let candidates = [NSApp.mainWindow, NSApp.keyWindow] + NSApp.orderedWindows
        return candidates.compactMap { $0 }.first { window in
            window.isShownFrame && (window is TerminalWindow || window === AppDelegate.shared.welcomeController?.window)
        }
    }

    private func answered(_ choice: UpdateWindowController.Choice, for release: ReleaseInfo, canInstall: Bool) {
        prompt = nil
        switch choice {
        case .install:
            UserDefaults.standard.removeObject(forKey: "updateRemindTag")
            if canInstall { download(release) } else { NSWorkspace.shared.open(release.pageURL) }
        case .later:
            UserDefaults.standard.set(release.tag, forKey: "updateRemindTag")
            UserDefaults.standard.set(Date().timeIntervalSince1970 + Self.snooze, forKey: "updateRemindAfter")
        case .skip:
            UserDefaults.standard.set(release.tag, forKey: "skippedVersion")
            changed()
        }
    }

    /// The notes of every release since `current` (at most five); the latest's alone if GitHub does not answer.
    private func fetchNotes(for release: ReleaseInfo, current: AppVersion, then show: @escaping ([ReleaseInfo]) -> Void) {
        guard let url = releasesURL else { return show([release]) }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NextTerm/\(current)", forHTTPHeaderField: "User-Agent")
        let allowFiles = testing
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? (data != nil ? 200 : 0)
            let list = status == 200 ? data.map { ReleaseInfo.parseList($0, allowingFileURLs: allowFiles) } ?? [] : []
            DispatchQueue.main.async { show(ReleaseInfo.since(current, latest: release, among: list)) }
        }.resume()
    }

    // MARK: download, verify, stage

    /// A release whose checksum is not signed yet (each is signed a few minutes after it is published):
    /// the install that was asked for is tried again, quietly, every `signatureRetry` for as long as
    /// `SignatureWait` says.
    private(set) var awaitingSignature: (tag: String, since: Date, timer: Timer)?
    static let signatureRetry: TimeInterval = 10 * 60
    /// A download, or the signature check before it, is under way.
    private(set) var installing = false

    /// `quietly`: a retry of an install asked for earlier (maybe hours ago), which opens nothing until it
    /// is done or fails: no progress window, and no offer to relaunch, only the Update button reading
    /// Relaunch to Update. Whatever is being typed stays where it is.
    func download(_ release: ReleaseInfo, quietly: Bool = false) {
        guard let dmgURL = release.dmgURL, release.checksumURL != nil, !installing else { return }
        let waitingSince = awaitingSignature?.tag == release.tag ? awaitingSignature?.since : nil
        awaitingSignature?.timer.invalidate()
        awaitingSignature = nil
        installing = true
        if !quietly { showProgress(release) }
        downloadTask = Task {
            var signed = false
            do {
                #if DEBUG
                // The self-test's stand-in for the network: it returns or throws as the download would, and Cancel
                // (or Escape) in the progress window cancels it as it does the real one.
                if let standIn = downloadStandIn {
                    try await standIn()
                    if Task.isCancelled { throw CancellationError() }
                    installing = false
                    hideProgress()
                    return
                }
                #endif
                // The checksum and its signature first: nothing big is downloaded for a release that is not signed yet.
                guard let expected = try await ReleaseSignature.signedChecksum(of: release) else {
                    installing = false
                    hideProgress()
                    return waitForSignature(release, since: waitingSince ?? Date(), quietly: quietly)
                }
                signed = true
                if quietly { downloading = true } // the Update button hides, as it does under the progress window
                let folder = try await fetch(dmgURL)
                // Cancelled while the last bytes came in: nothing is checked or staged.
                if Task.isCancelled { folder.remove(); throw CancellationError() }
                progress?.cancellable = false // from here on it is moments, and a half-staged update is worse than none
                let app: (url: URL, requirement: String, oldRequirement: String)
                do {
                    // The folder and the disk image in it go once staging ends, whether it worked or not.
                    defer { folder.remove() }
                    progress?.message = "Checking the download…"
                    let dmg = folder.url.appendingPathComponent(Self.diskImageName)
                    let actual = try await Task.detached { try Self.sha256(of: dmg) }.value
                    guard actual == expected else { throw ReleaseSignature.Refusal.mismatch }
                    progress?.message = "Preparing…"
                    let version = release.version
                    app = try await Task.detached { try Self.stage(in: folder, version: version) }.value
                }
                staged = (app.url, release.version, app.requirement, app.oldRequirement)
                installing = false
                hideProgress()
                if !quietly { offerInstall(release.version, from: .download) }
            } catch {
                let beforeDownload = quietly && !signed
                installing = false
                hideProgress()
                // Cancel (or Escape) in the progress window: the user stopped it, nothing to tell.
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                if let refusal = error as? ReleaseSignature.Refusal { return refuse(release, Self.text(of: refusal)) }
                // A quiet try that could not reach GitHub: the next one may.
                if beforeDownload { return waitForSignature(release, since: waitingSince ?? Date(), quietly: true, unreachable: true) }
                var message = (error as? UpdateError)?.text ?? error.localizedDescription
                if let failure = error as? ReleaseSignature.Unavailable { message = "GitHub did not answer (HTTP \(failure.status))." }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Next Term \(release.version) was not installed"
                alert.informativeText = message + "\n\nYou can download it from the release page instead."
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.pageURL) }
            }
        }
    }

    private func showProgress(_ release: ReleaseInfo) {
        downloading = true
        progress = UpdateProgressWindow(title: "Downloading Next Term \(release.version)…")
        progress?.onCancel = { [weak self] in self?.downloadTask?.cancel() }
        progress?.show()
    }

    private func hideProgress() {
        downloading = false
        progress?.close()
        progress = nil
    }

    /// No signature yet. One published in the last day is about to be signed: say so (once) and try
    /// again every 10 minutes without a word, for two hours. One published before that is refused.
    /// Each try fetches only the checksum and its signature. `unreachable`: this try got no answer from
    /// GitHub (offline, or an error page), so whether the release is signed by now is not known.
    private func waitForSignature(_ release: ReleaseInfo, since: Date, quietly: Bool, unreachable: Bool = false) {
        let outcome = SignatureWait.decide(published: release.published, since: since, now: Date())
        if let text = Self.endOfWait(outcome, unreachable: unreachable) { return refuse(release, text) }
        let timer = Timer(timeInterval: Self.signatureRetry, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // Skipped, put off or replaced by a newer version since: no more tries.
                guard self.available?.tag == release.tag, release.tag != self.skippedTag, !self.snoozed(release), self.staged == nil else {
                    self.awaitingSignature = nil
                    return
                }
                self.download(release, quietly: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        awaitingSignature = (release.tag, since, timer)
        if quietly { return }
        tell("Next Term \(release.version) is not signed yet",
             "Each release is signed with the Next Term release key a few minutes after it is published, and only a signed one is installed. Next Term checks again every 10 minutes for the next two hours, and downloads it once it is signed. The Update button then reads Relaunch to Update.")
    }

    /// Why the wait for a release's signature ended, or nil while it goes on.
    static func endOfWait(_ outcome: SignatureWait, unreachable: Bool) -> String? {
        guard outcome != .wait else { return nil }
        if unreachable { return "GitHub did not answer, so the release's signature could not be checked and it was not installed. Try again later." }
        if outcome == .tooOld { return "The release has no signature from the Next Term release key, so it was not installed." }
        return "The release is still not signed with the Next Term release key, so it was not installed. Try again later."
    }

    private static func text(of refusal: ReleaseSignature.Refusal) -> String {
        switch refusal {
        case .notSigned: return "Its checksum is not signed with the Next Term release key, so it was not installed."
        case .notFor(let file): return "The signed checksum is not for \(file), so it was not installed."
        case .mismatch: return "The download does not match its signed checksum, so it was not installed."
        case .noChecksum: return "The release has no checksum for its disk image, so it was not installed."
        }
    }

    /// A release the release-key check refuses. Its page offers the same files, so it is not suggested.
    private func refuse(_ release: ReleaseInfo, _ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Next Term \(release.version) was not installed"
        alert.informativeText = text
        alert.runModal()
    }

    struct UpdateError: Error { let text: String; init(_ text: String) { self.text = text } }

    /// The disk image's name in its private folder.
    private nonisolated static let diskImageName = "NextTerm-update.dmg"
    /// The start of the private folders' names.
    private nonisolated static let folderPrefix = "NextTerm-update-"
    /// Where the private folders are made: Next Term's own folder in Application Support, out of the temporary folder
    /// and the workspace, which sandboxed agents in a tab can write.
    private nonisolated static var downloadsFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("Next Term/Updates", isDirectory: true)
    }

    /// Downloads the disk image and copies it into a new private folder (`diskImageName` in it), where nothing else can
    /// swap it between the checksum check and the mount. The caller removes the folder.
    private func fetch(_ url: URL) async throws -> PrivateFolder {
        let (file, response) = try await URLSession.shared.download(from: url, delegate: progress)
        // URLSession leaves the downloaded file in the temporary folder: it goes when this returns.
        defer { try? FileManager.default.removeItem(at: file) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError("The download failed (HTTP \(http.statusCode)).") }
        let folder = try PrivateFolder.make(in: Self.downloadsFolder, prefix: Self.folderPrefix)
        let dmg = folder.url.appendingPathComponent(Self.diskImageName)
        do {
            // A copy, not the downloaded file: a new file only this folder names, which a link or an open handle to the
            // download, made in the temporary folder, can't change after its check. Hashed and mounted by its path, so a
            // plain file of this user's.
            try FileManager.default.copyItem(at: file, to: dmg)
            guard PrivateFolder.isOwnFile(dmg.path) else { throw UpdateError("The download could not be kept for its check.") }
        } catch {
            folder.remove()
            throw error
        }
        return folder
    }

    /// Removes the private folders a quit or a crash left mid-staging, in the background: only ones over an hour old,
    /// as a newer one may be another Next Term's, staging now. A disk image still mounted in one is detached first; a
    /// folder whose image stays mounted is kept.
    nonisolated static func removeLeftovers() {
        DispatchQueue.global(qos: .utility).async {
            let cutoff = Date(timeIntervalSinceNow: -60 * 60)
            for folder in PrivateFolder.leftovers(in: downloadsFolder, prefix: folderPrefix, madeBefore: cutoff) {
                let mount = folder.url.appendingPathComponent("mount").path
                if PrivateFolder.isMountPoint(mount) {
                    _ = try? runTool("/usr/bin/hdiutil", ["detach", mount, "-force", "-quiet"])
                    if PrivateFolder.isMountPoint(mount) { continue }
                }
                folder.remove()
            }
        }
    }

    private nonisolated static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Copies the app out of the disk image in `folder`, mounted in that folder too, into a folder on the same volume as
    /// this app, and checks it is Next Term at the expected version with an intact signature that meets the requirement
    /// the install script checks it against again (see `CodeSignature.updateRequirement`). The caller removes `folder`.
    private nonisolated static func stage(in folder: PrivateFolder, version: AppVersion) throws -> (url: URL, requirement: String, oldRequirement: String) {
        let dmg = folder.url.appendingPathComponent(diskImageName)
        let mount = folder.url.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        defer { _ = try? Self.runTool("/usr/bin/hdiutil", ["detach", mount.path, "-force", "-quiet"]) }
        guard try Self.runTool("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-quiet", "-mountpoint", mount.path]) else {
            throw UpdateError("The disk image could not be opened.")
        }
        let here = Bundle.main.bundleURL
        return try stageCopy(of: mount.appendingPathComponent("Next Term.app"), version: version) {
            try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true)
        }
    }

    /// Copies the app at `source` into the folder `makeStaging` makes, and checks it is Next Term at `version` with an intact
    /// signature that meets the requirement the install script checks it against again (see
    /// `CodeSignature.updateRequirement`). The folder goes when the copy is refused.
    private nonisolated static func stageCopy(of source: URL, version: AppVersion,
                                              in makeStaging: () throws -> URL) throws -> (url: URL, requirement: String, oldRequirement: String) {
        guard let running = CodeSignature.running(), let image = CodeSignature.of(source) else {
            throw UpdateError("The signatures of this app and the new one could not be read.")
        }
        let requirement = CodeSignature.updateRequirement(running: running, staged: image)
        let staging = try makeStaging()
        do {
            let target = staging.appendingPathComponent("Next Term.app")
            guard try Self.runTool("/usr/bin/ditto", [source.path, target.path]) else { throw UpdateError("The new app could not be copied.") }
            let info = Bundle(url: target)
            guard info?.bundleIdentifier == Bundle.main.bundleIdentifier,
                  (info?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init) == version else {
                throw UpdateError("The disk image does not hold Next Term \(version).")
            }
            guard try Self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", "=" + requirement, target.path]) else {
                throw UpdateError("The new app's signature is broken.")
            }
            return (target, requirement, running.requirement)
        } catch {
            // Not staged: the copy goes with its folder. A staged one stays there until the quit installs it.
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private nonisolated static func runTool(_ path: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The staged update, offered: the update sheet (UpdateKeepSessions), from a manual check with the update staged, the
    /// Update button or the end of a download. Not under a quit's question (a download can end there), a sheet or a
    /// modal window: the staged update stays on the Update button. The `updateInstallWithoutAsking` test switch shows no
    /// sheet and gives no consent: it quits as the user's quit, which installs without relaunching.
    private func offerInstall(_ version: AppVersion, from entry: UpdateFlow.Entry) {
        if AppDelegate.shared.askingToQuit { return }
        if testing, UserDefaults.standard.bool(forKey: "updateInstallWithoutAsking") { return NSApp.terminate(nil) }
        UpdateKeepSessions.shared.show(version: version, from: entry)
    }

    /// The update consent (KTD2): set by "Update Now", or "Wait for Them" at its countdown's end, immediately before the
    /// quit, and cleared when `terminate` returns, which happens only when the quit was cancelled.
    private(set) var consent: UpdateConsent?

    /// The consent, while it is valid: only while the update it was given for is still the staged one.
    var validConsent: UpdateConsent? {
        guard let consent, let staged, staged.version.description == consent.version else { return nil }
        return consent
    }

    /// The staged update's version, if one is staged.
    var stagedVersion: AppVersion? { staged?.version }

    /// The update sheet for the staged update, if one is staged: after a quit cancelled because another version was staged
    /// while it asked.
    func offerStaged() {
        guard let staged else { return }
        offerInstall(staged.version, from: .updateButton)
    }

    /// Why the update quit can't go ahead under `consent` now: a sheet, a modal window or a quit's question is up, or the
    /// staged update is another version. Nil when it can.
    func quitRefusal(for consent: UpdateConsent) -> UpdateQuitRefusal? {
        let sheet = NSApp.windows.contains { $0.attachedSheet != nil }
        return UpdateFlow.quitRefusal(for: consent, staged: staged?.version.description, sheetAttached: sheet,
                                      modalWindow: NSApp.modalWindow != nil, askingToQuit: AppDelegate.shared.askingToQuit)
    }

    /// Quits for the update, under `consent`: never over a sheet, a modal window or a quit's question, checked again here,
    /// just before `terminate`; the refusal is returned for the sheet to say. A quit the user cancels clears the consent,
    /// so the next quit asks its own questions (AE5).
    @discardableResult
    func quitForUpdate(_ consent: UpdateConsent) -> UpdateQuitRefusal? {
        if let refusal = quitRefusal(for: consent) { return refusal }
        self.consent = consent
        NSApp.terminate(nil)
        self.consent = nil // the quit was cancelled: only then does `terminate` return
        return nil
    }

    /// Called as Next Term quits, once the quit's last save is written (SessionRestore.finishAtQuit): if an update is
    /// staged, a small script (see `InstallScript`) waits for this process to end, checks the new app's signature again,
    /// swaps the apps (putting the old one back if anything fails) and starts the new one. It leaves its result in the
    /// sessions folder, naming the marker the saved session waits for (even one whose write failed), and opens an old app
    /// it could not put back from its backup with the folder's key. The marker replaced plan 005's relaunch flag.
    /// `relaunch`: only the update quit starts the new version; any other quit ("When I Quit") puts it in place alone.
    func installStagedUpdateOnQuit(sessions: SessionRestore.Finished, relaunch: Bool) {
        guard let staged else { return }
        let staging = staged.newApp.deletingLastPathComponent()
        let target = installTarget
        var script = InstallScript(pid: ProcessInfo.processInfo.processIdentifier, app: target.app,
                                   newApp: staged.newApp.path, staging: staging.path, requirement: staged.requirement,
                                   oldRequirement: staged.oldRequirement, relaunch: relaunch)
        script.open = target.open
        script.sessions = sessions.folder
        script.marker = sessions.marker
        script.folderKey = sessions.folderKey
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script.text]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run() // outlives this process
    }

    /// Where the install puts the update, and what opens it after: this app's place and `open`, or the relaunch harness's.
    var installTarget: (app: String, open: String) {
        #if DEBUG
        if let standIn { return (standIn.app.path, standIn.opener.path) }
        #endif
        return (Bundle.main.bundleURL.path, "/usr/bin/open")
    }

    #if DEBUG
    /// For the self-test: stands in for the signed checksum and the download, so a download can be under way with no
    /// network and nothing staged. It ends as the download would: returning (nothing is staged), or throwing; a cancel
    /// reaches it as Task cancellation.
    var downloadStandIn: (@MainActor () async throws -> Void)?
    /// For the self-test: the progress window of the download under way, nil when none shows.
    var progressWindow: UpdateProgressWindow? { progress }

    /// The relaunch harness's install path and stub opener: its install moves only these, in the harness's folder, never
    /// `Bundle.main.bundleURL`, and opens no app.
    private var standIn: (app: URL, opener: URL)?

    /// The relaunch harness's staged update (SelfTestRestore), in place of a download. `update` is a copy of this build that
    /// the harness's driver signed ad hoc at a harness version. It is staged as a disk image's app is (`stageCopy`), in the
    /// new folder `staging`, with the requirements `CodeSignature` picks for an app signed ad hoc: its own, and the running
    /// copy's for the old app. The install at quit then puts it in place of `app` and runs `opener` in place of `open`.
    /// It stands in for a checked download only: nothing quits or installs until the user's press on the update sheet.
    func stageStandIn(_ update: URL, in staging: URL, replacing app: URL, opener: URL) async throws -> AppVersion {
        guard SelfTest.mode == .relaunchHarness else { throw UpdateError("Only the relaunch harness stages a stand-in.") }
        let shortVersion = Bundle(url: update)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        guard let version = shortVersion.flatMap(AppVersion.init) else { throw UpdateError("The stand-in has no version.") }
        let copy = try await Task.detached {
            try Self.stageCopy(of: update, version: version) {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                return staging
            }
        }.value
        standIn = (app, opener)
        staged = (copy.url, version, copy.requirement, copy.oldRequirement)
        return version
    }

    /// The staged update's app and folder, for the harness's checks.
    var stagedApp: URL? { staged?.newApp }
    #endif

    private func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// A small window with the download's progress.
final class UpdateProgressWindow: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    /// Cancel, which Escape presses too (a running operation stops on Escape): the download stops, nothing is installed.
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    /// Called on the main thread when Cancel is pressed.
    @MainActor var onCancel: (() -> Void)?

    /// Whether Cancel can still stop it: once the download is checked and staged, it can't.
    @MainActor var cancellable: Bool {
        get { cancelButton.isEnabled }
        set { cancelButton.isEnabled = newValue }
    }

    @MainActor init(title: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 124), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.title = "Software Update"
        panel.keepsItsOwnFrame()
        label.stringValue = title
        Typography.singleLine(label, truncation: .byTruncatingTail)
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        let buttons = NSStackView(views: [NSView(), cancelButton])
        let stack = NSStackView(views: [label, bar, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 14, right: 20)
        bar.widthAnchor.constraint(equalToConstant: 320).isActive = true
        buttons.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        panel.contentView = stack
    }

    @MainActor @objc private func cancelPressed() {
        cancelButton.isEnabled = false
        message = "Cancelling…"
        onCancel?()
    }

    #if DEBUG
    /// For the self-test: the window, to press Escape in.
    @MainActor var window: NSWindow { panel }
    #endif

    @MainActor var message: String {
        get { label.stringValue }
        set { label.stringValue = newValue; bar.isIndeterminate = true; bar.startAnimation(nil) }
    }

    @MainActor func show() {
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    @MainActor func close() { panel.close() }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        DispatchQueue.main.async { self.bar.doubleValue = fraction }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
