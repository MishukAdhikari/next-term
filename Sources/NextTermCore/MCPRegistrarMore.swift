import Foundation

// The two agents whose servers are neither JSON members nor Codex's tables: Mistral Vibe's `[[mcp_servers]]` blocks and
// goose's `extensions` in YAML. As for the others, only Next Term's entry is written, by text, and the result is read
// back before anything is saved.

extension MCPRegistrar {
    // MARK: Mistral Vibe: [[mcp_servers]]

    /// Vibe's `[[mcp_servers]]` blocks. One is a header, its keys, and the `[mcp_servers.…]` tables after it.
    enum TOMLBlock: Equatable {
        case absent
        /// The one named next-term: from its header to the blank lines after its last line, and its command's string.
        case ours(whole: Range<String.Index>, command: Range<String.Index>, value: String)
        /// Two of that name, or one with no command string.
        case other
    }

    private static let blocks = ["mcp_servers"]

    static func tomlBlock(_ outline: TOMLOutline) -> TOMLBlock {
        let end = outline.text.endIndex
        let starts = outline.headers.filter { $0.isArray && $0.path == blocks }
        var found: [TOMLBlock] = []
        for header in starts {
            let start = header.line.lowerBound
            let next = outline.headers.first { next in
                next.line.lowerBound > start && (next.isArray || next.path.count < 2 || !next.path.starts(with: blocks))
            }
            let limit = next?.line.lowerBound ?? end
            let keys = outline.keys.filter { $0.line.lowerBound > start && $0.line.lowerBound < limit }
            let own = keys.filter { $0.table == blocks }
            guard let name = own.first(where: { $0.path == ["name"] }), outline.string(at: name.value)?.value == serverName else { continue }
            guard let key = own.first(where: { $0.path == ["command"] }), let command = firstString(outline, at: key.value) else {
                found.append(.other)
                continue
            }
            let lines = outline.headers.filter { $0.line.lowerBound >= start && $0.line.lowerBound < limit }.map(\.line.upperBound)
            let last = (lines + keys.map(\.line.upperBound)).max() ?? header.line.upperBound
            found.append(.ours(whole: start..<min(limit, outline.blankLinesAfter(last)), command: command.range, value: command.value))
        }
        return found.count > 1 ? .other : found.first ?? .absent
    }

    /// The string at `index`, or the first of a list of them.
    private static func firstString(_ outline: TOMLOutline, at index: String.Index) -> (range: Range<String.Index>, value: String)? {
        if let string = outline.string(at: index) { return string }
        guard let first = SecretImport.TOMLReader(outline).strings(at: index)?.elements.first else { return nil }
        return (first.range, first.value)
    }

    /// `mcp_servers` written as one key. Vibe saves an empty list as `mcp_servers = []`, beside which a block would make
    /// the file unreadable: that line gives way to ours. Any other value is the user's to rewrite.
    private static func emptyList(_ outline: TOMLOutline) -> (key: TOMLOutline.Key?, isOther: Bool) {
        let keys = outline.keys.filter { $0.table + $0.path == blocks }
        guard let key = keys.first else {
            let table = outline.headers.contains { !$0.isArray && $0.path == blocks }
            let dotted = outline.keys.contains { $0.table.isEmpty && $0.path.count > 1 && $0.path.starts(with: blocks) }
            return (nil, table || dotted)
        }
        let list = SecretImport.TOMLReader(outline).strings(at: key.value)
        return keys.count == 1 && list?.elements.isEmpty == true ? (key, false) : (nil, true)
    }

    static func registerTOMLBlock(_ original: String, command: String) -> Plan {
        guard let outline = TOMLOutline(original) else { return Plan(.skipped("not valid TOML")) }
        let list = emptyList(outline)
        if list.isOther { return Plan(.skipped("mcp_servers is not a list of [[mcp_servers]] blocks")) }
        var updated = original
        switch tomlBlock(outline) {
        case .other: return Plan(.nameTaken)
        case .ours(_, let range, let current):
            guard isOurs(command: current) else { return Plan(.nameTaken) }
            if current == command { return Plan(.alreadyRegistered) }
            updated.unicodeScalars.replaceSubrange(range, with: tomlString(command).unicodeScalars)
        case .absent:
            if let key = list.key { updated.unicodeScalars.removeSubrange(key.line) }
            let newline = original.contains("\r\n") ? "\r\n" : "\n"
            let ending = updated.isEmpty || updated.hasSuffix(newline) ? newline : ""
            let separator = updated.isEmpty ? "" : updated.hasSuffix(newline) ? newline : newline + newline
            // The command is a list: Vibe splits a string at its spaces, and the app's name has one.
            let lines = ["[[mcp_servers]]", "name = \"\(serverName)\"", "transport = \"stdio\"", "command = [\(tomlString(command))]",
                         "args = [\"mcp\"]"]
            updated += separator + lines.joined(separator: newline) + ending
        }
        guard let check = TOMLOutline(updated), !emptyList(check).isOther, emptyList(check).key == nil,
              case .ours(_, _, let written) = tomlBlock(check), written == command else { return Plan(.skipped("check failed")) }
        return Plan(.registered, text: updated)
    }

