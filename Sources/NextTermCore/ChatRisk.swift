import Foundation

/// How risky a permission is, in words the approval card shows (plan 050 R19, KD3, KTD11): what kind of thing "Yes"
/// does, and whether it can be undone. Words, never colour alone. Rules only, so a wrong word is one table row to fix:
/// - network: `curl`, `wget`, `git push`, package installs;
/// - writes outside the project folder;
/// - destructive git: `reset --hard`, `clean -f`, `push --force`, `branch -D`;
/// - deletes: `rm`;
/// - reads only: Read, Grep, Glob, `ls`, `cat`, `git status`, `git diff`;
/// - anything else: "Runs a command", or "Edits in the project".
public enum ChatRisk {
    public struct Assessment: Equatable, Sendable {
        /// What it does: "Reads only", "Deletes files", "Network"…
        public let risk: String
        /// Whether it can be undone, when that is worth saying: "can't undo", "undo with git".
        public let reversibility: String?
        /// Risky: the card says it loudly. Reads and edits inside the project stay quiet.
        public let loud: Bool

        public init(risk: String, reversibility: String?, loud: Bool) {
            self.risk = risk
            self.reversibility = reversibility
            self.loud = loud
        }

        /// "Deletes files · can't undo", or "Reads only".
        public var words: String { ([risk] + [reversibility].compactMap { $0 }).joined(separator: " \u{00B7} ") }
    }

    public static let readsOnly = Assessment(risk: "Reads only", reversibility: nil, loud: false)
    public static let editsProject = Assessment(risk: "Edits in the project", reversibility: "undo with git", loud: false)
    public static let writesOutside = Assessment(risk: "Writes outside the project", reversibility: "can't undo", loud: true)
    public static let deletes = Assessment(risk: "Deletes files", reversibility: "can't undo", loud: true)
    public static let destructiveGit = Assessment(risk: "Destructive git", reversibility: "can't undo", loud: true)
    public static let network = Assessment(risk: "Network", reversibility: "runs a command", loud: true)
    public static let runsCommand = Assessment(risk: "Runs a command", reversibility: nil, loud: true)

    /// The risk of `tool` (its name: Bash, Edit, Read, or ACP's kind: execute, edit, read…) on `input` (the command, or
    /// the path), with `folder` the project the agent works in.
    public static func assess(tool: String, input: String, folder: String?) -> Assessment {
        let name = tool.lowercased()
        switch name {
        case "read", "read_file", "view", "notebookread", "grep", "glob", "search", "find", "ls", "list_directory",
             "grep_search", "file_search", "think", "todowrite", "update_plan":
            return readsOnly
        case "webfetch", "websearch", "web_fetch", "web_search", "fetch":
            return Assessment(risk: "Network", reversibility: "reads only", loud: true)
        case "edit", "multiedit", "write", "notebookedit", "edit_file", "write_file", "create_file", "str_replace",
             "delete", "move":
            return inside(input, folder: folder) ? editsProject : writesOutside
        case "apply_patch":
            let paths = patchPaths(input)
            return paths.allSatisfy { inside($0, folder: folder) } ? editsProject : writesOutside
        case "bash", "shell", "exec", "exec_command", "local_shell", "run_command", "execute", "bashoutput":
            return command(input, folder: folder)
        default:
            return runsCommand
        }
    }

    /// The risk of a tool row's title ("Bash(rm -rf build)", or an ACP agent's "Run rm -rf build") of `kind`.
    public static func assess(title: String, kind: String, folder: String?) -> Assessment {
        let parts = split(title: title)
        if let name = parts.name { return assess(tool: name, input: parts.input, folder: folder) }
        return assess(tool: kind, input: commandWords(parts.input, kind: kind), folder: folder)
    }

