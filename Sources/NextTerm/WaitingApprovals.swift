import AppKit
import NextTermCore

/// The approval panels waiting for the user: an agent's request (AgentApprovalWindow, AgentSetupWindow) or a secret it asks
/// to use (SecretApprovalPanel). Each opens without taking the keyboard, so
/// Go to Next Agent Needing You (⇧⌘U) visits them, oldest first, before the terminals (NeedingYouCycle).
@MainActor
enum WaitingApprovals {
    private final class Shown {
        weak var window: NSWindow?
        let at: Date
        init(_ window: NSWindow, at: Date) { self.window = window; self.at = at }
    }

    private static var shown: [Shown] = []

    /// A panel came on screen to wait for an answer.
    static func note(_ window: NSWindow?) {
        guard let window else { return }
        shown.removeAll { $0.window == nil }
        guard !shown.contains(where: { $0.window === window }) else { return }
        shown.append(Shown(window, at: Date()))
    }

    /// The panels on screen now, the longest waiting first.
    static var waiting: [NSWindow] {
        shown.removeAll { $0.window == nil }
        return shown.sorted { $0.at < $1.at }.compactMap { (entry: Shown) -> NSWindow? in
            guard let window = entry.window, window.isVisible else { return nil }
            return window
        }
    }

    /// `window` takes the keyboard, in front: Tab reaches its buttons, and Return presses none until Tab reached one.
    static func go(to window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DialogKeys.keyedByUser(window)
    }
}
