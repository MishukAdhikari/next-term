import Foundation

/// The shell integrations (zsh, bash, fish) and the private OSC 6973 protocol they speak.
///
/// Next Term starts zsh with `ZDOTDIR` pointing at a directory holding `zshenvScript` as `.zshenv`.
/// That script restores the user's own `ZDOTDIR`, sources their `.zshenv`, and adds two hooks:
///
///     ESC ] 6973 ; <nonce> ; cmd ; <base64 typed> ; <base64 expanded> ; <flags> BEL   preexec, a command starts
///     ESC ] 6973 ; <nonce> ; end ; <exit status> BEL                         precmd, the command finished
///     ESC ] 6973 ; <nonce> ; cwd ; <base64 directory> BEL                    precmd, the working directory
///     ESC ] 6973 ; <nonce> ; jobs ; <count> ; <base64 job list> BEL          precmd, suspended/background jobs
///     ESC ] 6973 ; <nonce> ; eol ; BEL                                       the command's output ended at the cursor
///
/// `eol` comes before the shell draws its partial-line mark after output with no newline at its end (zsh's PROMPT_SP
/// `%`, fish's `⏎`), so Copy Output leaves that mark out (CommandRun.outputEnd). zsh draws it before precmd runs, so the
/// mark goes at the start of PROMPT_EOL_MARK, zero width; fish sends it from fish_postexec.
///
/// bash (BashIntegrationScript) and fish (FishIntegrationScript) send `cmd` (the typed text alone), `end`, `cwd`, `jobs`
/// and `eol` the same way, with the standard prompt marks (OSC 133) where the shell doesn't write them itself.
///
/// Tab completion's hook (ZshCompletionScript) adds arm, tab, comp, done and line (see CompletionProtocol), the history
/// hook (ZshHistoryScript) one more, at each new line:
///
///     ESC ] 6973 ; <nonce> ; hist ; <version> BEL                            zle-line-init, history's key is bound
///
/// and the ghost hook (ZshGhostScript) ghost, buf and gfb: the line as it is edited (see GhostProtocol).
///
/// "expanded" is the line with aliases expanded, so `claude-auto` (an alias for `claude …`) is seen as an agent. The flags
/// say who put the line there (CommandMarkFlags): `k`, the history hook kept it out of the history, as Next Term or an
/// agent submitted it; `j`, it resumes a job (`fg`), and the text is that job's.
///
/// Anything printed to the terminal can contain these bytes (a `cat` of a log, a remote host over ssh),
/// so each tab gets a random nonce. The shell receives it as `NEXTTERM_NONCE`, keeps it in an unexported
/// variable and removes it from the environment, so programs it runs never see it. Marks without the
/// tab's nonce are ignored.
public enum ShellIntegration {
    public static let oscCode = 6973
    public static let nonceVariable = "NEXTTERM_NONCE"
    /// Set to 1 for a shell that loads Tab completion's hook at its first prompt (the setting when it starts).
    public static let completionVariable = "NEXTTERM_COMPLETION"
    /// Set to `t` for a shell whose ghost hook turns zsh-autosuggestions' suggestions off at its first line, as the user
    /// chose Next Term's (GhostOwner).
    public static let ghostVariable = "NEXTTERM_GHOST"
    /// Longest command line kept (it is only shown in tooltips and used to name the program).
    public static let maxCommandLength = 4096
    static let maxPayloadBytes = 65_536

    public static func makeNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public enum Event: Equatable, Sendable {
        case commandStarted(String, expanded: String?, flags: CommandMarkFlags = [])
        case commandFinished(Int32)
        case directory(String)
        case jobs(Int, summary: String)
        case completion(CompletionProtocol.Message)
        /// A line is being edited and history's key is bound (ShellHistory), by a hook of this version.
        case history(version: Int)
        /// The ghost hook's marks: the line as it is edited (GhostProtocol).
        case ghost(GhostProtocol.Message)
        /// The command's output ended where the cursor is now, before the shell draws anything of its own (`eol`).
        case outputEnded
    }

