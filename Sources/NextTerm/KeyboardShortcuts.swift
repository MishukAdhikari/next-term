import AppKit
import NextTermCore

/// Every menu command's shortcut can be changed (Settings, Keyboard Shortcuts), and so can the keys outside the
/// menus (PartKeys.swift). The menus as built are the defaults; the user's changes are saved as overrides and laid
/// over them.
final class KeyboardShortcuts {
    static let shared = KeyboardShortcuts()

    struct Command {
        let id: String
        let title: String
        /// "Edit › Find" — where it lives in the menu bar.
        let path: String
        let defaultChord: KeyChord?
        weak var item: NSMenuItem?
    }

    private(set) var commands: [Command] = []
    private static let defaultsKey = "keyBindings"

    var bindings: KeyBindings {
        get { KeyBindings.decode(UserDefaults.standard.data(forKey: Self.defaultsKey)) }
        set { UserDefaults.standard.set(newValue.encoded(), forKey: Self.defaultsKey) }
    }

    /// Every command's shortcut before the user's own changes: the preset's, else the menu's.
    var defaults: [String: KeyChord?] {
        let preset = self.preset
        return Dictionary(commands.map { ($0.id, preset.chord(for: $0.id, default: $0.defaultChord)) }, uniquingKeysWith: { first, _ in first })
    }

    private static let presetKey = "keymapPreset"

