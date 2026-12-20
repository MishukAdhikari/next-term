import Foundation

/// A command an agent printed for the user to run themselves, as Claude Code's `!` prefix runs one: a line of its output
/// that is `! ssh -t host setup`, indented or not. The terminal shows a Run button on such a line under the pointer, and
/// its right-click menu a Run item; either runs the command in a new pane below the agent's, as run_command does once
/// the user clicks Run there.
///
/// Only `!` and a space start one: `!!`, `!important` and a bare `!` are not commands. The command is one line of at most
/// 2,000 characters with no control characters, as run_command takes; a command an agent wrapped in backticks loses
/// them.
public enum RunnableLine {
    public static let maxLength = 2000

    /// The command `line` asks the user to run, or nil when it asks for none.
    public static func command(in line: String) -> String? {
        let text = line.drop { $0 == " " || $0 == "\t" }
        guard text.hasPrefix("! ") else { return nil }
        var command = text.dropFirst(2).trimmingCharacters(in: .whitespaces)
        if command.count > 2, command.hasPrefix("`"), command.hasSuffix("`"), !command.dropFirst().dropLast().contains("`") {
            command = String(command.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard let first = command.unicodeScalars.first, first != "!",
              command.count <= maxLength,
              command.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
              !command.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return command
    }
}
