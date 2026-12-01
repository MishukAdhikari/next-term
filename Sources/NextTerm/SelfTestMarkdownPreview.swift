import AppKit
import NextTermCore

#if DEBUG
/// The markdownPreview part (NEXTTERM_SELFTEST_ONLY=markdownPreview): a Markdown file's Edit | Preview, as a hand uses it.
/// A README with a heading, a list, code, a table, links and an image opens with the control at the editor's top-right (a
/// Swift file has none); a click on Preview shows the file read as the chat reads, with no markup left, its code in a
/// monospaced font; an agent's write on disk shows there where the reader was; ⇧⌘J goes back to Edit and the View menu
/// says so; the file reopens in Preview; Escape and a double-click go back to Edit at about that place; a file too large
/// stays on Edit. Screenshots of the Preview, dark and light.
extension SelfTest {
    static func markdownPreviewChecks(_ c: TerminalWindowController, proj: URL) async {
        guard let app = AppDelegate.shared, let window = c.window else { return }
        let folder = proj.appendingPathComponent("markdown-preview-scratch")
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let savedChoices = app.markdownReadingChoices
        let savedAppearance = window.appearance
        defer {
            window.appearance = savedAppearance
            app.markdownReadingChoices = savedChoices
            for editor in c.editorArea.editors where editor.document.path.hasPrefix(canonicalPath(folder.path)) { c.editorArea.close(editor) }
            try? fm.removeItem(at: folder)
        }
        app.markdownReadingChoices = MarkdownReadingChoices()
        let readme = folder.appendingPathComponent("README.md")
        let filler = (1...40).map { "Paragraph \($0) of the notes, long enough to wrap once the pane is narrow, and to scroll the Preview." }
        let original = """
        # Preview Title

        Some **bold** words, `inline code`, and a [web link](https://example.com/docs) beside [the guide](guide.md#usage).

        ![The project logo](logo.png)

        - First item
        - Second item
          - A nested item

        ```swift
        let answer = 42
        print(answer)
        ```

        | Name | Kind |
        | ---- | ---- |
        | alpha | letter |
        | one | number |

        > A quoted line.

        ## Usage

        Run the app.

        """ + "\n" + filler.joined(separator: "\n\n") + "\n"
        try? original.write(to: readme, atomically: true, encoding: .utf8)
        try? "# Guide\n\nIntro.\n\n## Usage\n\nUse it.\n".write(to: folder.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        let swift = folder.appendingPathComponent("main.swift")
        try? "print(1)\n".write(to: swift, atomically: true, encoding: .utf8)

        // The control: a Markdown file's editor has it at its top-right, a Swift file's none.
        c.openFile(readme)
        guard let editor = c.editorArea.activeEditor, editor.document.path == canonicalPath(readme.path), let strip = editor.readingStrip else {
            return check(false, "markdown preview: README.md opens with an Edit | Preview control")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let corner = strip.frame
        check(!editor.showsReading && strip.superview === editor
              && abs(corner.maxX - (editor.bounds.maxX - LiveChatStrip.inset - LiveChatStrip.scrollerRoom)) < 0.5
              && abs(editor.bounds.maxY - corner.maxY - LiveChatStrip.inset) < 0.5 && corner.size == LiveChatStrip.size,
              "markdown preview: README.md opens in Edit, the control at the editor's top-right as an agent tab's",
              "strip \(corner), editor \(editor.bounds)")
        check(strip.terminalButton.accessibilityLabel() == "Edit view" && strip.chatButton.accessibilityLabel() == "Preview",
              "markdown preview: VoiceOver names the buttons Edit view and Preview")
        c.openFile(swift)
        check(c.editorArea.activeEditor?.readingStrip == nil && c.editorArea.activeEditor?.isMarkdownFile == false,
              "markdown preview: a Swift file's editor has no control")
        c.openFile(readme)
        // Over the text, as over an agent's terminal: only with the pointer in the corner.
        strip.pointerNear(false)
        check(await wait(1) { strip.alphaValue < 0.01 }, "markdown preview: over the text, the control hides with the pointer away")
        strip.pointerNear(true)
        check(await wait(1) { strip.alphaValue > 0.99 }, "markdown preview: and fades in with the pointer in the corner")

        // Preview, by a click.
        window.makeFirstResponder(editor.textView)
        strip.chatButton.performClick(nil)
        guard let reading = editor.reading else { return check(false, "markdown preview: a click on Preview shows the Preview") }
        strip.pointerNear(false)
        check(editor.showsReading && editor.scrollView.isHidden && !reading.isHidden && window.firstResponder === reading.textView,
              "markdown preview: a click on Preview shows it in place of the text, with the keyboard")
        check(await wait(1) { strip.alphaValue > 0.99 }, "markdown preview: over the Preview the control always shows")
        check(app.markdownReadingChoices.showsPreview(editor.document.path), "markdown preview: Preview is remembered for the file")
        let shown = reading.textView.string
        let lines = shown.components(separatedBy: "\n")
        check(shown.contains("Preview Title") && shown.contains("bold") && shown.contains("Second item") && shown.contains("alpha"),
              "markdown preview: the file reads as text", String(shown.prefix(200)))
        check(!lines.contains { $0.hasPrefix("#") || $0.hasPrefix("|") || $0.hasPrefix("```") || $0.hasPrefix(">") }
              && !shown.contains("**") && !shown.contains("](") && !shown.contains("![") && !shown.contains("`"),
              "markdown preview: no markup shows: no #, table pipes, fences, quote marks, ** or link syntax",
              lines.filter { $0.hasPrefix("#") || $0.hasPrefix("|") || $0.hasPrefix("```") }.joined(separator: " / "))
        let storage = reading.textView.textStorage ?? NSTextStorage()
        let code = (shown as NSString).range(of: "let answer = 42")
        let codeFont = code.location == NSNotFound ? nil : storage.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont
        check(codeFont?.isFixedPitch == true || codeFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true,
              "markdown preview: the code block is in a monospaced font", codeFont?.fontName ?? "none")
        check(code.location != NSNotFound && (storage.attribute(.markdownDecoration, at: code.location, effectiveRange: nil) as? MarkdownDecoration)
                .map { if case .codePanel = $0.kind { return true } else { return false } } == true,
              "markdown preview: the code block sits on a tinted panel")
        let guide = (shown as NSString).range(of: "the guide"), web = (shown as NSString).range(of: "web link")
        check(guide.location != NSNotFound && (storage.attribute(.link, at: guide.location, effectiveRange: nil) as? URL)?.relativeString == "guide.md#usage"
              && web.location != NSNotFound && (storage.attribute(.link, at: web.location, effectiveRange: nil) as? URL)?.host == "example.com",
              "markdown preview: a web link and a link to a file are links")
        check(shown.contains("The\u{00A0}project\u{00A0}logo") && !shown.contains("logo.png"),
              "markdown preview: an image that isn't there shows as a chip of its alt text")
        check(reading.textView.accessibilityLabel() == "Preview of README.md" && reading.textView.usesFindBar && !reading.textView.isEditable,
              "markdown preview: a read-only text area VoiceOver names Preview of README.md, with a find bar")
        check(reading.scroll(toAnchor: "usage"), "markdown preview: an #anchor scrolls to its heading")

        // The find bar: the control moves below it.
        let find = NSMenuItem()
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        reading.textView.performFindPanelAction(find)
        check(await wait(2) { reading.scrollView.isFindBarVisible && (editor.readingStripTop?.constant ?? 0) > LiveChatStrip.inset + 10 },
              "markdown preview: ⌘F's find bar shows over the Preview, the control below it",
              "bar \(reading.scrollView.isFindBarVisible), top \(editor.readingStripTop?.constant ?? -1)")
        window.contentView?.layoutSubtreeIfNeeded()
        let low = strip.frame
        check(editor.readingCorner.map { $0.rect.contains(NSPoint(x: low.midX, y: low.minY + 2)) && $0.rect.contains(NSPoint(x: low.midX, y: low.maxY - 2)) } == true,
              "markdown preview: the hover corner moves below the find bar with the control",
              "corner \(editor.readingCorner?.rect ?? .zero), strip \(low)")
        reading.scrollView.isFindBarVisible = false
        _ = await wait(1) { (editor.readingStripTop?.constant ?? 0) == LiveChatStrip.inset }
        window.makeFirstResponder(reading.textView)

        // Screenshots, dark and light.
        reading.scroll(toCharacter: 0)
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            window.appearance = NSAppearance(named: look)
            window.contentView?.layoutSubtreeIfNeeded()
            await screenshot(c, suffix: "-markdown-preview-\(name)")
        }
        window.appearance = savedAppearance

        // An agent's write on disk: the Preview shows it, where the reader was.
        let clip = reading.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 300))
        reading.scrollView.reflectScrolledClipView(clip)
        let rendersBefore = reading.renders
        try? (original + "\nAdded by an agent.\n").write(to: readme, atomically: true, encoding: .utf8)
        editor.document.checkDisk()
        check(await wait(5) { reading.textView.string.contains("Added by an agent.") },
              "markdown preview: an agent's write on disk shows in the Preview")
        check(abs(clip.bounds.origin.y - 300) < 1 && reading.renders == rendersBefore + 1,
              "markdown preview: drawn once, where the reader was", "y \(clip.bounds.origin.y), \(reading.renders - rendersBefore) draws")

