#if DEBUG
import AppKit
import NextTermCore

/// An agent session as a chat (plan 047 U6): `nxtrm agent gemini` with the ACP stand-in first on the PATH, started as a
/// chat. The chat is drawn from the session's journal: a reply shows, a permission is the card and its choice answers
/// the session's menu, the composer types into its input line, and the terminal button shows Next Term's text view and
/// back. Every action is called directly, never as a synthetic click.
extension SelfTest {
    static func agentChatChecks() async {
        guard let app = AppDelegate.shared else { return }
        // Every needs-you it showed cleared within 2 s of what should clear it (plan 050 R21).
        let missesBefore = app.statusAccuracy.missCount
        defer {
            check(app.statusAccuracy.missCount == missesBefore, "agent chat: the status check counts no miss",
                  "\(app.statusAccuracy.missCount - missesBefore) missed: \(app.statusAccuracy.misses.suffix(3))")
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), let binary = Bundle.main.executablePath else {
            return note("agent chat: skipped, no /usr/bin/python3 for the stand-in agent")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("nt-agent-chat-\(UUID().uuidString.prefix(8))")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let standIn = folder.appendingPathComponent("gemini")
        try? acpAgentStandIn.write(to: standIn, atomically: true, encoding: .utf8)
        chmod(standIn.path, 0o755)

        let savedSetting = LiveChatView.isOn
        LiveChatView.isOn = true
        let holder = app.openWindow(directory: folder.path)
        guard let tab = holder.tabs.first, let window = holder.window,
              let group = holder.groups.first(where: { $0.contains(tab) }) else {
            LiveChatView.isOn = savedSetting
            return check(false, "agent chat: the window has a tab")
        }
        let pane = group.paneView(tab)
        var journal: String?
        defer {
            pane.setChat(shown: false)
            LiveChatView.isOn = savedSetting
            window.close()
            try? fm.removeItem(at: folder)
        }
        window.makeKeyAndOrderFront(nil)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "agent chat: the tab starts its shell") }

        // Started as a chat, as the sheet's "Show as chat" and new_tab's view start it.
        AgentChatWatch.started(tab, asChat: true)
        tab.view.send(txt: "PATH=\(ShellQuote.quote(folder.path)):$PATH \(ShellQuote.quote(binary)) --cli agent gemini\r")
        let reported = await wait(15) { AgentSessionSocket.reports[tab.id]?.journal != nil }
        journal = AgentSessionSocket.reports[tab.id]?.journal
        check(reported && journal.map { ACPSessionJournal.isJournal($0, socket: MCPControlServer.shared.path) } == true,
              "agent chat: the session reports its journal, in the app's agent-chat folder", journal ?? "none")
        if let journal {
            let mode = ((try? fm.attributesOfItem(atPath: journal)[.posixPermissions]) as? Int) ?? 0
            check(mode == 0o600, "agent chat: the journal is the user's alone (0600)", String(mode, radix: 8))
        }
        let opened = await wait(5) { holder.refreshPaneHeaders(); return pane.showsChat }
        guard opened, let chat = pane.liveChat, case .session = chat.source else {
            return check(false, "agent chat: a session started as a chat shows its chat once it reports")
        }
        check(true, "agent chat: a session started as a chat shows its chat once it reports")
        let tip = pane.chatStrip.terminalButton.toolTip ?? ""
        check(tip.contains("without Gemini CLI\u{2019}s own screen") && tip.contains("text view"),
              "agent chat: the terminal button says the session has no screen of its agent's own", tip)