    static func unregisterTOMLBlock(_ text: String) -> Plan {
        guard let outline = TOMLOutline(text) else { return Plan(text.contains(serverName) ? .skipped("not valid TOML") : .removed) }
        switch tomlBlock(outline) {
        case .absent: return Plan(.removed)
        case .other: return Plan(.nameTaken)
        case .ours(let whole, _, let current):
            guard isOurs(command: current) else { return Plan(.nameTaken) }
            let newline = text.contains("\r\n") ? "\r\n" : "\n"
            var before = String(text.unicodeScalars[..<whole.lowerBound])
            let after = String(text.unicodeScalars[whole.upperBound...])
            // Last in the file: the blank line that set it apart goes too, and the file ends as our block did.
            if after.isEmpty, text.hasSuffix(newline) {
                if before.hasSuffix(newline + newline) { before.unicodeScalars.removeLast(newline.unicodeScalars.count) }
            } else if after.isEmpty {
                while before.hasSuffix(newline) { before.unicodeScalars.removeLast(newline.unicodeScalars.count) }
            }
            let updated = before + after
            guard let check = TOMLOutline(updated), tomlBlock(check) == .absent else { return Plan(.skipped("check failed")) }
            return Plan(.removed, text: updated)
        }
    }

    // MARK: goose: extensions in YAML

    private static let gooseKey = "extensions"
    /// Said to goose's model beside the tools' names.
    private static let gooseDescription = "Tabs, panes, projects and Secrets in Next Term"

    /// goose's file as far as an edit needs it: its one document, and its lines with their line breaks.
    private struct GooseFile {
        let root: YAMLSubset.Node?
        let lines: [String]

        init?(_ text: String) {
            guard case .success(let documents) = YAMLSubset.documents(text), documents.count < 2 else { return nil }
            root = documents.first
            var lines: [String] = []
            var line = String.UnicodeScalarView()
            for c in text.unicodeScalars {
                line.append(c)
                if c == "\n" { lines.append(String(line)); line = .init() }
            }
            if !line.isEmpty { lines.append(String(line)) }
            self.lines = lines
        }

        func pairs(_ key: String, in node: YAMLSubset.Node?) -> [YAMLSubset.Pair] { node?.pairs?.filter { $0.key == key } ?? [] }

        static func indent(_ line: String) -> Int { line.unicodeScalars.prefix { $0 == " " }.count }
        /// By scalar: as Characters, "\r\n" is one, which doesn't end in "\n".
        static func isEnded(_ line: String) -> Bool { line.unicodeScalars.last == "\n" }
        static func isBlank(_ line: String) -> Bool { line.unicodeScalars.allSatisfy(\.properties.isWhitespace) }

        /// The lines of the block whose key is on line `first` (0-based): to the last one indented deeper.
        func block(from first: Int) -> Range<Int> {
            let indent = Self.indent(lines[first])
            var end = first + 1
            for i in lines.indices.dropFirst(first + 1) where !Self.isBlank(lines[i]) {
                guard Self.indent(lines[i]) > indent else { break }
                end = i + 1
            }
            return first..<end
        }
    }

    /// A node without its lines, to compare a file before and after an edit.
    private static func plain(_ node: YAMLSubset.Node?) -> String {
        switch node {
        case nil: return ""
        case .scalar(let scalar): return "\(scalar.kind):\(scalar.text.debugDescription)"
        case .mapping(let pairs): return "{" + pairs.map { $0.key.debugDescription + "=" + plain($0.value) }.joined(separator: ",") + "}"
        case .sequence(let items): return "[" + items.map { plain($0) }.joined(separator: ",") + "]"
        case .skipped(let part, _): return "\(part)"
        }
    }

    /// The file without Next Term's entry, and without an `extensions` that holds nothing else.
    private static func othersOnly(_ root: YAMLSubset.Node?) -> String {
        let kept = (root?.pairs ?? []).compactMap { pair -> YAMLSubset.Pair? in
            guard pair.key == gooseKey else { return pair }
            if pair.value.scalar?.kind == .null { return nil }
            guard let extensions = pair.value.pairs else { return pair }
            let others = extensions.filter { $0.key != serverName }
            return others.isEmpty ? nil : YAMLSubset.Pair(key: pair.key, line: pair.line, value: .mapping(others))
        }
        return plain(.mapping(kept))
    }

    private static func gooseCommand(_ entry: YAMLSubset.Node) -> YAMLSubset.Scalar? {
        guard let command = entry["cmd"]?.scalar, command.kind == .string else { return nil }
        return command
    }

