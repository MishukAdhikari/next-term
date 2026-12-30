import Foundation
import Testing
@testable import NextTermCore

/// The agents added on 2026-12-30: Kiro CLI, Crush, Factory Droid, Auggie, Cline, Devin CLI, Mistral Vibe and Goose.
@Suite struct MCPRegistrarMoreTests {
    let command = "/Applications/Next Term.app/Contents/Resources/bin/nxtrm"
    let moved = "/Users/me/Apps/Next Term.app/Contents/Resources/bin/nxtrm"

    func home() throws -> String {
        let dir = canonicalPath(FileManager.default.temporaryDirectory.path) + "/nt-mcpmore-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    func target(_ id: String, home: String = "/nonexistent", environment: [String: String] = [:]) throws -> MCPRegistrar.Target {
        try #require(MCPRegistrar.targets(home: home, environment: environment).first { $0.id == id })
    }

    func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func bytes(_ text: String?) -> [UInt8]? { text.map { Array($0.utf8) } }

    // MARK: files

    @Test func eachAgentsFile() throws {
        let files = ["kiro": ".kiro/settings/mcp.json", "crush": ".config/crush/crush.json", "droid": ".factory/mcp.json",
                     "auggie": ".augment/settings.json", "cline": ".cline/data/settings/cline_mcp_settings.json",
                     "devin": ".config/devin/mcp_config.json", "vibe": ".vibe/config.toml", "goose": ".config/goose/config.yaml"]
        for (id, file) in files { #expect(try target(id).file == "/nonexistent/" + file) }
        // Crush and goose follow XDG_CONFIG_HOME; Devin's docs name ~/.config alone.
        let xdg = ["XDG_CONFIG_HOME": "/elsewhere"]
        #expect(try target("crush", environment: xdg).file == "/elsewhere/crush/crush.json")
        #expect(try target("goose", environment: xdg).file == "/elsewhere/goose/config.yaml")
        #expect(try target("devin", environment: xdg).file == "/nonexistent/.config/devin/mcp_config.json")
    }

    /// Before Devin has moved its servers out of config.json, ours goes in with them, and moves with them.
    @Test func devinsOlderFileIsUsedUntilItMoves() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        let settings = home + "/.config/devin/config.json", servers = home + "/.config/devin/mcp_config.json"
        try write("{\n  // mine\n  \"agent\": {}\n}\n", settings)
        #expect(try target("devin", home: home).file == servers)
        let older = "{\n  // mine\n  \"mcpServers\": {\n    \"github\": {\"command\": \"npx\"}\n  }\n}\n"
        try write(older, settings)
        let devin = try target("devin", home: home)
        #expect(devin.file == settings)
        #expect(MCPRegistrar.register(devin, command: command, programInstalled: true) == .registered)
        #expect(!FileManager.default.fileExists(atPath: servers))
        #expect(MCPRegistrar.unregister(devin) == .removed)
        #expect(try String(contentsOfFile: settings, encoding: .utf8) == older)
        try write("{\"mcpServers\": {}}", servers)
        #expect(try target("devin", home: home).file == servers)
    }