    /// Shortcuts from VS Code or JetBrains (macOS), laid between the menus' defaults and the user's own
    /// changes, which a preset never touches.
    var preset: KeymapPreset {
        get { KeymapPreset(rawValue: UserDefaults.standard.string(forKey: Self.presetKey) ?? "") ?? .nextTerm }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.presetKey)
            apply()
        }
    }

    /// A command's shortcut before the user's own change.
    func baseChord(for id: String) -> KeyChord? {
        preset.chord(for: id, default: commands.first { $0.id == id }?.defaultChord ?? nil)
    }

    /// Keys hidden menu items answer to (⌘= for Bigger), with the command each belongs to: no other
    /// command can take them.
    private(set) var aliases: [KeyChord: String] = [:]

    /// ⌘P, Next Term's Go to File key, as a second key for it when a shortcut set moves Go to File
    /// (the JetBrains set puts it on ⇧⌘O). It gives way to any command that has ⌘P.
    static let goToFileAlias = NSUserInterfaceItemIdentifier("goToFileAlias")
    static let goToFileKey = KeyChord(key: "p", command: true)
    private weak var goToFileAliasItem: NSMenuItem?

    /// Records the menus' commands and their default shortcuts, then applies the user's. Called before the
    /// menu is the menu bar: macOS then keeps only one item per key, and ⌘D is on two (Split Right, Duplicate Line).
    func capture(_ menu: NSMenu) {
        commands = []
        aliases = [:]
        alternates = []
        promptKeyItems = []
        walk(menu, path: [])
        commands += Self.partCommands
        apply()
        guard trackingObservers.isEmpty else { return }
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            trackingObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let menu = note.object as? NSMenu, menu === NSApp.mainMenu else { return }
                if open { self.menuBarOpened() } else { self.menuBarClosed() }
            })
        }
    }

    // MARK: the editor's own keys

    /// The editor's commands (Edit › Line) on their keys. Their menu items hold no key while the menus are
    /// closed: the editor answers these keys itself while it has the keyboard (CodeTextView.performKeyEquivalent),
    /// and everywhere else a key goes where it would without them: to the terminal command that shares it (⌘D,
    /// Split Right), or to the terminal or the sidebar (a disabled menu item would swallow it).
    private(set) var editorKeys: [KeyChord: NSMenuItem] = [:]
    /// The item of another command on the same key, which gives it up while the menus are open over the editor.
    private var sharedKeys: [KeyChord: NSMenuItem] = [:]
    /// Clear Buffer on a key a command for everywhere has too (⌘K, Commit… under the JetBrains set): its item holds
    /// no key while the menus are closed, and a terminal with the keyboard answers it (NextTermView.performKeyEquivalent);
    /// everywhere else the key is the other command's (KeyBindings.terminalKeyboardCommands).
    private(set) var terminalKeys: [KeyChord: NSMenuItem] = [:]
    /// The terminal's text-editing commands (TerminalTextEditing) by the key each has now, read again on every change
    /// (`apply`), so a key pressed in a terminal is one lookup.
    private(set) var terminalEditingKeys: [KeyChord: String] = [:]
    /// The command for everywhere on each of those keys, which gives it up while the menus are open over a terminal.
    private var terminalSharedKeys: [KeyChord: NSMenuItem] = [:]
    private var trackingObservers: [NSObjectProtocol] = []
    /// Whether the editor's items show their keys now (the menu bar is open).
    private(set) var showsEditorKeys = false

    /// The editor command `event` presses, if any: by the key as the menus read it (the ⌘ layer, "K" as ⇧K),
    /// then unshifted ("]" for ⇧⌘], which reads "}"). Both are the ⌘ layer's: on Dvorak – QWERTY ⌘ the key that
    /// types "d" is ⌘H with ⌘ down, and stays Hide Next Term.
    func editorItem(for event: NSEvent) -> NSMenuItem? {
        guard !editorKeys.isEmpty, let chord = Self.chord(from: event) else { return nil }
        if let typed = event.charactersIgnoringModifiers, typed.count == 1,
           let item = editorKeys[KeyChord(key: typed, command: chord.command, shift: chord.shift, option: chord.option, control: chord.control)] {
            return item
        }
        return editorKeys[chord]
    }

    /// The terminal command `event` presses while a terminal has the keyboard, if its key is shared (`terminalKeys`).
    func terminalItem(for event: NSEvent) -> NSMenuItem? {
        guard !terminalKeys.isEmpty, let chord = Self.chord(from: event) else { return nil }
        if let typed = event.charactersIgnoringModifiers, typed.count == 1,
           let item = terminalKeys[KeyChord(key: typed, command: chord.command, shift: chord.shift, option: chord.option, control: chord.control)] {
            return item
        }
        return terminalKeys[chord]
    }

    /// The menu bar opened: the editor's items show their keys, and with the editor's keyboard a shared key is
    /// shown on the editor's command only, since that is what it does there; a Markdown command's, only in a
    /// Markdown file's editor (⌘B: Bold there, Hide Project Sidebar in any other).
    func menuBarOpened() {
        TerminalPromptKeys.showKeys(true, on: promptKeyItems)
        let editor = NSApp.keyWindow?.firstResponder as? CodeTextView
        for (chord, item) in editorKeys {
            if let other = sharedKeys[chord] {
                let markdownOnly = Self.id(of: item).map { KeyBindings.markdownCommands.contains($0) } ?? false
                guard let editor, !markdownOnly || editor.markdownStyler != nil else { continue }
                Self.set(nil, on: other)
            }
            Self.set(chord, on: item)
        }
        // Over a terminal, a key Clear Buffer shares with a command for everywhere is shown on Clear Buffer.
        if NSApp.keyWindow?.firstResponder is NextTermView {
            for (chord, item) in terminalKeys {
                terminalSharedKeys[chord].map { Self.set(nil, on: $0) }
                Self.set(chord, on: item)
            }
        }
        showsEditorKeys = true
    }

    /// The menu bar closed: the editor's and the terminal's items give their keys back.
    func menuBarClosed() {
        TerminalPromptKeys.showKeys(false, on: promptKeyItems)
        guard showsEditorKeys else { return }
        showsEditorKeys = false
        for item in editorKeys.values { Self.set(nil, on: item) }
        for item in terminalKeys.values { Self.set(nil, on: item) }
        for (chord, other) in sharedKeys { Self.set(chord, on: other) }
        for (chord, other) in terminalSharedKeys { Self.set(chord, on: other) }
    }

    /// The menus' ⌥ alternates (Save As… under Duplicate, Minimize All under Minimize), each with the item it stands in for.
    /// They are no commands of their own: each keeps its item's key with ⌥ added, whatever key that item is given.
    private var alternates: [(alternate: NSMenuItem, primary: NSMenuItem)] = []
    /// Edit › Navigate's items (TerminalPromptKeys.menuEntries): fixed keys, shown only while the menu bar is open.
    private var promptKeyItems: [NSMenuItem] = []

    private func walk(_ menu: NSMenu, path: [String]) {
        for (index, item) in menu.items.enumerated() {
            if item.isAlternate, index > 0 {
                alternates.append((item, menu.items[index - 1]))
                continue
            }
            if item.identifier == TerminalPromptKeys.menuIdentifier {
                promptKeyItems.append(item)
                continue
            }
            if let submenu = item.submenu {
                walk(submenu, path: path + [item.title])
                continue
            }
            if item.identifier == Self.goToFileAlias {
                goToFileAliasItem = item
                continue
            }
            if item.isHidden, item.allowsKeyEquivalentWhenHidden, let id = Self.id(of: item), let chord = Self.chord(of: item) {
                aliases[chord] = id
            }
            // Hidden aliases (⌘= for Bigger) follow their visible item; dynamic menus (Open Recent) have none.
            guard !item.isSeparatorItem, !item.isHidden, let id = Self.id(of: item),
                  !commands.contains(where: { $0.id == id }) else { continue }
            commands.append(Command(id: id, title: item.title, path: path.joined(separator: " › "),
                                    defaultChord: Self.chord(of: item), item: item))
        }
    }

    /// A stable name for a menu command: its action, plus what tells same-action items apart.
    static func id(of item: NSMenuItem) -> String? {
        guard let action = item.action else { return nil }
        var id = NSStringFromSelector(action)
        if let value = item.representedObject as? String {
            id += value
        } else if let value = item.representedObject as? Double {
            id += String(value) // Line Height › 1.35: one id per item, not one for all seven
        } else if item.tag != 0 {
            id += "#\(item.tag)"
        }
        return id
    }

    static func chord(of item: NSMenuItem) -> KeyChord? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        let mask = item.keyEquivalentModifierMask
        return KeyChord(key: item.keyEquivalent, command: mask.contains(.command), shift: mask.contains(.shift),
                        option: mask.contains(.option), control: mask.contains(.control))
    }

    static func set(_ chord: KeyChord?, on item: NSMenuItem) {
        guard let chord else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        var mask: NSEvent.ModifierFlags = []
        if chord.command { mask.insert(.command) }
        if chord.shift { mask.insert(.shift) }
        if chord.option { mask.insert(.option) }
        if chord.control { mask.insert(.control) }
        item.keyEquivalent = chord.key
        item.keyEquivalentModifierMask = mask
    }

    /// The shortcut a key press makes, with the key unshifted ("]" for ⇧⌘], "t" for ⇧⌘T). With ⌘ down, the key
    /// as the ⌘ layer has it, as the menus read it (on Dvorak – QWERTY ⌘ the key that types "d" is ⌘H).
    static func chord(from event: NSEvent) -> KeyChord? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var key = event.characters(byApplyingModifiers: flags.intersection(.command)) ?? event.charactersIgnoringModifiers ?? ""
        // That gives a control character for the arrows, Home, ⌦ and every F key (↓ is U+001F, F1 to F12 all U+0010).
        if let typed = event.charactersIgnoringModifiers, typed.unicodeScalars.count == 1,
           let scalar = typed.unicodeScalars.first, (0xF700...0xF8FF).contains(scalar.value) {
            key = typed
        }
        if key == "\u{7F}" { key = "\u{8}" } // the Delete key, as menus spell it
        if key == "\u{3}" { key = "\r" }      // Enter on the keypad
        guard key.count == 1 else { return nil }
        return KeyChord(key: key.lowercased(), command: flags.contains(.command), shift: flags.contains(.shift),
                        option: flags.contains(.option), control: flags.contains(.control))
    }

    /// A command's shortcut now (a saved one that can't be typed counts as the default, as in `apply`). A command still
    /// at its default key has none while you gave that key to a command it can't share it with (KeyBindings.givesWay):
    /// the menus, the parts' own handlers and Settings all read it here.
    func chord(for id: String) -> KeyChord? {
        let bindings = self.bindings
        let base = baseChord(for: id)
        guard let chord = bindings.chord(for: id, default: base) else { return nil }
        guard KeyBindings.isUsable(chord, for: id) else { return base }
        return bindings.givesWay(id, chord, isCommand: isCommand) ? nil : chord
    }

    private func isCommand(_ id: String) -> Bool { commands.contains { $0.id == id } }

    func title(of id: String) -> String {
        commands.first { $0.id == id }?.title ?? id
    }

    /// Posted when the shortcuts change (Settings, a preset, an import), for tooltips that name a key.
    static let changed = Notification.Name("NextTermKeyboardShortcutsChanged")

    /// The key the menu command for `action` has now, if any.
    func key(for action: Selector) -> KeyChord? {
        let id = NSStringFromSelector(action)
        return commands.first(where: { $0.id == id })?.item.flatMap(Self.chord(of:))
    }

    /// "New tab (⌘T)": the words with the key the command has now, or the words alone without one.
    func hint(_ words: String, _ action: Selector) -> String {
        guard let chord = key(for: action) else { return words }
        return "\(words) (\(chord.display))"
    }

    /// Lays the preset and the user's shortcuts over the menus. A saved shortcut that could not be typed
    /// (no ⌘ or ⌃, or hand-edited preferences) is ignored rather than taking keys from typing. A default you gave
    /// to another command yourself stays that command's alone (KeyBindings.givesWay), so a key a version makes a
    /// menu command's default never lands on a second item.
    func apply() {
        let bindings = self.bindings
        let preset = self.preset
        var chords: [(NSMenuItem, KeyChord?)] = []
        for command in commands {
            guard let item = command.item else { continue }
            let base = preset.chord(for: command.id, default: command.defaultChord)
            var chord = bindings.chord(for: command.id, default: base)
            if let saved = chord, !KeyBindings.isUsable(saved, for: command.id) { chord = base }
            if let kept = chord, bindings.givesWay(command.id, kept, isCommand: isCommand) { chord = nil }
            chords.append((item, chord))
        }
        // Every key comes off before any goes on: AppKit leaves a menu item without its key when another
        // item still holds it, so a key moving between commands (or from ⌘P's alias) would be lost.
        goToFileAliasItem.map { Self.set(nil, on: $0) }
        for (item, _) in chords { Self.set(nil, on: item) }
        // The editor's commands keep theirs off the menus while they are closed (`editorKeys`).
        let editorIDs = KeyBindings.editorCommands
        showsEditorKeys = false
        editorKeys = [:]
        sharedKeys = [:]
        terminalKeys = [:]
        terminalSharedKeys = [:]
        func isEditors(_ item: NSMenuItem) -> Bool { Self.id(of: item).map { editorIDs.contains($0) } ?? false }
        func scope(_ item: NSMenuItem) -> KeyBindings.Scope? { Self.id(of: item).map(KeyBindings.scope(of:)) }
        func keepsToTerminal(_ item: NSMenuItem) -> Bool {
            Self.id(of: item).map { KeyBindings.terminalKeyboardCommands.contains($0) } ?? false
        }
        for (item, chord) in chords where isEditors(item) {
            if let chord { editorKeys[chord] = item }
        }
        // Keys a command for everywhere has: Clear Buffer gives such a key to it outside a terminal.
        var everywhere: [KeyChord: NSMenuItem] = [:]
        for (item, chord) in chords where scope(item) == .everywhere {
            if let chord, everywhere[chord] == nil { everywhere[chord] = item }
        }
        for (item, chord) in chords where !isEditors(item) {
            if let chord, keepsToTerminal(item), let other = everywhere[chord] {
                terminalKeys[chord] = item
                terminalSharedKeys[chord] = other
                continue
            }
            Self.set(chord, on: item)
            if let chord, editorKeys[chord] != nil { sharedKeys[chord] = item }
        }
        // ⌘P stays Go to File while no command has it.
        if let alias = goToFileAliasItem, !chords.contains(where: { $0.1 == Self.goToFileKey }) {
            Self.set(Self.goToFileKey, on: alias)
        }
        followPrimaries(taken: Set(chords.compactMap(\.1)))
        terminalEditingKeys = [:]
        for command in TerminalTextEditing.commands {
            if let chord = chord(for: command.id), terminalEditingKeys[chord] == nil { terminalEditingKeys[chord] = command.id }
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Each ⌥ alternate on its item's key with ⌥ added: no key when the item has none. One whose item already takes ⌥
    /// would share its key, so it hides (its item still works). So does one whose key the user gave a command (`taken`,
    /// the commands' keys now): ⌥⌘Q recorded for a command runs that command, never Quit and Keep Windows behind it.
    private func followPrimaries(taken: Set<KeyChord>) {
        for (alternate, primary) in alternates {
            let mask = primary.keyEquivalentModifierMask
            alternate.keyEquivalent = mask.contains(.option) ? "" : primary.keyEquivalent
            alternate.keyEquivalentModifierMask = mask.union(.option)
            let clashes = Self.chord(of: alternate).map { taken.contains($0) } ?? false
            alternate.isHidden = mask.contains(.option) || clashes
            if clashes { alternate.keyEquivalent = "" }
        }
    }

    /// For the self-test: each ⌥ alternate's title, its item's, and the key it has now.
    var alternateKeys: [(title: String, primary: String, chord: KeyChord?)] {
        alternates.map { ($0.alternate.title, $0.primary.title, Self.chord(of: $0.alternate)) }
    }

    /// Whether ⌘P opens Go to File through the alias now (for the self-test and the import preview).
    var goToFileAliasActive: Bool { goToFileAliasItem.flatMap(Self.chord(of:)) == Self.goToFileKey }

    func set(_ chord: KeyChord?, for id: String) {
        var bindings = self.bindings
        bindings.set(chord, for: id, default: baseChord(for: id))
        self.bindings = bindings
        apply()
    }

    /// Every command's shortcut as it would be under `preset`, the user's own changes on top (a saved one
    /// that can't be typed counts as the preset's, as in `apply`; a default can give way, as in `chord(for:)`).
    func chords(under preset: KeymapPreset) -> [String: KeyChord?] {
        let bindings = self.bindings
        var chords: [String: KeyChord?] = [:]
        for command in commands where chords[command.id] == nil {
            let base = preset.chord(for: command.id, default: command.defaultChord)
            var chord = bindings.chord(for: command.id, default: base)
            if let saved = chord, !KeyBindings.isUsable(saved, for: command.id) { chord = base }
            if let kept = chord, bindings.givesWay(command.id, kept, isCommand: isCommand) { chord = nil }
            chords[command.id] = .some(chord)
        }
        return chords
    }

    /// An import's shortcuts, saved as the user's own changes on top of the preset. A key another command
    /// has moves, leaving that command without one (as when it is typed in Settings), unless the two can share
    /// it (KeyBindings.canShareKey); a Control key without ⌘ is never taken.
    func setImported(_ shortcuts: [PlannedShortcut]) {
        var bindings = self.bindings
        let defaults = self.defaults
        for shortcut in shortcuts where shortcut.allowed && defaults[shortcut.command] != nil {
            if let chord = shortcut.chord {
                guard KeyBindings.isUsable(chord, for: shortcut.command), !ImportShortcuts.isShellKey(chord) else { continue }
                for owner in bindings.owners(of: chord, defaults: defaults, except: shortcut.command) {
                    bindings.set(nil, for: owner, default: defaults[owner] ?? nil)
                }
            }
            bindings.set(shortcut.chord, for: shortcut.command, default: defaults[shortcut.command] ?? nil)
        }
        self.bindings = bindings
        apply()
    }

    func reset(_ id: String) {
        var bindings = self.bindings
        bindings.reset(id)
        self.bindings = bindings
        apply()
    }

    func resetAll() {
        bindings = KeyBindings()
        apply()
    }

    func isCustomised(_ id: String) -> Bool { bindings.overrides[id] != nil }

    /// "⌘D is Duplicate Line while the editor has the keyboard, Split Right everywhere else", when the command's
    /// key is shared between parts of the window (Settings says so on each).
    func sharing(_ id: String) -> String? {
        guard let chord = chord(for: id) else { return nil }
        let others = bindings.sharers(of: chord, defaults: defaults, except: id)
        guard !others.isEmpty else { return nil }
        return KeyBindings.sharingNote(chord, [id] + others, title: title(of:))
    }
}

/// A view's tooltip that names a menu command's key as it is now ("New tab (⌘T)"), and follows it when
/// the shortcut changes. Kept by the view's owner for as long as the view.
final class ShortcutToolTip: NSObject {
    private weak var view: NSView?
    private let words: String
    private let action: Selector

    init(_ view: NSView, _ words: String, _ action: Selector) {
        self.view = view
        self.words = words
        self.action = action
        super.init()
        update()
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: KeyboardShortcuts.changed, object: nil)
    }

    @objc private func update() {
        view?.toolTip = KeyboardShortcuts.shared.hint(words, action)
    }
}