    /// Parses an OSC 6973 payload (everything after `6973;`). Returns nil unless it carries `nonce`.
    public static func parse(_ payload: some Collection<UInt8>, nonce: String) -> Event? {
        guard !nonce.isEmpty, payload.count <= maxPayloadBytes, let text = String(bytes: payload, encoding: .utf8) else { return nil }
        let parts = text.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == nonce else { return nil }
        let value = String(parts[2])
        switch parts[1] {
        case "cmd":
            let fields = value.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard let typed = decode(fields[0]) else { return nil }
            let expanded = fields.count > 1 ? decode(fields[1]).map { String($0.prefix(maxCommandLength)) } : nil
            let flags = fields.count > 2 ? CommandMarkFlags(fields[2]) : []
            return .commandStarted(String(typed.prefix(maxCommandLength)), expanded: expanded == typed ? nil : expanded, flags: flags)
        case "jobs":
            let fields = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let count = Int(fields[0]), count >= 0 else { return nil }
            let summary = fields.count > 1 ? (decode(fields[1]) ?? "") : ""
            return .jobs(count, summary: String(summary.prefix(1000)))
        case "end":
            return Int32(value).map(Event.commandFinished)
        case "cwd":
            guard let dir = decode(value), dir.hasPrefix("/"), dir.utf8.count <= 4096 else { return nil }
            return .directory(dir)
        case "eol":
            return value.isEmpty ? .outputEnded : nil
        case "hist":
            guard value.count <= 9, let version = Int(value), version >= 1 else { return nil }
            return .history(version: version)
        case let kind where CompletionProtocol.markKinds.contains(kind):
            return CompletionProtocol.parse(kind: kind, value: value).map(Event.completion)
        case let kind where GhostProtocol.markKinds.contains(kind):
            return GhostProtocol.parse(kind: kind, value: value).map(Event.ghost)
        default:
            return nil
        }
    }

