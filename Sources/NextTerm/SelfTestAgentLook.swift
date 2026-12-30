import AppKit
import NextTermCore

/// Programs are told the terminal's look: one that asked (mode 2031) gets one report for each change, with the new
/// background already in place; one that died without ending its reports leaves nothing for the prompt; and Claude Code (a
/// stand-in, with settings of the self-test's own) started by an agent gets the theme that fits, for that launch only.
extension SelfTest {
    /// Asks to hear of changes, waits for the first report, then a second more for any other, and shows all it was sent.
    private static let listener = #"""
    #!/usr/bin/perl
    $| = 1;
    system "stty raw -echo";
    print "\e[?2031hlistening-$ARGV[0]\r\n";
    sysread STDIN, $a, 100;
    sleep 1;
    print "\e]11;?\a";
    select undef, undef, undef, 0.4;
    sysread STDIN, $b, 400;
    system "stty sane";
    ($all = $a . $b) =~ s/[\e\a]/~/g;
    print "\nheard-$ARGV[0] $all\n";
    """#

    static func agentLookChecks(_ c: TerminalWindowController) async {
        let savedLook = Preferences.appearance, savedHome = SessionStore.home
        let fm = FileManager.default
        let dir = canonicalPath(NSTemporaryDirectory()) + "/nt-agent-look-\(getpid())"
        try? fm.createDirectory(atPath: dir + "/.claude", withIntermediateDirectories: true)
        var opened: [TerminalTab] = []
        defer {
            Preferences.appearance = savedLook
            SessionStore.home = savedHome
            for tab in opened { AppDelegate.shared.controllers.first { $0.tabs.contains { $0 === tab } }?.remove(tab) }
            try? fm.removeItem(atPath: dir)
        }
        fm.createFile(atPath: dir + "/listen", contents: Data(listener.utf8), attributes: [.posixPermissions: 0o755])
        fm.createFile(atPath: dir + "/claude", contents: Data("#!/bin/sh\necho \"started: $*\"\nsleep 60\n".utf8), attributes: [.posixPermissions: 0o755])
        Preferences.appearance = .dark
        _ = await wait(3) { !Theme.isLight }

        let tab = c.addTab(directory: dir, select: false) // not on screen
        opened.append(tab)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "agent look: a tab starts its shell") }
        func screen(_ tab: TerminalTab) -> String { tab.liveTail(40).joined(separator: "\n") }
        for (look, code, name) in [(AppAppearance.light, 2, "light"), (.dark, 1, "dark")] {
            tab.view.send(txt: "./listen \(name)\r")
            guard await wait(10, { screen(tab).contains("listening-\(name)") }) else { return check(false, "agent look: the listener starts", screen(tab)) }
            Preferences.appearance = look
            _ = await wait(6) { screen(tab).contains("heard-\(name) ") }
            let heard = screen(tab).components(separatedBy: "heard-\(name) ").last ?? ""
            let background = Theme.terminalDefaults(Theme.palette()).background
            let paper = [16, 8, 0].map { String(format: "%02x", (background >> UInt32($0)) & 0xFF) }
            check(heard.hasPrefix("~[?997;\(code)n") && heard.components(separatedBy: "997;").count == 2,
                  "agent look: a program that asked is told once that the terminal is \(name) now", heard)
            check(paper.allSatisfy { heard.contains($0) } && heard.contains("]11;"),
                  "agent look: and the \(name) background is what it then reads", "\(heard) for \(paper)")
            // It ended without ending its reports: they end with it.
            check(await wait(5) { !tab.status.running && !tab.view.getTerminal().colorSchemeUpdatesEnabled },
                  "agent look: a program that ends leaves no reports on at the prompt")
        }
        Preferences.appearance = .light
        _ = await wait(2) { false }
        check(!screen(tab).components(separatedBy: "heard-dark ").last!.dropFirst(20).contains("997"), "agent look: a change of look types nothing at the prompt", screen(tab))

        // Claude Code saved as dark, colour-blind-friendly, started by an agent (new_tab) on the light look.
        SessionStore.home = dir
        let settings = dir + "/.claude/settings.json", saved = "{\"theme\": \"dark-daltonized\"}"
        try? saved.write(toFile: settings, atomically: true, encoding: .utf8)
        for (look, expected) in [(AppAppearance.light, "started: Fix it --settings {\"theme\":\"light-daltonized\"}"), (.dark, "started: Fix it")] {
            Preferences.appearance = look
            _ = await wait(3) { Theme.isLight == (look == .light) }
            var answer: MCPServer.CallResult?
            MCPControl.call("new_tab", ["directory": dir, "command": dir + "/claude", "prompt": "Fix it"], caller: nil) { answer = $0 }
            _ = await wait(25) { answer != nil }
            let json = answer.flatMap { try? JSONSerialization.jsonObject(with: Data($0.text.utf8)) as? [String: Any] }
            let id = (json?["id"] as? String).flatMap { UUID(uuidString: $0) }
            guard let made = AppDelegate.shared.controllers.flatMap(\.tabs).first(where: { $0.id == id }) else {
                check(false, "agent look: new_tab opens the stand-in's tab", answer?.text ?? "no answer"); continue
            }
            opened.append(made)
            _ = await wait(10) { screen(made).contains("started:") }
            let line = made.liveTail(40).first { $0.hasPrefix("started:") }?.trimmingCharacters(in: .whitespaces) ?? screen(made)
            check(line == expected, "agent look: Claude Code saved as dark starts \(look == .light ? "light, still colour-blind-friendly, on a light look" : "as it is on a dark one")", line)
        }
        check((try? String(contentsOfFile: settings, encoding: .utf8)) == saved, "agent look: its settings file is never written")
    }
}