/// A menu command's key just before the icon button that does the same ("⌘B" before the sidebar icon), as a
/// tab shows "⌘1" before its ×. It follows the key as Settings changes it and says nothing while the command
/// has none; its owner shows it only while there is room. One that gave way still shows while the pointer is
/// on its button, over what is beside the icon. VoiceOver hears the key once, as the button's help.
final class KeyHint: NSTextField {
    /// A tab's "⌘1", and these: small and dim, never cut short.
    static func style(_ label: NSTextField) {
        label.font = .systemFont(ofSize: 11)
        label.textColor = Theme.textDim
        label.alignment = .right
        Typography.singleLine(label, truncation: .byClipping)
        // The tab's or the button's help says it. VoiceOver is given the field's cell, not the field.
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
    }

    /// From the key to the icon, as from a tab's "⌘1" to its ×.
    static let gap: CGFloat = 7
    /// Clear room before the key, a little more than `gap`, so it reads with its icon and not with what
    /// comes before it (the last tab, the Pull button).
    static let lead: CGFloat = 8

    private let command: Selector?
    /// Or a command outside the menus (KeyBindings.partCommands).
    private var partCommand: String?
    private weak var button: NSButton?
    /// Laid out by constraints (`constraintsBeforeIcon`): no owner places it, so it hides itself without a key.
    private var placedByConstraints = false

