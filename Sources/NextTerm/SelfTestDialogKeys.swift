import AppKit
import NextTermCore

#if DEBUG
/// Tab, Shift-Tab, Return, Space and Escape through real dialogs as the keyboard sends them, with Keyboard navigation
/// (Full Keyboard Access) off: a close confirm over a busy tab (by ⌘W and by the tab bar), an approval panel after a
/// click into it, Rename Project's sheet and an agent's question card in a project window (DialogKeys).
extension SelfTest {
    static func dialogKeysChecks(_ c: TerminalWindowController, proj: URL) async {
        guard let window = c.window else { return check(false, "dialog keys: the project window") }
        note("dialog keys: Keyboard navigation is \(NSApp.isFullKeyboardAccessEnabled ? "on" : "off") on this Mac; checked as with it off")
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        guard await wait(3, { NSApp.isActive && window.isKeyWindow }) else {
            return check(false, "dialog keys: the window has the keyboard", notFrontmost(window))
        }
        await dialogCloseConfirmChecks(c, window: window, proj: proj)
        await dialogApprovalChecks()
        await dialogRenameChecks(c, window: window)
        await dialogCardChecks(window)
    }

    private static func dialogTitle(_ view: NSView?) -> String {
        guard let view else { return "nothing" }
        if let button = view as? NSButton { return button.title.isEmpty ? String(describing: type(of: button)) : button.title }
        return String(describing: type(of: view))
    }

    /// The control the keyboard is at in `window`: the button Tab reached, else the field or view with the keyboard.
    private static func dialogAt(_ window: NSWindow) -> String {
        if let control = DialogKeys.focused, control.window === window { return dialogTitle(control) }
        var responder = window.firstResponder as? NSView
        if let text = responder as? NSTextView, text.isFieldEditor { responder = text.delegate as? NSView }
        return responder.map { "field:" + dialogTitle($0) } ?? "nothing"
    }

    private static func ringShows(in window: NSWindow) -> Bool {
        window.contentView?.subviews.last is FocusRingOverlay && DialogKeys.focused?.window === window
    }

