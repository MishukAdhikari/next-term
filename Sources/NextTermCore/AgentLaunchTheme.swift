import Foundation

/// The theme Claude Code gets for one launch, on a command line Next Term itself types: a session resumed, a tab an
/// agent opened, a tab brought back. Claude Code draws in the theme its settings save, whatever the terminal looks like,
/// so one saved as dark draws near-white text on a light look. When its theme and the terminal disagree, the line carries
/// `--settings '{"theme":"light"}'` for that launch alone: no settings file is written, a line that already agrees is
/// typed as it was, and a line the user types is never changed.
///
/// Other agents need no flag: Codex and OpenCode ask the terminal (OSC 11, mode 2031), as Claude Code's own `auto` does.
public enum AgentLaunchTheme {
    /// Claude Code's built-in themes that are for one background, each with the same kind of theme for the other.
    private static let pairs: [(dark: String, light: String)] = [
        ("dark", "light"), ("dark-daltonized", "light-daltonized"), ("dark-ansi", "light-ansi"),
    ]

    /// `saved` for a light or a dark terminal, of its own kind (colour-blind-friendly stays so); nil when it needs no
    /// change: it fits already, it follows the terminal (`auto`), or it is a custom theme, which is the user's own.
    static func replacement(for saved: String, light: Bool) -> String? {
        guard let pair = pairs.first(where: { $0.dark == saved || $0.light == saved }) else { return nil }
        let wanted: String = light ? pair.light : pair.dark
        return wanted == saved ? nil : wanted
    }

    private static func value(_ theme: String) -> String { "{\"theme\":\"\(theme)\"}" }

    /// Whether an option is this flag, as Next Term writes it. It is for one launch, so a tab brought back leaves it out
    /// and takes the theme that fits then.
    static func isOwn(_ option: [String]) -> Bool {
        guard option.count == 2, option[0] == "--settings" else { return false }
        return pairs.contains { option[1] == value($0.dark) || option[1] == value($0.light) }
    }

    /// The theme Claude Code would start with: its user settings', else an older version's in ~/.claude.json, else
    /// `dark`, its default once set up. Nil when it is not set up yet (it asks then) or a file can't be read. Only read.
    public static func saved(home: String) -> String? {
        func members(_ path: String) -> [String: Any]?? {
            guard let data = FileManager.default.contents(atPath: (home as NSString).appendingPathComponent(path)) else { return .some(nil) }
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return .some(json)
        }
        guard let settings = members(".claude/settings.json") else { return nil }
        if let theme = settings?["theme"] { return theme as? String }
        guard let state = members(".claude.json") else { return nil }
        if let theme = state?["theme"] { return theme as? String }
        return state?["hasCompletedOnboarding"] as? Bool == true ? "dark" : nil
    }

    /// `line` with the theme that fits, when it is one command that starts a Claude Code session and `saved` doesn't fit.
    /// Unchanged for anything else: another program, several commands, a subcommand (`claude mcp list`), a one-shot
    /// (`-p`), a line with settings or a config folder of its own.
    public static func line(_ line: String, light: Bool, saved: () -> String?) -> String {
        guard !line.contains("\n"), CommandClassifier.segments(line) == [line] else { return line }
        let words: [String] = WorktreeLifecycle.NewSession.shellTokens(line).map(\.word)
        guard let program = CommandClassifier.program(in: words), AgentKind(program: program.name) == .claude,
              !words[..<program.index].contains(where: { $0.hasPrefix("CLAUDE_CONFIG_DIR=") }) else { return line }
        let arguments: [String] = Array(words[(program.index + 1)...])
        guard !arguments.contains("--"), !arguments.contains(where: { $0 == "--settings" || $0.hasPrefix("--settings=") }) else { return line }
        for piece in AgentCLI.claude.read(arguments).pieces {
            if case .known(_, _, let option) = piece, option.kind == .oneShot { return line }
        }
        if let first = arguments.first, isSubcommand(first) { return line }
        guard let saved = saved(), let theme = replacement(for: saved, light: light) else { return line }
        return line + " --settings " + ShellQuote.quote(value(theme))
    }

    /// A first word that is a command of Claude Code's (`mcp`, `setup-token`), not a prompt: one plain lowercase word.
    private static func isSubcommand(_ word: String) -> Bool {
        guard let first = word.utf8.first, (0x61...0x7A).contains(first) else { return false }
        return word.utf8.allSatisfy { (0x61...0x7A).contains($0) || $0 == 0x2D }
    }
}