    /// The key `command`'s menu command has, before `button` (none: its owner places it, and says when the
    /// pointer is on its icon).
    init(_ command: Selector, for button: NSButton?) {
        self.command = command
        self.button = button
        super.init(frame: .zero)
        configure()
        update()
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: KeyboardShortcuts.changed, object: nil)
    }

    /// The key a command outside the menus has (the branch popup's Fetch, ⌘R unless Settings changes it).
    init(partCommand id: String, for button: NSButton) {
        command = nil
        partCommand = id
        self.button = button
        super.init(frame: .zero)
        configure()
        update()
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: KeyboardShortcuts.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func configure() {
        isEditable = false
        isSelectable = false
        isBezeled = false
        isBordered = false
        drawsBackground = false
        Self.style(self)
        isHidden = true
        // At once, as the pointer comes onto the button: no tooltip's wait.
        button?.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                               owner: self, userInfo: nil))
    }

    /// "⌘B", shown or not; empty while the command has no key.
    var key: String { stringValue }
    /// The key as it shows now: nil while hidden (for the self-test).
    var shownKey: String? { isHidden ? nil : key }

    @objc private func update() {
        let key: String
        if let command {
            key = KeyboardShortcuts.shared.key(for: command)?.display ?? ""
        } else if let partCommand {
            key = KeyboardShortcuts.shared.chord(for: partCommand)?.display ?? ""
        } else {
            return
        }
        guard key != stringValue else { return }
        if placedByConstraints { isHidden = key.isEmpty }
        stringValue = key
        if key.isEmpty { pointerOnIcon = false } // its exit would never come: a key given later starts clean
        button?.setAccessibilityHelp(key.isEmpty ? nil : key)
        superview?.needsLayout = true // its owner decides again whether there is room
        updateOverlay()
    }

    // MARK: while the pointer is on the button

    /// Its owner had no room for it, though it has a key and its button shows.
    private var gaveWay = false
    private var pointerOnIcon = false
    private var overlay: KeyHintOverlay?
    /// What is under the key where it shows over the row: the bar's colour (the rail's, while it is hovered).
    var backdrop = Theme.bar { didSet { overlay?.needsDisplay = true } }
    /// Where its overlay may start: the window's buttons sit before it (a tab bar's `leadingInset`). With no
    /// room before the icon there, the key shows just after it instead.
    var keepClear: CGFloat = 0
    /// Where its overlay may go, in its owner's coordinates: anywhere in it unless the owner says (the rail
    /// keeps the tab bars' line above the key clear).
    var overlayBounds: NSRect?

    /// The key shown over the row while the pointer is on the button, nil while it is not (for the self-test).
    var hoverKey: String? { overlay?.isHidden == false ? overlay?.label.stringValue : nil }
    /// Where it shows then, in its owner's coordinates (for the self-test).
    var hoverFrame: NSRect { overlay?.isHidden == false ? overlay?.frame ?? .zero : .zero }

    override func mouseEntered(with event: NSEvent) { pointer(onIcon: true) }
    override func mouseExited(with event: NSEvent) { pointer(onIcon: false) }

    /// The pointer came onto the button's icon or left it (the button's tracking area, or the rail's own).
    func pointer(onIcon: Bool) {
        let on = onIcon && !key.isEmpty // with no key nothing shows, and nothing would hear that the pointer went
        guard on != pointerOnIcon else { return }
        pointerOnIcon = on
        updateOverlay()
    }

    // Gone with the pointer still on it (a click hid the sidebar): it must not come back by itself. Its
    // owner hiding it says nothing; an ancestor hiding it, or its overlay, does.
    override func viewDidHide() {
        super.viewDidHide()
        if !isHidden { pointer(onIcon: false) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pointer(onIcon: false)
    }

    /// While it gave way and the pointer is on the button: the key at its own place before the icon, over
    /// whatever is there now, on `backdrop` with a little margin. It moves nothing and is gone when the
    /// pointer leaves.
    private func updateOverlay() {
        guard gaveWay, pointerOnIcon, !key.isEmpty, let superview else {
            overlay?.isHidden = true
            return
        }
        var text = frame
        if let button, text.minX - KeyHintOverlay.padding < keepClear {
            text.origin.x = button.frame.midX + iconWidth / 2 + Self.gap
        }
        let area = overlayBounds ?? superview.bounds
        // Cut at the area's edge (a long key on the narrow rail), it would read as another key: none then.
        guard text.minX >= area.minX, text.maxX <= area.maxX else {
            overlay?.isHidden = true
            return
        }
        let overlay = self.overlay ?? KeyHintOverlay(hint: self)
        self.overlay = overlay
        if superview.subviews.last !== overlay { superview.addSubview(overlay, positioned: .above, relativeTo: nil) }
        overlay.show(key, at: text, within: area)
    }

    /// A label: a click goes to what is under it (the bar, which drags the window, or the button's margin).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var keyWidth: CGFloat { key.isEmpty ? 0 : ceil(intrinsicContentSize.width) }
    private var iconWidth: CGFloat { button?.image?.size.width ?? 0 }

    /// The room it takes before the frame of its button, `buttonWidth` wide, with its `lead` (it may use the
    /// button's own margin beside the icon); 0 with no key.
    func room(buttonWidth: CGFloat) -> CGFloat {
        key.isEmpty ? 0 : max(0, Self.lead + keyWidth + Self.gap - (buttonWidth - iconWidth) / 2)
    }

    /// Lays it out just before its button's icon, centred on it: shown while its owner has room for it
    /// (`shown`), otherwise kept there for the pointer.
    func place(shown: Bool) {
        guard let button, !button.isHidden else { return place(nil, shown: false) }
        let height = intrinsicContentSize.height
        place(NSRect(x: button.frame.midX - iconWidth / 2 - Self.gap - keyWidth, y: button.frame.midY - height / 2,
                     width: keyWidth, height: height), shown: shown)
    }

    /// Lays it out at `frame` (none: its button is hidden, and so is it). Shown while there is room for it
    /// there; without, it gave way, and shows there only while the pointer is on its icon.
    func place(_ frame: NSRect?, shown: Bool) {
        if let frame { self.frame = frame }
        isHidden = !shown || key.isEmpty || frame == nil
        gaveWay = !shown && !key.isEmpty && frame != nil
        if frame == nil { pointerOnIcon = false } // a hidden button gets no word that the pointer left
        updateOverlay()
    }

    /// The same place, for a button laid out by constraints.
    func constraintsBeforeIcon() -> [NSLayoutConstraint] {
        guard let button else { return [] }
        translatesAutoresizingMaskIntoConstraints = false
        placedByConstraints = true
        isHidden = key.isEmpty
        return [trailingAnchor.constraint(equalTo: button.centerXAnchor, constant: -iconWidth / 2 - Self.gap),
                centerYAnchor.constraint(equalTo: button.centerYAnchor)]
    }
}

/// A key that gave way, while the pointer is on its button: drawn over the row on its hint's backdrop, with
/// a little margin so it reads over the counts or a tab. A click goes through it to what is under it, and
/// VoiceOver hears nothing of it: the key is in the button's help.
final class KeyHintOverlay: NSView {
    static let padding: CGFloat = 4
    let label = NSTextField(labelWithString: "")
    private weak var hint: KeyHint?
    /// As its hint's owner, where it goes: the key sits in it as in the owner.
    private let ownerIsFlipped: Bool

