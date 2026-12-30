import Foundation
import Testing
@testable import NextTermCore

@Suite struct AgentLaunchThemeTests {
    private func line(_ line: String, light: Bool = true, saved: String? = "dark") -> String {
        AgentLaunchTheme.line(line, light: light, saved: { saved })
    }

    private func withTheme(_ line: String, _ theme: String) -> String { line + " --settings '{\"theme\":\"\(theme)\"}'" }

    @Test func aThemeForTheOtherBackgroundIsFlippedAndKeepsItsKind() {
        for (dark, light) in [("dark", "light"), ("dark-daltonized", "light-daltonized"), ("dark-ansi", "light-ansi")] {
            #expect(line("claude", light: true, saved: dark) == withTheme("claude", light))
            #expect(line("claude", light: false, saved: light) == withTheme("claude", dark))
            #expect(line("claude", light: true, saved: light) == "claude")
            #expect(line("claude", light: false, saved: dark) == "claude")
        }
    }

    @Test func autoACustomThemeAndNoneAreLeftAlone() {
        for saved in ["auto", "custom:dracula", "custom:plugin:night", "something-new", nil] {
            #expect(line("claude", light: true, saved: saved) == "claude")
            #expect(line("claude", light: false, saved: saved) == "claude")
        }
    }

    @Test func theLinesNextTermTypesTakeIt() {
        let id = "5e4d3c2b-1a09-4f8e-9d7c-6b5a4f3e2d1c"
        for typed in ["claude --resume \(id)", "claude --resume \(id) --fork-session", "claude --continue", "claude 'Fix the login test; then stop'",
                      "/usr/bin/env -u ANTHROPIC_MODEL /Users/x/.local/bin/claude --resume \(id) --model opus",
                      "/usr/bin/env '/Users/x/My Tools/claude' --resume \(id)", "claude --add-dir ../a ../b"] {
            #expect(line(typed) == withTheme(typed, "light"), "\(typed)")
        }
    }

    @Test func otherLinesStayAsTheyAre() {
        for typed in ["codex", "opencode", "npm run claude", "echo claude", "claude mcp list", "claude doctor", "claude setup-token",
                      "claude -p 'say hi'", "claude --print hi", "cd app && claude", "claude; ls", "claude | cat", "claude &", "claude -- hi",
                      "claude --settings ./mine.json", "claude --settings=./mine.json", "CLAUDE_CONFIG_DIR=~/.work claude", "", "ls",
                      withTheme("claude", "light")] {
            #expect(line(typed) == typed, "\(typed)")
        }
    }

    @Test func theSavedThemeIsReadFromSettingsThenTheOlderFileThenTheDefault() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("nt-theme-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let settings = home.appendingPathComponent(".claude/settings.json"), state = home.appendingPathComponent(".claude.json")
        func saved() -> String? { AgentLaunchTheme.saved(home: home.path) }
        #expect(saved() == nil) // never set up: it asks for a theme itself
        try #"{"hasCompletedOnboarding": true}"#.write(to: state, atomically: true, encoding: .utf8)
        #expect(saved() == "dark")
        try #"{"hasCompletedOnboarding": true, "theme": "light-ansi"}"#.write(to: state, atomically: true, encoding: .utf8)
        #expect(saved() == "light-ansi")
        try #"{"model": "opus"}"#.write(to: settings, atomically: true, encoding: .utf8)
        #expect(saved() == "light-ansi")
        try #"{"theme": "auto"}"#.write(to: settings, atomically: true, encoding: .utf8)
        #expect(saved() == "auto")
        try "{ not json".write(to: settings, atomically: true, encoding: .utf8)
        #expect(saved() == nil)
        #expect(try String(contentsOf: settings, encoding: .utf8) == "{ not json")
    }

    /// The flag is for one launch: a restore's record leaves it out, so the tab still resumes by itself and takes the
    /// theme that fits then. The user's own `--settings` stays, and still keeps a resume from running by itself.
    @Test func aRestoreLeavesTheFlagOut() throws {
        let kept = try #require(RestoreAgent.claude.launchOptions(in: ["--model", "opus", "--settings", "{\"theme\":\"light\"}"]))
        #expect(kept.map(\.words) == [["--model", "opus"]])
        #expect(RestoreAgent.claude.reading(kept, confirmed: []).allowed)
        let own = try #require(RestoreAgent.claude.launchOptions(in: ["--settings", "./mine.json"]))
        #expect(own.map(\.words) == [["--settings", "./mine.json"]])
        #expect(!RestoreAgent.claude.reading(own, confirmed: []).allowed)
        let launch = WorktreeLifecycle.NewSession.launch(from: "claude --model opus --settings '{\"theme\":\"dark\"}'", agent: .claude)
        #expect(launch == "claude --model opus")
    }
}
