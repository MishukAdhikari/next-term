import AppKit
import Quartz
import NextTermCore
import SwiftTerm

/// The live chat view of an agent tab (plan 041), with a stand-in Command Code in a home of the test's own: a script named
/// command-code that writes a session file, turns bracketed paste on and writes what it reads to a file. Checks:
/// - the terminal and chat buttons show for that tab and not for a plain shell;
/// - the chat shows the session's items, and an appended line within a second or two;
/// - the composer types into the agent as one paste and Return;
/// - the agent keeps running under the chat, and the terminal comes back with the keyboard;
/// - the setting off takes the buttons and the chat away;
/// - the layout (plan 041 follow-up): nothing wider than the view and no sideways scroller, even with a 400-character
///   unbroken line; the conversation and the composer share their leading edge; hidden rows leave no gap above the
///   composer; the floating terminal and chat buttons take no room;
/// - screenshots of the chat, narrow and wide, and of the terminal with the floating buttons;
/// - a 3 MB transcript opens with the earlier-messages marker, and Load earlier keeps the top visible block in place;
/// - what the user set in the chat survives a switch to the terminal and back (liveChatViewStateCheck);
/// - keyboard and VoiceOver reach the plan row, the rotors and the turn's end (liveChatAccessibilityCheck).
extension SelfTest {
    static func liveChatChecks() async {
        guard let app = AppDelegate.shared else { return }
        // Every needs-you it showed cleared within 2 s of what should clear it (plan 050 R21).
        let missesBefore = app.statusAccuracy.missCount
        defer {
            check(app.statusAccuracy.missCount == missesBefore, "live chat: the status check counts no miss",
                  "\(app.statusAccuracy.missCount - missesBefore) missed: \(app.statusAccuracy.misses.suffix(3))")
        }
        toolRowChecks()
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-livechat-\(getpid())"
        let home = base + "/home", project = base + "/project", bin = base + "/bin"
        try? fm.removeItem(atPath: base)
        for folder in [home + "/.commandcode/projects/p", project, bin] {
            try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        let session = home + "/.commandcode/projects/p/s1.jsonl", got = base + "/got"
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        let lines = [
            line(["type": "session", "version": 3, "id": "s1", "cwd": project]),
            line(["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Tidy the readme"]]]]),
            line(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "thinking", "thinking": "Read it first."],
                ["type": "tool_use", "id": "r1", "name": "read_file", "input": ["file_path": "README.md"]]]]]),
            line(["type": "message", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "r1",
                                                                              "content": [["type": "text", "text": "# Title\nold words"]]]]]]),
            line(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": "e1", "name": "edit_file",
                 "input": ["file_path": "README.md", "old_string": "old words", "new_string": "new words\nand a second line"]]]]]),
            line(["type": "message", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "e1", "content": "Edited."]]]]),
            line(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "text", "text": "Done. The readme now says **new words**, and:\n\n```sh\nnpm test\n```"]]]]),
        ]
        // The stand-in agent: the session file as it starts, then a program that takes pastes and keeps them.
        let script = """
            #!/bin/sh
            cat > \(ShellQuote.quote(session)) <<'NT_EOF'
            \(lines.joined())NT_EOF
            cols=$(tput cols 2>/dev/null || echo 80)
            printf '\\033[2J\\033[H%s\\r\\n' "$(printf '%*s' "$cols" '' | tr ' ' '-')"
            printf '\\033[2;%dHstatus 42%%\\r\\n' $((cols - 9))
            ( i=0; while [ -d \(ShellQuote.quote(base)) ]; do
                if [ -e \(ShellQuote.quote(base + "/tick")) ]; then i=$((i+1)); printf 'tick %d\\r\\n' "$i"; fi
                sleep 0.05
            done ) &
            stty raw -echo
            printf '\\033[?2004h'
            exec cat > \(ShellQuote.quote(got))
            """
        try? script.write(toFile: bin + "/command-code", atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/command-code")

        let savedHome = LiveChatWatch.home, savedSetting = LiveChatView.isOn, savedFirst = ChatFirst.opensAsChat("commandcode")
        LiveChatWatch.home = home
        LiveChatView.isOn = true
        ChatFirst.set("commandcode", asChat: true)
        let holder = app.openWindow(directory: project)
        guard let tab = holder.tabs.first, let window = holder.window,
              let group = holder.groups.first(where: { $0.contains(tab) }) else { return check(false, "live chat: the window has a tab") }
        let pane = group.paneView(tab)
        defer {
            pane.setChat(shown: false)
            tab.view.send(txt: "\u{03}")
            LiveChatWatch.home = savedHome
            LiveChatView.isOn = savedSetting
            ChatFirst.set("commandcode", asChat: savedFirst)
            window.close()
            try? fm.removeItem(atPath: base)
        }
        window.makeKeyAndOrderFront(nil)
        _ = await wait(20) { tab.status.integrated }
        holder.refreshPaneHeaders()
        check(pane.chatStrip.isHidden, "live chat: a plain shell shows no chat buttons")

        tab.view.send(txt: ShellQuote.quote(bin + "/command-code") + "\r")
        _ = await wait(10) { fm.fileExists(atPath: got) && tab.view.getTerminal().bracketedPasteMode }
        check(await wait(5) { holder.refreshPaneHeaders(); return !pane.chatStrip.isHidden },
              "live chat: a Command Code tab shows the terminal and chat buttons, floating in its corner",
              "agent \(String(describing: tab.localAgent)), program \(tab.status.program)")
        let terminalTop = tab.view.frame.maxY
        check(await wait(5) { holder.refreshPaneHeaders(); return pane.showsChat },
              "live chat: with Command Code's Opens as set to Chat (Settings › Agents), a new session's tab opens as its chat")
        check(pane.chatStrip.chatButton.toolTip == "Show this session as a chat",
              "live chat: the chat button's tip names no key (the command has none until the user gives it one)",
              pane.chatStrip.chatButton.toolTip ?? "none")

        pane.chatStrip.chatButton.performClick(nil)
        guard await wait(3, { pane.showsChat }), let chat = pane.liveChat else { return check(false, "live chat: the chat button shows the chat") }
        let shown = await wait(5) { chat.shownBlocks.count >= 6 } // prompt, thought, two tools, the change, the reply
        let words = chat.shownBlocks.map { "\($0.content)" }.joined(separator: " | ")
        check(shown && words.contains("Tidy the readme") && words.contains("read_file(README.md)") && words.contains("new words"),
              "live chat: the chat shows the session: the prompt, reasoning, tool rows, the edit and the reply", words)
        check(chat.shownBlocks.contains { if case .change(let change) = $0.content { return change.added == 2 && change.removed == 1 }; return false },
              "live chat: the edit shows as a change with its counts")
        check(window.firstResponder === chat.composer.textView, "live chat: the composer has the keyboard")
        check(chat.usageLine.isHidden, "live chat: an agent that records no usage Next Term reads shows no usage line, never an estimate")
        slashMenuChecks(chat.composer)

        // Appended by the agent as it works: shown within a second or two.
        if let handle = FileHandle(forWritingAtPath: session) {
            handle.seekToEndOfFile()
            handle.write(Data(line(["type": "message", "message": ["role": "assistant", "content": [["type": "text", "text": "One more thing."]]]]).utf8))
            try? handle.close()
        }
        check(await wait(3) { chat.shownBlocks.contains { "\($0.content)".contains("One more thing.") } },
              "live chat: a line the agent appends shows within a second or two")

        // A quiet row (plan 050 R12) in the live chat's own view: one dim line, a longer one folded to its first.
        let quietBlocks: [ChatBlock] = chat.shownBlocks + [
            ChatBlock(id: "selftest-quiet-1", content: .quiet(ChatQuiet(.info, "Auto-update installed a new version."))),
            ChatBlock(id: "selftest-quiet-2", content: .quiet(ChatQuiet(.commandOutput, "Total cost: $0.12\nTotal duration: 2m 3s"))),
        ]
        chat.transcript.show(quietBlocks, sizes: LiveChatView.sizes, offersTerminal: true)
        let quietText = chat.transcript.textView.string
        check(quietText.contains("Auto-update installed a new version.") && quietText.contains("Total cost: $0.12  +1 line")
              && !quietText.contains("Total duration"),
              "live chat: a quiet row renders as one line, a longer one folded to its first with how much more there is",
              String(quietText.suffix(200)))
        liveChatSubagentCheck(chat)
        #if DEBUG
        liveChatAccessibilityCheck(chat)
        #endif
        chat.refresh()
        await screenshot(window, suffix: "live-chat")
        #if DEBUG
        await liveChatIdentityCheck(chat, window: window)
        #endif

        // Layout: a 400-character unbroken line, as code and as a word, wraps inside the view at any width.
        let unbroken = String(repeating: "abcdefghij/", count: 37).prefix(400)
        if let handle = FileHandle(forWritingAtPath: session) {
            handle.seekToEndOfFile()
            handle.write(Data(line(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "text", "text": "A long one: \(unbroken)\n\n\(Self.proseSample)\n\n```\n\(unbroken)\n```"]]]]).utf8))
            try? handle.close()
        }
        _ = await wait(3) { chat.shownBlocks.contains { "\($0.content)".contains(String(unbroken.prefix(40))) } }
        let savedFrame = window.frame
        for (width, suffix) in [(520.0, "chat-narrow"), (1400.0, "chat-wide")] {
            window.setContentSize(NSSize(width: width, height: window.contentLayoutRect.height))
            window.contentView?.layoutSubtreeIfNeeded()
            chat.transcript.scrollToEnd()
            await pause(0.3)
            let fits = liveChatFits(chat)
            check(fits.ok, "live chat: at \(Int(width)) pt nothing is wider than the view and no sideways scroller shows", fits.detail)
            let lead = chat.transcript.columnLeading
            let lineWidth = chat.transcript.textView.textContainer?.size.width ?? 0
            let room = chat.transcript.bounds.width - 2 * CGFloat(ChatColumn.margin)
            check(abs(lead - CGFloat(ChatColumn.margin)) <= 1 && abs(lineWidth - room) <= 2,
                  "live chat: at \(Int(width)) pt the chat fills the pane's width less a margin either side, as the terminal does",
                  "leading \(lead), line \(lineWidth)")
            // Prose stops at about 90 characters where the column is wider than that; code keeps the whole width (KTD3).
            let measure = proseAndCodeLines(chat)
            #if DEBUG
            if width >= 1400 {
                check(chat.transcript.shownProseCap != nil && (80...95).contains(measure.prose) && measure.codeReachesEdge,
                      "live chat: at 1400 pt a paragraph of prose stops at about 90 characters, and code runs to the column\u{2019}s edge",
                      "longest prose line \(measure.prose) characters, code \(measure.detail)")
            } else {
                check(chat.transcript.shownProseCap == nil && measure.codeReachesEdge,
                      "live chat: at \(Int(width)) pt, narrower than the measure, prose has no cap and code still fills the column",
                      "longest prose line \(measure.prose) characters, code \(measure.detail)")
            }
            #endif
            await screenshot(window, suffix: "-" + suffix)
        }
        // Squeezed to almost nothing (a column or the sidebar opening) and grown again: the text is the visible width,
        // never wider, so nothing runs under the pane's edge and no scroller shows along the bottom.
        window.setContentSize(NSSize(width: 120, height: window.contentLayoutRect.height))
        window.contentView?.layoutSubtreeIfNeeded()
        await pause(0.2)
        window.setFrame(savedFrame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        await pause(0.2)
        let clipWidth = chat.transcript.scrollView.contentView.bounds.width
        check(abs(chat.transcript.textView.frame.width - clipWidth) <= 1 && liveChatFits(chat).ok,
              "live chat: squeezed to nothing and grown again, the text is the pane's width, never wider",
              "text \(chat.transcript.textView.frame.width), visible \(clipWidth)")

        let composerX = chat.composer.convert(chat.composer.bounds, to: chat).minX
        let textX = chat.transcript.convert(NSPoint(x: chat.transcript.columnLeading, y: 0), to: chat).x
        check(abs(composerX - textX) <= 1, "live chat: the conversation and the composer share their leading edge",
              "text \(textX), composer \(composerX)")
        if !chat.showsStateRows {
            let composerTop = chat.composer.convert(chat.composer.bounds, to: chat).maxY
            let gap = chat.transcript.frame.minY - composerTop
            check(gap >= 0 && gap <= 12, "live chat: with no rows showing, the composer sits right under the conversation",
                  "gap \(gap)")
        }
        check(abs(chat.frame.maxY - pane.header.frame.minY) < 0.5 && !pane.chatStrip.isHidden,
              "live chat: the floating terminal and chat buttons take no room; the chat starts at the pane's top",
              "chat top \(chat.frame.maxY), content top \(pane.header.frame.minY)")

        await liveChatShowAllCheck(chat, session: session)
        await liveChatChangesCheck(chat, session: session, project: project)
        await liveChatPictureCheck(chat, session: session)

        // The composer types into the agent's own prompt: one paste, then Return.
        chat.composer.text = "Also fix the title"
        chat.composer.submit()
        func read() -> String { (try? String(contentsOfFile: got, encoding: .utf8)) ?? "" }
        check(await wait(5) { read().contains("\u{1b}[200~Also fix the title\u{1b}[201~\r") },
              "live chat: the composer types into the agent as one paste and Return", read().debugDescription)
        #if DEBUG
        await liveChatReceiptCheck(chat, session: session)
        #endif
        check(tab.status.running && tab.view.frame.maxY == terminalTop, "live chat: the agent keeps running under the chat, its terminal untouched")

        pane.chatStrip.terminalButton.performClick(nil)
        check(await wait(3) { !pane.showsChat } && window.firstResponder === tab.view,
              "live chat: the terminal button brings the terminal back with the keyboard")
        // The terminal's prompt box, shown, never draws over the chat's own: showing the chat closes it, and it stays
        // closed back on the terminal, where ⇧⌘I opens it again.
        pane.setPromptBox(shown: true)
        if let box = pane.promptBox {
            pane.setChat(shown: true, focus: false)
            _ = await wait(2) { pane.showsChat }
            check(!pane.showsPromptBox && box.isHiddenOrHasHiddenAncestor && window.firstResponder === pane.liveChat?.composer.textView,
                  "live chat: showing the chat closes the terminal's prompt box, and the chat's composer has the keyboard")
            pane.setChat(shown: false)
            _ = await wait(2) { !pane.showsChat }
            check(!pane.showsPromptBox && window.firstResponder === tab.view,
                  "live chat: back on the terminal, its prompt box stays closed and the terminal has the keyboard")
            holder.togglePromptBox(nil)
            check(pane.showsPromptBox && window.firstResponder === box.textView, "live chat: ⇧⌘I opens the prompt box again")
            pane.setPromptBox(shown: false)
        } else {
            check(false, "live chat: the prompt box shows over the terminal")
        }
        // Over the terminal the buttons stay out of the agent's text until the pointer comes to the corner.
        pane.chatStrip.pointerNear(false)
        check(await wait(1) { pane.chatStrip.alphaValue < 0.01 } && !pane.chatStrip.isRevealed,
              "live chat: over the terminal, the buttons are hidden with the pointer away", "alpha \(pane.chatStrip.alphaValue)")
        await screenshot(window, suffix: "-toggle-terminal")
        pane.chatStrip.pointerNear(true)
        check(await wait(1) { pane.chatStrip.alphaValue > 0.99 } && pane.chatStrip.isRevealed,
              "live chat: over the terminal, the buttons fade in with the pointer in the corner", "alpha \(pane.chatStrip.alphaValue)")
        await screenshot(window, suffix: "-toggle-terminal-hover")
        pane.chatStrip.pointerNear(false)

        holder.toggleLiveChat(nil)
        check(await wait(3) { pane.showsChat }, "live chat: View › Show as Chat (⇧⌘J) shows it again")
        check(await wait(1) { pane.chatStrip.alphaValue > 0.99 } && pane.chatStrip.isRevealed,
              "live chat: over the chat, the buttons always show, the pointer away", "alpha \(pane.chatStrip.alphaValue)")
        LiveChatView.isOn = false
        holder.liveChatSettingChanged()
        check(await wait(3) { !pane.showsChat && pane.chatStrip.isHidden }, "live chat: turned off in Settings, the chat and its buttons go")
        LiveChatView.isOn = true
        holder.liveChatSettingChanged()
        check(!pane.chatStrip.isHidden, "live chat: turned on again, the buttons come back")

        // MCP (plan 041 U5): list_tabs gives the view, switch_view changes it, a plain shell's tab is refused.
        let id = tab.id.uuidString.lowercased()
        func call(_ tool: String, _ arguments: [String: Any]) async -> MCPServer.CallResult {
            await withCheckedContinuation { done in MCPControl.call(tool, arguments, caller: nil) { done.resume(returning: $0) } }
        }
        let toChat = await call("switch_view", ["tab_id": id, "view": "chat"])
        check(!toChat.isError && toChat.text.contains("\"chat\"") && pane.showsChat, "live chat: switch_view shows the chat", toChat.text)
        let listed = await call("list_tabs", [:])
        check(listed.text.contains("\"view\" : \"chat\"") || listed.text.contains("\"view\":\"chat\""),
              "live chat: list_tabs gives the tab's view")
        let toTerminal = await call("switch_view", ["tab_id": id, "view": "terminal"])
        check(!toTerminal.isError && !pane.showsChat, "live chat: switch_view brings the terminal back", toTerminal.text)
        let other = holder.tabs.count > 1 ? holder.tabs[1] : nil
        if let other {
            let refused = await call("switch_view", ["tab_id": other.id.uuidString.lowercased(), "view": "chat"])
            check(refused.isError, "live chat: switch_view refuses a tab with no chat view", refused.text)
        }
        await liveChatQuietAndSmooth(pane: pane, tab: tab, window: window, tickFlag: base + "/tick")
        pane.setChat(shown: true)
        if await wait(3, { pane.showsChat }), let live = pane.liveChat {
            #if DEBUG
            await liveChatLivePath(live, session: session, window: window, tickFlag: base + "/tick")
            #endif
            await liveChatPictureScroll(live, window: window, folder: base)
        } else {
            check(false, "live chat: the chat shows for the live path's timing")
        }
        #if DEBUG
        await liveChatViewStateCheck(pane: pane, tab: tab, window: window, session: session)
        #endif
        // Last, so its 3 MB stays out of the timing above.
        pane.setChat(shown: true)
        guard await wait(3, { pane.showsChat }), let shownAgain = pane.liveChat else { return check(false, "live chat: the chat shows again") }
        await liveChatEarlierCheck(shownAgain, folder: (session as NSString).deletingLastPathComponent, project: project)
    }

    /// The message the composer just sent says what became of it (plan 050 R41): "Sent" in the row under the
    /// conversation until the transcript has it, then "Accepted" under its prompt, the only receipt said plainly.
    #if DEBUG
    @MainActor static func liveChatReceiptCheck(_ chat: LiveChatView, session: String) async {
        func receipt() -> ChatReceipt? {
            chat.shownBlocks.last { if case .prompt(let text) = $0.content { return text == "Also fix the title" }; return false }?.receipt
        }
        check(await wait(2) { chat.workingWords == "Sent" } && receipt() == nil,
              "live chat: a message sent reads Sent until the transcript has it", chat.workingWords ?? "no row")
        if let handle = FileHandle(forWritingAtPath: session) {
            let record = ["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Also fix the title"]]]] as [String: Any]
            handle.seekToEndOfFile()
            handle.write((try? JSONSerialization.data(withJSONObject: record)) ?? Data())
            handle.write(Data("\n".utf8))
            try? handle.close()
        }
        check(await wait(3) { receipt() == ChatReceipt(.accepted, current: true) } && chat.workingWords != "Sent",
              "live chat: its prompt record shows it Accepted, under its prompt",
              "\(String(describing: receipt())), row \(chat.workingWords ?? "hidden")")
        let older = chat.shownBlocks.filter { $0.receipt != nil }.count
        check(older == 1, "live chat: only the message sent from the chat has a receipt", "\(older) receipts")
    }
    #endif

    /// A subagent's rows under its Task (plan 050 R13), in the live chat's own view: folded, the Task row says how many
    /// tools its subagent used and that one failed; unfolded, the failed one shows under it, set in.
    #if DEBUG
    /// Which agent this is, at a glance (plan 050 U31): the header names the tab's agent with its mark, its replies carry
    /// its accent and the user's prompts none, and Claude Code, Codex and OpenCode, light and dark, are screenshots to
    /// tell apart. The chat is drawn as its own agent's again after.
    @MainActor static func liveChatIdentityCheck(_ chat: LiveChatView, window: NSWindow) async {
        let own = chat.identity
        check(own.name == "Command Code" && chat.identityRow.words.name == "Command Code" && !chat.identityRow.isHidden,
              "live chat: the header names the tab\u{2019}s agent", chat.identityRow.words.name)
        let storage = chat.transcript.textView.textStorage ?? NSTextStorage()
        var accented = false, promptAccented = false
        for block in chat.shownBlocks {
            guard let range = chat.transcript.range(of: block.id), range.length > 0 else { continue }
            let marked = storage.attribute(.chatAccent, at: range.location, effectiveRange: nil) != nil
            switch block.content {
            case .message: accented = accented || marked
            case .prompt: promptAccented = promptAccented || marked
            default: break
            }
        }
        check(accented && !promptAccented, "live chat: the agent\u{2019}s replies carry its accent, the user\u{2019}s prompts none")
        let saved = window.appearance
        for kind in [AgentKind.claude, .codex, .opencode] {
            let agent = AgentIdentity(kind: kind)
            chat.transcript.agent = agent
            chat.identityRow.show(agent, model: kind == .claude ? "selftest-model" : nil, sizes: LiveChatView.sizes)
            chat.transcript.show(chat.shownBlocks, sizes: LiveChatView.sizes, offersTerminal: true)
            check(chat.identityRow.words.name == agent.name, "live chat: the header shows \(agent.name)", chat.identityRow.words.name)
            for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                window.appearance = NSAppearance(named: look)
                window.contentView?.layoutSubtreeIfNeeded()
                await screenshot(window, suffix: "-identity-\(kind.rawValue)-\(name)")
            }
        }
        window.appearance = saved
        chat.refresh()
        check(chat.identityRow.words.name == own.name, "live chat: drawn as its own agent again", chat.identityRow.words.name)
    }
    #endif

    @MainActor static func liveChatSubagentCheck(_ chat: LiveChatView) {
        func items(_ records: [[String: Any]], from: Int, subagent: LiveChat.Subagent? = nil) -> [LiveChat.Item] {
            records.enumerated().flatMap { (index: Int, record: [String: Any]) -> [LiveChat.Item] in
                let data = (try? JSONSerialization.data(withJSONObject: record)) ?? Data()
                return LiveChat.items(AgentRecordDecoder.records(line: data, format: .claude), at: from + index * 100, format: .claude,
                                      masks: false, subagent: subagent)
            }
        }
        func call(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
            ["type": "assistant", "isSidechain": true, "agentId": "s1",
             "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]]
        }
        func result(_ id: String, _ output: String, error: Bool) -> [String: Any] {
            ["type": "user", "isSidechain": true, "agentId": "s1",
             "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": output, "is_error": error]]]]
        }
        let subagent = LiveChat.Subagent(path: "/selftest/agent-s1.jsonl", agentID: "s1", toolUseID: "selftest-task")
        let main = items([["type": "assistant", "message": ["role": "assistant", "content": [
            ["type": "tool_use", "id": "selftest-task", "name": "Task", "input": ["description": "Check the build"]]]]]], from: 900_000_000)
        let sub = items([call("st-grep", "Grep", ["pattern": "import"]), result("st-grep", "a.swift:1", error: false),
                         call("st-bash", "Bash", ["command": "swift build --selftest"]), result("st-bash", "error: no such module", error: true)],
                        from: 0, subagent: subagent)
        guard let taskID = main.first?.id else { return check(false, "live chat: a Task row is made") }
        let base = chat.shownBlocks
        func text(_ expanded: Set<String>) -> String {
            let blocks = ChatPresentation.shown(base + LiveChat.blocks(main + sub, expanded: expanded), folder: nil, home: nil,
                                                expanded: expanded)
            chat.transcript.show(blocks, sizes: LiveChatView.sizes, offersTerminal: true)
            return chat.transcript.textView.string
        }
        let folded = text([])
        check(folded.contains("Task(Check the build)") && folded.contains("2 tools") && folded.contains("1 failed")
              && !folded.contains("swift build --selftest"),
              "live chat: a folded Task row says how many tools its subagent used and that one failed", String(folded.suffix(200)))
        let unfolded = text([taskID])
        check(unfolded.contains("Bash(swift build --selftest)") && unfolded.contains("Failed"),
              "live chat: unfolded, the subagent's failed call shows under its Task", String(unfolded.suffix(300)))
    }

    /// A tool output past the view's caps (plan 050 AE1), its failure on its last line: unfolded it is capped, and
    /// Show all draws that last line. Folded again after, so the timing that follows lays out what it did before.
    @MainActor static func liveChatShowAllCheck(_ chat: LiveChatView, session: String) async {
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        let last = "FAIL: 1 of 3001 tests failed"
        let rows: [String] = (1...3_000).map { "ok \($0) - case \($0) passes" } + [last]
        if let handle = FileHandle(forWritingAtPath: session) {
            handle.seekToEndOfFile()
            handle.write(Data((line(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": "long1", "name": "run_command", "input": ["command": "swift test"]]]]])
                + line(["type": "message", "message": ["role": "user", "content": [
                    ["type": "tool_result", "tool_use_id": "long1", "content": rows.joined(separator: "\n")]]]])).utf8))
            try? handle.close()
        }
        func toolBlock() -> (id: String, tool: ChatTool)? {
            for block in chat.shownBlocks { if case .tool(let tool) = block.content, tool.callID == "long1" { return (block.id, tool) } }
            return nil
        }
        guard await wait(3, { toolBlock()?.tool.output.isEmpty == false }), let found = toolBlock() else {
            return check(false, "live chat: a long tool output shows as a row")
        }
        check(found.tool.output.hasSuffix(last), "live chat: a 90 KB tool output is kept whole, its last line too",
              "\(found.tool.output.utf8.count) bytes")
        chat.transcript.onLink?(.toggle(found.id))
        _ = await wait(2) { toolBlock()?.tool.expanded == true }
        let text = chat.transcript.textView
        check(!text.string.contains(last), "live chat: unfolded, a long output is capped before Show all")
        _ = chat.transcript.textView(text, clickedOnLink: ChatLink.showAll(found.id).url, at: 0)
        check(text.string.contains(last), "live chat: Show all draws a long output's last line")
        chat.transcript.onLink?(.toggle(found.id))
        _ = await wait(2) { toolBlock()?.tool.expanded == false }
    }

    /// A 3 MB stand-in transcript (plan 050 R10): the agent moves to it, the chat opens at its tail with the
    /// earlier-messages marker first, and Load earlier puts the part before in while the block at the top of the view
    /// stays where it was on screen.
    @MainActor static func liveChatEarlierCheck(_ chat: LiveChatView, folder: String, project: String) async {
        guard case .live(let feed) = chat.source else { return }
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        let padding = String(repeating: "Words the agent wrote to pad the session out. ", count: 40)
        var text = line(["type": "session", "version": 3, "id": "s2", "cwd": project])
        var index = 0
        while text.utf8.count < 3 * 1_048_576 {
            text += line(["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Earlier question \(index)"]]]])
            text += line(["type": "message", "message": ["role": "assistant", "content": [["type": "text", "text": "Answer \(index). " + padding]]]])
            index += 1
        }
        let path = folder + "/s2.jsonl"
        FileManager.default.createFile(atPath: path, contents: Data(text.utf8))
        // A found file's feed looks for a moved one every 5 s (its clock restarts each time the chat shows): one look's wait.
        guard await wait(7, { feed.path == path && chat.shownBlocks.count > 10 }) else {
            return check(false, "live chat: a 3 MB transcript the agent moves to shows", feed.path ?? "no file")
        }
        let first = chat.shownBlocks.first
        check(first?.id == LiveChat.earlierID && "\(first.map { "\($0.content)" } ?? "")".contains("earlier(loading: false)"),
              "live chat: a 3 MB transcript opens at its tail with \u{201C}Earlier messages not shown \u{00B7} Load earlier\u{201D} first",
              first.map { "\($0.content)" } ?? "no blocks")
        let transcript = chat.transcript
        let clip = transcript.scrollView.contentView
        // A little way down from the top, so the block at the top of the view is a message, not the marker.
        if let container = transcript.textView.textContainer { transcript.textView.layoutManager?.ensureLayout(for: container) }
        clip.scroll(to: NSPoint(x: 0, y: 400))
        transcript.scrollView.reflectScrolledClipView(clip)
        guard let anchor = transcript.topBlock() else { return check(false, "live chat: the view has a block at its top") }
        let count = feed.items.count
        chat.transcript.onLink?(.loadEarlier)
        let loaded = await wait(5) { feed.items.count > count && !feed.loadingEarlier }
        await pause(0.2)
        let after = transcript.top(of: anchor.id).map { $0 - clip.bounds.minY }
        check(loaded && after.map { abs($0 - anchor.offset) <= 1 } == true,
              "live chat: Load earlier puts the earlier part in and the block at the top of the view stays in place",
              "items \(count) \u{2192} \(feed.items.count), offset \(anchor.offset) \u{2192} \(after.map { "\($0)" } ?? "gone")")
        check(chat.shownBlocks.first?.id == LiveChat.earlierID, "live chat: the marker stays until the file's first byte is read")
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Small scroll steps over the chat's transcript, up from the end and back: each step's main-thread time (the
    /// scroll and the drawing it causes), in ms, sorted.
    @MainActor static func scrollSteps(_ transcript: ChatTranscriptView, window: NSWindow) -> [Double] {
        let clip = transcript.scrollView.contentView
        let document = transcript.textView
        transcript.scrollToEnd()
        window.displayIfNeeded()
        var steps: [Double] = []
        var y = clip.bounds.origin.y
        let top = -transcript.scrollView.contentInsets.top
        for direction in [-1.0, 1.0] {
            for _ in 0..<150 {
                y = max(top, min(document.frame.height - clip.bounds.height, y + direction * 14))
                let started = CACurrentMediaTime()
                clip.scroll(to: NSPoint(x: 0, y: y))
                transcript.scrollView.reflectScrolledClipView(clip)
                // The layout and drawing the step causes, inside the timing.
                window.contentView?.layoutSubtreeIfNeeded()
                transcript.textView.displayIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                steps.append((CACurrentMediaTime() - started) * 1000)
            }
        }
        return steps.sorted()
    }

    /// The chat as the owner asked for it: smooth and doing no work nobody sees.
    /// - With the chat over it, the terminal view is out of drawing: no draws for 2 s while the stand-in agent prints a
    ///   line every 50 ms behind the chat, its buffer still growing; back on the terminal, it draws and shows the
    ///   latest line.
    /// - Scrolling about 300 blocks in 14 pt steps, idle and with the agent printing behind: each step's main-thread
    ///   time, budget under 8 ms at the 95th percentile, the numbers noted for both runs.
    /// - A new block never pulls back a user who scrolled up, and is followed at the end.
    @MainActor static func liveChatQuietAndSmooth(pane: PaneView, tab: TerminalTab, window: NSWindow, tickFlag: String) async {
        let fm = FileManager.default
        func screen() -> String {
            let terminal = tab.view.getTerminal()
            return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }.joined(separator: "\n")
        }
        func lastTick() -> Int {
            screen().components(separatedBy: "tick ").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }.max() ?? 0
        }
        pane.setChat(shown: true)
        guard await wait(3, { pane.showsChat }), let chat = pane.liveChat else { return check(false, "live chat: the chat shows for the timing") }
        check(await wait(2) { tab.view.isHidden }, "live chat: under the chat the terminal view is out of drawing, as in a background tab")

        var blocks: [ChatBlock] = []
        for index in 0..<75 {
            blocks.append(ChatBlock(id: "p\(index)", content: .prompt(text: "Question \(index): why does the build take so long on the second run?")))
            blocks.append(ChatBlock(id: "m\(index)", content: .message(markdown: """
                The second run reuses the cache, **but** the module map is rebuilt each time, so the compiler checks every \
                header again. Here is what to change, in `Package.swift` number \(index):

                ```swift
                let settings: [SwiftSetting] = [.unsafeFlags(["-Xfrontend", "-warn-long-function-bodies=200"])]
                ```

                - Keep the flags in one place.
                - Run it twice and compare.
                """, streaming: false)))
            blocks.append(ChatBlock(id: "c\(index)", content: .change(ChatChange(toolID: "c\(index)", path: "Sources/App/File\(index).swift",
                                                                                 added: index % 9 + 1, removed: index % 4, created: false))))
            blocks.append(ChatBlock(id: "n\(index)", content: .note(text: "Note \(index): the cache was warm.", tone: .info)))
        }
        // The session's own blocks first, then the feed is set aside, so the 300 blocks stay what the chat shows
        // (a feed arriving late would replace them with the session's few, and the timing would scroll nothing).
        _ = await wait(3) { chat.shownBlocks.count >= 6 }
        guard case .live(let feed) = chat.source else { return }
        feed.onChange = nil
        defer {
            feed.onChange = { [weak chat] _ in chat?.feedChanged() }
            chat.refresh()
        }
        let transcript = chat.transcript
        var started = CACurrentMediaTime()
        transcript.show(blocks, sizes: LiveChatView.sizes, offersTerminal: true)
        window.displayIfNeeded()
        let loadMs = (CACurrentMediaTime() - started) * 1000
        await pause(0.3)
        let clip = transcript.scrollView.contentView
        func atBottom() -> Bool { clip.bounds.maxY >= transcript.textView.frame.height - 24 }
        check(atBottom(), "live chat: 300 blocks load scrolled to the end", "clip \(clip.bounds), document \(transcript.textView.frame.height)")

        func summary(_ steps: [Double]) -> (median: Double, p95: Double, words: String) {
            let median = steps[steps.count / 2], p95 = steps[Int(Double(steps.count) * 0.95)], worst = steps.last ?? 0
            return (median, p95, String(format: "median %.2f ms, 95th %.2f ms, worst %.2f ms", median, p95, worst))
        }
        let room = transcript.textView.frame.height - clip.bounds.height
        check(room > 150 * 14 && transcript.textView.string.count > 20_000,
              "live chat: the timing has 300 blocks to scroll through", "room \(room), characters \(transcript.textView.string.count)")
        let idle = summary(scrollSteps(transcript, window: window))

        // The agent prints a line every 50 ms behind the chat.
        // Counted as the drawing part counts them: one wrapper on SwiftTerm's draw, so every terminal view is counted.
        DrawCounter.install()
        DrawCounter.reset(tab.view)
        let ticksBefore = lastTick()
        fm.createFile(atPath: tickFlag, contents: nil)
        let busyStarted = Date()
        _ = await wait(3) { lastTick() > ticksBefore }
        let busy = summary(scrollSteps(transcript, window: window))
        await pause(max(0, 2 - Date().timeIntervalSince(busyStarted)))
        let ticksAfter = lastTick()
        let drawsHidden = DrawCounter.count(tab.view)

        let numbers = String(format: "300 blocks loaded in %.1f ms; 300 steps of 14 pt; idle: ", loadMs) + idle.words
            + "; agent printing every 50 ms: " + busy.words
        note("live chat scrolling: " + numbers)
        // The median catches a real regression (the usual step, about 2 ms on a busy Mac); the 95th percentile has to fit
        // in one 60 Hz frame. A 95th percentile under 8 ms flaked under load on builds that hadn't changed (2026-11-20).
        check(idle.median < 4 && idle.p95 < 16,
              "live chat: scrolling 300 blocks takes under 4 ms a step (median), every step but the slowest 5% inside a frame, idle", numbers)
        check(busy.median < 4 && busy.p95 < 16,
              "live chat: scrolling 300 blocks takes under 4 ms a step (median), every step but the slowest 5% inside a frame, with the agent printing", numbers)
        check(drawsHidden == 0 && ticksAfter >= ticksBefore + 20,
              "live chat: under the chat the terminal draws nothing for 2 s while its screen keeps up with the agent",
              "draws \(drawsHidden), ticks \(ticksBefore) → \(ticksAfter)")

        // Scrolled up, a new block never pulls the view back; at the end it follows.
        clip.scroll(to: NSPoint(x: 0, y: -transcript.scrollView.contentInsets.top))
        transcript.scrollView.reflectScrolledClipView(clip)
        let before = clip.bounds.origin.y
        blocks.append(ChatBlock(id: "late1", content: .message(markdown: "One more, while you read above.", streaming: false)))
        transcript.show(blocks, sizes: LiveChatView.sizes, offersTerminal: true)
        check(abs(clip.bounds.origin.y - before) < 0.5, "live chat: a new block leaves a user who scrolled up where they are",
              "from \(before) to \(clip.bounds.origin.y)")
        transcript.scrollToEnd()
        blocks.append(ChatBlock(id: "late2", content: .message(markdown: "And one at the end.", streaming: false)))
        started = CACurrentMediaTime()
        transcript.show(blocks, sizes: LiveChatView.sizes, offersTerminal: true)
        let appendMs = (CACurrentMediaTime() - started) * 1000
        check(atBottom(), "live chat: at the end, a new block is followed", String(format: "append %.2f ms", appendMs))

        // Back on the terminal: it draws at once and shows the agent's latest line.
        try? fm.removeItem(atPath: tickFlag)
        await pause(0.2)
        let latest = lastTick()
        pane.setChat(shown: false)
        check(await wait(2) { !tab.view.isHidden && DrawCounter.count(tab.view) > drawsHidden } && screen().contains("tick \(latest)"),
              "live chat: back on the terminal it draws at once, showing the agent's latest line",
              "hidden \(tab.view.isHidden), draws \(DrawCounter.count(tab.view) - drawsHidden), latest tick \(latest)")
        await screenshot(window, suffix: "-terminal-after-chat")
    }
}