    init(hint: KeyHint) {
        self.hint = hint
        ownerIsFlipped = hint.superview?.isFlipped ?? false
        super.init(frame: .zero)
        KeyHint.style(label)
        addSubview(label)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { ownerIsFlipped }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidHide() {
        super.viewDidHide()
        if !isHidden { hint?.pointer(onIcon: false) } // its owner went with the pointer on the button
    }

    /// `key` with its text at `text`, in its owner's coordinates, its margin kept inside `area`.
    func show(_ key: String, at text: NSRect, within area: NSRect) {
        let box = text.insetBy(dx: -Self.padding, dy: -Self.padding).intersection(area)
        label.stringValue = key
        frame = box
        label.frame = text.offsetBy(dx: -box.minX, dy: -box.minY)
        isHidden = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let backdrop: NSColor = hint?.backdrop ?? Theme.bar
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        backdrop.setFill()
        shape.fill()
        // Over the top row the bar's colour has the project's glow on it, where the key now is: no plain patch in it.
        guard backdrop === Theme.bar, let glow = (superview as? ProjectGlowing)?.projectGlow else { return }
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        glow.paint(bounds, in: self)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Settings window

/// Settings (⌘,): every command with its shortcut. Click a shortcut and press the new one; ⌫ removes it,
/// ⎋ cancels.
final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate,
                                      NSToolbarDelegate, NSTabViewDelegate, NSMenuItemValidation {
    private let table = SettingsListTable()
    private let search = NSSearchField()
    private var rows: [KeyboardShortcuts.Command] = []

    /// Each section's toolbar item: its name as the toolbar shows it, and its SF Symbol (all in macOS 13's set).
    /// Keyboard Shortcuts shows as Shortcuts, so all twelve fit whole; its tooltip and the window's title name it fully.
    static let sections: [(id: String, label: String, symbol: String)] = [
        ("general", "General", "gearshape"), ("editor", "Editor", "doc.text"), ("terminal", "Terminal", "terminal"),
        ("notifications", "Notifications", "bell.badge"), ("keys", "Shortcuts", "keyboard"),
        ("import", "Import", "square.and.arrow.down"), ("agents", "Agents", "cpu"), ("skills", "Skills", "sparkles"),
        ("mcp", "MCP Servers", "server.rack"),
        ("tasks", "Tasks", "checklist"), (RemoteAccessSettingsView.tabID, "Remote Access", "network"),
        ("secrets", "Secrets", "key"),
    ]

    /// The tab view the toolbar picks a section of: the window's content, with no tabs of its own.
    private var tabs: NSTabView? { window?.contentView as? NSTabView }

    init() {
        // The panes keep the room they had inside the old bordered tab view (600 × 684); the toolbar above them is
        // macOS's own Settings toolbar, as Safari's and Mail's are.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 684), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Settings"
        window.keepsItsOwnFrame()
        // A Mac Settings window never goes full screen: it joins the space it opens in, over a full-screen window too.
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.minSize = NSSize(width: 480, height: 320)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        super.init(window: window)
        // What a launch shows, the editor's settings, the terminal's, notifications, every shortcut, and imports.
        // General is first, so it is the tab Settings opens on.
        // The sections laid out top-down (General, Editor, Terminal, Notifications) each sit in a scroll view of their
        // own, which scrolls only when the window is shorter than they are (a small screen, or the user's resize).
        let tabs = SettingsTabView()
        tabs.tabViewType = .noTabsNoBorder
        tabs.delegate = self // set first: each pane is readied as it is selected, General as it is added
        let generalTab = NSTabViewItem(identifier: "general")
        generalTab.label = "General"
        generalTab.view = SettingsPaneScroll(pane: GeneralSettingsView())
        let editorTab = NSTabViewItem(identifier: "editor")
        editorTab.label = "Editor"
        editorTab.view = SettingsPaneScroll(pane: EditorSettingsView())
        let terminalTab = NSTabViewItem(identifier: "terminal")
        terminalTab.label = "Terminal"
        terminalTab.view = SettingsPaneScroll(pane: TerminalSettingsView())
        let notificationsTab = NSTabViewItem(identifier: "notifications")
        notificationsTab.label = "Notifications"
        notificationsTab.view = SettingsPaneScroll(pane: NotificationSettingsView())
        let keysTab = NSTabViewItem(identifier: "keys")
        keysTab.label = "Keyboard Shortcuts"
        keysTab.view = NSView()
        let importTab = NSTabViewItem(identifier: "import")
        importTab.label = "Import"
        importTab.view = ImportSettingsView()
        tabs.addTabViewItem(generalTab)
        tabs.addTabViewItem(editorTab)
        tabs.addTabViewItem(terminalTab)
        tabs.addTabViewItem(notificationsTab)
        tabs.addTabViewItem(keysTab)
        tabs.addTabViewItem(importTab)
        // The coding agents' CLIs: their versions, how each was installed, and their updates (plan 038).
        let agentsTab = NSTabViewItem(identifier: "agents")
        agentsTab.label = "Agents"
        agentsTab.view = AgentsSettingsView()
        tabs.addTabViewItem(agentsTab)
        let skillsTab = NSTabViewItem(identifier: "skills")
        skillsTab.label = "Skills"
        skillsTab.view = SkillsPane()
        tabs.addTabViewItem(skillsTab)
        // The MCP servers agents reach through Next Term, beside the skills they load.
        let mcpTab = NSTabViewItem(identifier: "mcp")
        mcpTab.label = "MCP Servers"
        mcpTab.view = MCPServersSettingsView()
        tabs.addTabViewItem(mcpTab)
        // Where the todo folder is (Tasks › Task Settings…).
        let tasksTab = NSTabViewItem(identifier: "tasks")
        tasksTab.label = "Tasks"
        tasksTab.view = TaskSettingsView()
        tabs.addTabViewItem(tasksTab)
        let remoteAccessTab = NSTabViewItem(identifier: RemoteAccessSettingsView.tabID)
        remoteAccessTab.label = "Remote Access"
        remoteAccessTab.view = RemoteAccessSettingsView()
        tabs.addTabViewItem(remoteAccessTab)
        // Secrets is last: after Skills and Tasks, and after Remote Access once that tab is in.
        let secretsTab = NSTabViewItem(identifier: "secrets")
        secretsTab.label = "Secrets"
        secretsTab.view = SecretsView()
        tabs.addTabViewItem(secretsTab)
        // A preset switched (here or by an import) changes the shortcuts listed.
        NotificationCenter.default.addObserver(self, selector: #selector(presetChanged), name: ImportCoordinator.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
        window.contentView = tabs
        tabs.onSection = { [weak self] step in self?.showSection(by: step) }
        tabs.onFind = { [weak self] in self?.focusSearch() ?? false }
        let toolbar = NSToolbar(identifier: "Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        // Never narrower than the toolbar with every name whole: no section goes into an overflow menu.
        window.layoutIfNeeded()
        window.minSize.width = max(window.minSize.width, toolbarFitWidth)
        settle()
        sectionShown()
        shortcutsContent = keysTab.view
        build()
        reload()
        window.center()
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: window)
    }

    // MARK: Toolbar

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.sections.map { NSToolbarItem.Identifier($0.id) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let section = Self.sections.first(where: { $0.id == itemIdentifier.rawValue }) else { return nil }
        let full = tabs?.tabViewItems.first { $0.identifier as? String == section.id }?.label ?? section.label
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = section.label
        item.paletteLabel = full
        item.toolTip = full
        item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: full)
            ?? NSImage(systemSymbolName: "gearshape", accessibilityDescription: full)
        item.target = self
        item.action = #selector(pickSection(_:))
        return item
    }

    @objc private func pickSection(_ sender: NSToolbarItem) { showTab(sender.itemIdentifier.rawValue) }

    // MARK: Keys

    /// ⌘[ and ⌘]: the section before or after the one shown, in the toolbar's order, stopping at either end.
    func showSection(by step: Int) {
        guard let shown = shownTab, let index = Self.sections.firstIndex(where: { $0.id == shown }) else { return }
        let next = index + step
        guard Self.sections.indices.contains(next) else { return NSSound.beep() }
        showTab(Self.sections[next].id)
    }

    /// The shown section's search field, if it has one (Keyboard Shortcuts does).
    var sectionSearch: NSSearchField? { SettingsKeys.searchField(in: tabs?.selectedTabViewItem?.view) }

    /// Find…: the shown section's search, its text selected; false where the section has none.
    @discardableResult
    func focusSearch() -> Bool { SettingsKeys.focus(sectionSearch) }

    /// Find… chosen in the menu bar, as its key does.
    @objc func performFindPanelAction(_ sender: Any?) {
        if !focusSearch() { NSSound.beep() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(performFindPanelAction(_:)) else { return true }
        return item.tag == Int(NSFindPanelAction.showFindPanel.rawValue) && sectionSearch != nil
    }

    /// ↓ in the shortcuts search: into the list, on its first row unless one is selected. The search keeps the
    /// keyboard for every other key.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === search, selector == #selector(NSResponder.moveDown(_:)), table.numberOfRows > 0 else { return false }
        if table.selectedRow < 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        window?.makeFirstResponder(table)
        table.scrollRowToVisible(table.selectedRow)
        return true
    }

    #if DEBUG
    /// For the self-test: the shortcuts list, and the title its row `row`'s shortcut shows.
    var shortcutsTable: SettingsListTable { table }
    func shortcutTitle(row: Int) -> String? {
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "shortcut" }) else { return nil }
        return (table.view(atColumn: column, row: row, makeIfNecessary: false) as? NSButton)?.title
    }
    #endif

    /// Return on a selected shortcut: recording starts, as a click on it does.
    private func recordSelected() {
        let row = table.selectedRow
        guard row >= 0, let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "shortcut" }),
              let recorder = table.view(atColumn: column, row: row, makeIfNecessary: true) as? ShortcutRecorder else { return }
        recorder.performClick(nil)
    }

    func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        if let tabViewItem { ready(tabViewItem) }
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) { sectionShown() }

    /// The toolbar marks the section shown and the window is titled with its whole name. The window keeps its size:
    /// a switch never moves or resizes it.
    private func sectionShown() {
        guard let item = tabs?.selectedTabViewItem, let id = item.identifier as? String else { return }
        window?.toolbar?.selectedItemIdentifier = NSToolbarItem.Identifier(id)
        window?.title = item.label
        ready(item)
    }

    // MARK: One steady size

    /// The sections laid out from the top down: they sit at the top with the room below them left empty. The others
    /// hold lists, which fill the window.
    static let flowingSections: Set<String> = ["general", "editor", "terminal", "notifications"]
    /// The least height of the sections with lists: the room Settings always gave them.
    static let listHeight: CGFloat = 684
    static let baseWidth: CGFloat = 620

    /// The tallest content the window's screen has room for, under the title bar and the toolbar.
    private var roomyHeight: CGFloat {
        guard let window, let screen = window.screen ?? NSScreen.main else { return .greatestFiniteMagnitude }
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        return screen.visibleFrame.height - chrome
    }

    private var contentWidth: CGFloat { window.map { $0.contentRect(forFrameRect: $0.frame).width } ?? Self.baseWidth }

    /// A flowing section's own height at `width`: its lowest view's bottom, and the margin its top has.
    static func flowingHeight(of pane: NSView, width: CGFloat) -> CGFloat {
        let saved = pane.frame
        let probe: CGFloat = 4000
        pane.frame = NSRect(x: 0, y: 0, width: width, height: probe)
        pane.layoutSubtreeIfNeeded()
        let shown = pane.subviews.filter { !$0.isHidden }
        let extent = pane.isFlipped ? shown.map(\.frame.maxY).max() ?? 0 : probe - (shown.map(\.frame.minY).min() ?? probe)
        pane.frame = saved
        pane.needsLayout = true
        return ceil(extent + 24)
    }

    /// The one size Settings has in every section: as wide as its toolbar with every name whole, and as tall as the
    /// tallest section laid out top-down (General), within the screen. Set once; a section switch never changes it.
    private func settle() {
        guard let window, let tabs else { return }
        let width = max(Self.baseWidth, window.minSize.width)
        let tallest = tabs.tabViewItems.filter { Self.flowingSections.contains($0.identifier as? String ?? "") }
            .compactMap(\.pane).map { Self.flowingHeight(of: $0, width: width) }.max() ?? 0
        window.setContentSize(NSSize(width: width, height: min(max(Self.listHeight, tallest), roomyHeight)))
    }

    /// The size Settings keeps across its sections (for the self-test).
    var steadyContentSize: NSSize {
        guard let window else { return .zero }
        return window.contentRect(forFrameRect: window.frame).size
    }

    /// A flowing section's scroll view holds the section at its own height at the window's width: it scrolls only
    /// when the window is shorter than that.
    private func ready(_ item: NSTabViewItem) {
        guard let scroll = item.view as? SettingsPaneScroll else { return }
        let width = scroll.contentSize.width > 1 ? scroll.contentSize.width : contentWidth
        scroll.paneHeight = Self.flowingHeight(of: scroll.pane, width: width)
    }

    /// Resized by the user: the section shown keeps its height right for the new width.
    @objc private func resized() {
        if let item = tabs?.selectedTabViewItem { ready(item) }
    }

    /// The narrowest window whose toolbar shows every item: each item's own width, and the toolbar's margins.
    private var toolbarFitWidth: CGFloat {
        guard let items = window?.toolbar?.items, !items.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let labels = items.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }
        // An item is at least as wide as its icon's well (about 40 pt) and its label with a margin each side.
        return labels.reduce(0) { $0 + max(40, ceil($1) + 16) } + CGFloat(items.count - 1) * 2 + 24
    }

    /// The toolbar's items, by section (for the self-test).
    var toolbarItems: [NSToolbarItem] { window?.toolbar?.items ?? [] }

    private var shortcutsContent: NSView?

    @objc private func presetChanged() { reload() }

    func showTab(_ identifier: String) {
        tabs?.selectTabViewItem(withIdentifier: identifier)
        sectionShown()
    }

    /// Settings › Terminal.
    var terminalSettings: TerminalSettingsView? {
        let tabs = window?.contentView as? NSTabView
        return tabs?.tabViewItems.first { $0.identifier as? String == "terminal" }?.pane as? TerminalSettingsView
    }

    /// Settings › Terminal at its Suggestions row, which says Suggest a Command is off and how to turn it on.
    func showSuggestions() {
        showTab("terminal")
        window?.layoutIfNeeded()
        terminalSettings?.completionPane.pointOutSuggestions()
    }

    /// The Suggestions row's note is for the visit Agents › Suggest a Command… began.
    @objc private func closing() {
        terminalSettings?.completionPane.rows.suggestions.pointOut(false)
    }

    /// Settings › MCP Servers (the MCP hub's new-server offer opens its sheet there).
    var mcpServers: MCPServersSettingsView? {
        let tabs = window?.contentView as? NSTabView
        return tabs?.tabViewItems.first { $0.identifier as? String == "mcp" }?.view as? MCPServersSettingsView
    }

    /// The tab shown, by its identifier (for the self-test of show_settings).
    var shownTab: String? { tabs?.selectedTabViewItem?.identifier as? String }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let content = shortcutsContent else { return }
        search.placeholderString = "Search commands or shortcuts"
        search.delegate = self
        search.sendsSearchStringImmediately = true

        for (id, title, width) in [("command", "Command", 330.0), ("shortcut", "Shortcut", 150.0), ("reset", "", 90.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = id == "command" ? 200 : width
            column.resizingMask = id == "command" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.onReturn = { [weak self] in self?.recordSelected() }
        table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let restore = NSButton(title: "Restore All Defaults", target: self, action: #selector(restoreAll))
        restore.bezelStyle = .rounded
        let hint = NSTextField(labelWithString: "Click a shortcut, then press the new keys. ⌫ removes it, ⎋ cancels.")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        Typography.singleLine(hint, truncation: .byTruncatingTail)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bottom = NSStackView(views: [hint, NSView(), restore])
        bottom.orientation = .horizontal

        for view in [search, scroll, bottom] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bottom.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
    }

    func reload() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let shortcuts = KeyboardShortcuts.shared
        rows = shortcuts.commands.filter { command in
            guard !query.isEmpty else { return true }
            let shortcut = shortcuts.chord(for: command.id)?.display.lowercased() ?? ""
            return command.title.lowercased().contains(query) || command.path.lowercased().contains(query) || shortcut.contains(query)
        }
        table.reloadData()
    }

    func controlTextDidChange(_ notification: Notification) { reload() }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let command = rows[row]
        switch column?.identifier.rawValue {
        case "command":
            let label = NSTextField(labelWithString: "")
            let text = NSMutableAttributedString(string: command.title, attributes: [.font: NSFont.systemFont(ofSize: 13)])
            if !command.path.isEmpty {
                text.append(NSAttributedString(string: "  " + command.path, attributes: [
                    .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                ]))
            }
            label.attributedStringValue = Typography.truncating(text, .byTruncatingTail)
            return label
        case "shortcut":
            let recorder = ShortcutRecorder(commandID: command.id)
            recorder.onChange = { [weak self] in self?.reload() }
            return recorder
        default:
            guard KeyboardShortcuts.shared.isCustomised(command.id) else { return NSView() }
            let button = NSButton(title: "Default", target: self, action: #selector(resetRow(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.identifier = .init(command.id)
            button.toolTip = "Back to " + (KeyboardShortcuts.shared.baseChord(for: command.id)?.display ?? "no shortcut")
            return button
        }
    }

    @objc private func resetRow(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        KeyboardShortcuts.shared.reset(id)
        reload()
    }

    @objc private func restoreAll() {
        KeyboardShortcuts.shared.resetAll()
        reload()
    }
}