    /// Vibe's and Goose's files hold all their settings, and their first run makes them.
    @Test func aFileTheAgentsFirstRunMakesIsNotMadeForIt() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(atPath: home) }
        for id in ["vibe", "goose"] {
            let target = try target(id, home: home)
            #expect(MCPRegistrar.register(target, command: command, programInstalled: true) == .notInstalled)
            #expect(!FileManager.default.fileExists(atPath: target.file))
            try write("", target.file)
            #expect(MCPRegistrar.register(target, command: command, programInstalled: true) == .registered)
            #expect(MCPRegistrar.register(target, command: command, programInstalled: true) == .alreadyRegistered)
            #expect(MCPRegistrar.unregister(target) == .removed)
        }
    }

    // MARK: Mistral Vibe

    @Test func vibeGetsABlock() throws {
        let vibe = try target("vibe")
        let original = "active_model = \"devstral\" # mine\n\n[[mcp_servers]]\nname = \"fetch\"\ntransport = \"stdio\"\ncommand = \"uvx\"\n"
        let plan = MCPRegistrar.plan(vibe, text: original, command: command)
        #expect(plan.status == .registered)
        // The command is a list: Vibe splits a string at its spaces.
        #expect(plan.text == original + "\n[[mcp_servers]]\nname = \"next-term\"\ntransport = \"stdio\"\ncommand = [\"\(command)\"]\nargs = [\"mcp\"]\n")
        #expect(MCPRegistrar.plan(vibe, text: plan.text, command: command).status == .alreadyRegistered)
    }

    /// Vibe saves no servers as `mcp_servers = []`; a block beside that line would make the file unreadable.
    @Test func vibesEmptyListGivesWay() throws {
        let vibe = try target("vibe")
        let original = "theme = \"x\"\nmcp_servers = []\nskills = []\n\n[tools.bash]\npermission = \"ask\"\n"
        let text = try #require(MCPRegistrar.plan(vibe, text: original, command: command).text)
        #expect(!text.contains("mcp_servers = []") && text.hasPrefix("theme = \"x\"\nskills = []\n\n[tools.bash]\n"))
        #expect(MCPRegistrar.plan(vibe, text: text, command: nil).text == original.replacingOccurrences(of: "mcp_servers = []\n", with: ""))
    }

    @Test func vibeFilesInManyShapesComeBackAsTheyWere() throws {
        let vibe = try target("vibe")
        let parts = [
            "theme = \"x\"", "notes = \"\"\"\n[[mcp_servers]]\nname = \"next-term\"\n\"\"\"", "[tools.bash]\npermission = \"ask\"",
            "[[mcp_servers]]\nname = \"linear\"\ntransport = \"http\"\nurl = \"https://x\"\n\n[mcp_servers.auth]\ntype = \"oauth\"\nscopes = []",
            "# mine\n[[models]]\nname = \"m\"", "[[mcp_servers]]\nname = \"a\"\ntransport = \"stdio\"\ncommand = [\"x\", \"y\"]",
        ]
        for mask in 0..<(1 << parts.count) {
            for (newline, ends) in [("\n", true), ("\n", false), ("\r\n", true), ("\r\n", false)] {
                let kept = parts.indices.filter { mask & (1 << $0) != 0 }.map { parts[$0] }
                let original = (kept.joined(separator: "\n\n") + (ends && !kept.isEmpty ? "\n" : "")).replacingOccurrences(of: "\n", with: newline)
                let added = MCPRegistrar.plan(vibe, text: original, command: command)
                #expect(added.status == .registered, "\(original)")
                let text = try #require(added.text)
                #expect(bytes(MCPRegistrar.plan(vibe, text: text, command: nil).text) == bytes(original), "\(original)")
                #expect(bytes(MCPRegistrar.plan(vibe, text: text, command: moved).text) == bytes(text.replacingOccurrences(of: command, with: moved)))
            }
        }
    }

    /// Saved by Vibe: arrays over lines, every member, env as a table of the block, and another server after it.
    @Test func vibesOwnSaveIsStillOurs() throws {
        let vibe = try target("vibe")
        let after = "[[mcp_servers]]\nname = \"b\"\ntransport = \"stdio\"\ncommand = \"b\"\n"
        let ours = "[[mcp_servers]]\nname = \"next-term\"\ndisabled = false\ntransport = \"stdio\"\ncommand = [\n    \"\(moved)\",\n]\nargs = [\n    \"mcp\",\n]\n\n[mcp_servers.env]\nA = \"1\"\n\n"
        #expect(MCPRegistrar.plan(vibe, text: ours + after, command: command).text == ours.replacingOccurrences(of: moved, with: command) + after)
        #expect(MCPRegistrar.plan(vibe, text: ours + after, command: nil).text == after)
    }

    @Test func vibeFilesThatAreLeftAlone() throws {
        let vibe = try target("vibe")
        let taken = ["[[mcp_servers]]\nname = \"next-term\"\ntransport = \"stdio\"\ncommand = \"npx\"\n",
                     "[[mcp_servers]]\nname = \"next-term\"\ntransport = \"http\"\nurl = \"https://x\"\n"]
        for text in taken {
            #expect(MCPRegistrar.plan(vibe, text: text, command: command) .status == .nameTaken)
            #expect(MCPRegistrar.plan(vibe, text: text, command: nil).status == .nameTaken)
        }
        for text in ["mcp_servers = [{ name = \"a\", transport = \"stdio\", command = \"a\" }]\n", "[mcp_servers]\na = 1\n", "x = [\n", "mcp_servers = 3\n"] {
            let plan = MCPRegistrar.plan(vibe, text: text, command: command)
            guard case .skipped = plan.status else { Issue.record("\(text): \(plan.status)"); continue }
            #expect(plan.text == nil)
        }
    }

    // MARK: Goose

    let developer = "extensions:\n  developer:\n    bundled: true\n    enabled: true\n    name: developer\n    timeout: 300\n    type: builtin\n"

    @Test func gooseGetsAnExtension() throws {
        let goose = try target("goose")
        let original = "GOOSE_PROVIDER: openai # mine\n" + developer + "GOOSE_MODE: auto\n"
        let plan = MCPRegistrar.plan(goose, text: original, command: command)
        #expect(plan.status == .registered)
        let ours = "  next-term:\n    enabled: true\n    type: stdio\n    name: next-term\n    description: Tabs, panes, projects and Secrets in Next Term\n    cmd: \"\(command)\"\n    args: [mcp]\n    timeout: 300\n"
        #expect(plan.text == original.replacingOccurrences(of: "extensions:\n", with: "extensions:\n" + ours))
        #expect(MCPRegistrar.plan(goose, text: plan.text, command: command).status == .alreadyRegistered)
    }

    @Test func gooseFilesInManyShapesComeBackAsTheyWere() throws {
        let goose = try target("goose")
        let before = ["", "# my settings\n", "---\nGOOSE_MODE: auto\n", "note: |\n  extensions:\n    next-term: no\n", "a: 'it''s'\n\n"]
        let blocks = [developer, "extensions: # mine\n    # the one I use\n    memory:\n        enabled: false\n        type: builtin\n\n    # off\n    fetch:\n        type: stdio\n        cmd: uvx\n        args:\n        - mcp-server-fetch\n        envs: {}\n"]
        let after = ["", "GOOSE_MODEL: x\n", "\n# last\nslash_commands:\n- command: a\n  path: b\n"]
        for a in before { for b in blocks { for c in after { for newline in ["\n", "\r\n"] {
            let original = (a + b + c).replacingOccurrences(of: "\n", with: newline)
            let added = MCPRegistrar.plan(goose, text: original, command: command)
            #expect(added.status == .registered, "\(original)")
            let text = try #require(added.text, "\(original)")
            #expect(bytes(MCPRegistrar.plan(goose, text: text, command: nil).text) == bytes(original), "\(original)")
            #expect(bytes(MCPRegistrar.plan(goose, text: text, command: moved).text) == bytes(text.replacingOccurrences(of: command, with: moved)))
        } } } }
    }

    /// With no extensions, `{}` or nothing after the key: taken out, the file says the same as before.
    @Test func gooseWithoutExtensions() throws {
        let goose = try target("goose")
        for original in ["", "A: 1", "A: 1\n", "A: 1\nextensions: {}\nB: 2\n", "A: 1\nextensions:\n", "extensions:"] {
            let added = MCPRegistrar.plan(goose, text: original, command: command)
            #expect(added.status == .registered, "\(original)")
            let removed = MCPRegistrar.plan(goose, text: added.text, command: nil)
            #expect(removed.status == .removed && removed.text?.contains("extensions: {}") == true, "\(original)")
            #expect(removed.text?.contains("next-term") == false)
        }
    }

    /// Saved by Goose: its own order, a plain cmd, a list at the key's indent, nulls.
    @Test func goosesOwnSaveIsStillOurs() throws {
        let goose = try target("goose")
        let ours = "  next-term:\n    enabled: false\n    type: stdio\n    name: next-term\n    description: x\n    cmd: \(moved)\n    args:\n    - mcp\n    envs: {}\n    env_keys: []\n    timeout: 300\n    cwd: null\n    bundled: null\n"
        let text = developer + ours + "GOOSE_MODE: auto\n"
        #expect(MCPRegistrar.plan(goose, text: text, command: command).text == text.replacingOccurrences(of: moved, with: command))
        #expect(MCPRegistrar.plan(goose, text: text, command: nil).text == developer + "GOOSE_MODE: auto\n")
    }

    @Test func gooseFilesThatAreLeftAlone() throws {
        let goose = try target("goose")
        let theirs = "extensions:\n  next-term:\n    type: stdio\n    cmd: npx\n    args: []\n"
        #expect(MCPRegistrar.plan(goose, text: theirs, command: command).status == .nameTaken)
        #expect(MCPRegistrar.plan(goose, text: theirs, command: nil).status == .nameTaken)
        for text in ["extensions: {a: {type: builtin}}\n", "- a\n- b\n", "extensions: *shared\n", "a: 1\n---\nb: 2\n", "a: \"open\n",
                     "extensions: 3\n", "extensions:\n  a: 1\nextensions:\n  b: 1\n", "a: 1\n...\n", "extensions:\n- a\n"] {
            let plan = MCPRegistrar.plan(goose, text: text, command: command)
            guard case .skipped = plan.status else { Issue.record("\(text): \(plan.status) \(plan.text ?? "")"); continue }
            #expect(plan.text == nil)
        }
    }

    // MARK: words

    @Test func theyAreNamedInSettings() {
        let summary = MCPRegistrar.summary(["goose": .registered, "vibe": .alreadyRegistered, "kiro": .registered], apps: [], home: "/nonexistent")
        for name in ["Goose", "Mistral Vibe", "Kiro CLI"] { #expect(summary.contains(name)) }
        #expect(AgentName.of(program: "droid") == "Factory Droid" && AgentName.of(program: "kiro-cli") == "Kiro CLI")
    }

    /// A sign-in allowed before these agents had names of their own is still theirs.
    @Test func aSignInsKeyStaysTheProgram() {
        for (program, name) in ["kiro-cli": "Kiro CLI", "droid": "Factory Droid", "devin": "Devin CLI", "vibe": "Mistral Vibe",
                                "goose": "Goose", "crush": "Crush", "cline": "Cline", "auggie": "Auggie"] {
            let key = MCPHubSignInWords.agentKey(program: program)
            #expect(key == program)
            #expect(MCPHubSignInWords.agentTitle(key) == name)
        }
    }
}
