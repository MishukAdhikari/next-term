import AppKit
import NextTermCore

#if DEBUG
private func macKeysJSONLine(_ object: [String: Any]) -> String {
    String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
}

/// macKeys4 (plan mac-keyboard-conformance R12): in a chat (a stand-in Command Code session, as the liveChat part makes),
/// ⇧⇥ from the composer gives the conversation the keyboard at its last block, Escape gives it back, ⌘↑ in an empty
/// composer goes there too, Tab comes back, and ⌘F from the composer opens the conversation's find bar; Escape there
/// closes the bar to the conversation, and again to the composer.
extension SelfTest {
    static func macKeys4Checks() async {
        guard let app = AppDelegate.shared else { return }
        DialogKeys.actsAsIfKeyboardNavigationOff = true
        defer { DialogKeys.actsAsIfKeyboardNavigationOff = false }
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-mackeys-chat-\(getpid())"
        let home = base + "/home", project = base + "/project", bin = base + "/bin"
        try? fm.removeItem(atPath: base)
        for folder in [home + "/.commandcode/projects/p", project, bin] {
            try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        let session = home + "/.commandcode/projects/p/s1.jsonl"
        let lines = [
            macKeysJSONLine(["type": "session", "version": 3, "id": "s1", "cwd": project]),
            macKeysJSONLine(["type": "message", "message": ["role": "user", "content": [["type": "text", "text": "Find the haystack word"]]]]),
            macKeysJSONLine(["type": "message", "message": ["role": "assistant", "content": [
                ["type": "text", "text": "The word is haystack, and it is here twice: haystack."]]]]),
        ]
        let script = """
            #!/bin/sh
            cat > \(ShellQuote.quote(session)) <<'NT_EOF'
            \(lines.joined())NT_EOF
            stty raw -echo
            printf '\\033[?2004h'
            exec cat > /dev/null
            """
        try? script.write(toFile: bin + "/command-code", atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/command-code")
        let savedHome = LiveChatWatch.home, savedSetting = LiveChatView.isOn, savedFirst = ChatFirst.opensAsChat("commandcode")
        LiveChatWatch.home = home
        LiveChatView.isOn = true
        ChatFirst.set("commandcode", asChat: true)
        let holder = app.openWindow(directory: project)
        guard let tab = holder.tabs.first, let window = holder.window,
              let group = holder.groups.first(where: { $0.contains(tab) }) else { return check(false, "mac keys R12: the window has a tab") }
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
        guard await bringToFront(window) else { return note("mac keys R12: skipped, \(notFrontmost(window))") }
        _ = await wait(20) { tab.status.integrated }
        tab.view.send(txt: ShellQuote.quote(bin + "/command-code") + "\r")
        guard await wait(10, { holder.refreshPaneHeaders(); return pane.showsChat }), let chat = pane.liveChat,
              await wait(5, { chat.shownBlocks.count >= 2 }) else {
            return check(false, "mac keys R12: the stand-in session shows as a chat")
        }
        let composer = chat.composer.textView, conversation = chat.transcript.textView
        guard await bringToFront(window) else { return note("mac keys R12: skipped, \(notFrontmost(window))") }
        window.makeFirstResponder(composer)
        check(chat.card.isHidden, "mac keys R12: no question card shows (⇧⇥ would go to it)")
        pressKey(window, code: 48, .shift) // ⇧⇥
        let reached = await wait(2) { window.firstResponder === conversation }
        let length = conversation.textStorage?.length ?? 0
        let lastBlock = length > 0 ? chat.transcript.block(at: length - 1)?.id : nil
        let atLast = lastBlock != nil && chat.transcript.block(at: conversation.selectedRange().location)?.id == lastBlock
        check(reached && atLast, "mac keys R12: ⇧⇥ from the composer gives the conversation the keyboard, at its last block",
              "responder \(String(describing: window.firstResponder)), caret \(conversation.selectedRange().location) of \(length)")
        pressKey(window, code: 53, []) // Escape
        check(await wait(2) { window.firstResponder === composer }, "mac keys R12: Escape in the conversation gives the keyboard back to the composer")
        _ = await bringToFront(window)
        window.makeFirstResponder(composer)
        let held = "\(window.firstResponder.map { "\(type(of: $0))" } ?? "nil"), \(composer.string.count) characters"
        pressKey(window, code: 126, .command) // ⌘↑ in the empty composer
        check(await wait(2) { window.firstResponder === conversation }, "mac keys R12: ⌘↑ in an empty composer goes to the conversation too",
              "before: \(held); after: \(window.firstResponder.map { "\(type(of: $0))" } ?? "nil"); " + keyRoute("toggleLiveChat:"))
        pressKey(window, code: 48, []) // Tab
        check(await wait(2) { window.firstResponder === composer }, "mac keys R12: Tab in the conversation goes back to the composer")

        // ⌘F from the composer: the conversation's find bar, not the composer's.
        composer.string = "draft"
        _ = await bringToFront(window)
        window.makeFirstResponder(composer)
        pressKey(window, code: 3, .command) // ⌘F
        let scroll = chat.transcript.scrollView
        check(await wait(3) { scroll.isFindBarVisible }, "mac keys R12: ⌘F from the composer opens the conversation's find bar",
              "composer's bar \(composer.enclosingScrollView?.isFindBarVisible == true)")
        await screenshot(window, suffix: "-mac-keys-chat-find")
        if let key = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 53, keyDown: true),
           let event = NSEvent(cgEvent: key) {
            NSApp.postEvent(event, atStart: false) // through the run loop, as the keyboard's: the find bar closes on it
        }
        check(await wait(3) { !scroll.isFindBarVisible } && window.firstResponder === conversation,
              "mac keys R12: Escape in the find bar closes it, the keyboard in the conversation", "\(String(describing: window.firstResponder))")
        pressKey(window, code: 53, [])
        check(await wait(2) { window.firstResponder === composer } && composer.string == "draft",
              "mac keys R12: Escape again goes back to the composer, the draft kept")
        composer.string = ""

        // ⌘+ and ⌘− in the chat: its conversation and composer grow and shrink with the text size, at once.
        let savedSize = app.fontSize
        defer { if app.fontSize != savedSize { app.setFontSize(savedSize) } }
        func shownSize() -> CGFloat {
            guard let storage = conversation.textStorage, storage.length > 0 else { return 0 }
            return (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        }
        func composerSize() -> CGFloat { composer.font?.pointSize ?? 0 }
        _ = await bringToFront(window)
        window.makeFirstResponder(composer)
        let before = shownSize(), composerBefore = composerSize()
        pressKey(window, code: 24, .command) // ⌘= (View › Bigger, as ⌘+)
        let grew = await wait(3) { shownSize() > before && composerSize() > composerBefore }
        check(grew && app.fontSize == savedSize + 1, "mac keys chat: ⌘+ makes the chat's text bigger (the conversation and the composer)",
              "conversation \(before) → \(shownSize()), composer \(composerBefore) → \(composerSize()), size \(app.fontSize); "
                + keyRoute("increaseFontSize:"))
        pressKey(window, code: 27, .command) // ⌘−
        let shrank = await wait(3) { shownSize() == before && composerSize() == composerBefore }
        check(shrank && app.fontSize == savedSize, "mac keys chat: ⌘− makes it smaller again",
              "conversation \(shownSize()), composer \(composerSize()), size \(app.fontSize)")
    }
}
#endif