extension SelfTest {
    /// The live update path (plan 050 R26, R27): lines the agent appends, through the feed, the frame's update and its
    /// drawing.
    /// - With about 300 blocks, a line appended every 50 ms: each frame's main-thread time, median under 4 ms and the
    ///   95th percentile inside a 60 Hz frame, idle and with the agent printing behind the chat.
    /// - Hidden, the chat builds and draws nothing while lines come in; shown again, it builds once.
    /// - An appearance switch draws the transcript again once and keeps the block at the top where it was.
    /// - A streaming message drawn from its kept paragraphs is the same text as drawn whole.
    #if DEBUG
    @MainActor static func liveChatLivePath(_ chat: LiveChatView, session: String, window: NSWindow, tickFlag: String) async {
        let fm = FileManager.default
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        func append(_ text: String) {
            guard let handle = FileHandle(forWritingAtPath: session) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        }
        func message(_ role: String, _ text: String) -> String {
            line(["type": "message", "message": ["role": role, "content": [["type": "text", "text": text]]]])
        }
        // About 300 blocks: prompts and replies with a little Markdown each.
        var bulk = ""
        for index in 0..<150 {
            bulk += message("user", "Question \(index): why is the second build slow?")
            bulk += message("assistant", "The module map is rebuilt, **so** every header is checked again (\(index)).\n\n- Keep flags in one place.\n- Run it twice.")
        }
        append(bulk)
        check(await wait(5) { chat.shownBlocks.count >= 300 }, "live chat: the live path's timing has 300 blocks", "\(chat.shownBlocks.count) blocks")
        chat.transcript.scrollToEnd()
        window.displayIfNeeded()

        func timed(_ count: Int) async -> [Double] {
            var frames: [Double] = []
            chat.onFrame = { frames.append($0) }
            let shownBefore = chat.shownBlocks.count
            for index in 0..<count {
                append(message("assistant", "Appended \(index) while the agent works: `swift build` passed."))
                await pause(0.05)
            }
            _ = await wait(3) { chat.shownBlocks.count >= shownBefore + count }
            chat.onFrame = nil
            return frames.sorted()
        }
        func summary(_ frames: [Double]) -> (median: Double, p95: Double, words: String) {
            guard !frames.isEmpty else { return (.infinity, .infinity, "no frames") }
            let median = frames[frames.count / 2], p95 = frames[min(frames.count - 1, Int(Double(frames.count) * 0.95))]
            return (median, p95, String(format: "%d frames, median %.2f ms, 95th %.2f ms, worst %.2f ms", frames.count, median, p95,
                                        frames.last ?? 0))
        }
        let idle = summary(await timed(40))
        fm.createFile(atPath: tickFlag, contents: nil)
        let busy = summary(await timed(40))
        try? fm.removeItem(atPath: tickFlag)
        let numbers = "idle: " + idle.words + "; agent printing every 50 ms: " + busy.words
        note("live chat live path: " + numbers)
        check(idle.median < 4 && idle.p95 < 16,
              "live chat: an appended line reaches the screen in under 4 ms of the main thread a frame (median), 95% inside a frame, idle", numbers)
        check(busy.median < 4 && busy.p95 < 16,
              "live chat: an appended line reaches the screen in under 4 ms of the main thread a frame (median), 95% inside a frame, with the agent printing",
              numbers)

        // Hidden: nothing is built or drawn; shown, one build.
        let transcript = chat.transcript
        chat.isHidden = true
        await pause(0.1)
        let builds = chat.builds, shows = transcript.shows, draws = transcript.textView.draws
        let count = chat.shownBlocks.count
        for index in 0..<10 {
            append(message("assistant", "Hidden \(index)."))
            await pause(0.05)
        }
        await pause(1.5)
        check(chat.builds == builds && transcript.shows == shows && transcript.textView.draws == draws,
              "live chat: hidden, the chat builds and draws nothing while the agent writes",
              "builds \(chat.builds - builds), updates \(transcript.shows - shows), draws \(transcript.textView.draws - draws)")
        chat.isHidden = false
        await pause(0.3)
        check(chat.builds == builds + 1 && chat.shownBlocks.count >= count + 10,
              "live chat: shown again, it builds once for everything that came", "builds \(chat.builds - builds)")

        // An appearance switch: one redraw, the top block kept.
        let clip = transcript.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, transcript.textView.frame.height / 2)))
        transcript.scrollView.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        let top = transcript.topBlock()
        let redraws = transcript.redraws
        let saved = window.appearance
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
        await pause(0.3)
        let after = transcript.topBlock()
        check(transcript.redraws == redraws + 1 && top != nil && after?.id == top?.id && abs((after?.offset ?? 0) - (top?.offset ?? 0)) < 2,
              "live chat: an appearance switch draws the chat again once and keeps the top block where it was",
              "redraws \(transcript.redraws - redraws), top \(String(describing: top)) → \(String(describing: after))")
        window.appearance = saved
        await pause(0.2)

        // A streaming message drawn from its kept paragraphs reads as the whole draw does.
        let renderer = ChatBlockRenderer(sizes: LiveChatView.sizes)
        let markdown = "First paragraph, **bold**.\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nA list:\n\n- one\n- two\n\nThe last one, still"
        func drawn(_ streaming: Bool) -> NSAttributedString {
            renderer.render(ChatBlock(id: "stream", content: .message(markdown: markdown, streaming: streaming)), after: nil)
        }
        // The same text with the same attributes at every character: a panel (one object a draw) by its kind, a colour
        // (a dynamic one made each draw) by what it resolves to now. Nil when they are the same, else where they differ.
        func difference(_ a: NSAttributedString, _ b: NSAttributedString) -> String? {
            guard a.string == b.string else { return "the text" }
            func plain(_ value: Any?) -> NSObject? {
                if let panel = value as? ChatPanel { return "\(panel.kind)" as NSString }
                if let color = value as? NSColor { return (color.usingColorSpace(.sRGB).map { "\($0)" } ?? "\(color)") as NSString }
                return value as? NSObject
            }
            for index in 0..<a.length {
                let x = a.attributes(at: index, effectiveRange: nil), y = b.attributes(at: index, effectiveRange: nil)
                for key in Set(x.keys).union(y.keys) where plain(x[key]) != plain(y[key]) {
                    return "at \(index) \(key.rawValue): \(String(describing: x[key])) vs \(String(describing: y[key]))"
                }
            }
            return nil
        }
        let first = drawn(true), again = drawn(true), whole = drawn(false)
        let differs = difference(first, whole) ?? difference(again, whole)
        check(differs == nil && renderer.streamed.runs["stream"] != nil,
              "live chat: a streaming message drawn from its kept paragraphs is the same as drawn whole",
              differs ?? "kept paragraphs not used")
    }
    #endif

    /// Whether the chat's content stays inside it: the transcript's text no wider than its clip view, and no visible
    /// sideways scroller anywhere in the chat. The detail names what is wider, for a failure.
    /// A paragraph of ordinary prose, long enough to wrap several times at any width.
    static let proseSample = (0..<6).map { _ in
        "The agent read the files, ran the tests and wrote a short note on what it changed and why it did so."
    }.joined(separator: " ")

    /// In the transcript: the longest line of `proseSample`, in characters, and whether the first line of the code
    /// block after it reaches the column's edge (less the code panel's inset and one character).
    @MainActor static func proseAndCodeLines(_ chat: LiveChatView) -> (prose: Int, codeReachesEdge: Bool, detail: String) {
        let view = chat.transcript.textView
        guard let layout = view.layoutManager, let container = view.textContainer, let storage = view.textStorage else {
            return (0, false, "no layout")
        }
        let string = storage.string as NSString
        let prose = string.range(of: String(proseSample.prefix(60)), options: .backwards)
        guard prose.location != NSNotFound else { return (0, false, "no prose paragraph") }
        let paragraph = string.paragraphRange(for: prose)
        var longest = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: paragraph, actualCharacterRange: nil)) { _, _, _, glyphs, _ in
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let line = string.substring(with: characters).trimmingCharacters(in: .whitespacesAndNewlines)
            longest = max(longest, line.count)
        }
        let code = string.range(of: "abcdefghij/abcdefghij/", options: [], range: NSRange(location: NSMaxRange(paragraph), length: string.length - NSMaxRange(paragraph)))
        guard code.location != NSNotFound else { return (longest, false, "no code block") }
        let glyph = layout.glyphIndexForCharacter(at: code.location)
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let mono = NSFont.monospacedSystemFont(ofSize: CGFloat(LiveChatView.sizes.monospaced), weight: .regular)
        let char = NSAttributedString(string: "a", attributes: [.font: mono]).size().width
        let edge = container.size.width - 12 - char - 2
        return (longest, used.maxX >= edge, "line ends at \(Int(used.maxX)) of \(Int(container.size.width))")
    }

    @MainActor static func liveChatFits(_ chat: LiveChatView) -> (ok: Bool, detail: String) {
        var problems: [String] = []
        let clip = chat.transcript.scrollView.contentView.bounds.width
        let document = chat.transcript.textView.frame.width
        if document > clip + 0.5 { problems.append("transcript document \(document) > clip \(clip)") }
        if let layout = chat.transcript.textView.layoutManager, let container = chat.transcript.textView.textContainer {
            let used = layout.usedRect(for: container).maxX + chat.transcript.textView.textContainerOrigin.x
            if used > clip + 0.5 { problems.append("text reaches \(used) > clip \(clip)") }
        }
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.hasHorizontalScroller, scroll.horizontalScroller?.isHidden == false {
                problems.append("sideways scroller in \(type(of: scroll.documentView as Any))")
            }
            let frame = view.convert(view.bounds, to: chat)
            if view !== chat, !(view.superview is NSClipView), frame.maxX > chat.bounds.maxX + 0.5 || frame.minX < -0.5 {
                problems.append("\(type(of: view)) spans \(frame.minX)–\(frame.maxX) of \(chat.bounds.width)")
            }
            view.subviews.forEach(walk)
        }
        walk(chat)
        return (problems.isEmpty, problems.prefix(6).joined(separator: "; "))
    }

    /// Tool rows are one line each, cut with an ellipsis, their text on one edge whatever the symbol; terminal colour
    /// codes never show in an unfolded output.
    @MainActor static func toolRowChecks() {
        let renderer = ChatBlockRenderer(sizes: ChatTextSizes(base: 13))
        let long = "Bash(cd /private/tmp/scratchpad/wt-bfcm3 && grep -rln \"LIVE_AT_OPTION\\|bfcm_2026_live_at\" app database; git log --oneline -1 --format=%h)"
        func lines(_ text: NSAttributedString, width: CGFloat) -> (count: Int, textX: [CGFloat]) {
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            var count = 0
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in count += 1 }
            // Where each row's text starts: the first glyph after the tab.
            var starts: [CGFloat] = []
            let string = storage.string as NSString
            var search = NSRange(location: 0, length: string.length)
            while true {
                let tab = string.range(of: "\t", options: [], range: search)
                guard tab.location != NSNotFound, tab.location + 1 < string.length else { break }
                let glyph = layout.glyphIndexForCharacter(at: tab.location + 1)
                starts.append(layout.location(forGlyphAt: glyph).x + layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX)
                search = NSRange(location: tab.location + 1, length: string.length - tab.location - 1)
            }
            return (count, starts)
        }
        let rows = NSMutableAttributedString()
        for (index, status) in [ACPSession.ToolCall.Status.completed, .inProgress, .failed].enumerated() {
            let tool = ChatTool(callID: "c\(index)", title: long, kind: "execute", status: status, output: "ok", expanded: false)
            rows.append(renderer.render(ChatBlock(id: "t\(index)", content: .tool(tool)), after: nil))
        }
        let laid = lines(rows, width: 420)
        check(laid.count == 3, "live chat: a long tool title stays on one line, cut at the edge", "\(laid.count) lines for 3 rows")
        check(laid.textX.count == 3 && Set(laid.textX.map { Int($0.rounded()) }).count == 1,
              "live chat: every row's text starts on the same edge, whatever its status symbol", "\(laid.textX)")
        // A note's and a plan step's text hang at the same tab stop as a tool row's (plan 050 R36).
        let others = NSMutableAttributedString()
        others.append(renderer.render(ChatBlock(id: "n", content: .note(text: "A note that says what happened", tone: .warning)), after: nil))
        others.append(renderer.render(ChatBlock(id: "p", content: .plan([ACPSession.PlanEntry(content: "Read the config", status: .pending)])), after: nil))
        let hung = lines(others, width: 420)
        check(hung.textX.count == 2 && laid.textX.first.map { first in hung.textX.allSatisfy { abs($0 - first) < 0.5 } } == true,
              "live chat: a note's and a plan step's text start on the tool rows' edge", "\(hung.textX) vs \(laid.textX)")
        let colours = ChatTool(callID: "x", title: "Bash(npm test)", kind: "execute", status: .completed,
                               output: "[90mTests:[39m    [32;1m52 passed[39;22m\n\u{1B}[2mDuration\u{1B}[0m 7.35s", expanded: true)
        let unfolded = renderer.render(ChatBlock(id: "x", content: .tool(colours)), after: nil).string
        check(unfolded.contains("Tests:    52 passed") && unfolded.contains("Duration 7.35s") && !unfolded.contains("[39m") && !unfolded.contains("\u{1B}"),
              "live chat: an unfolded output shows no terminal colour codes", unfolded)
    }

    /// The composer's "/" menu: it opens on a leading "/", narrows as the name is typed, ↓ chooses, Tab completes the
    /// name for an argument, Esc closes it and keeps the text, and the composer keeps the keyboard throughout.
    static func slashMenuChecks(_ box: AgentPromptBox) {
        let saved = AgentPromptBox.commandsForTest
        AgentPromptBox.commandsForTest = [
            ChatCommand(name: "compact", description: "Compact the conversation", source: .builtIn),
            ChatCommand(name: "config", description: "Open settings", source: .builtIn, opensScreen: true),
            ChatCommand(name: "model", description: "Choose the model", source: .builtIn, opensScreen: true),
        ]
        defer {
            AgentPromptBox.commandsForTest = saved
            box.text = ""
        }
        let menu = box.slashMenu
        box.text = "/co"
        check(menu.isShown && menu.items.map(\.name) == ["compact", "config"], "live chat: “/co” opens the command menu with the names that start with it",
              menu.items.map(\.name).joined(separator: ", "))
        box.textView.doCommand(by: #selector(NSResponder.moveDown(_:)))
        check(menu.current?.name == "config", "live chat: ↓ chooses the next command", menu.current?.name ?? "none")
        box.textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        check(box.text == "/config " && !menu.isShown, "live chat: Tab completes the name and a space, and the menu goes", box.text.debugDescription)
        check(box.window?.firstResponder === box.textView, "live chat: the composer keeps the keyboard with the menu")
        box.text = "/m"
        box.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        check(!menu.isShown && box.text == "/m", "live chat: Esc closes the menu and keeps the text", box.text.debugDescription)
        box.text = "tell me /co"
        check(!menu.isShown, "live chat: a “/” inside a message opens no menu")
    }
}