    /// Closing a tab where something runs asks first, by ⌘W (requestClose) as by the tab bar (closeTabs): Return with
    /// nothing reached keeps it (Cancel is the default, Close Tab destroys), Tab goes through Close Tab and Cancel and
    /// round, Shift-Tab back, Cancel giving up its Return while Close Tab is reached, Escape cancels, and Tab then Return on
    /// Close Tab closes it.
    private static func dialogCloseConfirmChecks(_ c: TerminalWindowController, window: NSWindow, proj: URL) async {
        let tab = c.addTab(directory: proj.path)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "dialog keys: a tab's shell starts for the close confirm") }
        tab.view.send(txt: "sleep 300\r")
        guard await wait(8, { tab.closeNote != nil }) else { return check(false, "dialog keys: the tab is busy with sleep") }
        func ask(commandW: Bool) async -> NSWindow? {
            guard let group = c.groups.first(where: { $0.panes.contains { $0 === tab } }) else { return nil }
            if commandW { c.requestClose(tab) } else { c.closeTabs([group]) }
            guard await wait(3, { window.attachedSheet?.isKeyWindow == true }) else { return nil }
            return window.attachedSheet
        }
        func open() -> Bool { c.groups.contains { $0.panes.contains { $0 === tab } } }

        func returnKey(_ sheet: NSWindow) -> String {
            DialogKeys.stops(in: sheet).compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" }?.title ?? "none"
        }
        for commandW in [true, false] {
            let way = commandW ? "⌘W" : "the tab bar"
            guard let sheet = await ask(commandW: commandW) else {
                return check(false, "dialog keys: closing a busy tab by \(way) asks in a sheet with the keyboard")
            }
            let buttons: [NSButton] = DialogKeys.stops(in: sheet).compactMap { $0 as? NSButton }
            let key = returnKey(sheet)
            check(key == "Cancel" && buttons.first { $0.title == "Close Tab" }?.hasDestructiveAction == true,
                  "dialog keys: a close confirm by \(way) has Cancel as its Return default, never Close Tab", "Return: \(key); \(buttons.map(\.title))")
            pressKey(sheet, code: 36, [])
            check(await wait(3) { window.attachedSheet == nil } && open(), "dialog keys: Return with nothing reached cancels (\(way)), the tab stays")
        }

        guard let again = await ask(commandW: false) else { return check(false, "dialog keys: the confirm asks again") }
        var visited: [String] = []
        var heldWhileClose = false
        for _ in 0..<3 {
            pressKey(again, code: 48, [])
            visited.append(dialogAt(again))
            if visited.last == "Close Tab" { heldWhileClose = returnKey(again) == "none" }
        }
        let ring = ringShows(in: again)
        await screenshot(again, suffix: "-dialog-keys-close-confirm")
        pressKey(again, code: 48, [.shift])
        let back = dialogAt(again)
        check(Set(visited.prefix(2)) == ["Close Tab", "Cancel"] && visited[2] == visited[0] && back == visited[1] && ring,
              "dialog keys: Tab goes through the confirm's buttons and round, Shift-Tab back, with a focus ring",
              "Tab: \(visited), Shift-Tab: \(back), ring \(ring)")
        check(heldWhileClose, "dialog keys: while Close Tab is reached, Cancel gives up its Return (one cue for what Return does)")
        pressKey(again, code: 53, [])
        check(await wait(3) { window.attachedSheet == nil } && open(), "dialog keys: Escape cancels the confirm")

        guard let last = await ask(commandW: true) else { return check(false, "dialog keys: the confirm asks a third time") }
        var reached = false
        for _ in 0..<3 where !reached {
            pressKey(last, code: 48, [])
            reached = DialogKeys.focused.map(dialogTitle) == "Close Tab"
        }
        pressKey(last, code: 36, [])
        let closed = await wait(5) { !open() }
        check(reached && closed, "dialog keys: Tab to Close Tab in the ⌘W confirm, then Return, presses it: the tab closes",
              "reached \(reached), open \(open())")
        if open() { await endSheets(over: window, with: .alertSecondButtonReturn); tab.view.send(txt: "\u{3}") }
    }

    /// An agent's approval panel opens without the keyboard: Return answers nothing. A click in it gives it the keyboard;
    /// Tab goes through Don't Ask Again, Decline and Approve; Return presses the one reached, Space too, Escape declines.
    private static func dialogApprovalChecks() async {
        final class Answers { var approved = 0, declined = 0, stopped = 0 }
        let answers = Answers()
        func panel() -> AgentApprovalWindow {
            let request = AgentApprovalWindow.Request(title: "The self-test asks to check the keys", requester: "the self-test",
                                                      agentWords: nil, details: "Nothing runs.", approveTitle: "Approve",
                                                      stopTitle: ApprovalLayout.stopTitle)
            let shown = AgentApprovalWindow(request, approve: { (window: AgentApprovalWindow) in
                answers.approved += 1
                window.finish() // answered: its close is no decline
            }, decline: { (stop: Bool) in
                if stop { answers.stopped += 1 } else { answers.declined += 1 }
            })
            shown.present()
            return shown
        }
        func click(_ window: NSWindow) async -> Bool {
            let point = NSPoint(x: 12, y: (window.contentView?.bounds.height ?? 100) - 12)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                  pressure: type == .leftMouseUp ? 0 : 1) {
                    NSApp.sendEvent(event)
                }
            }
            return await wait(3) { window.isKeyWindow }
        }

        let first = panel()
        guard let window = first.window, await wait(3, { window.isVisible }) else { return check(false, "dialog keys: the approval panel shows") }
        check(!window.isKeyWindow, "dialog keys: an approval panel opens without the keyboard")
        check(window.level == .floating && window.collectionBehavior.contains(.canJoinAllSpaces)
              && window.collectionBehavior.contains(.fullScreenAuxiliary),
              "dialog keys: an approval panel floats in front of other apps, on the Space in use")
        if let front = NSApp.keyWindow { pressKey(front, code: 36, []) }
        await pause(0.3)
        check(answers.approved == 0 && answers.declined == 0, "dialog keys: a Return meant elsewhere answers no approval panel")
        guard await click(window) else { return check(false, "dialog keys: a click in the approval panel gives it the keyboard") }
        pressKey(window, code: 36, [])
        await pause(0.3)
        check(answers.approved == 0, "dialog keys: Return with nothing reached presses no Approve (the panels keep no default)")
        var visited: [String] = []
        for _ in 0..<3 {
            pressKey(window, code: 48, [])
            visited.append(dialogAt(window))
        }
        check(visited == [ApprovalLayout.stopTitle, "Decline", "Approve"] && ringShows(in: window),
              "dialog keys: Tab goes through an approval panel's Don't Ask Again, Decline and Approve, with a focus ring", "\(visited)")
        await screenshot(window, suffix: "-dialog-keys-approval")
        pressKey(window, code: 36, [])
        check(await wait(3) { answers.approved == 1 }, "dialog keys: Return presses Approve once Tab reached it")
        if window.isVisible { window.close() }

        let second = panel()
        if let other = second.window, await wait(3, { other.isVisible }), await click(other) {
            pressKey(other, code: 48, [])
            pressKey(other, code: 48, [])
            let at = dialogAt(other)
            pressKey(other, code: 49, [])
            let declined = await wait(3) { answers.declined == 1 }
            check(at == "Decline" && declined, "dialog keys: Space presses the button Tab reached (Decline)", at)
            if other.isVisible { other.close() }
        } else {
            check(false, "dialog keys: a second approval panel takes the keyboard after a click")
        }

        let third = panel()
        if let other = third.window, await wait(3, { other.isVisible }), await click(other) {
            pressAppKey(other, "\u{1b}", code: 53)
            check(await wait(3) { answers.declined == 2 }, "dialog keys: Escape declines an approval panel")
            if other.isVisible { other.close() }
        } else {
            check(false, "dialog keys: a third approval panel takes the keyboard after a click")
        }
    }

    /// Rename Project…: the name field has the keyboard; Tab goes on to the buttons and back to the field; Tab to Cancel
    /// and Return cancels, nothing renamed.
    private static func dialogRenameChecks(_ c: TerminalWindowController, window: NSWindow) async {
        guard let root = c.sidebar.root?.path else { return note("dialog keys: Rename Project skipped, the sidebar shows no project") }
        let before = ProjectNames.name(of: root)
        c.sidebar.renameProject()
        guard await wait(3, { window.attachedSheet?.isKeyWindow == true }), let sheet = window.attachedSheet else {
            return note("dialog keys: Rename Project skipped, its sheet did not open (a plain window's sidebar)")
        }
        _ = await wait(2) { dialogAt(sheet).hasPrefix("field:") }
        let start = dialogAt(sheet)
        var visited: [String] = []
        for _ in 0..<3 {
            pressKey(sheet, code: 48, [])
            visited.append(dialogAt(sheet))
        }
        check(start.hasPrefix("field:") && Set(visited.prefix(2)) == ["Rename", "Cancel"] && visited[2].hasPrefix("field:"),
              "dialog keys: Rename Project's Tab goes from the name to Rename and Cancel, then back to the name", "\(start) → \(visited)")
        // A button reached, then the keyboard back in the name by another way than Tab (as a shortcut would): Space types.
        var onButton = false
        for _ in 0..<3 where !onButton {
            pressKey(sheet, code: 48, [])
            onButton = DialogKeys.focused?.window === sheet
        }
        let field = DialogKeys.stops(in: sheet).first { $0 is NSTextField } as? NSTextField
        if onButton, let field {
            sheet.makeFirstResponder(field)
            pressKey(sheet, code: 49, [])
            await pause(0.2)
            let typed = (field.currentEditor()?.string ?? field.stringValue).hasSuffix(" ")
            check(window.attachedSheet === sheet && DialogKeys.focused == nil && typed,
                  "dialog keys: with the keyboard back in a field, Space types there and presses no button reached before",
                  "sheet open \(window.attachedSheet === sheet), reached \(DialogKeys.focused.map(dialogTitle) ?? "none"), typed \(typed)")
            pressKey(sheet, code: 51, []) // the space back out
        } else {
            check(false, "dialog keys: Rename Project's Tab reaches a button again", "reached \(onButton)")
        }
        var reached = false
        for _ in 0..<3 where !reached {
            pressKey(sheet, code: 48, [])
            reached = DialogKeys.focused.map(dialogTitle) == "Cancel"
        }
        pressKey(sheet, code: 36, [])
        let ended = await wait(3) { window.attachedSheet == nil }
        check(reached && ended && ProjectNames.name(of: root) == before,
              "dialog keys: Tab to Cancel and Return cancels Rename Project, the name as it was")
        await endSheets(over: window, with: .alertSecondButtonReturn)
    }

    /// An agent's question card, in the project window with the keyboard, its keys sent through the app as the keyboard's
    /// go: Tab and Shift-Tab move through its choices as the arrows do, and past either end give the keyboard back to the
    /// composer; Return picks the choice selected.
    private static func dialogCardChecks(_ window: NSWindow) async {
        guard let content = window.contentView else { return check(false, "dialog keys: the project window's content for the card") }
        let card = ChatDecisionCard()
        var backs = 0
        var picked: Int?
        card.onTabBack = { backs += 1 }
        card.onChoose = { picked = $0 }
        let decision = ChatDecision.from(question: "Which one?", choices: ["One", "Two", "Three"], highlighted: 0, escape: nil)
        card.frame = NSRect(x: 20, y: 20, width: 420, height: 200)
        content.addSubview(card)
        let before = window.firstResponder
        defer {
            card.removeFromSuperview()
            window.makeFirstResponder(before)
        }
        card.show(decision, agent: "the self-test", sizes: ChatTextSizes(base: ChatTextSizes.standard), draftWaits: false, fresh: true)
        window.makeKeyAndOrderFront(nil)
        guard window.makeFirstResponder(card), await wait(2, { window.isKeyWindow }) else {
            return check(false, "dialog keys: the question card takes the keyboard", notFrontmost(window))
        }
        await pause(ChatDecisionCard.guardInterval + 0.1)
        pressKey(window, code: 48, [])
        let one = card.selected
        pressKey(window, code: 48, [])
        let two = card.selected
        pressKey(window, code: 48, [])
        let pastEnd = backs
        pressKey(window, code: 48, [.shift])
        let shiftBack = card.selected
        pressKey(window, code: 36, [])
        check(one == 1 && two == 2 && pastEnd == 1 && shiftBack == 1 && picked == 1,
              "dialog keys: a question card's Tab and Shift-Tab move through its choices, past the end back to the composer, Return picks",
              "Tab \(one), \(two), back \(pastEnd), Shift-Tab \(shiftBack), picked \(picked.map(String.init) ?? "none")")
    }
}
#endif
