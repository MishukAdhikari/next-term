import AppKit

/// Secrets and Settings › Remote Access, easy to read and sure to click: sections further apart than anything inside
/// them, one help style with a line length that holds, Add… the one filled button, and the selected key's buttons in one
/// place that never moves. NEXTTERM_SELFTEST_ONLY=readability runs it alone, with a whole picture of each, light and dark.
extension SelfTest {
    static func readabilityChecks() async {
        await secretsReadabilityChecks()
        await remoteAccessReadabilityChecks()
    }

    private static func secretsReadabilityChecks() async {
        AppDelegate.shared.showSecrets(nil)
        guard let controller = SecretsWindowController.shared, let window = controller.window else {
            return check(false, "readability: the Secrets window opens")
        }
        let frame: NSRect = window.frame
        let view: SecretsView = controller.secretsView
        defer {
            window.setFrame(frame, display: false)
            window.close()
        }
        // As long as a name can be: it is cut in its middle, on one line.
        let longName: String = "READ_HIDDEN_KEY".padding(toLength: 64, withPad: "_LONG", startingAt: 0)
        for (name, hidden) in [("READ_SHOWN_KEY", false), (longName, true)] {
            view.add()
            guard let sheet = view.sheet else { return check(false, "readability: Add… opens its sheet") }
            sheet.nameField.stringValue = name
            sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.nameField))
            sheet.valueField.stringValue = secretsValue("readable")
            sheet.writeOnlyBox.state = hidden ? .on : .off
            sheet.refresh()
            sheet.saveButton.performClick(nil)
            _ = await wait(10) { view.entries.contains { $0.name == name } && view.sheet == nil }
        }
        let keyButtons: [NSButton] = [view.editButton, view.replaceButton, view.rotateButton, view.deleteButton,
                                      view.revealButton, view.copyButton, view.writeOnlyButton]
        func places() -> [NSRect] {
            window.contentView?.layoutSubtreeIfNeeded()
            return keyButtons.map { $0.convert($0.bounds, to: view.table.enclosingScrollView) }
        }
        let tinted: [NSButton] = ([view.addButton, view.importMenuButton] + keyButtons).filter { $0.bezelColor != nil }

        view.table.deselectAll(nil)
        let before: [NSRect] = places()
        check(tinted == [view.addButton] && view.selectionLabel.stringValue == SecretsView.selectHint && !view.selectionLabel.isHidden
              && keyButtons.allSatisfy { !$0.isEnabled && !$0.isHiddenOrHasHiddenAncestor } && !view.deleteButton.hasDestructiveAction,
              "readability: with no key selected, Add… is the one filled button, the key buttons show greyed, and a line says to select a key")
        await readabilityPictures(view, "secrets-none")

        view.select("READ_SHOWN_KEY")
        check(view.selectionLabel.stringValue == "Selected key: READ_SHOWN_KEY" && keyButtons.allSatisfy(\.isEnabled)
              && view.deleteButton.hasDestructiveAction && view.deleteButton.title == SecretsView.deleteTitle && places() == before,
              "readability: a selected key is named over its buttons, which turn on where they are, Delete as the one that destroys")
        await readabilityPictures(view, "secrets-selected")

        view.select(longName)
        check(view.selectionLabel.stringValue == "Selected key: \(longName)" && !view.revealButton.isEnabled && !view.copyButton.isEnabled
              && !view.writeOnlyLabel.isHidden && places() == before,
              "readability: a never-shown key keeps Reveal and Copy off, says why, and moves no button")
        await readabilityPictures(view, "secrets-hidden")

        for width in [window.minSize.width, 1000] {
            var wide: NSRect = frame
            wide.size.width = width
            window.setFrame(wide, display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            let row: CGFloat = view.table.enclosingScrollView?.bounds.width ?? 0
            let past: [NSButton] = keyButtons.filter { $0.convert($0.bounds, to: view.table.enclosingScrollView).maxX > row + 0.5 }
            check(row > 0 && past.isEmpty, "readability: the key buttons fit the Secrets window at \(Int(width)) wide",
                  past.map(\.title).joined(separator: ", "))
            checkReadable(view, "Secrets at \(Int(width)) wide")
            let line: NSTextField = view.selectionLabel
            let cut = line.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            check(line.bounds.height < 20 && line.bounds.width <= row + 4 && cut?.lineBreakMode == .byTruncatingMiddle,
                  "readability: a name as long as can be stays on one line at \(Int(width)) wide, cut in its middle",
                  "\(line.bounds.size)")
        }
        await readabilityPictures(view, "secrets-wide")

        // Beside a button in too little room, help wraps and the button keeps its size.
        let help = ApprovalLayout.help(SecretsView.revokeHelp)
        let button = NSButton(title: "Revoke All", target: nil, action: nil)
        let beside = NSStackView(views: [help, NSView(), button])
        beside.widthAnchor.constraint(equalToConstant: window.minSize.width - 32).isActive = true
        beside.layoutSubtreeIfNeeded()
        check(button.alignmentRect(forFrame: button.frame).width + 0.5 >= button.intrinsicContentSize.width && help.frame.maxX <= button.frame.minX + 4,
              "readability: help beside a button wraps, and leaves the button its size", "\(help.frame) \(button.frame)")

        // Its text selected, as a click does: the field editor keeps the line height, and so does the label after.
        if let shown = readabilityViews(view, HelpLabel.self).first(where: { !$0.isHiddenOrHasHiddenAncestor && $0.isSelectable }) {
            shown.selectText(nil)
            let editor = shown.currentEditor() as? NSTextView
            let during = editor?.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            window.makeFirstResponder(nil)
            let after = shown.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            check(during?.lineHeightMultiple == 1.15 && after?.lineHeightMultiple == 1.15,
                  "readability: help text keeps its line height when it is selected",
                  "\(during?.lineHeightMultiple ?? -1), then \(after?.lineHeightMultiple ?? -1)")
        } else {
            check(false, "readability: help text can be selected")
        }
    }

    private static func remoteAccessReadabilityChecks() async {
        AppDelegate.shared.showSettings(tab: RemoteAccessSettingsView.tabID)
        guard await wait(3, { AppDelegate.shared.openSettings?.window?.isVisible == true }),
              let window = AppDelegate.shared.openSettings?.window, let content = window.contentView,
              let view = readabilityViews(content, RemoteAccessSettingsView.self).first else {
            return check(false, "readability: Settings › Remote Access opens")
        }
        defer { window.close() }
        window.layoutIfNeeded()
        checkReadable(view, "Remote Access")
        await readabilityPictures(view, "remote-access")
        view.modeButton.performClick(nil)
        window.layoutIfNeeded()
        checkReadable(view, "Remote Access with all its options")
        await readabilityPictures(view, "remote-access-all")
        view.modeButton.performClick(nil)
    }

    /// Every help text in `view` has the shared style, no longer than its longest line and no shorter than its words
    /// need, and its sections are the shared distance apart.
    private static func checkReadable(_ view: NSView, _ place: String) {
        let help: [HelpLabel] = readabilityViews(view, HelpLabel.self).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }
        let wrong: [String] = help.compactMap { (label: HelpLabel) -> String? in
            let words = String(label.stringValue.prefix(30))
            let style = label.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            if style?.lineHeightMultiple != 1.15 || label.font?.pointSize != 11 { return "\(words): not the help style" }
            let width: CGFloat = label.alignmentRect(forFrame: label.frame).width
            if width > ApprovalLayout.helpWidth + 0.5 { return "\(words): \(Int(width)) wide" }
            let needed: CGFloat = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000)).height ?? 0
            return label.bounds.height + 0.5 < needed ? "\(words): \(Int(label.bounds.height)) of \(Int(needed)) pt high" : nil
        }
        check(!help.isEmpty && wrong.isEmpty, "readability: \(place): all \(help.count) help texts have one style and a line length that holds",
              wrong.joined(separator: "; "))
        let sections: NSStackView? = readabilityViews(view, NSStackView.self).first
        check(sections?.spacing == ApprovalLayout.sectionSpacing, "readability: \(place): its sections are the shared distance apart",
              "\(sections?.spacing ?? 0)")
    }

    private static func readabilityViews<V: NSView>(_ root: NSView, _ type: V.Type) -> [V] {
        root.subviews.flatMap { (sub: NSView) -> [V] in ((sub as? V).map { [$0] } ?? []) + readabilityViews(sub, type) }
    }

    /// The whole of what `view` scrolls, drawn off the screen, light and dark.
    private static func readabilityPictures(_ view: NSView, _ name: String) async {
        guard let base = reportPath, let window = view.window,
              let document = readabilityViews(view, NSScrollView.self).first?.documentView else { return }
        let saved: NSAppearance? = window.appearance
        defer { window.appearance = saved }
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            await pause(0.2)
            guard let drawn = document.bitmapImageRepForCachingDisplay(in: document.bounds) else { continue }
            document.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: drawn)
                NSColor.windowBackgroundColor.setFill()
                document.bounds.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            document.cacheDisplay(in: document.bounds, to: drawn)
            let path = (base as NSString).deletingPathExtension + "-\(name)-\(look).png"
            try? drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            note("screenshot: \(path)")
        }
    }
}