extension SelfTest {
    /// What the user set in the chat survives a switch to the terminal and back (plan 050 R24, KTD9):
    /// - two rows unfolded, one of them shown whole, the view scrolled to the middle: shown again, the same rows are
    ///   unfolded, the whole output is drawn, the same block is at the top within 1 pt, and the feed read nothing again;
    /// - lines the agent writes while the terminal shows: back at the end, the chat follows the latest; back in the
    ///   middle, it stays on the block that was at the top;
    /// - unfolding a row at the end raises no Jump to Latest;
    /// - a block above the view growing by about 200 pt moves nothing that shows;
    /// - 20 switches free each view built, and memory stays about flat.
    #if DEBUG
    @MainActor static func liveChatViewStateCheck(pane: PaneView, tab: TerminalTab, window: NSWindow, session: String) async {
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        func append(_ text: String) {
            guard let handle = FileHandle(forWritingAtPath: session) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        }
        func tool(_ id: String, _ command: String, lines: Int, last: String) -> String {
            let rows: [String] = (1...lines).map { "\(command): line \($0)" } + [last]
            return line(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": id, "name": "run_command", "input": ["command": command]]]]])
                + line(["type": "message", "message": ["role": "user", "content": [
                    ["type": "tool_result", "tool_use_id": id, "content": rows.joined(separator: "\n")]]]])
        }
        func message(_ text: String) -> String {
            line(["type": "message", "message": ["role": "assistant", "content": [["type": "text", "text": text]]]])
        }
        /// Off the terminal and back: the chat built again, laid out and drawn.
        func switchBack() async -> LiveChatView? {
            pane.setChat(shown: false)
            _ = await wait(3) { !pane.showsChat }
            pane.setChat(shown: true)
            guard await wait(3, { pane.showsChat }), let chat = pane.liveChat else { return nil }
            await pause(0.4)
            window.displayIfNeeded()
            return chat
        }
        pane.setChat(shown: true)
        guard await wait(3, { pane.showsChat }), let first = pane.liveChat, case .live(let feed) = first.source else {
            return check(false, "chat view state: the chat shows")
        }
        // Three rows in the middle of the conversation: two to unfold (one shown whole), one left folded; then enough
        // after them to scroll past.
        let wholeLast = "END: the whole output of the third row"
        append(tool("vs1", "make one", lines: 30, last: "done one") + tool("vs2", "make two", lines: 30, last: "done two")
               + tool("vs3", "make three", lines: 3_000, last: wholeLast)
               + (0..<40).map { message("After the rows, reply \($0): the build passed and the tests ran in about a minute.") }.joined())
        func toolID(_ chat: LiveChatView, _ call: String) -> (id: String, tool: ChatTool)? {
            for block in chat.shownBlocks {
                if case .tool(let tool) = block.content, tool.callID == call { return (block.id, tool) }
                if case .group(let group) = block.content {
                    for member in group.members { if case .tool(let tool) = member.content, tool.callID == call { return (member.id, tool) } }
                }
            }
            return nil
        }
        guard await wait(5, { toolID(first, "vs3")?.tool.output.isEmpty == false && first.shownBlocks.count > 40 }),
              let one = toolID(first, "vs1"), let three = toolID(first, "vs3") else {
            return check(false, "chat view state: the rows show")
        }
        first.transcript.onLink?(.toggle(one.id))
        first.transcript.onLink?(.toggle(three.id))
        _ = first.transcript.textView(first.transcript.textView, clickedOnLink: ChatLink.showAll(three.id).url, at: 0)
        let clip = first.transcript.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, first.transcript.textView.frame.height / 2)))
        first.transcript.scrollView.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        let saved = first.transcript.topBlock()
        let opens = feed.opens
        weak var gone = first
        guard let again = await switchBack() else { return check(false, "chat view state: the chat shows again") }
        let now = again.transcript.topBlock()
        let unfolded: [Bool?] = ["vs1", "vs2", "vs3"].map { toolID(again, $0)?.tool.expanded }
        check(again !== gone && unfolded == [true, false, true] && again.transcript.textView.string.contains(wholeLast),
              "chat view state: shown again, the same rows are unfolded and the row shown whole is drawn whole",
              "\(unfolded), whole drawn \(again.transcript.textView.string.contains(wholeLast))")
        check(saved != nil && now?.id == saved?.id && abs((now?.offset ?? 0) - (saved?.offset ?? 99)) <= 1,
              "chat view state: shown again, the same block is at the top within 1 pt",
              "\(String(describing: saved)) → \(String(describing: now))")
        check(feed.opens == opens && (again.source.object === feed), "chat view state: shown again, the feed read nothing again",
              "opens \(feed.opens - opens)")

        // The agent writes while the terminal shows: at the end, the chat follows; in the middle, it stays.
        again.transcript.scrollToEnd()
        window.displayIfNeeded()
        pane.setChat(shown: false)
        _ = await wait(3) { !pane.showsChat }
        append(message("Written while the terminal showed, at the end."))
        await pause(0.4)
        pane.setChat(shown: true)
        _ = await wait(3) { pane.showsChat }
        await pause(0.4)
        window.displayIfNeeded()
        if let chat = pane.liveChat {
            let end = chat.transcript.place()
            let latest = chat.transcript.textView.string.hasSuffix("Written while the terminal showed, at the end.")
                || chat.transcript.textView.string.contains("Written while the terminal showed, at the end.")
            check(end.follows && latest && !chat.transcript.showsJump,
                  "chat view state: shown again at the end, the chat follows what the agent wrote meanwhile",
                  "follows \(end.follows), latest \(latest), jump \(chat.transcript.showsJump)")
            let middle = chat.transcript.scrollView.contentView
            middle.scroll(to: NSPoint(x: 0, y: max(0, chat.transcript.textView.frame.height / 3)))
            chat.transcript.scrollView.reflectScrolledClipView(middle)
            window.displayIfNeeded()
        }
        let reading = pane.liveChat?.transcript.topBlock()
        pane.setChat(shown: false)
        _ = await wait(3) { !pane.showsChat }
        append(message("Written while the terminal showed, read from the middle."))
        await pause(0.4)
        pane.setChat(shown: true)
        _ = await wait(3) { pane.showsChat }
        await pause(0.4)
        window.displayIfNeeded()
        let stayed = pane.liveChat?.transcript.topBlock()
        check(reading != nil && stayed?.id == reading?.id && abs((stayed?.offset ?? 0) - (reading?.offset ?? 99)) <= 1,
              "chat view state: shown again in the middle, the chat stays on the block that was at the top",
              "\(String(describing: reading)) → \(String(describing: stayed))")

        // Unfolding a row at the end raises no Jump to Latest.
        append(tool("vs4", "make four", lines: 40, last: "done four"))
        guard let chat = pane.liveChat, await wait(3, { toolID(chat, "vs4")?.tool.output.isEmpty == false }),
              let four = toolID(chat, "vs4") else { return check(false, "chat view state: the last row shows") }
        chat.transcript.scrollToEnd()
        window.displayIfNeeded()
        chat.transcript.onLink?(.toggle(four.id))
        await pause(0.2)
        window.displayIfNeeded()
        check(toolID(chat, "vs4")?.tool.expanded == true && !chat.transcript.showsJump,
              "chat view state: unfolding a row at the end raises no Jump to Latest")
        chat.transcript.onLink?(.toggle(four.id))
        await pause(0.2)

        // A block above the view grows by about 200 pt: what shows stays where it is.
        let transcript = chat.transcript
        let view = transcript.scrollView.contentView
        view.scroll(to: NSPoint(x: 0, y: max(0, transcript.textView.frame.height / 2)))
        transcript.scrollView.reflectScrolledClipView(view)
        window.displayIfNeeded()
        guard let top = transcript.topBlock(), let topIndex = transcript.blocks.firstIndex(where: { $0.id == top.id }),
              let above = transcript.blocks[..<max(0, topIndex - 2)].lastIndex(where: { block in
                  if case .message = block.content { return true } else { return false }
              }), case .message(let markdown, let streaming) = transcript.blocks[above].content else {
            return check(false, "chat view state: a message above the view to grow")
        }
        guard case .live(let liveFeed) = chat.source else { return }
        liveFeed.onChange = nil
        var grown = transcript.blocks
        let more = (0..<12).map { "Another paragraph \($0) added above the view." }.joined(separator: "\n\n")
        grown[above] = ChatBlock(id: grown[above].id, content: .message(markdown: markdown + "\n\n" + more, streaming: streaming))
        let before = transcript.top(of: top.id) ?? 0
        transcript.show(grown, sizes: LiveChatView.sizes, offersTerminal: true)
        window.displayIfNeeded()
        let growth = (transcript.top(of: top.id) ?? 0) - before
        let still = transcript.topBlock()
        check(growth >= 150 && still?.id == top.id && abs((still?.offset ?? 0) - top.offset) <= 1,
              "chat view state: a block above the view grows by about 200 pt, and the block that shows does not move",
              String(format: "grew %.0f pt, ", growth) + "\(top) → \(String(describing: still))")
        liveFeed.onChange = { [weak chat] _ in chat?.feedChanged() }
        chat.refresh()

        // Twenty switches: each view built is freed, and memory stays about flat.
        func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
        }
        _ = await switchBack()
        await pause(0.5)
        let startMB = footprint()
        var freed = 0
        for _ in 0..<20 {
            weak var built = pane.liveChat
            _ = await switchBack()
            await pause(0.3)
            if built == nil { freed += 1 }
        }
        let endMB = footprint()
        note(String(format: "chat view state: 20 switches, memory %.1f MB → %.1f MB", startMB, endMB))
        check(freed == 20 && endMB - startMB < 40, "chat view state: 20 switches free each view built, and memory stays about flat",
              String(format: "freed %d of 20, memory %.1f MB → %.1f MB", freed, startMB, endMB))
    }
    #endif
}

