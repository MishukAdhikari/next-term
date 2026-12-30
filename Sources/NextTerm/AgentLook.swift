import NextTermCore

/// What the programs in a tab are told of its look, so they draw in colours meant for it: the light or dark report a
/// terminal gives those that ask (Theme.applyColours), and Claude Code's theme on the lines Next Term types.
enum AgentLook {
    /// `line`, about to be typed by Next Term in a tab on this Mac, with Claude Code's theme for this look when its saved
    /// one is for the other (AgentLaunchTheme).
    static func line(_ line: String) -> String {
        AgentLaunchTheme.line(line, light: Theme.terminalIsLight, saved: { AgentLaunchTheme.saved(home: SessionStore.home) })
    }
}
