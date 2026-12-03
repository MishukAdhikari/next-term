import Foundation

/// A password prompt read off the screen, for Secure Keyboard Entry (R19) where this Mac's pty can't tell: a prompt from
/// the far side of ssh, or from a program inside tmux or herdr, reads a pty there while the one here stays raw. Only the
/// cursor's own line counts, and only when it is the prompt alone: the cursor right after "Password:" (or the asterisks a
/// sudo with pwfeedback shows), nothing after it, and nothing before it but the prompt's own words. So output that only
/// mentions a password (a log line, a file named password.ts, "password:" printed and then a new prompt below it) never
/// counts, nor a shell prompt or an agent's composer with the word typed into it. Once the line is submitted the cursor
/// leaves it, and the prompt no longer counts.
public enum PasswordPrompt {
    /// Programs whose screen can carry a prompt from another pty: ssh (and its kin) and the multiplexers.
    public static let relays: Set<String> = ["ssh", "autossh", "mosh-client", "et", "tmux", "herdr", "zellij", "screen"]

    /// Whether the cursor's line is a password prompt waiting for its answer. `left` is the line left of the cursor (its
    /// wrapped rows joined), `right` the rest of the row.
    public static func isAsking(left: String, right: String) -> Bool {
        // A pane beside this one (tmux's or herdr's border) is no part of the prompt's line.
        let before = left.split(separator: "│", omittingEmptySubsequences: false).last.map(String.init) ?? left
        let after = right.split(separator: "│", omittingEmptySubsequences: false).first.map(String.init) ?? right
        guard after.allSatisfy(\.isWhitespace) else { return false }
        let text = before.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 240 else { return false }
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The prompt's shapes: sudo's "[sudo] password for ann:" and "Password:", ssh's "ann@web-1's password:", "(ann@web-1)
    /// Password:" and "Enter passphrase for key '/Users/ann/.ssh/id_ed25519':", git's "Password for 'https://…':", su's,
    /// mysql's "Enter password:", ssh-keygen's "Enter passphrase (empty for no passphrase):", passwd's "New password:" and
    /// "Retype new password:", each perhaps followed by the asterisks typed so far.
    static let pattern: String = {
        let lead = #"(?:\[sudo\] |\([^()]{1,100}\) |[^\s:'"]{1,100}'s )?"#
        let words = #"(?:(?:enter|retype|re-enter|reenter|confirm|verify|repeat|new|current|old|same|your|the|unix|ldap|sudo|login|vault|key|kerberos) ){0,4}"#
        let noun = #"(?:password|passphrase|pass phrase|passcode)"#
        let tail = #"(?: (?:for|of) [^\n]{1,160}| \([^()]{1,80}\)| again)?"#
        return "^" + lead + words + noun + tail + #":\s*[*•]*$"#
    }()
}
