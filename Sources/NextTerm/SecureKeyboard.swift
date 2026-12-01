import AppKit
import Carbon.HIToolbox
import Darwin

extension Preferences {
    /// Next Term › Secure Keyboard Entry, as Terminal.app has it: while Next Term is the app in front, no other app can
    /// read the keys typed.
    static var secureKeyboardEntry: Bool {
        get { UserDefaults.standard.bool(forKey: "secureKeyboardEntry") }
        set { UserDefaults.standard.set(newValue, forKey: "secureKeyboardEntry") }
    }
}

/// Secure Keyboard Entry (R19): on while Next Term is active and the menu toggle is on, and on by itself while the
/// terminal with the keyboard waits for a password (its pty reads a line without echoing it: sudo, ssh, `read -s`), as
/// iTerm2 does. Off whenever Next Term is not the app in front, so no other app's text field is held by it. Only a
/// prompt this Mac's pty reads counts: ssh asking for its own password does, but `sudo` on the far side of ssh, or
/// anything inside tmux or herdr, reads a pty there while the one here stays raw, so those need the menu toggle.
/// R19, settled in the plan.
@MainActor
enum SecureKeyboard {
    /// Whether Next Term turned the system's secure input on (EnableSecureEventInput counts, so each on has one off).
    private(set) static var isOn = false
    /// On only because a password is being typed, not by the toggle.
    private(set) static var isAutomatic = false
    private static var timer: Timer?
    private static var observers: [NSObjectProtocol] = []

    /// Once, at launch.
    static func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { update() }
            })
        }
        // Whether a password is asked for changes with no event of ours: looked at twice a second while Next Term is
        // in front (one tcgetattr on the pty in front).
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { if NSApp.isActive { update() } } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        update()
    }

    /// The menu toggle.
    static func toggle() {
        Preferences.secureKeyboardEntry.toggle()
        update()
    }

    /// The terminal with the keyboard in the key window, if any.
    static var terminalInFront: NextTermView? { NSApp.keyWindow?.firstResponder as? NextTermView }

    /// Whether `view`'s program reads a line with echo off: a password prompt. A program drawing its own screen (an
    /// agent, vim) reads keys raw, with ICANON off, and is not one.
    static func asksForPassword(_ view: NextTermView) -> Bool {
        guard view.acceptsInput, let process = view.process, process.running, process.childfd >= 0 else { return false }
        var modes = termios()
        guard tcgetattr(process.childfd, &modes) == 0 else { return false }
        return modes.c_lflag & tcflag_t(ECHO) == 0 && modes.c_lflag & tcflag_t(ICANON) != 0
    }

    static func update() {
        let password = NSApp.isActive && terminalInFront.map(asksForPassword) == true
        let wanted = NSApp.isActive && (Preferences.secureKeyboardEntry || password)
        let automatic = wanted && !Preferences.secureKeyboardEntry
        if wanted != isOn {
            if wanted { EnableSecureEventInput() } else { DisableSecureEventInput() }
            isOn = wanted
        }
        if automatic, !isAutomatic, let view = terminalInFront {
            view.showNote("Secure Keyboard Entry is on while you type the password: no other app can read these keys.")
        }
        isAutomatic = automatic
    }
}

extension AppDelegate {
    /// Next Term › Secure Keyboard Entry.
    @objc func toggleSecureKeyboardEntry(_ sender: Any?) {
        MainActor.assumeIsolated { SecureKeyboard.toggle() }
    }
}
