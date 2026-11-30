import AppKit
import NextTermCore

#if DEBUG
/// The owner's everyday-use scenarios for the chat (plan 050, "Everyday-use scenarios"), on stand-in Command Code agents
/// in a home of the test's own: a script named command-code that writes its session (a prompt, a tool row to unfold and
/// enough replies to scroll), waits at its prompt, and asks "Do you want to make this edit…?" when its ask file appears.
/// 1. A project opened from a nextterm://open link, an agent started in it, the tab switched to chat.
/// 2. Two agents side by side in panes of one tab: each pane's chat, needs-you and Needs You entry are its own agent's,
///    also when the other agent writes later, and after each pane goes to the terminal and back.
/// 3. Merge All Windows with a second project's chat window in full screen: tab switches, a tear-off and a merge again;
///    the chats keep their unfolded rows and reading place, the keyboard follows the tab in front, and no window is left
///    behind.
/// 4. Switching between waiting agents: Go to Next Agent Needing You, a nextterm://tab link, the window column and ⌘1/⌘2
///    each land on the right chat with the keyboard in it, and answering one agent clears its needs-you alone.
/// NEXTTERM_SELFTEST_ONLY=everyday runs it alone.
extension SelfTest {
    static func everydayChecks() async {
        guard let app = AppDelegate.shared else { return }
        let fm = FileManager.default
        let base: String = canonicalPath(NSTemporaryDirectory()) + "/nt-everyday-\(getpid())"
        let home: String = base + "/home", bin: String = base + "/bin", sessions: String = base + "/home/.commandcode/projects/p"
        let first: String = base + "/alpha", second: String = base + "/beta"
        try? fm.removeItem(atPath: base)
        for folder in [sessions, bin, first, second] { try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        // Each agent's session as it starts and the reply after its question is answered: by its id, the folder it runs in.
        func seed(_ id: String, folder: String) {
            var lines: [String] = [
                Self.everydayLine(["type": "session", "version": 3, "id": id, "cwd": folder]),
                Self.everydayLine(["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Task for agent \(id)"]]]]),
                Self.everydayLine(["type": "message", "message": ["role": "assistant", "content": [
                    ["type": "tool_use", "id": "run-\(id)", "name": "run_command", "input": ["command": "make \(id)"]]]]]),
                Self.everydayLine(["type": "message", "message": ["role": "user", "content": [
                    ["type": "tool_result", "tool_use_id": "run-\(id)",
                     "content": (1...40).map { "make \(id): line \($0)" }.joined(separator: "\n")]]]]),
            ]
            lines += (0..<30).map { (n: Int) -> String in
                Self.everydayLine(["type": "message", "message": ["role": "assistant", "content": [
                    ["type": "text", "text": "Reply \(n) from agent \(id): the build passed and the tests ran in about a minute."]]]])
            }
            try? lines.joined().write(toFile: base + "/seed-\(id).jsonl", atomically: true, encoding: .utf8)
            try? Self.everydayLine(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "text", "text": "Agent \(id) made the edit after your answer."]]]])
                .write(toFile: base + "/answered-\(id).jsonl", atomically: true, encoding: .utf8)
        }
        seed("a", folder: first)
        seed("b", folder: first)
        seed("c", folder: second)
        let script: String = """
            #!/bin/sh
            \(stopsOnCtrlC)
            id="$1"
            base=\(ShellQuote.quote(base))
            session=\(ShellQuote.quote(sessions))/"$id".jsonl
            cat "$base/seed-$id.jsonl" > "$session"
            idle() { printf '\\033[2J\\033[HAgent %s is ready.\\r\\n\\r\\n  ? for shortcuts\\r\\n' "$id"; }
            idle
            while [ -d "$base" ]; do
              if [ -e "$base/ask-$id" ]; then
                rm -f "$base/ask-$id"
                printf '\\033[2J\\033[HDo you want to make this edit to %s.txt?\\r\\n\u{276F} 1. Yes\\r\\n  2. Yes, and don'"'"'t ask again this session\\r\\n  3. No, and tell Command Code what to do differently (esc)\\r\\n' "$id"
                read answer
                cat "$base/answered-$id.jsonl" >> "$session"
                idle
              fi
              \(standInWait("0.1"))
            done
            """
        try? script.write(toFile: bin + "/command-code", atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/command-code")

        let savedHome: String = LiveChatWatch.home, savedSetting: Bool = LiveChatView.isOn
        let savedFirst: Bool = ChatFirst.opensAsChat("commandcode")
        let savedTabbing: (suppressed: Bool, automatic: Bool) = (WindowTabbing.suppressed, NSWindow.allowsAutomaticWindowTabbing)
        LiveChatWatch.home = home
        LiveChatView.isOn = true
        ChatFirst.set("commandcode", asChat: false) // the tab is switched to chat by hand, as scenario 1 says
        var made: [TerminalWindowController] = []
        defer {
            for controller in made where !controller.hasClosed {
                for tab in controller.tabs { tab.view.send(txt: "\u{03}") }
                if let window = controller.window {
                    if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
                    if window.tabGroup?.windows.count ?? 0 > 1 { window.moveTabToNewWindow(nil) }
                }
            }
            for controller in made where !controller.hasClosed { controller.window?.close() }
            LiveChatWatch.home = savedHome
            LiveChatView.isOn = savedSetting
            ChatFirst.set("commandcode", asChat: savedFirst)
            WindowTabbing.suppressed = savedTabbing.suppressed
            NSWindow.allowsAutomaticWindowTabbing = savedTabbing.automatic
            try? fm.removeItem(atPath: base)
        }
        /// Starts the stand-in agent `id` in `tab` and waits for its chat buttons.
        func start(_ id: String, in tab: TerminalTab, of controller: TerminalWindowController) async -> Bool {
            _ = await wait(20) { tab.status.integrated }
            tab.view.send(txt: ShellQuote.quote(bin + "/command-code") + " " + id + "\r")
            _ = await wait(10) { fm.fileExists(atPath: sessions + "/\(id).jsonl") }
            return await wait(8) {
                controller.refreshPaneHeaders()
                return controller.paneView(of: tab)?.chatStrip.isHidden == false
            }
        }

        // MARK: 1. Open a project, start an agent, switch the tab to chat

        LinkHandler.follow(URL(string: "nextterm://open?path=" + (first.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? first))!)
        guard await wait(5, { app.controllers.contains { $0.project == first && !$0.hasClosed } }),
              let alpha = app.controllers.first(where: { $0.project == first && !$0.hasClosed }),
              let alphaWindow = alpha.window, let tabA = alpha.activeTab else {
            return check(false, "everyday 1: a nextterm://open link opens the project in a window")
        }
        made.append(alpha)
        check(await wait(3) { NSApp.keyWindow === alphaWindow }, "everyday 1: the project opened from a link is in front with the keyboard",
              "key \(NSApp.keyWindow?.title ?? "none")")
        guard await start("a", in: tabA, of: alpha), let paneA = alpha.paneView(of: tabA) else {
            return check(false, "everyday 1: the agent started in the project's tab offers its chat", "agent \(String(describing: tabA.localAgent))")
        }
        paneA.chatStrip.chatButton.performClick(nil)
        guard await wait(3, { paneA.showsChat }), let chatA = paneA.liveChat else {
            return check(false, "everyday 1: the chat button switches the tab to its chat")
        }
        let shownA: Bool = await wait(6) { Self.everydayWords(chatA).contains("Reply 29 from agent a") }
        check(shownA && Self.everydayWords(chatA).contains("Task for agent a") && Self.everydayKeyboard(chatA),
              "everyday 1: the tab shows its agent's chat, with its prompt and replies, and the keyboard in the chat",
              String(Self.everydayWords(chatA).prefix(300)))
        await screenshot(alpha, suffix: "-everyday-open")

        // MARK: 2. Several agents in panes of one tab

        guard let tabB = alpha.split(vertical: true, from: tabA), await start("b", in: tabB, of: alpha),
              let paneB = alpha.paneView(of: tabB) else {
            return check(false, "everyday 2: a second agent starts in a pane beside the first")
        }
        paneB.setChat(shown: true)
        guard await wait(3, { paneB.showsChat }), let chatB = paneB.liveChat else {
            return check(false, "everyday 2: the second pane shows its chat")
        }
        _ = await wait(6) { Self.everydayWords(chatB).contains("Reply 29 from agent b") }
        // The first agent writes after the second started: its file is the folder's newest. Each pane keeps its own.
        Self.everydayAppend(sessions + "/a.jsonl", "Later words from agent a.")
        await pause(6.5) // past the feeds' next look (every 5 s once found)
        func own(_ chat: LiveChatView?, _ id: String, not other: String) -> Bool {
            let words: String = chat.map(Self.everydayWords) ?? ""
            return words.contains("Task for agent \(id)") && !words.contains("Task for agent \(other)")
        }
        check(own(paneA.liveChat, "a", not: "b") && own(paneB.liveChat, "b", not: "a")
              && Self.everydayWords(paneA.liveChat).contains("Later words from agent a."),
              "everyday 2: two agents in one project's panes: each pane's chat is its own agent's, also after the other writes",
              "first: \(Self.everydayPath(paneA.liveChat)), second: \(Self.everydayPath(paneB.liveChat))")
        // Each pane to the terminal and back: still its own.
        for pane in [paneA, paneB] {
            pane.setChat(shown: false)
            _ = await wait(3) { !pane.showsChat }
            pane.setChat(shown: true)
            _ = await wait(3) { pane.showsChat }
        }
        await pause(0.5)
        check(own(paneA.liveChat, "a", not: "b") && own(paneB.liveChat, "b", not: "a"),
              "everyday 2: each pane switched to the terminal and back shows its own agent's chat again",
              "first: \(Self.everydayPath(paneA.liveChat)), second: \(Self.everydayPath(paneB.liveChat))")
        // The second asks: its pane alone needs you, and Needs You lists it alone.
        try? Data().write(to: URL(fileURLWithPath: base + "/ask-b"))
        let asked: Bool = await wait(6) { tabB.status.state == .attention }
        _ = await wait(3) { paneB.liveChat?.card.isHidden == false }
        app.refreshWindowIndex()
        let listed: [UUID] = app.windowIndex.waiting.map(\.tab)
        check(asked && tabA.status.state != .attention && listed.contains(tabB.id) && !listed.contains(tabA.id)
              && paneB.liveChat?.card.isHidden == false && paneA.liveChat?.card.isHidden != false,
              "everyday 2: the agent that asks marks its own pane, its own chat's card and its own Needs You entry, not its neighbour's",
              "states \(tabA.status.state.rawValue)/\(tabB.status.state.rawValue), listed \(listed.count), "
                  + "cards \(paneA.liveChat?.card.isHidden == false)/\(paneB.liveChat?.card.isHidden == false)")
        await screenshot(alpha, suffix: "-everyday-panes")

        // MARK: 3. Merge windows, one in full screen; switch, tear off, merge again

        WindowTabbing.suppressed = false
        NSWindow.allowsAutomaticWindowTabbing = true
        let beta = app.openWindow(directory: second, project: second)
        made.append(beta)
        guard let betaWindow = beta.window, let tabC = beta.activeTab, await start("c", in: tabC, of: beta),
              let paneC = beta.paneView(of: tabC) else {
            return check(false, "everyday 3: a second project's window starts its agent")
        }
        paneC.setChat(shown: true)
        guard await wait(3, { paneC.showsChat }), let chatC = paneC.liveChat,
              await wait(6, { Self.everydayWords(chatC).contains("Reply 29 from agent c") }) else {
            return check(false, "everyday 3: the second project's tab shows its chat")
        }
        // What the user set in each chat: a row unfolded and a reading place in the middle.
        func unfoldAndPark(_ chat: LiveChatView, _ id: String) async {
            if let row = Self.everydayTool(chat, "run-\(id)"), row.tool.expanded != true { chat.transcript.onLink?(.toggle(row.id)) }
            await pause(0.5) // the unfold is drawn, its row held in place, before the reading place is set
            let clip = chat.transcript.scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, chat.transcript.textView.frame.height / 3)))
            chat.transcript.scrollView.reflectScrolledClipView(clip)
            chat.window?.displayIfNeeded()
        }
        guard let shownA = paneA.liveChat else { return check(false, "everyday 3: the first pane shows its chat") }
        await unfoldAndPark(shownA, "a")
        await unfoldAndPark(chatC, "c")
        await pause(0.5)
        let placeA = paneA.liveChat?.transcript.topBlock(), placeC = paneC.liveChat?.transcript.topBlock()
        func kept(_ pane: PaneView, _ id: String, _ place: (id: String, offset: CGFloat)?) -> Bool {
            guard pane.showsChat, let chat = pane.liveChat, let row = Self.everydayTool(chat, "run-\(id)"), row.tool.expanded == true,
                  let place, let now = chat.transcript.topBlock() else { return false }
            // The same block at the top, at the same height within 2 pt, also after the window changed size (full screen,
            // a tab bar over it) and the text wrapped again.
            let drift: CGFloat = now.offset - place.offset
            if abs(drift) > 2 { note(String(format: "everyday: chat %@ reads its top block %.1f pt off", id, drift)) }
            return now.id == place.id && abs(drift) <= 2
        }
        let windowsBefore: Int = NSApp.windows.filter { $0.isVisible && $0.windowController is TerminalWindowController }.count

        betaWindow.toggleFullScreen(nil)
        let full: Bool = await wait(8) { betaWindow.styleMask.contains(.fullScreen) }
        await pause(1)
        check(full, "everyday 3: the second project's window goes full screen")
        guard await bringToFront(alphaWindow) else { return note("everyday 3: skipped, " + notFrontmost(alphaWindow)) }
        alphaWindow.mergeAllWindows(nil)
        let mergedAll: Bool = await wait(8) { alphaWindow.tabGroup?.windows.contains(betaWindow) == true }
        // Merged into a full-screen window, the group moves into its space: an animation of a second or two.
        let hostKey: Bool = await wait(8) { NSApp.keyWindow === alphaWindow || NSApp.keyWindow === betaWindow }
        note("everyday 3: merged, full screen \(alphaWindow.styleMask.contains(.fullScreen))/\(betaWindow.styleMask.contains(.fullScreen)), "
             + "key \(NSApp.keyWindow.map { "\($0.className) \($0.title)" } ?? "none"), active \(NSApp.isActive)")
        check(mergedAll && hostKey, "everyday 3: Merge All Windows takes in the window that was full screen",
              "group \(alphaWindow.tabGroup?.windows.count ?? 0), full \(betaWindow.styleMask.contains(.fullScreen)), "
                  + "key \(NSApp.keyWindow?.title ?? "none")")
        // Switch tabs in the group: the keyboard goes with the tab in front, into its chat.
        alphaWindow.tabGroup?.selectedWindow = betaWindow
        betaWindow.makeKeyAndOrderFront(nil)
        let onBeta: Bool = await wait(6) { NSApp.keyWindow === betaWindow }
        let betaKeys: Bool = paneC.liveChat.map(Self.everydayKeyboard) ?? false
        alphaWindow.tabGroup?.selectedWindow = alphaWindow
        alphaWindow.makeKeyAndOrderFront(nil)
        let onAlpha: Bool = await wait(6) { NSApp.keyWindow === alphaWindow }
        let focusedA: LiveChatView? = alpha.activeGroup?.focused === tabB ? paneB.liveChat : paneA.liveChat
        let alphaKeys: Bool = focusedA.map(Self.everydayKeyboard) ?? false
        check(onBeta && betaKeys && onAlpha && alphaKeys,
              "everyday 3: switching tabs in the merged window gives the keyboard to the chat of the tab in front",
              "beta key \(onBeta), in its chat \(betaKeys), alpha key \(onAlpha), in its chat \(alphaKeys); "
                  + "responder \(String(describing: NSApp.keyWindow?.firstResponder))")
        await screenshot(alpha, suffix: "-everyday-merged")
        check(kept(paneA, "a", placeA) && kept(paneC, "c", placeC),
              "everyday 3: merged, both chats keep their unfolded row and reading place",
              "\(String(describing: placeA)) → \(String(describing: paneA.liveChat?.transcript.topBlock())); "
                  + "\(String(describing: placeC)) → \(String(describing: paneC.liveChat?.transcript.topBlock()))")
        // Tear one off, then merge again.
        alphaWindow.tabGroup?.selectedWindow = betaWindow
        betaWindow.makeKeyAndOrderFront(nil)
        _ = await wait(3) { NSApp.keyWindow === betaWindow }
        betaWindow.moveTabToNewWindow(nil)
        let torn: Bool = await wait(5) { (alphaWindow.tabGroup?.windows.count ?? 1) == 1 && (betaWindow.tabGroup?.windows.count ?? 1) == 1 }
        await pause(1)
        check(torn && betaWindow.isVisible && alphaWindow.isVisible && kept(paneC, "c", placeC) && kept(paneA, "a", placeA),
              "everyday 3: a tab torn off is a window of its own again, both chats as they were",
              "torn \(torn), visible \(alphaWindow.isVisible)/\(betaWindow.isVisible)")
        guard await bringToFront(alphaWindow) else { return note("everyday 3: merge again skipped, " + notFrontmost(alphaWindow)) }
        alphaWindow.mergeAllWindows(nil)
        let again: Bool = await wait(5) { alphaWindow.tabGroup?.windows.contains(betaWindow) == true }
        await pause(1)
        let windowsAfter: [NSWindow] = NSApp.windows.filter { $0.isVisible && $0.windowController is TerminalWindowController }
        let ghosts: [String] = NSApp.windows.filter { $0.isVisible && $0.windowController == nil && $0.contentView?.subviews.isEmpty != false
            && !($0 is NSPanel) && $0.frame.width > 100 }.map { "\($0.className) \($0.title)" }
        check(again && kept(paneA, "a", placeA) && kept(paneC, "c", placeC) && windowsAfter.count == windowsBefore && ghosts.isEmpty
              && NSApp.mainMenu?.items.isEmpty == false,
              "everyday 3: merged again, both chats keep their state, and no window is left behind",
              "merged \(again), windows \(windowsBefore) → \(windowsAfter.count), ghosts \(ghosts), kept \(kept(paneA, "a", placeA))/\(kept(paneC, "c", placeC)), "
                  + "chats \(paneA.showsChat)/\(paneC.showsChat), unfolded \(paneA.liveChat.flatMap { Self.everydayTool($0, "run-a")?.tool.expanded } ?? nil)/"
                  + "\(paneC.liveChat.flatMap { Self.everydayTool($0, "run-c")?.tool.expanded } ?? nil), "
                  + "\(String(describing: placeA)) → \(String(describing: paneA.liveChat?.transcript.topBlock())); "
                  + "\(String(describing: placeC)) → \(String(describing: paneC.liveChat?.transcript.topBlock()))")
        betaWindow.moveTabToNewWindow(nil)
        _ = await wait(5) { (alphaWindow.tabGroup?.windows.count ?? 1) == 1 }
        if betaWindow.styleMask.contains(.fullScreen) {
            betaWindow.toggleFullScreen(nil)
            _ = await wait(8) { !betaWindow.styleMask.contains(.fullScreen) }
        }
        WindowTabbing.suppressed = savedTabbing.suppressed
        NSWindow.allowsAutomaticWindowTabbing = savedTabbing.automatic

        // MARK: 4. Switch between waiting agents

        // Agent c asks too, after b: b has waited longer.
        try? Data().write(to: URL(fileURLWithPath: base + "/ask-c"))
        _ = await wait(6) { tabC.status.state == .attention }
        // A plain tab in front of the first window, so the switches below have somewhere to come from.
        let plain = alpha.addTab(directory: first)
        _ = await wait(20) { plain.status.integrated }
        guard await bringToFront(alphaWindow) else { return note("everyday 4: skipped, " + notFrontmost(alphaWindow)) }
        alpha.show(plain)
        app.goToNextAgentNeedingYou(nil)
        let wentB: Bool = await wait(3) { NSApp.keyWindow === alphaWindow && alpha.activeGroup?.focused === tabB }
        let bKeys: Bool = paneB.liveChat.map(Self.everydayKeyboard) ?? false
        check(wentB && bKeys, "everyday 4: Go to Next Agent Needing You lands on the agent waiting longest, in its chat with the keyboard",
              "key \(NSApp.keyWindow?.title ?? "none"), focused \(alpha.activeGroup?.focused.title ?? "none"), "
                  + "responder \(String(describing: alphaWindow.firstResponder))")
        // Answered from its chat's card: b's needs-you goes, c's stays.
        if let chat = paneB.liveChat, !chat.card.isHidden {
            alphaWindow.makeFirstResponder(chat.card)
            chat.card.press(keyCode: 36, characters: "\r")
        }
        let answered: Bool = await wait(6) { tabB.status.state != .attention }
        _ = await wait(4) { Self.everydayWords(paneB.liveChat).contains("Agent b made the edit after your answer.") }
        app.refreshWindowIndex()
        let left: [UUID] = app.windowIndex.waiting.filter { $0.state == .attention }.map(\.tab)
        check(answered && tabC.status.state == .attention && left == [tabC.id] && tabA.status.state != .attention,
              "everyday 4: answering one agent from its chat clears its needs-you alone; the other still waits",
              "b \(tabB.status.state.rawValue), c \(tabC.status.state.rawValue), waiting \(left.count)")
        // Again: the other window's agent, in its chat.
        app.goToNextAgentNeedingYou(nil)
        let wentC: Bool = await wait(3) { NSApp.keyWindow === betaWindow }
        check(wentC && (paneC.liveChat.map(Self.everydayKeyboard) ?? false),
              "everyday 4: pressed again, it goes to the other project's waiting agent, its chat with the keyboard",
              "key \(NSApp.keyWindow?.title ?? "none"), responder \(String(describing: betaWindow.firstResponder))")
        // A launcher's nextterm://tab link (Search Tabs) to the first agent: its chat, with the keyboard.
        LinkHandler.follow(URL(string: "nextterm://tab?id=" + tabA.id.uuidString)!)
        let linked: Bool = await wait(3) { NSApp.keyWindow === alphaWindow && alpha.activeGroup?.focused === tabA }
        check(linked && (paneA.liveChat.map(Self.everydayKeyboard) ?? false) && kept(paneA, "a", placeA),
              "everyday 4: a nextterm://tab link lands on that agent's chat, scrolled where it was left, with the keyboard",
              "linked \(linked), responder \(String(describing: alphaWindow.firstResponder))")
        // The window column: the other window's row brings it forward, on its chat.
        betaWindow.makeKeyAndOrderFront(nil)
        _ = await wait(3) { NSApp.keyWindow === betaWindow }
        alpha.show(plain)
        if let row = beta.windowColumn.button(for: alpha.indexID) {
            row.performClick(nil)
            let column: Bool = await wait(3) { NSApp.keyWindow === alphaWindow }
            check(column && alpha.activeTab === plain, "everyday 4: the window column's row brings that window forward, its tab as it was",
                  "key \(NSApp.keyWindow?.title ?? "none"), tab \(alpha.activeTab?.title ?? "none")")
        } else {
            note("everyday 4: the window column shows no row for the first window: not checked")
        }
        // ⌘1 to the agents' tab, ⌘2 to the plain one, ⌘1 back: the chat has the keyboard each time it shows.
        guard await bringToFront(alphaWindow) else { return note("everyday 4: tab keys skipped, " + notFrontmost(alphaWindow)) }
        let agentsIndex: Int = alpha.groups.firstIndex { $0.contains(tabA) } ?? 0
        let plainIndex: Int = alpha.groups.firstIndex { $0.contains(plain) } ?? 1
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        if agentsIndex < 9, plainIndex < 9 {
            pressKey(alphaWindow, code: codes[agentsIndex], .command)
            let toChat: Bool = alpha.activeIndex == agentsIndex
                && ((alpha.activeGroup?.focused).flatMap { alpha.paneView(of: $0)?.liveChat }.map(Self.everydayKeyboard) ?? false)
            pressKey(alphaWindow, code: codes[plainIndex], .command)
            let toPlain: Bool = alpha.activeIndex == plainIndex && alphaWindow.firstResponder === plain.view
            pressKey(alphaWindow, code: codes[agentsIndex], .command)
            let back: Bool = alpha.activeIndex == agentsIndex
                && ((alpha.activeGroup?.focused).flatMap { alpha.paneView(of: $0)?.liveChat }.map(Self.everydayKeyboard) ?? false)
            check(toChat && toPlain && back && kept(paneA, "a", placeA),
                  "everyday 4: ⌘-number keys land on the agents' tab with its chat's keyboard, and on a plain tab's terminal",
                  "to chat \(toChat), to plain \(toPlain), back \(back), responder \(String(describing: alphaWindow.firstResponder))")
        }
        // c is answered from its terminal: its needs-you goes, and nothing needs you after.
        tabC.view.send(txt: "\r")
        let cleared: Bool = await wait(6) { tabC.status.state != .attention }
        app.refreshWindowIndex()
        check(cleared && app.windowIndex.waiting.allSatisfy { $0.state != .attention },
              "everyday 4: the last agent answered, no needs-you is left", "c \(tabC.status.state.rawValue)")
        alpha.remove(plain)
    }

    private static func everydayLine(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
    }

    private static func everydayAppend(_ path: String, _ text: String) {
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(everydayLine(["type": "message", "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]).utf8))
        try? handle.close()
    }

    @MainActor private static func everydayWords(_ chat: LiveChatView?) -> String {
        (chat?.shownBlocks ?? []).map { "\($0.content)" }.joined(separator: " | ")
    }

    @MainActor private static func everydayPath(_ chat: LiveChatView?) -> String {
        guard let chat, case .live(let feed) = chat.source else { return "no feed" }
        return (feed.path as NSString?)?.lastPathComponent ?? "no file"
    }

    /// The keyboard is somewhere in `chat` (its composer, its card), its window key.
    @MainActor private static func everydayKeyboard(_ chat: LiveChatView) -> Bool {
        guard let window = chat.window, window.isKeyWindow, let view = window.firstResponder as? NSView else { return false }
        return view.isDescendant(of: chat)
    }

    /// The tool row of `call` in the chat, inside a group or not.
    @MainActor private static func everydayTool(_ chat: LiveChatView, _ call: String) -> (id: String, tool: ChatTool)? {
        for block in chat.shownBlocks {
            if case .tool(let tool) = block.content, tool.callID == call { return (block.id, tool) }
            if case .group(let group) = block.content {
                for member in group.members { if case .tool(let tool) = member.content, tool.callID == call { return (member.id, tool) } }
            }
        }
        return nil
    }
}
#endif
