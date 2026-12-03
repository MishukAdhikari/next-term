import Testing
@testable import NextTermCore

/// Secure Keyboard Entry's prompts read off the screen (from the far side of ssh, or inside tmux or herdr).
@Suite struct PasswordPromptTests {
    @Test func promptsThatAsk() {
        let prompts = [
            "Password:", "Password: ", "[sudo] password for ann: ", "ann@web-1's password: ", "(ann@web-1) Password:",
            "Enter passphrase for key '/Users/ann/.ssh/id_ed25519': ", "Password for 'https://ann@github.com': ",
            "Enter password: ", "Enter passphrase (empty for no passphrase): ", "Enter same passphrase again: ",
            "New password: ", "Retype new password: ", "Current password: ", "Password: ****", "LDAP Password: ",
        ]
        for prompt in prompts { #expect(PasswordPrompt.isAsking(left: prompt, right: ""), "\(prompt)") }
        // Inside a tmux pane split beside another: the border and the other pane's text are no part of the line.
        #expect(PasswordPrompt.isAsking(left: "$ ls                │[sudo] password for ann: ", right: "    │ top - 10:01"))
        #expect(PasswordPrompt.isAsking(left: "Password: ", right: "        "))
    }

    @Test func textThatOnlyMentionsAPassword() {
        let lines = [
            "", "% ", "ann@web-1 ~ % echo password:", "$ cat password.ts", "Your password: expires in 3 days",
            "│ > what is the password:", "> password:", "password reset: done", "Forgot your password?", "passwords:",
            "password", "export PASSWORD=x:", "ERROR: wrong password: try again", "1  password:",
            "The password for the database is stored in the vault: see the docs for how to get it out of there quickly",
        ]
        for line in lines { #expect(!PasswordPrompt.isAsking(left: line, right: ""), "\(line)") }
        // Text after the cursor: the cursor is not at the end of a prompt.
        #expect(!PasswordPrompt.isAsking(left: "Password:", right: " hunter"))
        #expect(!PasswordPrompt.isAsking(left: String(repeating: "x", count: 300) + " password:", right: ""))
    }

    @Test func theRelaysAreSshAndTheMultiplexers() {
        for name in ["ssh", "tmux", "herdr", "mosh-client"] { #expect(PasswordPrompt.relays.contains(name)) }
        for name in ["zsh", "sudo", "vim", "claude"] { #expect(!PasswordPrompt.relays.contains(name)) }
    }
}
