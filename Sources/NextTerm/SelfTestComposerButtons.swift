import AppKit
import NextTermCore

#if DEBUG
/// The composer's buttons (plan 050, Composer buttons: always right, always centred): Send, or Stop while the agent
/// works, sits at the box's right edge and the mic just left of it, both centred to the box's height, in every state:
/// one line, eight, past eight (the box scrolls), with chips over the text, while working, with and without the mic, and
/// in a narrow pane. The text's column ends before the buttons. The prompt box under a terminal pane offers Stop on the same signal. Measured from the views' frames, within half a point.
extension SelfTest {
    static func composerButtonChecks() async {
        guard let app = AppDelegate.shared else { return }
        let fm = FileManager.default
        let base = canonicalPath(NSTemporaryDirectory()) + "/nt-composer-buttons-\(getpid())"
        try? fm.removeItem(atPath: base)
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        let holder = app.openWindow(directory: base)
        guard let tab = holder.tabs.first else { return check(false, "composer buttons: the window has a tab") }
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 400),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Composer buttons"
        defer {
            window.close()
            holder.window?.close()
            try? fm.removeItem(atPath: base)
        }
        guard let content = window.contentView else { return check(false, "composer buttons: the test window has a view") }
        let box = AgentPromptBox(tab: tab)
        box.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(box)
        let width = box.widthAnchor.constraint(equalToConstant: 520)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            box.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            width,
        ])
        window.orderFront(nil)

        func lines(_ count: Int) -> String { (1...count).map { "line \($0)" }.joined(separator: "\n") }
        var heights: [String: CGFloat] = [:]

        /// Lays the box out and measures Send (and the mic when shown) against the box's bounds.
        func measure(_ state: String, voice: Bool) {
            box.mic.isHidden = !voice
            content.layoutSubtreeIfNeeded()
            box.layoutSubtreeIfNeeded()
            let bounds: NSRect = box.bounds
            let send: NSRect = box.convert(box.send.bounds, from: box.send)
            let name = "composer buttons (\(state), \(voice ? "mic" : "no mic"), \(Int(bounds.width)) pt)"
            heights[state] = bounds.height
            let gap: CGFloat = bounds.maxX - send.maxX
            check(abs(gap - AgentPromptBox.buttonInset) <= 0.5, name + ": Send sits at the right edge",
                  "gap \(gap), box \(bounds), send \(send)")
            let centre: CGFloat = send.midY - bounds.midY
            check(abs(centre) <= 0.5, name + ": Send is centred to the box's height", "off by \(centre), box \(bounds), send \(send)")
            var leftmost: CGFloat = send.minX
            if voice {
                let mic: NSRect = box.convert(box.mic.bounds, from: box.mic)
                let between: CGFloat = send.minX - mic.maxX
                check(!box.mic.isHidden && abs(between - AgentPromptBox.buttonGap) <= 0.5, name + ": the mic sits just left of Send",
                      "gap \(between), mic \(mic), send \(send)")
                check(abs(mic.midY - bounds.midY) <= 0.5, name + ": the mic is centred to the box's height",
                      "off by \(mic.midY - bounds.midY), mic \(mic)")
                leftmost = mic.minX
            }
            if let scroll = box.textView.enclosingScrollView {
                let text: NSRect = box.convert(scroll.bounds, from: scroll)
                check(text.maxX <= leftmost - 0.5 && box.textView.frame.width <= scroll.contentSize.width + 0.5,
                      name + ": the text ends before the buttons", "text \(text), buttons from \(leftmost)")
            } else {
                check(false, name + ": the text has its scroll view")
            }
        }

        for voice in [false, true] {
            width.constant = 520
            box.working = false
            box.text = "hello"
            measure("one line", voice: voice)
            box.text = lines(8)
            measure("eight lines", voice: voice)
            box.text = lines(20)
            measure("past eight lines", voice: voice)
            check(abs((heights["past eight lines"] ?? 0) - (heights["eight lines"] ?? -1)) <= 0.5,
                  "composer buttons: past eight lines the box stops growing and scrolls",
                  "eight \(heights["eight lines"] ?? 0), twenty \(heights["past eight lines"] ?? 0)")
            box.text = ""
            box.working = true
            measure("working", voice: voice)
            check(box.showsStop && box.send.isEnabled && box.send.accessibilityLabel() == "Stop",
                  "composer buttons: while the agent works an empty box offers Stop", "label \(box.send.accessibilityLabel() ?? "none")")
            box.text = "more"
            check(!box.showsStop && box.send.accessibilityLabel() == "Send", "composer buttons: words typed while it works bring Send back")
            measure("working, typed", voice: voice)
            box.text = ""
            box.working = false
            check(!box.showsStop && box.send.accessibilityLabel() == "Send", "composer buttons: done working, Send is back")
            width.constant = 190
            box.text = "a narrow pane wraps this message over a few lines"
            measure("narrow", voice: voice)
            box.text = lines(12)
            measure("narrow, past eight lines", voice: voice)
        }

        // Chips over the text: an image pasted.
        width.constant = 520
        box.text = "with an image"
        let picture = NSImage(size: NSSize(width: 64, height: 64))
        picture.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        picture.unlockFocus()
        if let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            box.attach(data: png)
            let ready: Bool = await wait(10) { box.attachments.first?.isReady == true }
            check(ready, "composer buttons: an image chip is ready", "\(box.attachments.count) chips")
            for voice in [false, true] {
                measure("chips", voice: voice)
                box.text = lines(8)
                measure("chips, eight lines", voice: voice)
                box.working = true
                box.text = ""
                measure("chips, working", voice: voice)
                box.working = false
                box.text = "with an image"
            }
            for attachment in box.attachments { box.removeAttachment(attachment.id) }
        } else {
            check(false, "composer buttons: a test image is made")
        }
        box.text = ""
        await paneBoxStopChecks(holder: holder, tab: tab)
    }

    /// The prompt box under a terminal pane (View › Prompt Box) offers Stop on the chat's signal: the tab's turn, read on
    /// the window's own refresh, as the chat's composer reads it.
    @MainActor
    private static func paneBoxStopChecks(holder: TerminalWindowController, tab: TerminalTab) async {
        guard let pane = holder.paneView(of: tab) else { return check(false, "composer buttons: the terminal has its pane") }
        defer {
            LiveChatView.worksForTest.removeValue(forKey: tab.id)
            pane.setPromptBox(shown: false)
        }
        pane.setPromptBox(shown: true)
        guard let box = pane.promptBox else { return check(false, "composer buttons: the pane's prompt box shows") }
        box.text = ""
        LiveChatView.worksForTest[tab.id] = false
        holder.refresh()
        check(!box.showsStop && box.send.accessibilityLabel() == "Send", "composer buttons: the pane's box offers Send while the agent waits")
        LiveChatView.worksForTest[tab.id] = true
        holder.refresh()
        check(box.working && box.showsStop && box.send.isEnabled && box.send.accessibilityLabel() == "Stop",
              "composer buttons: the pane's box offers Stop while the agent works",
              "working \(box.working), label \(box.send.accessibilityLabel() ?? "none")")
        box.text = "more"
        check(!box.showsStop && box.send.accessibilityLabel() == "Send", "composer buttons: words typed in the pane's box bring Send back")
        box.text = ""
        check(box.showsStop, "composer buttons: emptied again while it works, the pane's box offers Stop again")
        // Hidden and shown again mid-turn: it opens on the turn as it is, not on what it last saw.
        pane.setPromptBox(shown: false)
        LiveChatView.worksForTest[tab.id] = false
        pane.setPromptBox(shown: true)
        check(!box.showsStop && box.send.accessibilityLabel() == "Send", "composer buttons: the pane's box shown again after the turn ended offers Send")
        LiveChatView.worksForTest[tab.id] = true
        holder.refresh()
        LiveChatView.worksForTest[tab.id] = false
        holder.refresh()
        check(!box.showsStop && box.send.accessibilityLabel() == "Send", "composer buttons: the turn over, the pane's box offers Send again")
    }
}
#endif
