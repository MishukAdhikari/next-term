import Foundation
import Testing
@testable import NextTermCore

/// The bash and fish integrations (BashIntegrationScript, FishIntegrationScript): how a tab starts them, what they mark,
/// and a real bash running the shipped script. scripts/shell-marks-test.py drives them in a pty as well, fish included.
@Suite struct ShellMarksTests {
    @Test func bash32StartsWithItsRcfileAndLaterOnesInPosixModeWithENV() {
        let old = BashIntegrationScript.launch(bash: "/bin/bash", script: "/s/next-term.bash", environment: ["ENV": "/u/env"])
        #expect(old.arguments == ["--rcfile", "/s/next-term.bash"] && old.execName == "bash")
        #expect(old.environment == [BashIntegrationScript.injectVariable: "rcfile"])
        let new = BashIntegrationScript.launch(bash: "/opt/homebrew/bin/bash", script: "/s/next-term.bash", environment: ["ENV": "/u/env"])
        #expect(new.arguments == ["--posix"] && new.execName == "-bash")
        #expect(new.environment == [BashIntegrationScript.injectVariable: "posix", "ENV": "/s/next-term.bash",
                                    BashIntegrationScript.userEnvVariable: "/u/env"])
        // No ENV of the user's: none to put back.
        let none = BashIntegrationScript.launch(bash: "/usr/local/bin/bash", script: "/s/b", environment: [:])
        #expect(none.environment[BashIntegrationScript.userEnvVariable] == nil)
    }

    @Test func fishFindsTheIntegrationFirstInXDGDataDirsAndGetsTheUsersBack() {
        let unset = FishIntegrationScript.environment(dataDirectory: "/s/fish-data", environment: [:])
        #expect(unset == ["XDG_DATA_DIRS": "/s/fish-data:/usr/local/share:/usr/share", FishIntegrationScript.userDataDirsVariable: "-"])
        let set = FishIntegrationScript.environment(dataDirectory: "/s/fish-data", environment: ["XDG_DATA_DIRS": "/nix/share"])
        #expect(set == ["XDG_DATA_DIRS": "/s/fish-data:/nix/share", FishIntegrationScript.userDataDirsVariable: "=/nix/share"])
    }

    @Test func installWritesTheBashAndFishScriptsBesideZshs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nt-marks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let zdotdir = try ShellIntegration.install(in: dir)
        let bash = try String(contentsOf: ShellIntegration.bashScript(zdotdir: zdotdir), encoding: .utf8)
        #expect(bash == BashIntegrationScript.script)
        let fish = ShellIntegration.fishDataDirectory(zdotdir: zdotdir).appendingPathComponent("fish/vendor_conf.d/next-term-shell-integration.fish")
        #expect(try String(contentsOf: fish, encoding: .utf8) == FishIntegrationScript.script)
    }

    /// The marks each script writes, as zsh's integration writes them (ShellIntegration's protocol).
    @Test func theScriptsWriteTheSameMarksAsZshs() {
        let bash = BashIntegrationScript.script
        for mark in [#"\033]6973;%s;cmd;%s\007\033]133;C\007"#, #"\033]6973;%s;end;%s\007"#, #"\033]6973;%s;cwd;%s\007"#,
                     #"\033]6973;%s;jobs;%s;%s\007"#, #"\033]133;D;%s\007\033]133;A;cl=line\007"#, #"\[\e]133;B\a\]"#] {
            #expect(bash.contains(mark), "bash: \(mark)")
        }
        // The nonce leaves the environment before the user's files load, and the user's own trap and PROMPT_COMMAND stay.
        #expect(bash.range(of: "builtin unset NEXTTERM_NONCE")!.lowerBound < bash.range(of: "builtin source /etc/profile")!.lowerBound)
        #expect(bash.contains("__nextterm_user_debug=${__nextterm_words[2]-}") && bash.contains(#"builtin eval "$__nextterm_user_debug""#))
        #expect(bash.contains("preexec_functions+=(__nextterm_preexec)"))
        let fish = FishIntegrationScript.script
        for mark in [#"\e]6973;%s;cmd;%s\a"#, #"\e]6973;%s;eol;\a"#, #"\e]6973;%s;end;%s\a"#, #"\e]6973;%s;cwd;%s\a"#,
                     #"\e]6973;%s;jobs;%s;%s\a"#, #"\e]133;C\a"#, #"\e]133;D;%s\a"#, #"\e]133;A;cl=line\a"#] {
            #expect(fish.contains(mark), "fish: \(mark)")
        }
        #expect(fish.contains("--on-event fish_preexec") && fish.contains("--on-event fish_postexec") && fish.contains("--on-event fish_prompt"))
        #expect(fish.range(of: "set -e NEXTTERM_FISH_XDG")!.lowerBound < fish.range(of: "set -e NEXTTERM_NONCE")!.lowerBound)
    }

    /// The shipped script in a real bash (macOS's 3.2, started as a tab starts it), commands on its input: each command's
    /// line, its output between C and D, its status, and nothing of Next Term's left in its environment.
    @Test func aRealBashMarksEachCommand() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("nt-bash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let zdotdir = try ShellIntegration.install(in: home.appendingPathComponent("support"))
        try Data("PS1='$ '\n__profile=1\n".utf8).write(to: home.appendingPathComponent(".bash_profile"))
        let launch = BashIntegrationScript.launch(bash: "/bin/bash", script: ShellIntegration.bashScript(zdotdir: zdotdir).path,
                                                  environment: [:])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = launch.arguments + ["-i"]
        var env = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "TERM": "xterm-256color",
                   ShellIntegration.nonceVariable: "abc123", "BASH_SILENCE_DEPRECATION_WARNING": "1"]
        env.merge(launch.environment) { $1 }
        process.environment = env
        let input = Pipe(), out = Pipe()
        process.standardInput = input
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data("echo hello\nfalse\necho \"P=$__profile N=$(env | grep -c NEXTTERM_)\"\nexit\n".utf8))
        try input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let hello = "\u{1b}]6973;abc123;cmd;\(Data("echo hello".utf8).base64EncodedString())\u{07}\u{1b}]133;C\u{07}hello\n"
        #expect(text.contains(hello), "\(text.debugDescription)")
        #expect(text.contains("\u{1b}]6973;abc123;end;1\u{07}") && text.contains("\u{1b}]133;D;1\u{07}"))
        #expect(text.contains("P=1 N=0"))
    }
}