    private static func decode(_ base64: String) -> String? {
        if base64.isEmpty { return "" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Writes `.zshenv`, and beside it Tab completion's `completion.zsh`, the history hook's `history.zsh` and the ghost
    /// hook's `ghost.zsh`, under `directory` (each only if it changed) and returns the directory to use as `ZDOTDIR`. The
    /// bash and fish integrations go beside it (`bashScript(zdotdir:)`, `fishDataDirectory(zdotdir:)`).
    public static func install(in directory: URL) throws -> URL {
        let zdotdir = directory.appendingPathComponent("shell/zsh", isDirectory: true)
        let files: [(file: URL, script: String)] = [
            (zdotdir.appendingPathComponent(".zshenv"), zshenvScript),
            (zdotdir.appendingPathComponent("completion.zsh"), ZshCompletionScript.script),
            (zdotdir.appendingPathComponent("history.zsh"), ZshHistoryScript.script),
            (zdotdir.appendingPathComponent("ghost.zsh"), ZshGhostScript.script),
            (bashScript(zdotdir: zdotdir), BashIntegrationScript.script),
            (fishScript(zdotdir: zdotdir), FishIntegrationScript.script),
        ]
        for (file, script) in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data(script.utf8)
            if (try? Data(contentsOf: file)) != data {
                try data.write(to: file, options: .atomic)
            }
        }
        return zdotdir
    }

    /// The bash integration's file, beside the zsh one: what a bash tab's `ENV` (bash 4 and later) or `--rcfile` (3.2) names.
    public static func bashScript(zdotdir: URL) -> URL {
        zdotdir.deletingLastPathComponent().appendingPathComponent("bash/next-term.bash")
    }

    /// The folder a fish tab finds first in `XDG_DATA_DIRS`: fish sources `fish/vendor_conf.d/*.fish` from each.
    public static func fishDataDirectory(zdotdir: URL) -> URL {
        zdotdir.deletingLastPathComponent().appendingPathComponent("fish-data", isDirectory: true)
    }

    static func fishScript(zdotdir: URL) -> URL {
        fishDataDirectory(zdotdir: zdotdir).appendingPathComponent("fish/vendor_conf.d/next-term-shell-integration.fish")
    }

    public static let zshenvScript = #"""
# Next Term shell integration.
# Next Term starts zsh with ZDOTDIR pointing here. Put the user's ZDOTDIR back first, so their own
# .zshenv, .zprofile, .zshrc and .zlogin load from where they always do.
# Take the tab's nonce out of the environment first, so not even the user's .zshenv (or anything it
# starts) can see it.
typeset -g __nextterm_nonce="${NEXTTERM_NONCE-}"
unset NEXTTERM_NONCE
# Tab completion was on when this tab opened: its hook (completion.zsh, beside this file) loads at the first
# prompt. `q`: with zsh-autocomplete's list as you type off from the start.
typeset -g __nextterm_completion="${NEXTTERM_COMPLETION-}" __nextterm_dir="${${(%):-%x}:h}"
unset NEXTTERM_COMPLETION
# `t`: the ghost hook (ghost.zsh) turns zsh-autosuggestions' suggestions off at the first line, as the user chose Next Term's;
# `a`: the same where they are Atuin's.
typeset -g __nextterm_gstart="${NEXTTERM_GHOST-}"
unset NEXTTERM_GHOST

if [[ -n "$NEXTTERM_USER_ZDOTDIR" ]]; then
  ZDOTDIR="$NEXTTERM_USER_ZDOTDIR"
else
  unset ZDOTDIR
fi
unset NEXTTERM_USER_ZDOTDIR

[[ -f "${ZDOTDIR:-$HOME}/.zshenv" ]] && builtin source "${ZDOTDIR:-$HOME}/.zshenv"

# Report command start (with its text), command end (with exit code) and the working directory over a
# private OSC 6973, tagged with this tab's nonce. The nonce lives in an unexported variable: programs
# started from this shell never see it, so nothing they print can pass for these marks.
if [[ -o interactive && -n "${__nextterm_nonce-}" && -z "${__nextterm_hooked-}" ]]; then
  typeset -g __nextterm_hooked=1
  zmodload zsh/parameter 2>/dev/null

  __nextterm_b64() { emulate -L zsh; builtin printf '%s' "$1" | command base64 | command tr -d '\n'; }

  # `fg`, `fg %2`, `%2`: sets REPLY to the command line of the job being resumed.
  __nextterm_jobtext() {
    emulate -L zsh
    REPLY=
    local -a w=(${=1})
    local spec n k
    if [[ ${w[1]-} == fg ]]; then spec=${w[2]:-%+}
    elif [[ ${w[1]-} == %* && ${#w} -eq 1 ]]; then spec=${w[1]}
    else return; fi
    case $spec in
      (%|%%|%+) for k in ${(k)jobstates}; do [[ ${jobstates[$k]} == *:+:* ]] && n=$k; done ;;
      (%-) for k in ${(k)jobstates}; do [[ ${jobstates[$k]} == *:-:* ]] && n=$k; done ;;
      (%<->) n=${spec#%} ;;
    esac
    [[ -n $n ]] && REPLY=${jobtexts[$n]-}
  }

  __nextterm_preexec() {
    emulate -L zsh
    # A line the history hook kept out of the history (history.zsh) comes with no typed text: the hook kept it, and the
    # mark says so (k). A job resumed (j) is named by its own text.
    local line=${1:-${__nextterm_hran-}} expanded=${3-$1} flags=
    [[ -n ${__nextterm_hran-} ]] && __nextterm_hran= flags=k
    __nextterm_jobtext "$line"
    [[ -n $REPLY ]] && line=$REPLY expanded=$REPLY flags+=j
    builtin printf '\033]6973;%s;cmd;%s;%s;%s\007' "$__nextterm_nonce" "$(__nextterm_b64 "$line")" "$(__nextterm_b64 "$expanded")" "$flags"
    # The standard prompt mark (OSC 133): the command's output starts here.
    builtin printf '\033]133;C\007'
  }

  __nextterm_precmd() {
    local ret=$?  # first, before anything else changes it
    emulate -L zsh
    builtin printf '\033]6973;%s;end;%s\007' "$__nextterm_nonce" "$ret"
    builtin printf '\033]6973;%s;cwd;%s\007' "$__nextterm_nonce" "$(__nextterm_b64 "$PWD")"
    # Jobs left behind (Ctrl-Z, `&`), so closing the tab can warn before they are killed.
    local -a js
    local k
    for k in ${(k)jobstates}; do js+=("${jobtexts[$k]-} (${jobstates[$k]%%:*})"); done
    builtin printf '\033]6973;%s;jobs;%s;%s\007' "$__nextterm_nonce" "${#js}" "$(__nextterm_b64 "${(pj:\n:)js}")"
    # The standard prompt marks (OSC 133), which other terminals and tmux know too: the command ended, and a prompt
    # starts here. ⌘↑ and ⌘↓ jump between prompts, and ⌥-click on the line being typed moves the cursor there (cl=line:
    # arrow keys along that line). The input starts at zle-line-init (history.zsh), after the prompt is drawn.
    builtin printf '\033]133;D;%s\007\033]133;A;cl=line\007' "$ret"
    # zsh draws its partial-line mark (PROMPT_SP: the `%` after output with no newline at its end) before precmd runs. A
    # mark of ours at its start, zero width so the padding after it stays right, says where the output ended, so Copy
    # Output leaves the `%` out. Not where PROMPT_EOL_MARK is exported: the programs this shell runs would see the nonce.
    if [[ ${(t)PROMPT_EOL_MARK-} != *export* ]]; then
      local eol=$'%{\e]6973;'$__nextterm_nonce$';eol;\a%}'
      if (( ! ${+PROMPT_EOL_MARK} )); then
        PROMPT_EOL_MARK=$eol'%B%S%#%s%b'
      elif [[ $PROMPT_EOL_MARK != $eol* ]]; then
        PROMPT_EOL_MARK=$eol$PROMPT_EOL_MARK
      fi
    fi
    # Tab completion's hook, once, now that the user's config and plugins have loaded.
    if [[ -n $__nextterm_completion ]]; then
      typeset -g __nextterm_cstart=$__nextterm_completion
      __nextterm_completion=
      [[ -r $__nextterm_dir/completion.zsh ]] && builtin source "$__nextterm_dir/completion.zsh"
    fi
    # The history hook, once, the same way, with Tab completion on or off: a line Next Term or an agent submits by
    # itself stays out of the history (history.zsh).
    if [[ -z ${__nextterm_hloaded-} ]]; then
      typeset -g __nextterm_hloaded=1
      [[ -r $__nextterm_dir/history.zsh ]] && builtin source "$__nextterm_dir/history.zsh"
    fi
    # The ghost hook, once, the same way: the line as it is edited (ghost.zsh), for suggestions while typing and for what
    # an agent reads as typed.
    if [[ -z ${__nextterm_gloaded-} ]]; then
      typeset -g __nextterm_gloaded=1
      [[ -r $__nextterm_dir/ghost.zsh ]] && builtin source "$__nextterm_dir/ghost.zsh"
    fi
  }

  # Register in a function: the user's .zshenv may already have set options such as nounset or
  # ksh_arrays, and `emulate -L zsh` shields this code from them. Our hooks run first, so $? is still
  # the command's exit status and not another hook's.
  __nextterm_install() {
    emulate -L zsh
    typeset -ga precmd_functions preexec_functions
    precmd_functions=(__nextterm_precmd ${precmd_functions:#__nextterm_precmd})
    preexec_functions=(__nextterm_preexec ${preexec_functions:#__nextterm_preexec})
  }
  __nextterm_install
  unfunction __nextterm_install
else
  unset __nextterm_nonce __nextterm_completion __nextterm_dir __nextterm_gstart
fi
"""#
}

/// What the integration's `cmd` mark says about who put the line there.
public struct CommandMarkFlags: OptionSet, Equatable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The history hook kept the line out of zsh's history: Next Term or an agent submitted it (ShellHistory).
    public static let keptOut = CommandMarkFlags(rawValue: 1 << 0)
    /// `fg` or `%2`: the text is the resumed job's, not a line typed now.
    public static let jobResume = CommandMarkFlags(rawValue: 1 << 1)

    /// The mark's flag field. A letter this version doesn't know makes it say nothing, as an older Next Term would read it.
    init(_ field: String) {
        var flags: CommandMarkFlags = []
        for letter in field {
            switch letter {
            case "k": flags.insert(.keptOut)
            case "j": flags.insert(.jobResume)
            default: self = []; return
            }
        }
        self = flags
    }
}