/// A shortcut you click and then type.
final class ShortcutRecorder: NSButton {
    let commandID: String
    var onChange: (() -> Void)?
    private var monitor: Any?
    private var clickMonitor: Any?
    /// Recording stops when Settings stops being the key window: the keys typed elsewhere are never taken.
    private var resignObserver: NSObjectProtocol?

    /// Whether it is waiting for a key now (for the self-test).
    var isRecording: Bool { monitor != nil }

    init(commandID: String) {
        self.commandID = commandID
        super.init(frame: .zero)
        bezelStyle = .rounded
        controlSize = .small
        target = self
        action = #selector(startRecording)
        showCurrent()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func showCurrent() {
        let shortcuts = KeyboardShortcuts.shared
        title = shortcuts.chord(for: commandID)?.display ?? "—"
        setAccessibilityLabel("Shortcut for \(shortcuts.placedTitle(of: commandID)): \(title)")
        toolTip = shortcuts.sharing(commandID)
    }

    @objc private func startRecording() {
        guard monitor == nil else { return }
        title = "Type shortcut…"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // A key typed in another window (a panel that took the keyboard) is that window's, and recording stops.
            guard (event.window ?? NSApp.keyWindow) === self.window else {
                self.stopRecording()
                return event
            }
            self.record(event)
            return nil // the keys belong to the recorder, not to the menus
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording() }
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.stopRecording()
            return event
        }
    }

    private func record(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 { return stopRecording() } // ⎋
        // ⌘. is Cancel on a Mac, as ⎋.
        if let typed = KeyboardShortcuts.chord(from: event), MacKeyConventions.cancels(typed) { return stopRecording() }
        if flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 { // ⌫ or ⌦ alone: no shortcut
            commit(nil)
            return
        }
        guard let chord = KeyboardShortcuts.chord(from: event), KeyBindings.isUsable(chord, for: commandID) else {
            NSSound.beep() // needs ⌘ or ⌃ (or a function key), so typing is never swallowed; ↩ will do in the sidebar
            return
        }
        // macOS keeps it: saved, it would never fire. Said why, and the old shortcut stays.
        if let reason = MacKeyConventions.systemReason(chord) {
            stopRecording()
            let alert = NSAlert()
            alert.messageText = "\(chord.display) can\u{2019}t be a shortcut in Next Term."
            alert.informativeText = "macOS keeps it for \(reason), so Next Term never sees it. Choose another shortcut for “\(KeyboardShortcuts.shared.placedTitle(of: commandID))”."
            alert.addButton(withTitle: "OK")
            present(alert) { _ in }
            return
        }
        commit(chord)
    }

    /// The last alert it showed (for the self-test).
    private(set) weak var shownAlert: NSAlert?

    /// An alert as a sheet over Settings (so the keyboard and the self-test reach it), or on its own without a window.
    private func present(_ alert: NSAlert, then done: @escaping (NSApplication.ModalResponse) -> Void) {
        shownAlert = alert
        guard let window else { return done(alert.runModal()) }
        alert.beginSheetModal(for: window, completionHandler: done)
    }

    private func commit(_ chord: KeyChord?) {
        stopRecording()
        let shortcuts = KeyboardShortcuts.shared
        // A key two parts of the window share is no clash (KeyBindings.canShareKey): the editor's command and a
        // terminal command on ⌘D. A command for everywhere on ⌘D clashes with both.
        let owners = chord.map { shortcuts.bindings.owners(of: $0, defaults: shortcuts.defaults, except: commandID) } ?? []
        // A key every Mac app gives one command (⌘C Copy, ⌘Q Quit): taking it is allowed, after a warning that names what
        // loses it, whose Return and Escape keep things as they are.
        let standard = chord.flatMap { MacKeyConventions.standardWarning($0, for: commandID) }
        guard let chord, !owners.isEmpty || standard != nil else {
            shortcuts.set(chord, for: commandID)
            showCurrent()
            onChange?()
            return
        }
        let names = owners.map { "“\(shortcuts.placedTitle(of: $0))”" }.joined(separator: " and ")
        let title = shortcuts.placedTitle(of: commandID)
        let alert = NSAlert()
        if let standard {
            alert.messageText = "\(chord.display) is \(standard.name) in every Mac app."
            let loses = owners.isEmpty ? "" : " \(names) \(owners.count == 1 ? "is" : "are") left without a shortcut."
            alert.informativeText = "Use it for “\(title)” instead? Pressing \(chord.display) in Next Term then no longer does \(standard.name).\(loses)"
        } else {
            alert.messageText = "\(chord.display) is used by \(names)."
            alert.informativeText = "Use it for “\(title)” instead? \(names) \(owners.count == 1 ? "is" : "are") left without a shortcut."
        }
        alert.addButton(withTitle: "Use It Here")
        alert.addButton(withTitle: "Cancel")
        if standard != nil { alert.returnCancels() } // the Mac's own key: keeping it is the safe answer
        present(alert) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return self.showCurrent() }
            for owner in owners { shortcuts.set(nil, for: owner) }
            shortcuts.set(chord, for: self.commandID)
            self.showCurrent()
            self.onChange?()
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        monitor = nil
        clickMonitor = nil
        resignObserver = nil
        showCurrent()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopRecording() }
    }
}