        check(chat.composer.textView.placeholder.hasPrefix("Message Gemini CLI"), "agent chat: the composer names the session's agent",
              chat.composer.textView.placeholder)
        // A prompt from the composer, as soon as the chat shows (the agent may not be ready yet: it is held, never lost):
        // typed into the session's input line, and the reply shows.
        func says(_ words: String) -> Bool { chat.shownBlocks.contains { "\($0.content)".contains(words) } }
        chat.composer.textView.string = "hello there"
        chat.composer.submit()
        let replied = await wait(15) { says("You said: hello there") }
        check(replied && says("hello there") && says("Read README.md"),
              "agent chat: the composer's prompt runs a turn, held until the agent is ready if it wasn't; the prompt, the tool call and the reply show",
              chat.shownBlocks.map { "\($0.content)" }.joined(separator: " | "))
        await pause(0.4)
        check(!chat.showsStateRows, "agent chat: with the turn over, no working row or card shows")

        // The usage the agent itself reported (usage_update): one quiet line under the composer, tinted near the limit.
        let usageShown = await wait(3) { !chat.usageLine.isHidden }
        let usageWords = chat.usageLine.stringValue
        var tinted = false
        chat.usageLine.attributedStringValue.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: chat.usageLine.attributedStringValue.length)) { value, _, _ in
            // The chat's attention colour, as the line's own appearance draws it (a dynamic colour is never the same object).
            guard let colour = value as? NSColor else { return }
            chat.usageLine.effectiveAppearance.performAsCurrentDrawingAppearance {
                if colour.usingColorSpace(.sRGB) == Theme.chat(.attention).usingColorSpace(.sRGB) { tinted = true }
            }
        }
        check(usageShown && usageWords == "184k tokens \u{00B7} 92% of context" && tinted
              && chat.usageLine.toolTip?.hasPrefix("Context: 184,000 of 200,000 tokens") == true,
              "agent chat: the agent's own usage shows as one line under the composer, the percent tinted near the limit",
              "\(usageWords) — \(chat.usageLine.toolTip ?? "no tip")")
        await screenshot(window, suffix: "agent-chat-usage")
        LiveChatView.showsTokenUsage = false
        chat.refresh()
        check(chat.usageLine.isHidden, "agent chat: with Show token usage in chat off, the line is gone")
        LiveChatView.showsTokenUsage = true
        chat.refresh()

        // An edit whose result sends its output alone (plan 050 U7): its change row stays, with its counts.
        chat.composer.textView.string = "patch app.py"
        chat.composer.submit()
        let patched = await wait(10) { says("You said: patch app.py") }
        let changeRows: [ChatChange] = chat.shownBlocks.compactMap { block in
            if case .change(let change) = block.content { return change } else { return nil }
        }
        check(patched && changeRows.map { "\($0.path) +\($0.added) \($0.removed)" } == ["app.py +1 1"],
              "agent chat: an edit's change row stays after its result, with the change's own counts",
              changeRows.map { "\($0.path) +\($0.added) -\($0.removed)" }.joined(separator: ", "))
        // The agent's mode change (plan 050 R8) is one quiet row, drawn in the transcript.
        let quietRows: [ChatQuiet] = chat.shownBlocks.compactMap { block in
            if case .quiet(let quiet) = block.content { return quiet } else { return nil }
        }
        check(quietRows.map(\.text) == ["Mode: plan"] && chat.transcript.textView.string.contains("Mode: plan"),
              "agent chat: the agent's mode change shows as one quiet row",
              quietRows.map(\.text).joined(separator: ", "))

        // A long command (plan 050 R25): the working row names it with its time, and its last lines show under it as
        // they stream, the latest within a second; the time goes on.
        chat.composer.textView.string = "compile slowly"
        chat.composer.submit()
        let named = await wait(6) { chat.workingWords?.hasPrefix("Command \u{00B7} make all") == true }
        let firstWords = chat.workingWords ?? ""
        let firstTail = chat.workingTailLines
        await pause(1.3)
        let laterWords = chat.workingWords ?? ""
        let laterTail = chat.workingTailLines
        func part(_ lines: [String]) -> Int { lines.last.flatMap { Int($0.replacingOccurrences(of: "Compiling part ", with: "")) } ?? 0 }
        func time(_ words: String) -> Int { Int(words.components(separatedBy: " \u{00B7} ").last?.replacingOccurrences(of: "\u{00A0}s", with: "").replacingOccurrences(of: " s", with: "") ?? "") ?? -1 }
        check(named && laterTail.count <= ChatProgress.tailLines && part(laterTail) >= part(firstTail) + 4 && time(laterWords) > time(firstWords),
              "agent chat: a long command's row names it with its time, and its latest output lines show as they stream",
              "\(firstWords) \(firstTail) then \(laterWords) \(laterTail); last block "
              + (chat.shownBlocks.last.map { "\($0.content)" }.map { String($0.prefix(160)) } ?? "none"))
        await screenshot(window, suffix: "agent-chat-progress")
        let finished = await wait(8) { says("You said: compile slowly") && chat.workingWords == nil }
        check(finished, "agent chat: the working row goes when the turn ends", chat.workingWords ?? "gone")

        // A permission: the card from the session's own request; a choice answers the session's menu.
        chat.composer.textView.string = "please rm it"
        chat.composer.submit()
        let started = CACurrentMediaTime()
        let carded = await wait(8) { chat.showsCard }
        let seconds = CACurrentMediaTime() - started
        check(carded && seconds < 2, "agent chat: what the agent writes shows within a second or so (the prompt's paste, its Return, the turn, the card)",
              String(format: "%.2f s", seconds))
        let names: [String] = chat.card.decision?.choices.map { $0.name } ?? []
        check(carded && names == ["Allow once", "Always allow", "Reject"] && chat.card.decision?.title == "Run rm -rf build",
              "agent chat: the permission is the card, with the agent's options and its action",
              "\(names), \(chat.card.decision?.title ?? "no card")")
        // The tab's state follows the session's report, a moment after the journal line the card is drawn from.
        let asking = await wait(3) { tab.status.state == TabState.attention }
        check(asking, "agent chat: the tab asks, as answer_agent and notifications see it",
              tab.status.state.rawValue)
        // What "Yes" runs, its risk in words, and its row waiting for the user (plan 050 R16, R19).
        let words = chat.card.shownWords
        check(words.preview == ["rm -rf build"] && words.risk == "Deletes files \u{00B7} can't undo" && words.stale.isEmpty,
              "agent chat: the card shows the whole command and its risk in words", "\(words)")
        let waitingRow = await wait(3) { chat.transcript.textView.string.contains("Waiting for you") }
        check(waitingRow, "agent chat: the call the card asks about reads Waiting for you")
        // With the composer empty and the window key, the card has the keyboard (R17).
        let keyed = await wait(2) { chat.card.hasKeyboard }
        check(keyed || !window.isKeyWindow, "agent chat: the card takes the keyboard when the composer is empty",
              "key window \(window.isKeyWindow), keyWindow \(NSApp.keyWindow?.title ?? "none"), active \(NSApp.isActive)")
        await screenshot(window, suffix: "agent-chat-card")
        // ↓ moves the selection, ↑ back, and Return answers the selected choice (Reject, the third).
        await pause(ChatDecisionCard.guardInterval + 0.1)
        chat.card.press(keyCode: 125)
        chat.card.press(keyCode: 125)
        chat.card.press(keyCode: 125)
        let movedDown = chat.card.selected
        chat.card.press(keyCode: 126)
        chat.card.press(keyCode: 125)
        check(movedDown == 2 && chat.card.selected == 2, "agent chat: the arrows move the card's selection, round neither end",
              "\(movedDown), \(chat.card.selected)")
        chat.card.press(keyCode: 36, characters: "\r")
        let rejected = await wait(8) { says("Permission answer: no") && !chat.showsCard }
        check(rejected && tab.status.state != TabState.attention, "agent chat: Return answers the card's selected choice, Reject here",
              chat.shownBlocks.suffix(3).map { "\($0.content)" }.joined(separator: " | "))
        check(!chat.transcript.textView.string.contains("Waiting for you"), "agent chat: once answered, no row waits")

        // A card that comes while the terminal shows is said once when the chat shows again, and not again on the next
        // switch (plan 050 R24): the chat is built again each time, the card's announcement is the tab's.
        let said = LiveChatView.announced.count
        chat.composer.textView.string = "rm it again"
        chat.composer.submit()
        pane.chatStrip.onPick?(false)
        _ = await wait(3) { !pane.showsChat }
        let askedAway = await wait(8) { tab.status.state == TabState.attention }
        pane.chatStrip.onPick?(true)
        let cardBack = await wait(3) { pane.liveChat?.showsCard == true }
        await pause(0.6)
        let once = LiveChatView.announced.count - said
        pane.chatStrip.onPick?(false)
        _ = await wait(3) { !pane.showsChat }
        pane.chatStrip.onPick?(true)
        _ = await wait(3) { pane.liveChat?.showsCard == true }
        await pause(0.6)
        let twice = LiveChatView.announced.count - said
        check(askedAway && cardBack && once == 1 && twice == 1,
              "agent chat: a card that came while the terminal showed is announced once, and not again after another switch",
              "asked \(askedAway), card \(cardBack), announced \(once) then \(twice), key \(window.isKeyWindow), "
              + "keyWindow \(NSApp.keyWindow?.title ?? "none"), active \(NSApp.isActive)")
        // The same command asked again after a No says so (AE3).
        let again = pane.liveChat?.card.shownWords.stale ?? ""
        check(again.contains("Asked again"), "agent chat: the same command asked again after a No says Asked again", again)
        // With a draft, Tab moves the keyboard to the card and the draft stays (R17).
        if let live = pane.liveChat {
            window.makeFirstResponder(live.composer.textView)
            live.composer.textView.string = "a draft"
            live.refresh()
            let took = live.composer.onTab?() == true
            check(took && live.card.hasKeyboard && live.composer.textView.string == "a draft",
                  "agent chat: with a draft, Tab moves to the card and the draft is kept")
            live.composer.textView.string = ""
        }
        pane.liveChat?.card.onChoose?(2)
        _ = await wait(8) { pane.liveChat?.showsCard == false && tab.status.state != TabState.attention }

        // Next Term's windows are dark (TerminalWindowController): one appearance to see.
        await screenshot(window, suffix: "agent-chat")

        // The terminal button: Next Term's text view of the same session, and back.
        pane.chatStrip.onPick?(false)
        let terminal = await wait(3) { !pane.showsChat && !tab.view.isHidden }
        check(terminal && flatScreen(tab).contains("Permission answer: no"),
              "agent chat: the terminal button shows the session's text view, the same turns in it",
              String(flatScreen(tab).suffix(200)))
        pane.chatStrip.onPick?(true)
        let back = await wait(3) { pane.showsChat }
        // Shown at once: the session's feed stayed while the terminal showed.
        check(back && pane.liveChat.map { chat in chat.shownBlocks.contains { "\($0.content)".contains("Permission answer: no") } } == true,
              "agent chat: the chat button brings the chat back, the whole session in it")

        // switch_view works on these tabs as on a live chat tab.
        var result: MCPServer.CallResult?
        MCPControl.call("switch_view", ["tab_id": tab.id.uuidString.lowercased(), "view": "terminal"], caller: nil) { result = $0 }
        _ = await wait(5) { result != nil }
        check(result?.isError == false && !pane.showsChat, "agent chat: switch_view shows the session's terminal", result?.text ?? "no answer")

        // Ended and closed: the journal goes with the tab.
        tab.view.send(txt: "\u{04}")
        _ = await wait(6) { !tab.status.running }
        holder.remove(tab)
        if let journal {
            check(await wait(3) { !fm.fileExists(atPath: journal) }, "agent chat: the tab's journal is removed when it closes", journal)
        }
    }
}
#endif
