import AppKit
import NextTermCore

#if DEBUG
/// The composer's message queue (plan 050, multi-message queue), with a stand-in agent: `cat` in a tab, whose turn the
/// test sets (LiveChatView.worksForTest) and whose screen shows what was typed, in order.
/// - three messages sent while it works wait as three rows ("Queued · 1 of 3"), and nothing is typed;
/// - an open card lets none go; the turn over, they go one at a time, in order, each after the turn it started;
/// - Stop pauses the queue ("Queue paused" with Resume) and keeps what waits; Resume sends it;
/// - ↑ in an empty box edits the last queued message in its place; Delete and Send now; another tab's queue is its own.
extension SelfTest {
    static func messageQueueChecks() async {
        guard let app = AppDelegate.shared else { return }
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-message-queue-\(getpid())"
        try? fm.removeItem(atPath: base)
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        let holder = app.openWindow(directory: base)
        guard let tab = holder.tabs.first, let pane = holder.paneView(of: tab) else { return check(false, "message queue: the window has a tab") }
        let other = holder.addTab(directory: base, select: false)
        defer {
            LiveChatView.worksForTest.removeValue(forKey: tab.id)
            ChatQueue.asksForTest.removeValue(forKey: tab.id)
            ChatQueue.forget(tab.id)
            pane.setPromptBox(shown: false)
            holder.window?.close()
            try? fm.removeItem(atPath: base)
        }
        _ = await wait(20) { tab.status.integrated }
        // The stand-in agent: what is typed comes back on its screen.
        tab.view.send(txt: "cat\r")
        _ = await wait(5) { tab.status.running }
        pane.setPromptBox(shown: true)
        guard let box = pane.promptBox else { return check(false, "message queue: the prompt box shows") }
        let queue = ChatQueue.of(tab)
        func works(_ on: Bool) {
            LiveChatView.worksForTest[tab.id] = on
            holder.refresh()
        }
        func screen() -> [String] { tab.screenTail(40) }
        /// The first line on screen holding `words`, from the top of the tail.
        func line(_ words: String) -> Int? { screen().firstIndex { $0.contains(words) } }
        func send(_ words: String) {
            box.text = words
            box.submit()
        }

        // Three sent while it works: three rows, in order, and nothing typed.
        works(true)
        send("queued one")
        send("queued two")
        send("queued three")
        box.layoutSubtreeIfNeeded()
        check(queue.queue.messages.map(\.text) == ["queued one", "queued two", "queued three"] && box.text.isEmpty,
              "message queue: three messages sent while the agent works wait, in order, and the box empties",
              "\(queue.queue.messages.map(\.text)), box \(box.text)")
        check(box.queueView.shownWords == ["Queued \u{00B7} 1 of 3", "Queued \u{00B7} 2 of 3", "Queued \u{00B7} 3 of 3"] && !box.queueView.isHidden,
              "message queue: each shows as a row with its place", "\(box.queueView.shownWords)")
        let second = queue.queue.messages[1].id
        check(box.queueView.rows[second]?.accessibilityLabel() == "Queued message 2 of 3: queued two",
              "message queue: VoiceOver reads a row's place and words", box.queueView.rows[second]?.accessibilityLabel() ?? "no row")
        check(queue.queue.withCount("Working") == "Working \u{00B7} 3 queued", "message queue: the turn row says how many wait")
        box.text = "a fourth"
        check(box.send.toolTip?.hasPrefix("Add to the queue") == true && box.send.accessibilityLabel() == "Send",
              "message queue: Send says a message now would wait", box.send.toolTip ?? "no tip")
        box.text = ""
        check(await wait(1) { false } == false && line("queued one") == nil, "message queue: nothing is typed into the busy agent")
        check(ChatQueue.existing(other.id) == nil || ChatQueue.existing(other.id)?.queue.isEmpty == true,
              "message queue: another tab's queue is its own")

        // A card open: the turn over or not, none goes; answering it takes none.
        ChatQueue.asksForTest[tab.id] = true
        works(false)
        queue.pump()
        _ = await wait(1.5) { false }
        check(line("queued one") == nil && queue.queue.count == 3, "message queue: an open card lets no message go")
        ChatQueue.asksForTest[tab.id] = nil

        // The turn over: the first goes, alone.
        queue.pump()
        check(await wait(5) { line("queued one") != nil }, "message queue: the turn over, the first message goes",
              screen().suffix(6).joined(separator: " | "))
        check(await wait(3) { queue.queue.messages.map(\.text) == ["queued two", "queued three"] } && box.queueView.shownWords.count == 2,
              "message queue: its row goes; the others wait", "\(queue.queue.messages.map(\.text))")
        _ = await wait(1) { false }
        check(line("queued two") == nil, "message queue: the next waits for the turn the first started")
        // The agent works on it, then its turn ends: the second goes, after the first.
        works(true)
        _ = await wait(1) { false }
        works(false)
        check(await wait(6) { line("queued two") != nil }, "message queue: its turn over, the second goes",
              screen().suffix(6).joined(separator: " | "))
        check((line("queued one") ?? .max) < (line("queued two") ?? .min), "message queue: they go in order")
        _ = await wait(3) { queue.queue.count == 1 && queue.queue.sending == nil }

        // Stop: the queue keeps the third and pauses.
        works(true)
        box.text = ""
        check(box.showsStop, "message queue: an empty box offers Stop while the agent works")
        box.send.performClick(nil)
        box.layoutSubtreeIfNeeded()
        check(queue.queue.paused && queue.queue.messages.map(\.text) == ["queued three"] && box.queueView.pausedShown,
              "message queue: Stop keeps the queue and pauses it, with Resume", "paused \(queue.queue.paused)")
        works(false)
        _ = await wait(3.5) { false }
        check(line("queued three") == nil, "message queue: paused, nothing goes when the turn ends")
        box.queueView.resumeButton.performClick(nil)
        check(await wait(6) { line("queued three") != nil }, "message queue: Resume sends what waits",
              screen().suffix(6).joined(separator: " | "))
        check(await wait(6) { queue.queue.isEmpty && queue.queue.flight == nil } && box.queueView.shownWords.isEmpty,
              "message queue: emptied, the rows go")
        _ = await wait(1) { box.queueView.isHidden }
        // A message queued while the last row fades out: the rows come back, not left see-through.
        let probe = MessageQueue(messages: [.init(text: "probe")])
        box.queueView.show(probe, editing: nil)
        _ = await wait(0.4) { false }
        box.queueView.show(MessageQueue(), editing: nil)
        box.queueView.show(probe, editing: nil)
        _ = await wait(MessageQueueView.fade * 3) { false }
        check(!box.queueView.isHidden && box.queueView.alphaValue > 0.99,
              "message queue: a message queued while the rows fade out shows", "alpha \(box.queueView.alphaValue)")
        box.queueView.show(queue.queue, editing: nil)
        _ = await wait(1) { box.queueView.isHidden }

        // Edit with ↑, Delete, Send now.
        works(true)
        send("alpha")
        send("bravo")
        send("charlie")
        box.text = ""
        box.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))
        check(box.editing == queue.queue.messages.last?.id && box.text == "charlie",
              "message queue: \u{2191} in an empty box edits the last queued message", "text \(box.text)")
        check(box.queueView.shownWords.last == "Editing", "message queue: its row says Editing", "\(box.queueView.shownWords)")
        box.text = "charlie two"
        box.submit()
        check(queue.queue.messages.map(\.text) == ["alpha", "bravo", "charlie two"] && box.editing == nil && box.text.isEmpty,
              "message queue: Return saves the edit in its place", "\(queue.queue.messages.map(\.text))")
        let bravo = queue.queue.messages[1].id
        box.queueView.onDelete?(bravo)
        let charlie = queue.queue.messages[1].id
        box.queueView.onSendNow?(charlie)
        check(queue.queue.messages.map(\.text) == ["charlie two", "alpha"], "message queue: Delete removes one; Send now puts one first",
              "\(queue.queue.messages.map(\.text))")
        works(false)
        check(await wait(5) { line("charlie two") != nil && queue.queue.count == 1 && queue.queue.sending == nil },
              "message queue: the one sent now goes first")
        works(true)
        _ = await wait(1) { false }
        works(false)
        check(await wait(6) { line("alpha") != nil } && line("bravo") == nil, "message queue: then the rest; the deleted one never goes")
        tab.view.send(txt: "\u{3}")
    }
}
#endif