/// Settings › Editor: line height, soft wrap, hidden .env values, Markdown's Live Preview and font size, the sidebar,
/// agents and git, applied as they change.
final class EditorSettingsView: NSView {
    private let lineHeight = NSSlider(value: 1.35, minValue: 1.0, maxValue: 2.0, target: nil, action: nil)
    private let lineHeightValue = NSTextField(labelWithString: "")
    private let wrap = NSButton(checkboxWithTitle: "Wrap long lines at the edge", target: nil, action: nil)
    private let envValues = NSButton(checkboxWithTitle: "Hide values in .env files", target: nil, action: nil)
    private let markdownPreview = NSButton(checkboxWithTitle: "Show Markdown files in Live Preview", target: nil, action: nil)
    private let singleClick = NSButton(checkboxWithTitle: "Open files and folders with a single click", target: nil, action: nil)
    private let dotIcons = NSButton(checkboxWithTitle: "Icons on configuration folders (.github, .claude, .idea…)", target: nil, action: nil)
    private let claude = NSButton(checkboxWithTitle: "Agents in a tab see the editor (Claude Code, Gemini, Qwen, OpenCode)", target: nil, action: nil)
    private let copilot = NSButton(checkboxWithTitle: "GitHub Copilot CLI in a tab sees the editor", target: nil, action: nil)
    private let control = NSButton(checkboxWithTitle: "Let agents control Next Term (MCP: projects, tabs, prompts, the editor)", target: nil, action: nil)
    private let controlStatus = NSTextField(wrappingLabelWithString: "")
    /// AppDelegate.agentsOfferTabs: the next-term-tabs skill in Next Term's skill library and the offer in the MCP instructions.
    let offerTabs = NSButton(checkboxWithTitle: "Agents offer to run parallel work in tabs (the next-term-tabs skill)", target: nil, action: nil)
    /// AppDelegate.agentArrival: whether the window of a tab an agent opens comes forward (AgentArrival).
    let arrival = NSPopUpButton()
    private let fontSize = NSStepper()
    private let fontSizeValue = NSTextField(labelWithString: "")
    private let fontFamily = FontFamilyPopup()
    /// How often git fetches by itself, to keep the sidebar's "Pull 3" up to date.
    let backgroundFetch = NSPopUpButton()
    /// Where Open in New Worktree… makes folders.
    let worktreeLocation = NSPopUpButton()
    /// Clean-up on save, and the files the sidebar hides (EditorSaving.swift).
    let saving = EditorSavingControls()

