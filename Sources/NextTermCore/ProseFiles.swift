import Foundation

/// Files written as prose rather than code: Markdown and plain text. The editor checks their spelling as you type
/// (Edit › Spelling and Grammar turns it off for the one open); code, configuration and data files start with it off,
/// where every identifier would be underlined.
public enum ProseFiles {
    public static let extensions: Set<String> = ["md", "markdown", "txt", "text"]

    public static func checksSpelling(fileName: String) -> Bool {
        extensions.contains((fileName.lowercased() as NSString).pathExtension)
    }
}