extension SelfTest {
    /// A PNG `width` by `height` pixels of one colour: a stand-in screenshot.
    @MainActor static func picturePNG(width: Int, height: Int, hue: CGFloat) -> Data {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedHue: hue, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    /// Pictures (plan 050 U26, R14) in the live chat: a prompt the stand-in agent records with a PNG shows its thumbnail
    /// under the words, no taller than 48 points, and a click on it opens Quick Look at that picture.
    @MainActor static func liveChatPictureCheck(_ chat: LiveChatView, session: String) async {
        let png = picturePNG(width: 640, height: 400, hue: 0.55)
        let record: [String: Any] = ["type": "message", "message": ["role": "user", "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]],
            ["type": "text", "text": "What is wrong in this screenshot?"]]]]
        if let handle = FileHandle(forWritingAtPath: session) {
            handle.seekToEndOfFile()
            handle.write((try? JSONSerialization.data(withJSONObject: record)) ?? Data())
            handle.write(Data("\n".utf8))
            try? handle.close()
        }
        func pictured() -> ChatBlock? {
            chat.shownBlocks.last { if case .prompt(let text) = $0.content { return text.contains("screenshot") && !$0.images.isEmpty }; return false }
        }
        guard await wait(3, { pictured() != nil }), let block = pictured(), let picture = block.images.first else {
            return check(false, "live chat: a prompt with a PNG shows with its picture", chat.shownBlocks.suffix(3).map { "\($0.content)" }.joined(separator: " | "))
        }
        check(block.images.count == 1 && PrivateFolder.isOwnFile(picture.path),
              "live chat: a prompt with a PNG has one picture, written to a private file", picture.path)
        _ = await wait(3) { ChatThumbnails.shared.settled(picture.key) }
        await pause(0.2)
        // The thumbnail in the text: an attachment in the prompt's range, with its Quick Look link.
        let transcript = chat.transcript
        guard let storage = transcript.textView.textStorage, let range = transcript.range(of: block.id) else {
            return check(false, "live chat: the pictured prompt is in the text")
        }
        var found: (index: Int, size: NSSize)?
        storage.enumerateAttribute(.attachment, in: range) { value, at, stop in
            guard let attachment = value as? NSTextAttachment else { return }
            found = (at.location, attachment.bounds.size)
            stop.pointee = true
        }
        guard let found else { return check(false, "live chat: the pictured prompt draws a thumbnail", storage.attributedSubstring(from: range).string) }
        check(found.size.height <= ChatThumbnails.height && found.size.height >= 20 && abs(found.size.width / found.size.height - 1.6) < 0.1,
              "live chat: the thumbnail is no taller than 48 pt and keeps the picture's shape", "\(found.size)")
        let link = storage.attribute(.link, at: found.index, effectiveRange: nil)
        check(link.flatMap(ChatLink.init) == .image(block.id, 0), "live chat: the thumbnail is a link to its picture", String(describing: link))
        if let link {
            _ = transcript.textView(transcript.textView, clickedOnLink: link, at: found.index)
        }
        let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
        let opened = await wait(3) { panel?.isVisible == true }
        let shownURL = (panel?.currentPreviewItem as? URL)?.path ?? (panel?.currentPreviewItem as? NSURL)?.path
        check(opened && shownURL == picture.path, "live chat: a click on the thumbnail opens Quick Look at its picture",
              "visible \(panel?.isVisible ?? false), item \(shownURL ?? "none")")
        panel?.orderOut(nil)
        chat.window?.makeKeyAndOrderFront(nil)
    }