    static func registerYAML(_ text: String, command: String) -> Plan {
        guard let file = GooseFile(text) else { return Plan(.skipped("not YAML Next Term can follow")) }
        if let root = file.root, root.pairs == nil { return Plan(.skipped("not a YAML mapping")) }
        let found = file.pairs(gooseKey, in: file.root)
        guard found.count < 2 else { return Plan(.skipped("repeated keys")) }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = file.lines
        if let extensions = found.first {
            let entries = file.pairs(serverName, in: extensions.value)
            guard entries.count < 2 else { return Plan(.skipped("repeated keys")) }
            if let entry = entries.first {
                guard let current = gooseCommand(entry.value), isOurs(command: current.text) else { return Plan(.nameTaken) }
                if current.text == command { return Plan(.alreadyRegistered) }
                // Ours, from another copy of the app: only the path in its line changes.
                let at = current.line - 1
                guard lines.indices.contains(at), lines[at].components(separatedBy: current.text).count == 2 else {
                    return Plan(.skipped("odd shape"))
                }
                lines[at] = lines[at].replacingOccurrences(of: current.text, with: command)
                return verifiedYAML(lines.joined(), before: file, command: command)
            }
            let at = extensions.line - 1
            guard lines.indices.contains(at), lines[at].hasPrefix(gooseKey + ":") else { return Plan(.skipped("odd shape")) }
            let rest = lines[at].dropFirst(gooseKey.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
            var indent = 2
            if let first = extensions.value.pairs?.first {
                // An inline {…} with something in it is the user's to rewrite.
                guard rest.isEmpty || rest.hasPrefix("#"), first.line > extensions.line else { return Plan(.skipped("extensions is written inline")) }
                indent = GooseFile.indent(lines[first.line - 1])
                guard indent > 0 else { return Plan(.skipped("odd shape")) }
            } else if rest == "{}" {
                lines[at] = gooseKey + ":" + newline
            } else if !rest.isEmpty, !rest.hasPrefix("#") {
                return Plan(.skipped("extensions is written inline"))
            }
            if !GooseFile.isEnded(lines[at]) { lines[at] += newline }
            // First, right under `extensions:`, so a comment above another extension stays with it.
            lines.insert(contentsOf: gooseEntry(command, indent: indent, newline: newline), at: at + 1)
        } else {
            if let last = lines.last, !GooseFile.isEnded(last) { lines[lines.count - 1] += newline }
            lines.append(gooseKey + ":" + newline)
            lines += gooseEntry(command, indent: 2, newline: newline)
        }
        return verifiedYAML(lines.joined(), before: file, command: command)
    }

    private static func gooseEntry(_ command: String, indent: Int, newline: String) -> [String] {
        let outer = String(repeating: " ", count: indent)
        // A JSON string is a YAML one.
        let members = ["enabled: true", "type: stdio", "name: \(serverName)", "description: \(gooseDescription)",
                       "cmd: " + (compact(command) ?? tomlString(command)), "args: [mcp]", "timeout: 300"]
        return ([outer + serverName + ":"] + members.map { outer + "  " + $0 }).map { $0 + newline }
    }

    private static func verifiedYAML(_ text: String, before: GooseFile, command: String) -> Plan {
        guard let after = GooseFile(text), let entry = after.root?[gooseKey]?[serverName], gooseCommand(entry)?.text == command,
              othersOnly(after.root) == othersOnly(before.root) else { return Plan(.skipped("check failed")) }
        return Plan(.registered, text: text)
    }

    static func unregisterYAML(_ text: String) -> Plan {
        guard let file = GooseFile(text) else {
            return Plan(text.contains(serverName) ? .skipped("not YAML Next Term can follow") : .removed)
        }
        guard let extensions = file.pairs(gooseKey, in: file.root).last,
              let entry = file.pairs(serverName, in: extensions.value).last else { return Plan(.removed) }
        guard let current = gooseCommand(entry.value), isOurs(command: current.text) else { return Plan(.nameTaken) }
        let at = extensions.line - 1
        guard entry.line > extensions.line, file.lines.indices.contains(entry.line - 1),
              file.lines[at].hasPrefix(gooseKey + ":") else { return Plan(.skipped("extensions is written inline")) }
        var lines = file.lines
        lines.removeSubrange(file.block(from: entry.line - 1))
        // Ours alone: `extensions:` with nothing under it would be null, which goose complains about.
        if extensions.value.pairs?.count == 1 {
            let header = lines[at]
            lines[at] = gooseKey + ": {}" + header.dropFirst(gooseKey.count + 1)
        }
        let updated = lines.joined()
        guard let after = GooseFile(updated), after.root?[gooseKey]?[serverName] == nil,
              othersOnly(after.root) == othersOnly(file.root) else { return Plan(.skipped("check failed")) }
        return Plan(.removed, text: updated)
    }
}