        // ⇧⌘J, while the Preview has the keyboard, goes back to Edit; the View menu says which shows.
        let toggle = NSMenuItem(title: "", action: #selector(TerminalWindowController.toggleLiveChat(_:)), keyEquivalent: "")
        check(c.validateMenuItem(toggle) && toggle.title == "Show Edit View", "markdown preview: ⇧⌘J's item reads Show Edit View", toggle.title)
        let viewItem = NSMenuItem(title: "", action: #selector(TerminalWindowController.toggleMarkdownReading(_:)), keyEquivalent: "")
        check(c.validateMenuItem(viewItem) && viewItem.state == .on && viewItem.title == "Markdown Preview",
              "markdown preview: View › Editor › Markdown Preview is on, checked")
        // The View menu's own ⇧⌘J item, validated and sent as the menu bar sends it. (A made-up key event can't carry ⇧ the way
        // the keyboard does: AppKit matches it to ⌘J, Collapse Terminal, so the key itself is not pressed here, as in the
        // liveChat part.)
        func menuItem(_ action: Selector, in menu: NSMenu?) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if item.action == action { return item }
                if let found = menuItem(action, in: item.submenu) { return found }
            }
            return nil
        }
        let showItem = menuItem(#selector(TerminalWindowController.toggleLiveChat(_:)), in: NSApp.mainMenu)
        showItem?.menu?.update()
        check(showItem?.keyEquivalent == "j" && showItem?.keyEquivalentModifierMask == [.command, .shift] && showItem?.isEnabled == true
              && showItem?.title == "Show Edit View", "markdown preview: the View menu's ⇧⌘J item is on and reads Show Edit View",
              showItem?.title ?? "none")
        if let showItem, let action = showItem.action { NSApp.sendAction(action, to: showItem.target, from: showItem) }
        check(await wait(3) { !editor.showsReading && !editor.scrollView.isHidden && window.firstResponder === editor.textView },
              "markdown preview: ⇧⌘J goes back to Edit, the text with the keyboard")
        check(!app.markdownReadingChoices.showsPreview(editor.document.path), "markdown preview: Edit is remembered for the file")
        check(c.validateMenuItem(toggle) && toggle.title == "Show Preview", "markdown preview: then the item reads Show Preview", toggle.title)
        // Hidden, the Preview draws nothing for a change.
        let hiddenRenders = reading.renders
        try? original.write(to: readme, atomically: true, encoding: .utf8)
        editor.document.checkDisk()
        await pause(0.5)
        check(reading.renders == hiddenRenders, "markdown preview: hidden, it draws nothing for a change")
        c.toggleMarkdownReading(nil)
        check(editor.showsReading && !reading.textView.string.contains("Added by an agent."),
              "markdown preview: View › Editor › Markdown Preview shows it again, drawn as the file is now")

        // Reopened, the file shows in Preview again.
        c.editorArea.close(editor)
        c.openFile(readme)
        guard let again = c.editorArea.activeEditor, again.document.path == canonicalPath(readme.path), let againReading = again.reading else {
            return check(false, "markdown preview: README.md reopens in Preview")
        }
        check(again.showsReading && window.firstResponder === againReading.textView && again.readingStrip?.isShowingChat == true,
              "markdown preview: README.md reopens in Preview, with the keyboard")

        // Escape, and a double-click, go back to Edit at about that place.
        window.contentView?.layoutSubtreeIfNeeded()
        againReading.render()
        let runText = ((againReading.textView.string) as NSString).range(of: "Run the app.")
        let runLine = original.components(separatedBy: "\n").firstIndex(of: "Run the app.") ?? -1
        check(runText.location != NSNotFound && againReading.sourceLine(at: runText.location) == runLine,
              "markdown preview: a place in the Preview finds its line in the file", "\(againReading.sourceLine(at: max(0, runText.location))) for \(runLine)")
        againReading.scroll(toCharacter: runText.location)
        pressKey(window, "\u{1b}", code: 53)
        let left = await wait(2) { !again.showsReading }
        let caretLine = again.document.lines.line(at: again.textView.selectedRange().location)
        check(left && window.firstResponder === again.textView && abs(caretLine - runLine) <= 2,
              "markdown preview: Escape goes back to Edit at about that place", "line \(caretLine), wanted \(runLine)")
        again.setReading(true)
        againReading.textView.onDoubleClick?(0)
        check(!again.showsReading && again.document.lines.line(at: again.textView.selectedRange().location) == 0,
              "markdown preview: a double-click goes back to Edit at its line")

        // A link to a Markdown file opens it in Preview at its anchor.
        again.setReading(true)
        again.openPreviewLink(URL(string: "guide.md#usage")!)
        let guideEditor = c.editorArea.activeEditor
        check(guideEditor?.document.name == "guide.md" && guideEditor?.showsReading == true,
              "markdown preview: a link to a Markdown file opens it in Preview")
        if let guideEditor { c.editorArea.close(guideEditor) }

        // ⌃` from the terminal gives the keyboard to the Preview, never to the hidden text behind it.
        if c.editorArea.activeEditor === again, again.showsReading {
            c.toggleEditorFocus(nil)
            let inTerminal = await wait(2) { !c.isEditorFocused }
            c.toggleEditorFocus(nil)
            check(inTerminal && window.firstResponder === againReading.textView && c.editorArea.activeTextView === againReading.textView,
                  "markdown preview: ⌃` from the terminal gives the keyboard to the Preview, not the hidden text",
                  "\(String(describing: window.firstResponder))")
            // Asked anyway, it refuses (the window keeps the keyboard itself).
            window.makeFirstResponder(again.textView)
            check(!again.textView.acceptsFirstResponder && window.firstResponder !== again.textView && !again.document.isDirty,
                  "markdown preview: the hidden text takes no keyboard while the Preview shows")
            window.makeFirstResponder(againReading.textView)
        } else {
            check(false, "markdown preview: README.md is in front in Preview after the link")
        }

        // Grown past the size limit on disk while the Preview shows: back to Edit, the button off; shrunk, on again.
        let bigLine = String(repeating: "word ", count: 20) + "\n"
        let grown = original + String(repeating: bigLine, count: MarkdownSyntax.previewMaxLength / bigLine.utf8.count + 10)
        try? grown.write(to: readme, atomically: true, encoding: .utf8)
        again.document.checkDisk()
        let gaveWay = await wait(5) { !again.showsReading && again.readingStrip?.chatButton.isEnabled == false }
        let grownItem = NSMenuItem(title: "", action: #selector(TerminalWindowController.toggleMarkdownReading(_:)), keyEquivalent: "")
        check(gaveWay && !c.validateMenuItem(grownItem) && grownItem.title == "Markdown Preview (file too large)"
              && app.markdownReadingChoices.showsPreview(again.document.path),
              "markdown preview: a file grown past the limit goes back to Edit, Preview off, the choice kept")
        try? original.write(to: readme, atomically: true, encoding: .utf8)
        again.document.checkDisk()
        check(await wait(5) { again.readingStrip?.chatButton.isEnabled == true && again.document.storage.length < 100_000 },
              "markdown preview: shrunk under it, the Preview button is on again")

        // Renamed away from Markdown while the Preview shows: back to Edit, no control; renamed back, the control returns.
        again.setReading(true)
        let renamed = folder.appendingPathComponent("README.txt")
        try? fm.moveItem(at: readme, to: renamed)
        c.editorArea.itemMoved(from: canonicalPath(readme.path), to: canonicalPath(renamed.path))
        check(!again.showsReading && again.readingStrip == nil && !again.scrollView.isHidden,
              "markdown preview: renamed to README.txt, the editor goes back to Edit and loses the control")
        try? fm.moveItem(at: renamed, to: readme)
        c.editorArea.itemMoved(from: canonicalPath(renamed.path), to: canonicalPath(readme.path))
        check(again.readingStrip != nil && again.readingStrip?.superview === again,
              "markdown preview: renamed back to README.md, the control returns")

        // A README with every element a GitHub README uses, in the reading look (SelfTestMarkdownReadme).
        await markdownReadmeChecks(c, folder: folder)

        // Too large: Preview says so and the file stays on Edit.
        let big = folder.appendingPathComponent("big.md")
        let line = String(repeating: "word ", count: 20) + "\n"
        try? String(repeating: line, count: MarkdownSyntax.previewMaxLength / line.utf8.count + 10).write(to: big, atomically: true, encoding: .utf8)
        app.markdownReadingChoices.set(true, for: canonicalPath(big.path))
        c.openFile(big)
        if let large = c.editorArea.activeEditor, large.document.name == "big.md" {
            large.setReading(true)
            let item = NSMenuItem(title: "", action: #selector(TerminalWindowController.toggleMarkdownReading(_:)), keyEquivalent: "")
            check(!large.showsReading && large.readingStrip?.chatButton.isEnabled == false
                  && (large.readingStrip?.chatButton.toolTip ?? "").contains("too large")
                  && !c.validateMenuItem(item) && item.title == "Markdown Preview (file too large)",
                  "markdown preview: a file too large stays on Edit, and Preview says why")
            c.editorArea.close(large)
        } else {
            check(false, "markdown preview: the large file opens")
        }
    }
}
#endif