    override init(frame: NSRect) {
        super.init(frame: frame)
        fontFamily.onChange = { family in AppDelegate.shared.setEditorFontFamily(family) }
        // agents_offer_tabs changed by an agent over MCP (settings_set): the box follows.
        NotificationCenter.default.addObserver(self, selector: #selector(offerTabsFollow), name: AppDelegate.offerTabsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(arrivalFollow), name: AppDelegate.agentArrivalChanged, object: nil)
        for (mode, title) in [(AgentArrival.Mode.focus, "Bring its window forward and focus it"), (.show, "Bring its window forward"),
                              (.off, "Leave it in the background")] {
            arrival.addItem(withTitle: title)
            arrival.lastItem?.representedObject = mode.rawValue
        }
        arrival.target = self
        arrival.action = #selector(arrivalChanged)
        arrival.toolTip = "The new tab is selected so you can see it, but it never takes what you type: click it to type there. In the window you are typing in, it opens behind your tab, and while you type, its window waits until you stop. From another app, the Dock icon bounces instead."
        for frequency in FetchFrequency.allCases {
            backgroundFetch.addItem(withTitle: frequency.title)
            backgroundFetch.lastItem?.representedObject = frequency.rawValue
        }
        backgroundFetch.target = self
        backgroundFetch.action = #selector(backgroundFetchChanged)
        backgroundFetch.toolTip = "Fetches the remotes your branches track, so the sidebar can say “Pull 3” by itself. It waits for the git commands Next Term runs for you, never asks for a password, and leaves FETCH_HEAD as it is."
        for (location, title) in [(WorktreeLocation.beside, "Beside the repository"), (.claudeWorktrees, "Inside .claude/worktrees")] {
            worktreeLocation.addItem(withTitle: title)
            worktreeLocation.lastItem?.representedObject = location.rawValue
        }
        worktreeLocation.target = self
        worktreeLocation.action = #selector(worktreeLocationChanged)
        worktreeLocation.toolTip = "Where Open in New Worktree… makes folders: beside the repository (~/Code/xCloud-wt-7027-sso), or inside it (xCloud/.claude/worktrees/7027-sso), which is used only for a repository that already ignores .claude/worktrees. Next Term never edits an ignore file."
        // VoiceOver reads each popup by its row's words, which are a label of their own.
        backgroundFetch.setAccessibilityLabel("Fetch in the background")
        worktreeLocation.setAccessibilityLabel("New worktrees")
        lineHeight.target = self
        lineHeight.action = #selector(lineHeightChanged)
        lineHeight.isContinuous = true
        lineHeight.numberOfTickMarks = 21 // steps of 0.05
        lineHeight.allowsTickMarkValuesOnly = true
        lineHeightValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        wrap.target = self
        wrap.action = #selector(wrapChanged)
        envValues.target = self
        envValues.action = #selector(envValuesChanged)
        envValues.toolTip = "For screen sharing: values show as dots, and the file itself does not change. The line you click or type in shows its value."
        markdownPreview.target = self
        markdownPreview.action = #selector(markdownPreviewChanged)
        markdownPreview.toolTip = "Headings, bold, links, lists, tasks and quotes show styled where you type, with their syntax hidden except on the lines you are on. The file itself never changes. View › Editor › Markdown Live Preview switches one file to its source and back."
        singleClick.target = self
        singleClick.action = #selector(singleClickChanged)
        singleClick.toolTip = "A click opens a file in a preview tab and opens or closes a folder; a double-click keeps the file as a tab. Off: a click selects, and a double-click opens."
        dotIcons.target = self
        dotIcons.action = #selector(dotIconsChanged)
        claude.target = self
        claude.toolTip = "Claude Code, Gemini CLI, Qwen Code and OpenCode started in a new tab connect to Next Term as their IDE: the selected lines go with each prompt (and for Gemini and Qwen, the open files), never from .env files. They connect by themselves (Next Term turns Gemini's and Qwen's IDE mode on); turn this off to stop sharing. ⌥⌘K adds an @-mention to the prompt of Claude, OpenCode and Copilot."
        claude.action = #selector(claudeChanged)
        copilot.target = self
        copilot.action = #selector(copilotChanged)
        copilot.toolTip = "Copilot CLI connects when it starts in a tab’s folder or an open project. Its proposed edits open as diffs to accept or reject."
        control.target = self
        control.action = #selector(controlChanged)
        offerTabs.target = self
        offerTabs.action = #selector(offerTabsChanged)
        offerTabs.toolTip = "When you ask an agent in a tab for work in parallel, or for another agent's help, it offers to run each task in a tab of its own that you can watch and answer, and opens them only after your yes. Agents read its next-term-tabs skill from Next Term over MCP (get_skill); nothing is written in their folders, and off takes it out."
        controlStatus.textColor = .secondaryLabelColor
        controlStatus.font = .systemFont(ofSize: 11)
        controlStatus.preferredMaxLayoutWidth = 400
        fontSize.minValue = Double(Theme.fontSizeRange.lowerBound)
        fontSize.maxValue = Double(Theme.fontSizeRange.upperBound)
        fontSize.increment = 1
        fontSize.target = self
        fontSize.action = #selector(fontSizeChanged)
        fontSizeValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        func row(_ title: String, _ views: [NSView]) -> NSStackView {
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 110).isActive = true
            let stack = NSStackView(views: [label] + views)
            stack.spacing = 10
            return stack
        }
        let note = NSTextField(wrappingLabelWithString: "Line height is a multiple of the font’s own; 1.35 reads well for code. Terminals use this size unless the Terminal tab gives them their own (and their font); ⌘+ and ⌘- size what has the keyboard. Agents started in a new tab see your selected lines, never from .env files; ⌥⌘K @-mentions them in the prompt. A Markdown file shows its syntax only on the lines you are on, and its bytes never change unless you type; ⇧⌘V shows one file’s source.")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 11)
        note.preferredMaxLayoutWidth = 420
        lineHeight.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let stack = NSStackView(views: [
            row("Font:", [fontFamily]),
            row("Font size:", [fontSize, fontSizeValue]),
            row("Line height:", [lineHeight, lineHeightValue]),
            row("", [wrap]),
            row("", [envValues]),
            row("", [markdownPreview]),
            row("On save:", [saving.trim, saving.newline]),
            row("Sidebar:", [singleClick]),
            row("", [dotIcons]),
            row("", [NSTextField(labelWithString: "Hide:"), saving.hidden]),
            row("Git:", [NSTextField(labelWithString: "Fetch in the background:"), backgroundFetch]),
            row("", [NSTextField(labelWithString: "New worktrees:"), worktreeLocation]),
            row("Agents:", [claude]),
            row("", [copilot]),
            row("", [control]),
            row("", [offerTabs]),
            row("", [NSTextField(labelWithString: "When an agent opens a tab:"), arrival]),
            row("", [controlStatus]),
            note,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        // The agents' options sit closer together, as one group.
        let agents = stack.arrangedSubviews.suffix(7).dropLast(2)
        for view in agents { stack.setCustomSpacing(8, after: view) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(registrationsChanged), name: MCPRegistration.changed, object: nil)
        // An import or its undo can change the font.
        NotificationCenter.default.addObserver(self, selector: #selector(registrationsChanged), name: ImportCoordinator.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func registrationsChanged() { refresh() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    private func refresh() {
        guard let app = AppDelegate.shared else { return }
        lineHeight.doubleValue = Double(app.editorLineHeight)
        lineHeightValue.stringValue = String(format: "%.2f×", app.editorLineHeight)
        wrap.state = app.softWrap ? .on : .off
        envValues.state = app.hidesEnvValues ? .on : .off
        markdownPreview.state = app.markdownLivePreview ? .on : .off
        singleClick.state = app.sidebarSingleClickOpens ? .on : .off
        dotIcons.state = app.iconsOnDotFolders ? .on : .off
        claude.state = app.shareWithClaude ? .on : .off
        copilot.state = app.shareWithCopilot ? .on : .off
        control.state = app.agentControl ? .on : .off
        offerTabs.state = app.agentsOfferTabs ? .on : .off
        offerTabs.isEnabled = app.agentControl // it needs the tab tools
        arrival.selectItem(at: arrival.indexOfItem(withRepresentedObject: app.agentArrival.rawValue))
        arrival.isEnabled = app.agentControl
        let status = !app.agentControl ? "Off: no agent can reach Next Term, and it is removed from the agents it was added to."
            : CommandLineTool.script == nil ? "Only the installed app adds itself to your agents."
            : "Any agent can open projects and tabs, start agents, give them prompts and read their screens. " + MCPRegistration.summary
        controlStatus.stringValue = status + MCPRegistration.claudeAppNote(on: app.agentControl)
        fontSize.doubleValue = Double(app.fontSize)
        fontSizeValue.stringValue = "\(Int(app.fontSize)) pt"
        fontFamily.show(Preferences.editorFontFamily)
        backgroundFetch.selectItem(at: FetchFrequency.allCases.firstIndex(of: BackgroundFetcher.shared.frequency) ?? 0)
        worktreeLocation.selectItem(at: app.worktreeLocation == .beside ? 0 : 1)
        saving.refresh()
    }

    @objc private func worktreeLocationChanged() {
        guard let raw = worktreeLocation.selectedItem?.representedObject as? String, let location = WorktreeLocation(rawValue: raw) else { return }
        AppDelegate.shared.worktreeLocation = location
    }

    @objc private func backgroundFetchChanged() {
        guard let raw = backgroundFetch.selectedItem?.representedObject as? String, let frequency = FetchFrequency(rawValue: raw) else { return }
        BackgroundFetcher.shared.frequency = frequency
    }

    @objc private func lineHeightChanged() {
        AppDelegate.shared.editorLineHeight = CGFloat((lineHeight.doubleValue * 20).rounded() / 20)
        refresh()
    }

    @objc private func wrapChanged() {
        if (wrap.state == .on) != AppDelegate.shared.softWrap { AppDelegate.shared.toggleSoftWrap(nil) }
        refresh()
    }

    @objc private func envValuesChanged() {
        AppDelegate.shared.hidesEnvValues = envValues.state == .on
        refresh()
    }

    @objc private func markdownPreviewChanged() {
        AppDelegate.shared.markdownLivePreview = markdownPreview.state == .on
        refresh()
    }

    @objc private func claudeChanged() {
        AppDelegate.shared.shareWithClaude = claude.state == .on
        refresh()
    }

    @objc private func copilotChanged() {
        AppDelegate.shared.shareWithCopilot = copilot.state == .on
        refresh()
    }

    @objc private func controlChanged() {
        AppDelegate.shared.agentControl = control.state == .on
        refresh()
    }

    @objc private func offerTabsFollow() { offerTabs.state = AppDelegate.shared.agentsOfferTabs ? .on : .off }

    @objc private func arrivalFollow() { arrival.selectItem(at: arrival.indexOfItem(withRepresentedObject: AppDelegate.shared.agentArrival.rawValue)) }

    @objc private func arrivalChanged() {
        guard let raw = arrival.selectedItem?.representedObject as? String, let mode = AgentArrival.Mode(rawValue: raw) else { return }
        AppDelegate.shared.agentArrival = mode
    }

    @objc private func offerTabsChanged() {
        AppDelegate.shared.agentsOfferTabs = offerTabs.state == .on
        refresh()
    }

    @objc private func singleClickChanged() {
        AppDelegate.shared.sidebarSingleClickOpens = singleClick.state == .on
        refresh()
    }

    @objc private func dotIconsChanged() {
        AppDelegate.shared.iconsOnDotFolders = dotIcons.state == .on
        refresh()
    }

    @objc private func fontSizeChanged() {
        AppDelegate.shared.setFontSize(CGFloat(fontSize.doubleValue))
        refresh()
    }
}

/// A Settings section laid out top-down, in a scroll view: at the top of the window with the room below it empty, and
/// scrolled when the window is shorter than it (a small screen, or the user's resize), never cut off. It takes the
/// window's width.
final class SettingsPaneScroll: NSScrollView {
    let pane: NSView
    var paneHeight: CGFloat = 0 { didSet { if paneHeight != oldValue { tile() } } }

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    init(pane: NSView) {
        self.pane = pane
        super.init(frame: pane.frame)
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder
        let document = Flipped()
        pane.removeFromSuperview()
        pane.translatesAutoresizingMaskIntoConstraints = true
        document.addSubview(pane)
        documentView = document
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func tile() {
        super.tile()
        let size = NSSize(width: contentSize.width, height: max(paneHeight, contentSize.height))
        documentView?.frame = NSRect(origin: .zero, size: size)
        pane.frame = NSRect(origin: .zero, size: size)
    }
}

extension NSTabViewItem {
    /// The section's own view: the one in its scroll view for a section laid out top-down.
    var pane: NSView? { (view as? SettingsPaneScroll)?.pane ?? view }
}

