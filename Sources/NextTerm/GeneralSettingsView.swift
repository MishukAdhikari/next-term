import AppKit
import NextTermCore

/// Settings › General: what a launch that names no folder or file shows, whether a quit with a terminal window open asks
/// about resuming, whether a restore brings scrollback back, Choose a Layout… (the layout picker), whether windows show their project's colour, where a
/// project opens when the window in front is in use, whether the window column shows, whether tips show (and Reset Tips),
/// and Full Disk Access… for the user who wants it. Each control saves
/// only its own choice, as it changes, and it is read at the next launch, reopen or quit (LaunchSettings): "At launch"
/// counts as chosen only once the user chose it. The project colours show or hide at once, as View › Project Color ›
/// Show Project Colors does, and where projects open is File › Open Projects In's setting, read at the next open.
final class GeneralSettingsView: NSView {
    /// A radio button for each choice, in LaunchOpens' order, beside "At launch:".
    let opens: [NSButton] = LaunchOpens.allCases.map { NSButton(radioButtonWithTitle: $0.title, target: nil, action: nil) }
    /// The radio buttons, which VoiceOver reads as one group named as its visible label, "At launch".
    let opensGroup = NSStackView()
    /// Beside "At quit:".
    let askToResume = NSButton(checkboxWithTitle: "Ask whether to resume when quitting", target: nil, action: nil)
    /// Beside "Sessions:".
    let keepScrollback = NSButton(checkboxWithTitle: "Keep scrollback", target: nil, action: nil)
    /// Beside "Windows:": Show Project Colors.
    let projectColors = NSButton(checkboxWithTitle: "Show project colors", target: nil, action: nil)
    /// Under it: the window column, as View › Hide Window Column sets it.
    let windowColumn = NSButton(checkboxWithTitle: "Show the window column when two or more windows are open", target: nil, action: nil)
    /// Beside "Projects:", after "Open in": File › Open Projects In's choices, in its order.
    let projectsIn = NSPopUpButton(frame: .zero, pullsDown: false)
    /// Beside "Tips:": the hints that teach a feature once (HintCenter), on by default.
    let tips = NSButton(checkboxWithTitle: "Show tips for features you haven’t used", target: nil, action: nil)
    /// Under it: every tip seen or closed shows again, as Help › Show Tips Again does.
    let resetTips = NSButton(title: "Reset Tips", target: nil, action: nil)
    /// Beside "Layout:": the sheet a new install's first launch shows, "How do you like to work?", any time.
    let chooseLayout = NSButton(title: LayoutPicker.settingsButtonTitle, target: nil, action: nil)
    /// Beside "Privacy:": System Settings' Full Disk Access pane, opened when clicked. Nothing asks for it by itself.
    let fullDiskAccess = NSButton(title: "Full Disk Access…", target: nil, action: nil)
    /// The labels in the 110 pt column on the left, as in the other tabs.
    let launchLabel = NSTextField(labelWithString: "At launch:")
    let quitLabel = NSTextField(labelWithString: "At quit:")
    let sessionsLabel = NSTextField(labelWithString: "Sessions:")
    let layoutLabel = NSTextField(labelWithString: "Layout:")
    /// Appearance: Match System, Light or Dark (plan 049).
    let appearanceLabel = NSTextField(labelWithString: "Appearance:")
    /// The theme each look takes, by name: Next Term Light and Next Term Dark now, more later.
    let lightThemeChoice = NSPopUpButton(frame: .zero, pullsDown: false)
    let darkThemeChoice = NSPopUpButton(frame: .zero, pullsDown: false)
    let appearanceChoice = NSSegmentedControl(labels: AppAppearance.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    /// The project sidebar's text size: As macOS, Small, Medium or Large (SidebarSizing); also View › Sidebar Text Size.
    let sidebarSizeChoice = NSPopUpButton(frame: .zero, pullsDown: false)
    let windowsLabel = NSTextField(labelWithString: "Windows:")
    let projectsLabel = NSTextField(labelWithString: "Projects:")
    let tipsLabel = NSTextField(labelWithString: "Tips:")
    let privacyLabel = NSTextField(labelWithString: "Privacy:")
    /// Support: the supporter license and the checkout (plan 051), only while the program is live.
    private(set) var supportSection: SupportSettingsSection?
    /// I Already Support on the reminder card: Settings › General opens at Support, its field ready to paste into.
    static let showSupport = Notification.Name("NextTermShowSupportSettings")
    /// Where the choices are kept: the defaults the launch and the quit read them from.
    private let defaults: UserDefaults = AppDelegate.shared?.launchDefaults ?? .standard

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (index, radio) in opens.enumerated() {
            radio.tag = index
            radio.target = self
            radio.action = #selector(opensChanged(_:))
            opensGroup.addArrangedSubview(radio)
        }
        opensGroup.orientation = .vertical
        opensGroup.alignment = .leading
        opensGroup.spacing = 6
        opensGroup.setAccessibilityElement(true)
        opensGroup.setAccessibilityRole(.radioGroup)
        opensGroup.setAccessibilityLabel("At launch")
        askToResume.target = self
        askToResume.action = #selector(askToResumeChanged)
        keepScrollback.target = self
        keepScrollback.action = #selector(keepScrollbackChanged)
        projectColors.target = self
        projectColors.action = #selector(projectColorsChanged)
        windowColumn.target = self
        windowColumn.action = #selector(windowColumnChanged)
        for target in AppDelegate.ProjectTarget.allCases {
            projectsIn.addItem(withTitle: target.title)
            projectsIn.lastItem?.representedObject = target.rawValue
        }
        projectsIn.target = self
        projectsIn.action = #selector(projectsInChanged)
        projectsIn.setAccessibilityLabel("Open projects in")
        tips.target = self
        tips.action = #selector(tipsChanged)
        resetTips.bezelStyle = .rounded
        resetTips.target = self
        resetTips.action = #selector(resetTipsClicked)
        appearanceChoice.target = self
        appearanceChoice.action = #selector(appearanceChanged)
        appearanceChoice.selectedSegment = AppAppearance.allCases.firstIndex(of: Preferences.appearance) ?? 2
        appearanceChoice.setAccessibilityLabel("Appearance")
        sidebarSizeChoice.removeAllItems()
        for scale in SidebarTextScale.allCases {
            sidebarSizeChoice.addItem(withTitle: scale.title)
            sidebarSizeChoice.lastItem?.representedObject = scale.rawValue
        }
        sidebarSizeChoice.target = self
        sidebarSizeChoice.action = #selector(sidebarSizeChanged)
        sidebarSizeChoice.setAccessibilityLabel("Sidebar text size")
        for (popUp, themes, chosen) in [(lightThemeChoice, ThemePalette.lightThemes, Theme.palettes.light.id),
                                        (darkThemeChoice, ThemePalette.darkThemes, Theme.palettes.dark.id)] {
            popUp.removeAllItems()
            for theme in themes {
                popUp.addItem(withTitle: theme.name)
                popUp.lastItem?.representedObject = theme.id
                if theme.id == chosen { popUp.select(popUp.lastItem) }
            }
            popUp.target = self
            popUp.action = #selector(themeChanged(_:))
        }
        lightThemeChoice.setAccessibilityLabel("Light theme")
        darkThemeChoice.setAccessibilityLabel("Dark theme")
        chooseLayout.bezelStyle = .rounded
        chooseLayout.target = self
        chooseLayout.action = #selector(chooseLayoutClicked)
        fullDiskAccess.bezelStyle = .rounded
        fullDiskAccess.target = self
        fullDiskAccess.action = #selector(openFullDiskAccess)

        // No wider than the widest control above them, which the column never gets narrower than: a note squeezed in a
        // narrow window would wrap to a line its height leaves out.
        let noteWidth: CGFloat = (opens + [askToResume, keepScrollback, projectColors, windowColumn, tips]).map(\.fittingSize.width).max() ?? 290
        func note(_ text: String) -> NSTextField {
            let note = NSTextField(wrappingLabelWithString: text)
            note.textColor = .secondaryLabelColor
            note.font = .systemFont(ofSize: 11)
            note.preferredMaxLayoutWidth = noteWidth
            return note
        }
        let opensNote = note("Brings back windows, tabs, splits, scrollback and agents. Resume is the default; with nothing to bring back, as at the first launch, the Welcome window shows. Agents resume by themselves only after a quit with its reopen box checked; otherwise each agent’s resume command waits on the line. A folder or file named at launch opens too. With every window closed, a click on the Dock icon opens the most recent project under Resume, shows the Welcome window under “Show the Welcome window”, and opens a shell window under “Open a new terminal”.")
        let askNote = note("Asks only when a terminal window is open. Unsaved files and running work are always asked about.")
        let scrollbackNote = note("Brings shell output back when windows resume after a quit or an update. It is kept in private files, with secrets masked on a best-effort basis, until Next Term next opens.")
        let colorsNote = note("A soft glow of each project’s colour along the top of its window, behind the window’s buttons. A worktree’s window has its repository’s. Choose another in View › Project Color, or right-click the window’s top row.")
        let columnNote = note("A strip at the window’s edge listing every open window; a click brings one forward.")
        let projectsNote = note("Where Open Project and Open as Project Window go when the window in front is in use. An unused window always takes the project. Also in File › Open Projects In.")
        let layoutNote = note("Where the project folder, the terminal and its tabs, and the window column go, in every window.")
        let tipsNote = note("Tips you’ve seen or closed will show again.")
        let privacyNote = note("Only if you want Next Term and the commands in it to reach every folder without macOS asking: this opens System Settings, where you add Next Term yourself.")
        // VoiceOver reads each note with the controls it is about.
        for radio in opens { radio.setAccessibilityHelp(opensNote.stringValue) }
        askToResume.setAccessibilityHelp(askNote.stringValue)
        keepScrollback.setAccessibilityHelp(scrollbackNote.stringValue)
        projectColors.setAccessibilityHelp(colorsNote.stringValue)
        windowColumn.setAccessibilityHelp(columnNote.stringValue)
        projectsIn.setAccessibilityHelp(projectsNote.stringValue)
        resetTips.setAccessibilityHelp(tipsNote.stringValue)
        chooseLayout.setAccessibilityHelp(layoutNote.stringValue)
        fullDiskAccess.setAccessibilityHelp(privacyNote.stringValue)
        // A label in the 110 pt column on the left, as in the other tabs, and its controls beside it: on the first line's
        // baseline, for the radio buttons' two lines.
        func row(_ label: NSTextField, _ views: [NSView]) -> NSStackView {
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 110).isActive = true
            let stack = NSStackView(views: [label] + views)
            stack.alignment = .firstBaseline
            stack.spacing = 10
            return stack
        }
        // The radio group has the label's words for its name, "At launch": VoiceOver reads them once, with the group.
        launchLabel.setAccessibilityElement(false)
        // The notes' rows start with an empty label, for the column: nothing for VoiceOver to read.
        func blank() -> NSTextField {
            let label = NSTextField(labelWithString: "")
            label.setAccessibilityElement(false)
            return label
        }
        let launchRow = row(launchLabel, [opensGroup])
        let opensNoteRow = row(blank(), [opensNote])
        let quitRow = row(quitLabel, [askToResume])
        let askNoteRow = row(blank(), [askNote])
        let sessionsRow = row(sessionsLabel, [keepScrollback])
        let scrollbackNoteRow = row(blank(), [scrollbackNote])
        let lightWords = NSTextField(labelWithString: "Light")
        let darkWords = NSTextField(labelWithString: "Dark")
        for words in [lightWords, darkWords] { words.setAccessibilityElement(false) }
        let appearanceRow = row(appearanceLabel, [appearanceChoice])
        let themesRow = row(blank(), [lightWords, lightThemeChoice, darkWords, darkThemeChoice])
        themesRow.setCustomSpacing(6, after: lightWords)
        themesRow.setCustomSpacing(16, after: lightThemeChoice)
        themesRow.setCustomSpacing(6, after: darkWords)
        let appearanceNote = note("Light or dark windows, terminals and code, each in the theme chosen for it. Match System follows the "
            + "Mac\u{2019}s own as it changes.")
        appearanceChoice.setAccessibilityHelp(appearanceNote.stringValue)
        let appearanceNoteRow = row(blank(), [appearanceNote])
        let sidebarWords = NSTextField(labelWithString: "Sidebar text")
        sidebarWords.setAccessibilityElement(false)
        let sidebarSizeRow = row(blank(), [sidebarWords, sidebarSizeChoice])
        sidebarSizeRow.setCustomSpacing(6, after: sidebarWords)
        let layoutRow = row(layoutLabel, [chooseLayout])
        let layoutNoteRow = row(blank(), [layoutNote])
        let windowsRow = row(windowsLabel, [projectColors])
        let colorsNoteRow = row(blank(), [colorsNote])
        let columnRow = row(blank(), [windowColumn])
        let columnNoteRow = row(blank(), [columnNote])
        // "Open in" before the pop-up, which VoiceOver names "Open projects in" itself.
        let openIn = NSTextField(labelWithString: "Open in")
        openIn.setAccessibilityElement(false)
        let projectsRow = row(projectsLabel, [openIn, projectsIn])
        projectsRow.setCustomSpacing(6, after: openIn)
        let projectsNoteRow = row(blank(), [projectsNote])
        let tipsRow = row(tipsLabel, [tips])
        let resetRow = row(blank(), [resetTips])
        let tipsNoteRow = row(blank(), [tipsNote])
        let privacyRow = row(privacyLabel, [fullDiskAccess])
        let privacyNoteRow = row(blank(), [privacyNote])
        var rows: [NSView] = [launchRow, opensNoteRow, quitRow, askNoteRow, sessionsRow, scrollbackNoteRow, appearanceRow, themesRow, appearanceNoteRow, sidebarSizeRow, layoutRow, layoutNoteRow, windowsRow, colorsNoteRow,
                              columnRow, columnNoteRow, projectsRow, projectsNoteRow, tipsRow, resetRow, tipsNoteRow, privacyRow,
                              privacyNoteRow]
        if SupporterProgram.isLive {
            let section = MainActor.assumeIsolated { SupportSettingsSection(noteWidth: noteWidth, row: row, blank: blank) }
            supportSection = section
            rows.append(section)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(20, after: opensNoteRow)
        stack.setCustomSpacing(20, after: askNoteRow)
        stack.setCustomSpacing(20, after: scrollbackNoteRow)
        stack.setCustomSpacing(20, after: layoutNoteRow)
        stack.setCustomSpacing(20, after: sidebarSizeRow)
        stack.setCustomSpacing(12, after: colorsNoteRow)
        stack.setCustomSpacing(20, after: columnNoteRow)
        stack.setCustomSpacing(20, after: projectsNoteRow)
        stack.setCustomSpacing(20, after: tipsNoteRow)
        stack.setCustomSpacing(20, after: privacyNoteRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
        refresh()
        // An import or its Undo can change what reopens at launch, and so can the Welcome window's At launch pop-up.
        NotificationCenter.default.addObserver(self, selector: #selector(importChanged), name: ImportCoordinator.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(importChanged), name: LaunchSettings.changed, object: nil)
        // Show Project Colors from the View menu, while this shows.
        NotificationCenter.default.addObserver(self, selector: #selector(importChanged), name: ProjectColorStore.changed, object: nil)
        // File › Open Projects In, or the Ask dialog's "Always do this".
        let targetChanged: Notification.Name = AppDelegate.projectTargetChanged
        NotificationCenter.default.addObserver(self, selector: #selector(importChanged), name: targetChanged, object: nil)
        // View › Hide Window Column, while this shows.
        NotificationCenter.default.addObserver(self, selector: #selector(importChanged), name: AppDelegate.windowColumnChanged, object: nil)
        // Help › Show Tips Again, or tips turned off elsewhere, while this shows.
        NotificationCenter.default.addObserver(self, selector: #selector(importChanged), name: HintCenter.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(revealSupport), name: Self.showSupport, object: nil)
    }

    /// Support in view, its license field with the keyboard.
    @objc private func revealSupport() {
        guard let section = supportSection else { return }
        section.scrollToVisible(section.bounds)
        window?.makeFirstResponder(section.licenseField)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func importChanged() { refresh() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    /// The radio button for a choice.
    func radio(_ choice: LaunchOpens) -> NSButton {
        opens[LaunchOpens.allCases.firstIndex(of: choice) ?? 0]
    }

    func refresh() {
        let settings = LaunchSettings(defaults: defaults)
        for choice in LaunchOpens.allCases {
            radio(choice).state = choice == settings.opens ? .on : .off
        }
        askToResume.state = settings.askToReopenOnQuit ? .on : .off
        sidebarSizeChoice.selectItem(at: SidebarTextScale.allCases.firstIndex(of: SidebarSizing.scale) ?? 0)
        keepScrollback.state = settings.keepScrollback ? .on : .off
        projectColors.state = ProjectColorStore.isShown ? .on : .off
        windowColumn.state = AppDelegate.shared?.showsWindowColumn ?? true ? .on : .off
        tips.state = HintCenter.shared.tipsOn ? .on : .off
        let target: AppDelegate.ProjectTarget = AppDelegate.shared?.projectTarget ?? .ask
        let index: Int = projectsIn.indexOfItem(withRepresentedObject: target.rawValue)
        projectsIn.selectItem(at: max(index, 0))
    }

    @objc private func opensChanged(_ sender: NSButton) {
        let choices = LaunchOpens.allCases
        guard choices.indices.contains(sender.tag) else { return }
        var settings = LaunchSettings(defaults: defaults)
        settings.opens = choices[sender.tag]
        settings.save(.opens, to: defaults)
        for radio in opens { radio.state = radio === sender ? .on : .off }
        NotificationCenter.default.post(name: LaunchSettings.changed, object: self)
    }

    @objc private func askToResumeChanged() {
        var settings = LaunchSettings(defaults: defaults)
        settings.askToReopenOnQuit = askToResume.state == .on
        settings.save(.askToReopenOnQuit, to: defaults)
    }

    /// Full Disk Access…: System Settings' pane, for the user to add Next Term there if they want to.
    @objc private func openFullDiskAccess() {
        NSWorkspace.shared.open(PrivacySettings.url(.fullDiskAccess))
    }

    /// Where Open Project goes from a window in use, as File › Open Projects In sets it.
    @objc private func projectsInChanged() {
        let raw: String? = projectsIn.selectedItem?.representedObject as? String
        guard let target = raw.flatMap(AppDelegate.ProjectTarget.init(rawValue:)) else { return }
        AppDelegate.shared?.projectTarget = target
    }

    /// Choose a Layout…: the layout picker, over Settings.
    @objc private func themeChanged(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        if sender === lightThemeChoice { Preferences.lightTheme = id } else { Preferences.darkTheme = id }
    }

    @objc private func sidebarSizeChanged() {
        guard let raw = sidebarSizeChoice.selectedItem?.representedObject as? String, let scale = SidebarTextScale(rawValue: raw) else { return }
        SidebarSizing.scale = scale
    }

    @objc private func appearanceChanged() {
        let all = AppAppearance.allCases
        guard all.indices.contains(appearanceChoice.selectedSegment) else { return }
        Preferences.appearance = all[appearanceChoice.selectedSegment]
    }

    @objc private func chooseLayoutClicked() {
        guard let window else { return }
        LayoutPickerSheet.present(over: window)
    }

    /// Every window's project colour, shown or hidden at once.
    @objc private func projectColorsChanged() {
        ProjectColorStore.isShown = projectColors.state == .on
    }

    /// The window column in every window, shown while two or more are open, or never.
    @objc private func windowColumnChanged() {
        AppDelegate.shared?.showsWindowColumn = windowColumn.state == .on
    }

    /// Tips on or off. Off, no tip shows; on again, those not yet retired come back.
    @objc private func tipsChanged() {
        HintCenter.shared.tipsOn = tips.state == .on
    }

    /// Reset Tips: every tip seen or closed shows again, each on its trigger.
    @objc private func resetTipsClicked() {
        HintCenter.shared.reset()
    }

    @objc private func keepScrollbackChanged() {
        var settings = LaunchSettings(defaults: defaults)
        settings.keepScrollback = keepScrollback.state == .on
        settings.save(.keepScrollback, to: defaults)
    }
}

extension LaunchSettings {
    /// "At launch" was chosen here or in the Welcome window's footer: the other shows it at once.
    static let changed = Notification.Name("NextTermLaunchSettingsChanged")
}