    /// "Bash(rm -rf build)" as its name and input; a title of another shape has no name.
    public static func split(title: String) -> (name: String?, input: String) {
        guard title.hasSuffix(")"), let open = title.firstIndex(of: "("), open > title.startIndex else { return (nil, title) }
        let name = String(title[..<open])
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return (nil, title) }
        return (name, String(title[title.index(after: open)..<title.index(before: title.endIndex)]))
    }

    /// An ACP agent's title as the command or path it names: "Run `ls`?" is `ls`.
    static func commandWords(_ title: String, kind: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("?") { text.removeLast() }
        let leads = kind == "execute" ? ["Run ", "Running ", "Execute "] : ["Edit ", "Write ", "Create ", "Delete ", "Move "]
        for lead in leads where text.hasPrefix(lead) {
            text = String(text.dropFirst(lead.count))
            break
        }
        if text.hasPrefix("`"), text.hasSuffix("`"), text.count >= 2 { text = String(text.dropFirst().dropLast()) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: commands

    /// The worst of a command line's parts: a pipe, `&&`, `||` or `;` starts another. A command run inside it (`$(…)`,
    /// backticks, `<(…)`, `>(…)`) counts as its own line, so `echo "$(rm -rf x)"` deletes files.
    static func command(_ line: String, folder: String?) -> Assessment {
        let segments = segments(of: line)
        guard !segments.isEmpty else { return runsCommand }
        var worst = readsOnly
        for words in segments { worst = worse(worst, segment(words, folder: folder)) }
        for inner in substitutions(in: line) { worst = worse(worst, command(inner, folder: folder)) }
        return worst
    }

    /// The riskier of two assessments.
    private static func worse(_ a: Assessment, _ b: Assessment) -> Assessment {
        let ranked: [Assessment] = [destructiveGit, deletes, network, writesOutside, runsCommand, editsProject, readsOnly]
        guard let x = ranked.firstIndex(of: a), let y = ranked.firstIndex(of: b) else { return a }
        return y < x ? b : a
    }

    /// The commands a line runs inside itself: the text of each outermost `$(…)`, `<(…)`, `>(…)` and backtick pair, outside
    /// single quotes (where they are only text). `$((…))` is arithmetic and runs nothing.
    static func substitutions(in line: String) -> [String] {
        let characters = Array(line)
        var found: [String] = []
        var index = 0
        var single = false
        var double = false
        while index < characters.count {
            let character = characters[index]
            if single {
                if character == "'" { single = false }
            } else if character == "\\" {
                index += 1
            } else if character == "\"" {
                double.toggle()
            } else if character == "'", !double {
                single = true
            } else if character == "`" {
                var end = index + 1
                while end < characters.count, characters[end] != "`" { end += 1 }
                found.append(String(characters[(index + 1)..<min(end, characters.count)]))
                index = end
            } else if "$<>".contains(character), index + 1 < characters.count, characters[index + 1] == "(" {
                let arithmetic = character == "$" && index + 2 < characters.count && characters[index + 2] == "("
                var depth = 1
                var end = index + 2
                while end < characters.count {
                    if characters[end] == "(" { depth += 1 }
                    if characters[end] == ")" { depth -= 1; if depth == 0 { break } }
                    end += 1
                }
                if !arithmetic { found.append(String(characters[(index + 2)..<min(end, characters.count)])) }
                index = end
            }
            index += 1
        }
        return found.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static let readCommands: Set<String> = [
        "ls", "cat", "head", "tail", "less", "more", "grep", "rg", "ag", "wc", "pwd", "echo", "printf", "which", "whoami",
        "file", "stat", "du", "df", "tree", "diff", "cmp", "sort", "uniq", "cut", "tr", "date", "env", "printenv", "true",
        "basename", "dirname", "realpath", "readlink", "type", "uname", "jq",
    ]
    private static let readGit: Set<String> = ["status", "diff", "log", "show", "blame", "rev-parse", "ls-files", "describe", "shortlog"]
    private static let networkCommands: Set<String> = ["curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "telnet", "ftp"]
    private static let installers: Set<String> = ["npm", "pnpm", "yarn", "bun", "pip", "pip3", "uv", "brew", "cargo", "gem",
                                                  "go", "poetry", "composer", "apt", "apt-get", "port", "npx", "bunx", "pipx"]
    private static let installWords: Set<String> = ["install", "i", "add", "get", "update", "upgrade", "ci"]

    private static func segment(_ given: [String], folder: String?) -> Assessment {
        var words = given
        // Who runs it and with what, not what it does.
        while let first = words.first, first == "sudo" || first == "env" || first == "time" || first == "nohup"
                || (first.contains("=") && !first.hasPrefix("-") && !first.hasPrefix("=")) {
            words.removeFirst()
        }
        guard let program = words.first.map({ ($0 as NSString).lastPathComponent }) else { return readsOnly }
        let args = Array(words.dropFirst())
        let written = redirectTargets(given)
        let outside = written.contains(where: { !inside($0, folder: folder) && $0 != "/dev/null" })
        switch program {
        case "git":
            return git(args, outside: outside)
        case "rm", "rmdir", "unlink", "shred", "trash":
            return deletes
        case "find" where args.contains("-delete") || args.contains("-exec"):
            return args.contains("-delete") ? deletes : runsCommand
        case "cd", "pushd", "popd", "export", "set", "source", ".":
            return readsOnly
        default:
            break
        }
        if networkCommands.contains(program) { return network }
        if installers.contains(program), let verb = args.first(where: { !$0.hasPrefix("-") }), installWords.contains(verb) {
            return network
        }
        if program == "npx" || program == "bunx" || program == "pipx" { return network }
        if outside { return writesOutside }
        if readCommands.contains(program), written.isEmpty { return readsOnly }
        return runsCommand
    }

    /// git's own options before its verb, each with the value it takes: `git -C /other reset --hard` is a reset.
    private static let gitValueOptions: Set<String> = ["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"]

    private static func git(_ given: [String], outside: Bool) -> Assessment {
        var args = given
        while let first = args.first, first.hasPrefix("-") {
            args.removeFirst(gitValueOptions.contains(first) ? min(2, args.count) : 1)
        }
        let flags = args.filter { $0.hasPrefix("-") }
        guard let verb = args.first else { return readsOnly }
        switch verb {
        case "reset" where flags.contains("--hard"):
            return destructiveGit
        case "clean" where flags.contains(where: { $0 == "--force" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("f")) }):
            return destructiveGit
        case "push" where flags.contains(where: { $0 == "-f" || $0.hasPrefix("--force") }) || args.contains(where: { $0.hasPrefix("+") }):
            return destructiveGit
        case "branch" where flags.contains("-D") || (flags.contains("-d") && flags.contains("--force")):
            return destructiveGit
        case "checkout" where flags.contains("-f") || flags.contains("--force"):
            return destructiveGit
        case "push", "pull", "fetch", "clone", "ls-remote":
            return network
        case "branch" where args.count == 1 || flags.allSatisfy({ ["-a", "-r", "-v", "-vv", "--list", "--show-current"].contains($0) }):
            return outside ? writesOutside : readsOnly
        default:
            if outside { return writesOutside }
            return readGit.contains(verb) ? readsOnly : runsCommand
        }
    }

    /// The command line's parts, each as its words: quotes keep a word whole, and `|`, `||`, `&&` and `;` end a part.
    static func segments(of line: String) -> [[String]] {
        var parts: [[String]] = []
        var words: [String] = []
        var word = ""
        var quote: Character?
        var hasWord = false
        func endWord() {
            if hasWord { words.append(word) }
            word = ""
            hasWord = false
        }
        func endPart() {
            endWord()
            if !words.isEmpty { parts.append(words) }
            words = []
        }
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                hasWord = true
            } else if character == "|" || character == ";" || character == "&" || character == "\n" {
                // `2>&1` is a redirect, not a part's end.
                if character == "&", word.hasSuffix(">") {
                    word.append(character)
                } else {
                    endPart()
                    if index + 1 < characters.count, characters[index + 1] == character { index += 1 }
                }
            } else if character.isWhitespace {
                endWord()
            } else {
                word.append(character)
                hasWord = true
            }
            index += 1
        }
        endPart()
        return parts
    }

    /// The files a part's `>`, `>>` and `tee` write to.
    static func redirectTargets(_ words: [String]) -> [String] {
        var targets: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            if word == ">" || word == ">>" || word == "1>" || word == "2>" || word == "&>" {
                if index + 1 < words.count { targets.append(words[index + 1]) }
                index += 2
                continue
            }
            for lead in [">>", ">", "1>", "2>", "&>"] where word.hasPrefix(lead) && word.count > lead.count && !word.hasSuffix("&1") {
                targets.append(String(word.dropFirst(lead.count)))
                break
            }
            index += 1
        }
        if let tee = words.firstIndex(where: { ($0 as NSString).lastPathComponent == "tee" }) {
            targets += words[(tee + 1)...].filter { !$0.hasPrefix("-") }
        }
        return targets
    }

    // MARK: paths

    /// Whether `path` is in `folder`: a relative path is, `~` is the home folder. With no folder known, only a relative
    /// path is.
    public static func inside(_ path: String, folder: String?) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~") else {
            // A `..` anywhere may climb out: `src/../../etc/x` is outside.
            var depth = 0
            for part in trimmed.split(separator: "/") where part != "." {
                depth += part == ".." ? -1 : 1
                if depth < 0 { return false }
            }
            return true
        }
        guard let folder, !folder.isEmpty else { return false }
        let full = (trimmed as NSString).expandingTildeInPath
        let standard = (full as NSString).standardizingPath
        let root = ((folder as NSString).expandingTildeInPath as NSString).standardizingPath
        return standard == root || standard.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// The files an apply_patch input names (`*** Update File: x`), or the input itself when it names none.
    static func patchPaths(_ input: String) -> [String] {
        let leads = ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "]
        let paths: [String] = input.components(separatedBy: "\n").compactMap { line in
            leads.first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)) }
        }
        return paths.isEmpty ? [input] : paths
    }
}