    /// 300 rows with a picture each scroll inside the budget (plan 050 R27, KTD18): the timing of `scrollSteps`, the
    /// thumbnails decoded before it starts.
    @MainActor static func liveChatPictureScroll(_ chat: LiveChatView, window: NSWindow, folder: String) async {
        let store = ChatPictureStore(parent: URL(fileURLWithPath: folder + "/pictures"))
        let pictures: [ChatPicture] = (0..<30).compactMap { index in
            store.picture(picturePNG(width: 320 + index * 8, height: 200, hue: CGFloat(index) / 30))
        }
        guard pictures.count == 30 else { return check(false, "live chat: the picture rows' pictures are written", "\(pictures.count)") }
        var blocks: [ChatBlock] = []
        for index in 0..<150 {
            blocks.append(ChatBlock(id: "pp\(index)", content: .prompt(text: "Screenshot \(index): what changed here?"),
                                    images: [pictures[index % pictures.count]]))
            let tool = ChatTool(callID: "pt\(index)", title: "Read(/work/shots/shot-\(index).png)", kind: "read", status: .completed,
                                output: "", expanded: false)
            blocks.append(ChatBlock(id: "pt\(index)", content: .tool(tool), images: [pictures[(index + 7) % pictures.count]]))
        }
        guard case .live(let feed) = chat.source else { return }
        feed.onChange = nil
        defer {
            feed.onChange = { [weak chat] _ in chat?.feedChanged() }
            chat.refresh()
        }
        let transcript = chat.transcript
        transcript.show(blocks, sizes: LiveChatView.sizes, offersTerminal: true)
        let settled = await wait(5) { pictures.allSatisfy { ChatThumbnails.shared.settled($0.key) } }
        await pause(0.3)
        window.displayIfNeeded()
        let steps = scrollSteps(transcript, window: window)
        let median = steps[steps.count / 2], p95 = steps[Int(Double(steps.count) * 0.95)]
        let words = String(format: "300 rows with pictures; median %.2f ms, 95th %.2f ms, worst %.2f ms", median, p95, steps.last ?? 0)
        note("live chat picture scrolling: " + words)
        check(settled && median < 4 && p95 < 16,
              "live chat: 300 rows with pictures scroll in under 4 ms a step (median), 95% inside a frame", words)
        try? FileManager.default.removeItem(atPath: folder + "/pictures")
    }
}

