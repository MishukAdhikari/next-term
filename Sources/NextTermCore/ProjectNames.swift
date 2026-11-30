import Foundation

/// The names the user gave projects (Rename Project… on the project's own row), by folder. The folder keeps its name on
/// disk: terminals in it, agents' saved sessions and git's linked worktrees all know it by its path. A project with no
/// name of its own goes by its folder's.
public enum ProjectNames {
    static let key = "projectNames"

    /// The longest name kept, in characters.
    public static let maxLength = 80

    /// The name `path` goes by: the user's, or else nil (the caller's own title, the folder's name).
    public static func name(of path: String, defaults: UserDefaults = .standard) -> String? {
        all(defaults)[canonicalPath(path)]
    }

    /// `name` with spaces and line breaks trimmed at both ends, line breaks inside it made spaces, and cut at
    /// `maxLength`. Empty: none.
    public static func cleaned(_ name: String) -> String? {
        let line = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(maxLength))
    }

    /// Gives `path` the name, or takes its name away (nil, empty, or the folder's own name). Returns what it keeps.
    @discardableResult
    public static func set(_ name: String?, for path: String, defaults: UserDefaults = .standard) -> String? {
        var names = all(defaults)
        let key = canonicalPath(path)
        let folder = (key as NSString).lastPathComponent
        let kept = name.flatMap(cleaned).flatMap { $0 == folder ? nil : $0 }
        names[key] = kept
        if names.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(names, forKey: Self.key) }
        return kept
    }

    private static func all(_ defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }
}
