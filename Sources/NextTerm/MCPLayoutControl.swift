import AppKit
import NextTermCore

/// focus_tab, split_pane, close_pane, zoom_pane, set_layout, settings_get and settings_set: what the View
/// menu, the pane commands and a few settings do, each asked about first. A call that would change nothing
/// answers at once, without asking.
extension MCPWriteControl {
    // MARK: panes

    static func focusTab(_ arguments: [String: Any], _ context: Context, reply: @escaping Reply) {
        if let raw = arguments["tab_id"] as? String, let target = HerdrTarget.parse(raw) { return focusAgent(target, context, reply: reply) }
        let tab: TerminalTab, controller: TerminalWindowController
        switch paneTarget(arguments) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let found): (tab, controller) = (found.0, found.1)
        }
        let id = tab.id.uuidString.lowercased()
        // Merged behind another project's tab (plan 032), its keyboard is nobody's until its tab comes to the front.
        let behind: Bool = controller.window?.isBackgroundTab == true
        if !behind, controller.activeTab === tab, controller.window?.firstResponder === tab.view {
            return reply(MCPControl.ok(["id": id, "focused": true, "note": "It has its window's keyboard already."]))
        }
        let ask = Ask(title: "An agent asks to move the keyboard to a tab",
                      details: behind
                          ? "In \(place(controller)), merged behind another project’s tab, its tab comes to the front of that window and \(MCPTabNames.named(tab)) takes the keyboard: what you type there goes to it."
                          : "In \(place(controller)), \(MCPTabNames.named(tab)) comes to the front and takes the keyboard: what you type in that window goes to it. The window stays where it is.")
        approve(ask, context, reply: reply) { approved, window in
            window?.finish()
            guard let controller = MCPControl.controller(of: tab) else { return reply(MCPControl.fail("That tab closed meanwhile; nothing changed.")) }
            if let why = MCPInputLine.refusal(tab) { return reply(MCPControl.fail(why)) }
            tab.view.awaitsChoice = false // the user approved giving it the keyboard
            controller.show(tab)
            if let shown = controller.window, shown.isBackgroundTab { shown.makeKeyAndOrderFront(nil) } // selects its tab
            reply(MCPControl.ok(["id": id, "focused": true, "approved": approved]))
        }
    }

    /// focus_tab with a herdr agent's id: asked first, since herdr moves its view in every window attached to that
    /// session, not only here; then the tab takes the keyboard and herdr shows the agent's pane (HerdrMCP.focus).
    static func focusAgent(_ target: HerdrTarget, _ context: Context, reply: @escaping Reply) {
        let found: (ref: HerdrAgentRef, agent: HerdrAgent)
        switch HerdrMCP.agent(target, caller: context.caller, herdrCaller: [:], typing: false) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let pair): found = pair
        }
        let tab = found.ref.tab
        guard let controller = MCPControl.controller(of: tab) else { return reply(MCPControl.fail("That tab is gone.")) }
        if let why = MCPInputLine.refusal(tab) { return reply(MCPControl.fail(why)) }
        let host = found.ref.machineLabel.map { "on its machine “\($0)”" } ?? tab.remote.map { "on \($0.host.name)" } ?? "on this Mac"
        let ask = Ask(title: "An agent asks to show a herdr agent",
                      details: "“\(SecretApprovalPanel.sanitized(found.agent.name, limit: 60))” (\(found.agent.paneID)) in herdr \(host) comes to the front of \(place(controller)): herdr shows that pane in every window attached to its session, and the tab takes the keyboard.")
        approve(ask, context, reply: reply) { approved, window in
            window?.finish()
            guard let controller = MCPControl.controller(of: tab) else {
                return reply(MCPControl.fail("That tab closed meanwhile; nothing changed."))
            }
            guard let agent = found.ref.agent else {
                return reply(MCPControl.fail("herdr no longer lists \(target.pane) there; nothing changed."))
            }
            if let why = MCPInputLine.refusal(tab) { return reply(MCPControl.fail(why)) }
            tab.view.awaitsChoice = false // the user approved giving it the keyboard
            controller.show(tab)
            HerdrMCP.focus(found.ref, agent, approved: approved, reply: reply)
        }
    }

    static func splitPane(_ arguments: [String: Any], _ context: Context, reply: @escaping Reply) {
        let tab: TerminalTab, controller: TerminalWindowController
        switch paneTarget(arguments) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let found): (tab, controller) = (found.0, found.1)
        }
        let direction = arguments["direction"] as? String ?? "right"
        guard direction == "right" || direction == "down" else { return reply(MCPControl.fail("direction is right or down.")) }
        var directory: String?
        if let raw = arguments["directory"] {
            guard let text = raw as? String, text.hasPrefix("/") || text.hasPrefix("~") else {
                return reply(MCPControl.fail("directory is an absolute folder on this Mac."))
            }
            let path = canonicalPath((text as NSString).expandingTildeInPath)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
                return reply(MCPControl.fail("Not a folder: \(text)"))
            }
            directory = path
        }
        let down = direction == "down"
        let folder = directory ?? (tab.remote.map { "\(tab.directory) on \($0.host.name)" } ?? tab.directory)
        let ask = Ask(title: "An agent asks to split a pane",
                      details: "A new terminal opens \(down ? "below" : "to the right of") \(MCPTabNames.named(tab)) in \(place(controller)), in \(folder). It doesn't take the keyboard.")
        approve(ask, context, reply: reply) { approved, window in
            window?.finish()
            guard let controller = MCPControl.controller(of: tab) else { return reply(MCPControl.fail("That tab closed meanwhile; nothing changed.")) }
            guard let pane = controller.split(vertical: !down, from: tab, directory: directory, focus: false, byAgent: true) else {
                return reply(MCPControl.fail("Could not split that tab."))
            }
            controller.presentForAgent(nil) // its window comes forward; the pane waits for the user's click
            MCPControl.driven.insert(pane.id) // the agent that asked for it waits for its work
            MCPTabOpeners.record(pane, openedBy: context.caller)
            reply(MCPControl.ok(["id": pane.id.uuidString.lowercased(), "beside": tab.id.uuidString.lowercased(),
                                 "directory": pane.directory, "approved": approved]))
        }
    }

    static func closePane(_ arguments: [String: Any], _ context: Context, reply: @escaping Reply) {
        let tab: TerminalTab, controller: TerminalWindowController, group: PaneGroup
        switch paneTarget(arguments) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let found): (tab, controller, group) = found
        }
        guard group.isSplit else { return reply(MCPControl.fail("That tab is not split; close_tab closes a whole tab.")) }
        if tab === context.caller { return reply(MCPControl.fail("That is your own pane.")) }
        let force = arguments["force"] as? Bool ?? false
        let id = tab.id.uuidString.lowercased()
        let kept = tab.remote != nil && tab.isKept
        if !kept, let warning = tab.closeWarning, !force {
            return reply(MCPControl.fail("The pane is running \(warning); pass force: true to stop it and close the pane."))
        }
        var details = "Closes the pane “\(MCPTabNames.title(tab))” of \(MCPTabNames.position(tab)) in \(place(controller)); the tab's other panes stay."
        if kept, let host = tab.remote?.host.name { details += " It only detaches: what runs on \(host) keeps running." }
        if !kept, let warning = tab.closeWarning { details += " This stops \(warning)." }
        approve(Ask(title: "An agent asks to close a pane", details: details), context, reply: reply) { approved, window in
            window?.finish()
            guard let controller = MCPControl.controller(of: tab), controller.group(of: tab)?.isSplit == true else {
                return reply(MCPControl.fail("That pane closed meanwhile, or its tab is no longer split; nothing changed."))
            }
            if !kept, let warning = tab.closeWarning, !force {
                return reply(MCPControl.fail("The pane started running \(warning) meanwhile; pass force: true to stop it and close the pane."))
            }
            controller.remove(tab)
            var answer: [String: Any] = ["id": id, "closed": true, "approved": approved]
            if kept { answer["detached"] = true }
            reply(MCPControl.ok(answer))
        }
    }

    /// reopen_before_update: the windows open before the last update that did not come back, asked about first.
    static func reopenBeforeUpdate(_ context: Context, reply: @escaping Reply) {
        let missing = BeforeUpdateControl.missingNow()
        guard !missing.isEmpty else { return reply(MCPControl.ok(["reopened": 0, "note": "Every window from before the update is open."])) }
        let names: [String] = missing.map { window in window.project.map { ($0 as NSString).lastPathComponent } ?? "a window with no project" }
        let details = "\(missing.count) window\(missing.count == 1 ? "" : "s") from before the update reopen\(missing.count == 1 ? "s" : ""): \(names.joined(separator: ", ")), each with its tabs in their folders."
        approve(Ask(title: "An agent asks to reopen the windows from before the update", details: details), context, reply: reply) { approved, window in
            window?.finish()
            let opened = BeforeUpdateControl.reopen()
            reply(MCPControl.ok(["reopened": opened, "approved": approved]))
        }
    }

    static func zoomPane(_ arguments: [String: Any], _ context: Context, reply: @escaping Reply) {
        let tab: TerminalTab, controller: TerminalWindowController, group: PaneGroup
        switch paneTarget(arguments) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let found): (tab, controller, group) = found
        }
        guard group.isSplit else { return reply(MCPControl.fail("That tab is not split; there is nothing to zoom.")) }
        if let raw = arguments["zoomed"], !MCPServer.isBoolean(raw) { return reply(MCPControl.fail("zoomed must be true or false.")) }
        let zoomed = arguments["zoomed"] as? Bool ?? true
        let id = tab.id.uuidString.lowercased()
        if zoomed ? group.zoomed === tab : group.zoomed == nil {
            return reply(MCPControl.ok(["id": id, "zoomed": zoomed, "note": "It is so already."]))
        }
        let details = zoomed ? "The pane “\(MCPTabNames.title(tab))” fills \(MCPTabNames.position(tab)) in \(place(controller)) and takes the window's keyboard; the other panes keep running behind it."
                             : "Every pane of \(MCPTabNames.named(tab)) in \(place(controller)) comes back."
        approve(Ask(title: zoomed ? "An agent asks to zoom a pane" : "An agent asks to bring the panes back", details: details), context, reply: reply) { approved, window in
            window?.finish()
            guard let controller = MCPControl.controller(of: tab), let group = controller.group(of: tab), group.isSplit else {
                return reply(MCPControl.fail("That pane closed meanwhile, or its tab is no longer split; nothing changed."))
            }
            controller.setZoomed(zoomed ? tab : nil, in: group)
            reply(MCPControl.ok(["id": id, "zoomed": zoomed, "approved": approved]))
        }
    }

    // MARK: layout

    /// The window set_layout's per-window changes go to: the project's, the caller's, or the front one.
    static func layoutWindow(_ arguments: [String: Any], _ context: Context) -> Result<TerminalWindowController, MCPToolError> {
        let controllers = AppDelegate.shared.controllers
        if arguments["project"] != nil {
            switch context.projects.project(arguments["project"]) {
            case .failure(let error): return .failure(error)
            case .success(let folder):
                let holders = controllers.filter { $0.project.map { folder == $0 || folder.hasPrefix($0 + "/") } ?? false }
                guard let holder = holders.max(by: { ($0.project?.count ?? 0) < ($1.project?.count ?? 0) }) else {
                    return .failure(MCPToolError("No window has \(folder) open."))
                }
                return .success(holder)
            }
        }
        if let mine = context.caller.flatMap(MCPControl.controller(of:)) { return .success(mine) }
        if let front = (NSApp.keyWindow?.windowController as? TerminalWindowController) ?? controllers.last { return .success(front) }
        return .failure(MCPToolError("No Next Term window is open."))
    }

    static func layout(of controller: TerminalWindowController) -> [String: Any] {
        let app = AppDelegate.shared!
        var layout: [String: Any] = [
            "terminal_position": app.terminalPosition.rawValue, "sidebar_side": app.sidebarSide.rawValue,
            "window_column_side": app.windowColumnOnRight ? "right" : "left",
            "terminal_tabs": app.terminalTabs.rawValue,
            "sidebar": controller.isSidebarVisible ? "shown" : "hidden", "terminal_folded": controller.terminalCollapsed,
            "window_column": app.showsWindowColumn ? "shown" : "hidden", "window_column_folded": !app.windowColumnExpanded,
            "window_column_here": columnHere(controller),
        ]
        if let project = controller.project { layout["project"] = project }
        return layout
    }

    /// How the column shows in that window: hidden (the setting off, one window open, or no room), folded or unfolded.
    private static func columnHere(_ controller: TerminalWindowController) -> String {
        switch controller.columnHost.shown.form {
        case .hidden: return "hidden"
        case .folded: return "folded"
        case .expanded: return "unfolded"
        }
    }

    static func setLayout(_ arguments: [String: Any], _ context: Context, reply: @escaping Reply) {
        let wanted: MCPLayoutChange
        switch MCPLayoutChange.parse(arguments) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let change): wanted = change
        }
        let controller: TerminalWindowController
        switch layoutWindow(arguments, context) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let found): controller = found
        }
        let change: MCPLayoutChange, lines: [String]
        switch layoutPlan(wanted, in: controller) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let plan): (change, lines) = (plan.change, plan.lines)
        }
        if change.isEmpty {
            var answer = layout(of: controller)
            answer["changed"] = [String]()
            return reply(MCPControl.ok(answer))
        }
        approve(Ask(title: "An agent asks to change the layout", details: lines.joined(separator: "\n")), context, reply: reply) { approved, window in
            window?.finish()
            let changed = applyLayout(change, in: controller, asked: window != nil)
            var answer = layout(of: controller)
            answer["changed"] = changed
            answer["approved"] = approved
            reply(MCPControl.ok(answer))
        }
    }

    /// What `wanted` would change, in `controller`'s window for its per-window fields: only the fields that differ
    /// now, each with the line the approval window shows. A fold the window can't make is refused.
    static func layoutPlan(_ wanted: MCPLayoutChange, in controller: TerminalWindowController) -> Result<(change: MCPLayoutChange, lines: [String]), MCPToolError> {
        let app = AppDelegate.shared!
        var change = MCPLayoutChange()
        var lines: [String] = []
        if let position = wanted.terminalPosition, position != app.terminalPosition.rawValue {
            change.terminalPosition = position
            lines.append("The terminal moves from \(app.terminalPosition.rawValue) to \(position), in every window.")
        }
        if let side = wanted.sidebarSide, side != app.sidebarSide.rawValue {
            change.sidebarSide = side
            lines.append("The project sidebar moves to the \(side), in every window.")
        }
        if let side = wanted.windowColumnSide, side != (app.windowColumnOnRight ? "right" : "left") {
            change.windowColumnSide = side
            lines.append("The window column moves to the \(side), in every window.")
        }
        if let tabs = wanted.terminalTabs, tabs != app.terminalTabs.rawValue {
            change.terminalTabs = tabs
            lines.append(TerminalTabsSetting(stored: tabs).approvalLine)
        }
        let columnKey: String? = KeyboardShortcuts.shared.chord(for: "toggleWindowColumn:")?.display
        if let shown = wanted.windowColumnShown, shown != app.showsWindowColumn {
            change.windowColumnShown = shown
            lines.append(WindowColumnSettings.approvalLine(shown: shown, key: columnKey))
        }
        if let folded = wanted.windowColumnFolded, folded != !app.windowColumnExpanded {
            guard app.windowColumns.wouldShow(ifShown: wanted.windowColumnShown ?? app.showsWindowColumn) else {
                return .failure(MCPToolError("The window column isn’t showing (it needs window_column shown and two or more windows open), so it can’t fold or unfold; nothing changed."))
            }
            change.windowColumnFolded = folded
            lines.append(WindowColumnSettings.approvalLine(folded: folded))
        }
        if let shown = wanted.sidebarShown, shown != controller.isSidebarVisible {
            change.sidebarShown = shown
            lines.append("The project sidebar is \(shown ? "shown" : "hidden") in \(place(controller)).")
        }
        if let folded = wanted.terminalFolded {
            if folded, controller.editorArea.isHidden {
                return .failure(MCPToolError("The editor is closed in that window (no file is open), so the terminal fills it and can’t fold; nothing changed."))
            }
            // A new terminal position unfolds it: fold again after the move. Moving the sidebar leaves it as it is.
            if MCPLayoutChange.needsFoldStep(wanted: folded, folded: controller.terminalCollapsed, newPosition: change.terminalPosition != nil) {
                change.terminalFolded = folded
                lines.append("The terminal is \(folded ? "folded" : "unfolded") in \(place(controller)).")
            }
        }
        return .success((change, lines))
    }

    /// Makes a layout change as the View menu does, the per-window fields in `controller`'s window while it is open, and
    /// returns the fields changed. `asked`: the user approved it in a window; a remote door's grant asked nothing, so a
    /// toast says what changed in the window column, and how to put it back.
    @discardableResult
    static func applyLayout(_ change: MCPLayoutChange, in controller: TerminalWindowController?, asked: Bool) -> [String] {
        let app = AppDelegate.shared!
        var changed: [String] = []
        if let position = change.terminalPosition {
            app.applyImported(.terminalPosition(position))
            changed.append("terminal_position")
        }
        if let side = change.sidebarSide {
            app.applyImported(.sidebarSide(side))
            changed.append("sidebar_side")
        }
        // Only the tabs move: a folded terminal stays folded, so terminal_folded needs no step for it.
        if let tabs = change.terminalTabs {
            app.moveTerminalTabs(to: TerminalTabsSetting(stored: tabs))
            changed.append("terminal_tabs")
        }
        // The window column: every window, as the View menu and Settings › General change it.
        if let shown = change.windowColumnShown {
            app.showsWindowColumn = shown
            changed.append("window_column")
            if !asked {
                let columnKey: String? = KeyboardShortcuts.shared.chord(for: "toggleWindowColumn:")?.display
                GitToast.whenFree {
                    guard let front = (NSApp.keyWindow?.windowController as? TerminalWindowController)?.window ?? controller?.window else { return }
                    GitToast.show(WindowColumnSettings.grantedLine(shown: shown, key: columnKey), in: front)
                }
            }
        }
        if let folded = change.windowColumnFolded {
            app.windowColumnExpanded = !folded
            changed.append("window_column_folded")
        }
        if let side = change.windowColumnSide {
            app.setWindowColumnSide(side == "right" ? .right : .left)
            changed.append("window_column_side")
        }
        guard let controller, AppDelegate.shared.controllers.contains(where: { $0 === controller }) else { return changed }
        if let shown = change.sidebarShown {
            app.sidebarVisible = shown
            controller.setSidebarVisible(shown)
            changed.append("sidebar")
        }
        if let folded = change.terminalFolded {
            if folded { controller.collapseTerminal() } else { controller.expandTerminal() }
            changed.append("terminal_folded")
        }
        return changed
    }

    // MARK: settings

    /// A setting's value now.
    static func value(of setting: MCPSettings.Setting) -> MCPSettings.Value {
        let app = AppDelegate.shared!
        let notifications = NotificationSettings(defaults: .standard)
        switch setting.name {
        case "font_size": return .number(Double(app.fontSize))
        case "line_height": return .number((Double(app.editorLineHeight) * 100).rounded() / 100)
        case "soft_wrap": return .flag(app.softWrap)
        case "terminal_position": return .choice(app.terminalPosition.rawValue)
        case "notify_decisions": return .flag(notifications.decisions)
        case "notify_agent_finished": return .flag(notifications.agentFinished)
        case "notify_program_alerts": return .flag(notifications.programAlerts)
        case "notification_sound": return .flag(notifications.sound)
        case "notify_commands": return .choice(mcpName(notifications.commands))
        case "agent_spinner": return .choice(AgentSpinner.current.rawValue)
        case "sidebar_text_size": return .choice(SidebarSizing.scale.rawValue)
        case "agents_offer_tabs": return .flag(app.agentsOfferTabs)
        case "agents_bring_tabs_forward": return .choice(app.agentArrival.rawValue)
        case "open_projects_in": return .choice(app.projectTarget.mcpName)
        case "notify_threshold_seconds": return .number(Double(notifications.threshold.rawValue))
        default: return behaviourValue(of: setting)
        }
    }

    /// The terminal's font, colours, cursor and scrollback, where a new tab opens, what opens at launch, the
    /// sidebar's single click and the shortcut set, as Settings shows them.
    private static func behaviourValue(of setting: MCPSettings.Setting) -> MCPSettings.Value {
        let app = AppDelegate.shared!
        switch setting.name {
        case "terminal_font_family": return .choice(Preferences.terminalFontFamily ?? MCPSettings.defaultFont)
        case "terminal_font_size": return app.terminalOwnFontSize.map { .number(Double($0)) } ?? .choice(MCPSettings.sameAsEditor)
        case "appearance": return .choice(Preferences.appearance.rawValue)
        case "light_theme": return .choice(Theme.palettes.light.id)
        case "dark_theme": return .choice(Theme.palettes.dark.id)
        case "terminal_colours": return .choice(Preferences.terminalPalette == nil ? "next_term" : "imported")
        case "terminal_cursor": return .choice(Preferences.terminalCursorShape.rawValue)
        case "terminal_cursor_blink": return .flag(Preferences.terminalCursorBlinks)
        case "terminal_scrollback": return .number(Double(Preferences.terminalScrollback))
        case "terminal_option_as_meta": return .flag(Preferences.optionAsMeta)
        case "new_tab_folder": return .choice(Preferences.terminalStartFolder.stored)
        case "at_launch": return .choice(LaunchSettings(defaults: .standard).opens.mcpName)
        case "sidebar_single_click": return .flag(app.sidebarSingleClickOpens)
        case "shortcut_set": return .choice(KeyboardShortcuts.shared.preset.mcpName)
        case "agents_open_as_chat": return .choice(ChatFirst.chatAgents().joined(separator: ","))
        case "chat_token_usage": return .flag(LiveChatView.showsTokenUsage)
        default: return .flag(false)
        }
    }

    /// Why a change checked against the allowlist still can't be made here (nil: it can): imported colours need
    /// colours an import brought over, which Settings keeps.
    static func refusal(_ setting: MCPSettings.Setting, _ value: MCPSettings.Value) -> String? {
        if setting.name == "terminal_colours", value == .choice("imported"), Preferences.customTerminalPalette == nil {
            return "No import has brought terminal colours over, so terminal_colours takes only next_term here; nothing was changed. list_import_sources and preview_import bring colours over from another terminal."
        }
        return nil
    }

    /// Sets a value the way the menus and Settings do, so it applies at once.
    static func apply(_ setting: MCPSettings.Setting, _ value: MCPSettings.Value) {
        let app = AppDelegate.shared!
        switch (setting.name, value) {
        case ("font_size", .number(let size)): app.setFontSize(CGFloat(size))
        case ("line_height", .number(let factor)): app.editorLineHeight = CGFloat(factor)
        case ("soft_wrap", .flag(let on)): app.applyImported(.softWrap(on))
        case ("terminal_position", .choice(let position)): app.applyImported(.terminalPosition(position))
        case ("notify_decisions", .flag(let on)): UserDefaults.standard.set(on, forKey: NotificationSettings.Key.decisions)
        case ("notify_agent_finished", .flag(let on)): UserDefaults.standard.set(on, forKey: NotificationSettings.Key.agentFinished)
        case ("notify_program_alerts", .flag(let on)): UserDefaults.standard.set(on, forKey: NotificationSettings.Key.programAlerts)
        case ("notification_sound", .flag(let on)): UserDefaults.standard.set(on, forKey: NotificationSettings.Key.sound)
        case ("notify_commands", .choice(let name)):
            if let choice = CommandNotifications.allCases.first(where: { mcpName($0) == name }) {
                UserDefaults.standard.set(choice.rawValue, forKey: NotificationSettings.Key.commands)
            }
        case ("agent_spinner", .choice(let name)): if let choice = AgentSpinner(rawValue: name) { AgentSpinner.current = choice }
        case ("sidebar_text_size", .choice(let name)): if let scale = SidebarTextScale(rawValue: name) { SidebarSizing.scale = scale }
        case ("agents_offer_tabs", .flag(let on)): app.agentsOfferTabs = on
        case ("agents_bring_tabs_forward", .choice(let name)): if let mode = AgentArrival.Mode(rawValue: name) { app.agentArrival = mode }
        case ("open_projects_in", .choice(let name)): if let target = ProjectOpening.Setting(mcpName: name) { app.projectTarget = target }
        case ("notify_threshold_seconds", .number(let seconds)):
            if let threshold = WorkThreshold(rawValue: Int(seconds)) { UserDefaults.standard.set(threshold.rawValue, forKey: NotificationSettings.Key.threshold) }
        default: applyBehaviour(setting, value)
        }
        // Settings › Notifications shows it, if open.
        if setting.name.hasPrefix("notif") { NotificationCenter.default.post(name: NotificationsMenu.changed, object: nil) }
    }

    /// The terminal's settings, what opens at launch, the sidebar's single click and the shortcut set, as Settings
    /// sets them; each Settings tab that shows one is told, as after an import.
    private static func applyBehaviour(_ setting: MCPSettings.Setting, _ value: MCPSettings.Value) {
        let app = AppDelegate.shared!
        switch (setting.name, value) {
        case ("terminal_font_family", .choice(let family)): app.setTerminalFontFamily(family == MCPSettings.defaultFont ? nil : family)
        case ("terminal_font_size", .number(let size)): app.setTerminalFontSize(CGFloat(size))
        case ("terminal_font_size", .choice): app.setTerminalFontSize(nil)
        case ("appearance", .choice(let raw)): Preferences.appearance = AppAppearance(stored: raw)
        case ("light_theme", .choice(let id)): Preferences.lightTheme = id
        case ("dark_theme", .choice(let id)): Preferences.darkTheme = id
        case ("terminal_colours", .choice(let name)):
            // Imported: the colours Settings keeps from the last import, as its Colours menu offers them.
            app.setTerminalPalette(name == "imported" ? Preferences.customTerminalPalette : nil)
        case ("terminal_cursor", .choice(let raw)): if let shape = CursorShape(rawValue: raw) { app.setTerminalCursor(shape: shape) }
        case ("terminal_cursor_blink", .flag(let on)): app.setTerminalCursor(blinks: on)
        case ("terminal_scrollback", .number(let lines)): app.setTerminalScrollback(Int(lines))
        case ("terminal_option_as_meta", .flag(let on)): app.applyImported(.optionAsMeta(on))
        case ("new_tab_folder", .choice(let stored)): Preferences.terminalStartFolder = StartFolder(stored: stored)
        case ("at_launch", .choice(let name)):
            guard let opens = LaunchOpens(mcpName: name) else { return }
            var launch = LaunchSettings(defaults: .standard)
            launch.opens = opens
            launch.save(.opens, to: .standard)
            // Settings › General and the Welcome window's At launch pop-up show it.
            NotificationCenter.default.post(name: LaunchSettings.changed, object: nil)
            return
        case ("sidebar_single_click", .flag(let on)): app.sidebarSingleClickOpens = on
        case ("shortcut_set", .choice(let name)):
            // As Settings › Keyboard Shortcuts switches it: the preset under the user's own keys, which stay.
            if let preset = KeymapPreset(mcpName: name) { KeyboardShortcuts.shared.preset = preset }
        case ("chat_token_usage", .flag(let on)): LiveChatView.showsTokenUsage = on
        case ("agents_open_as_chat", .choice(let list)):
            // Each agent's Opens as (Settings › Agents): the listed ones Chat, the others Terminal. New sessions only.
            let chat = Set(list.split(separator: ",").map(String.init))
            for id in ChatFirst.agentIDs { ChatFirst.set(id, asChat: chat.contains(id)) }
        default: return
        }
        NotificationCenter.default.post(name: ImportCoordinator.changed, object: nil)
    }

    /// A command notification choice as MCP names it: in_another_app, always, never.
    private static func mcpName(_ choice: CommandNotifications) -> String {
        switch choice {
        case .inAnotherApp: return "in_another_app"
        case .always: return "always"
        case .never: return "never"
        }
    }

    static func same(_ a: MCPSettings.Value, _ b: MCPSettings.Value) -> Bool {
        if case .number(let x) = a, case .number(let y) = b { return abs(x - y) < 0.001 }
        return a == b
    }

    /// settings_get: the settings agents may change, and the layout as set_layout answers it (none with no window open).
    static func settingsList(_ context: Context) -> [String: Any] {
        let settings: [[String: Any]] = MCPSettings.allowlist.map { setting in
            ["name": setting.name, "title": setting.title, "value": value(of: setting).json, "takes": setting.takes]
        }
        var list: [String: Any] = [
            "settings": settings,
            "note": "settings_set changes these, and nothing else. set_layout changes the layout: the project sidebar, the window column, and the terminal's place, tabs and fold.",
        ]
        if case .success(let controller) = layoutWindow([:], context) { list["layout"] = layout(of: controller) }
        return list
    }

    static func setSettings(_ arguments: [String: Any], _ context: Context, reply: @escaping Reply) {
        let asked: [(MCPSettings.Setting, MCPSettings.Value)]
        switch MCPSettings.changes(arguments["values"]) {
        case .failure(let error): return reply(MCPControl.fail(error.text))
        case .success(let changes): asked = changes
        }
        if let refused = asked.lazy.compactMap({ refusal($0.0, $0.1) }).first { return reply(MCPControl.fail(refused)) }
        let changes = asked.filter { !same(value(of: $0.0), $0.1) }
        guard !changes.isEmpty else { return reply(MCPControl.ok(["changed": [String](), "note": "Those values are set already."])) }
        let lines = changes.map { "\($0.0.title): \(value(of: $0.0).text) → \($0.1.text)" }
        approve(Ask(title: "An agent asks to change settings", details: lines.joined(separator: "\n")), context, reply: reply) { approved, window in
            window?.finish()
            for (setting, value) in changes { apply(setting, value) }
            var values: [String: Any] = [:]
            for (setting, _) in changes { values[setting.name] = value(of: setting).json }
            reply(MCPControl.ok(["changed": changes.map(\.0.name), "values": values, "approved": approved]))
        }
    }
}

extension TerminalWindowController {
    /// zoom_pane: `tab` fills its tab (nil: every pane comes back), as Maximize Pane does for the focused
    /// pane. The zoomed pane takes the window's keyboard, since the one that had it may be hidden now.
    /// Bringing the panes back keeps the keyboard where it is: in the pane that had it, or in the editor.
    func setZoomed(_ tab: TerminalTab?, in group: PaneGroup) {
        let paneHadKeyboard = group.panes.contains { window?.firstResponder === $0.view }
        group.zoomed = tab
        if let tab { group.focused = tab }
        group.layout()
        window?.contentView?.layoutSubtreeIfNeeded()
        if group === activeGroup, tab != nil || paneHadKeyboard { window?.makeFirstResponder(group.focused.view) }
        group.updateDimming()
        refreshVisibility()
        refresh()
    }
}