extension SelfTest {
    /// Changes by turn and session (plan 050 U27, R40): a second turn edits notes.txt; the pill counts that turn, its
    /// menu lists the turn's and the session's files, and Last turn opens the Git Diff tab's page showing only notes.txt,
    /// though the repository has another uncommitted file. Session shows both of the agent's files; Show All Files all.
    @MainActor static func liveChatChangesCheck(_ chat: LiveChatView, session: String, project: String) async {
        guard let git = GitRunner.locateGit(), let controller = chat.window?.windowController as? TerminalWindowController else {
            return check(false, "live chat changes: git and the window are there")
        }
        let fm = FileManager.default
        for name in ["README.md", "notes.txt", "other.txt"] { try? "one\ntwo\n".write(toFile: project + "/" + name, atomically: true, encoding: .utf8) }
        gitOutput(git, project, ["init", "-q"])
        gitOutput(git, project, ["add", "-A"])
        gitOutput(git, project, ["commit", "-q", "-m", "start"])
        defer { try? fm.removeItem(atPath: project + "/.git") }
        for name in ["README.md", "notes.txt", "other.txt"] { try? "one\nthree\n".write(toFile: project + "/" + name, atomically: true, encoding: .utf8) }
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        if let handle = FileHandle(forWritingAtPath: session) {
            handle.seekToEndOfFile()
            handle.write(Data((line(["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Now the notes"]]]])
                + line(["type": "message", "message": ["role": "assistant", "content": [
                    ["type": "tool_use", "id": "n1", "name": "edit_file", "input": ["file_path": "notes.txt", "old_string": "two", "new_string": "three"]]]]])
                + line(["type": "message", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "n1", "content": "Edited."]]]])).utf8))
            try? handle.close()
        }
        let counted = await wait(3) { chat.changes.lastTurn.map(\.shown) == ["notes.txt"] }
        check(counted && chat.changes.session.map(\.shown) == ["README.md", "notes.txt"] && !chat.changesPill.isHidden
              && chat.changesPill.title.hasPrefix("1 file +"),
              "live chat changes: the pill counts the last turn's files; the session has both",
              "pill \(chat.changesPill.title), last \(chat.changes.lastTurn.map(\.shown)), session \(chat.changes.session.map(\.shown))")
        let titles = chat.changesMenu().items.filter { !$0.isSeparatorItem }.map(\.title)
        check(titles.count == 5 && titles[0].hasPrefix("Last turn \u{00B7} 1 file") && titles[1].hasPrefix("notes.txt")
              && titles[2].hasPrefix("Session \u{00B7} 2 files") && titles[3].hasPrefix("README.md") && titles[4].hasPrefix("notes.txt"),
              "live chat changes: the menu lists the last turn's files, then the session's", titles.joined(separator: " | "))

        chat.openChanges(.lastTurn)
        func page() -> AllFilesView? { controller.editorArea.activeGitDiff?.allFiles }
        let turnShown = await wait(8) { page().map { !$0.isHidden && $0.paths == ["notes.txt"] } == true }
        check(turnShown && controller.editorArea.activeGitDiff?.effectiveScope == .uncommitted && page()?.only?.title == "Last turn",
              "live chat changes: Last turn opens the Git Diff page showing only the turn's files",
              page().map { "\($0.only?.title ?? "no title"): \($0.paths)" } ?? "no page")
        chat.openChanges(.session, reveal: project + "/notes.txt")
        let sessionShown = await wait(8) { page().map { Set($0.paths) == ["README.md", "notes.txt"] && $0.only?.title == "Session" } == true }
        check(sessionShown, "live chat changes: Session shows the session's files, not the other uncommitted one", page().map { "\($0.paths)" } ?? "no page")
        controller.editorArea.activeGitDiff?.showOverview()
        let allShown = await wait(8) { page().map { Set($0.paths) == ["README.md", "notes.txt", "other.txt"] && $0.only == nil } == true }
        check(allShown, "live chat changes: Show All Files shows every changed file again", page().map { "\($0.paths)" } ?? "no page")
        if let tab = controller.editorArea.activeGitDiff { controller.editorArea.close(tab) }
        chat.window?.makeFirstResponder(chat.composer.textView)
    }
}
