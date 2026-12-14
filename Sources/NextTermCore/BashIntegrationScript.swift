import Foundation

/// The bash integration (see ShellIntegration), written beside the zsh one as `bash/next-term.bash`
/// (ShellIntegration.install). A local bash tab starts with it, and none of the user's files is edited:
///
/// - bash 4 and later: `-bash --posix`, a login shell, with `ENV` naming this file. In posix mode bash reads `$ENV` and no
///   other startup file; the script turns posix mode off again and loads the user's login files as bash would have.
/// - bash 3.2 (macOS's /bin/bash), whose posix mode reads no `$ENV` in an interactive shell: `bash --rcfile` naming it,
///   and the script loads the same login files, as Next Term's tabs are login shells.
///
/// Then, as zsh's integration does, it sends the private marks (`cmd`, `end`, `cwd`, `jobs`) with the tab's nonce and the
/// standard prompt marks (OSC 133 A, B, C, D): from a DEBUG trap and PROMPT_COMMAND, the user's own trap and
/// PROMPT_COMMAND kept and run as before, or from bash-preexec's `preexec_functions` and `precmd_functions` where it is
/// loaded (starship and atuin use it too). The command's text comes from the history when the line went in; else
/// it is sent empty and Next Term reads the line typed from the screen, after the B mark at the end of PS1.
///
/// It is one raw literal: scripts/shell-marks-test.py reads it from here and runs it in a real bash.
public enum BashIntegrationScript {
    /// `NEXTTERM_BASH_INJECT`'s value for a shell started in posix mode (bash 4 and later); `rcfile` for bash 3.2.
    public static let injectVariable = "NEXTTERM_BASH_INJECT"
    /// The user's own `ENV`, put back once the shell has read this file through it.
    public static let userEnvVariable = "NEXTTERM_BASH_ENV"

    /// How a tab starts the bash at `path` with this file, and what it adds to its environment.
    public struct Launch: Equatable, Sendable {
        public let arguments: [String]
        /// The login shell's name, as execve gets it: `-bash` for a login shell, `bash` for bash 3.2's rcfile start.
        public let execName: String
        public let environment: [String: String]
    }

    /// bash 3.2 is macOS's /bin/bash, and every other bash on a Mac is a later one (Homebrew's, MacPorts', nix's).
    public static func launch(bash path: String, script: String, environment: [String: String]) -> Launch {
        if path == "/bin/bash" {
            return Launch(arguments: ["--rcfile", script], execName: "bash", environment: [injectVariable: "rcfile"])
        }
        var added = [injectVariable: "posix", "ENV": script]
        if let user = environment["ENV"] { added[userEnvVariable] = user }
        return Launch(arguments: ["--posix"], execName: "-bash", environment: added)
    }

    public static let script = #"""
# Next Term shell integration for bash.
# Next Term starts bash 4 and later as `-bash --posix` with ENV naming this file (posix mode reads $ENV and no other
# startup file), and bash 3.2 as `bash --rcfile` naming it. Either way the user's own login files load from here, as a
# login shell loads them, and none of them is edited.
# The tab's nonce out of the environment first, so not even the user's files (or anything they start) can see it.
__nextterm_nonce="${NEXTTERM_NONCE-}"
builtin unset NEXTTERM_NONCE
__nextterm_inject="${NEXTTERM_BASH_INJECT-}"
builtin unset NEXTTERM_BASH_INJECT
if [ "$__nextterm_inject" = posix ]; then
  # The user's own ENV back, posix mode off (its errexit inheritance too), and history in ~/.bash_history unless the
  # environment names another file: posix mode's default is ~/.sh_history.
  builtin unset ENV
  if [ -n "${NEXTTERM_BASH_ENV+x}" ]; then builtin export ENV="$NEXTTERM_BASH_ENV"; fi
  builtin unset NEXTTERM_BASH_ENV
  builtin set +o posix
  builtin shopt -u inherit_errexit 2>/dev/null
  case "$(builtin declare -p HISTFILE 2>/dev/null)" in
    "declare -x"*) ;;
    *) HISTFILE="$HOME/.bash_history" ;;
  esac
fi

# A login shell's files: /etc/profile, then the first of ~/.bash_profile, ~/.bash_login and ~/.profile.
if [ -n "$__nextterm_inject" ]; then
  if [ -r /etc/profile ]; then builtin source /etc/profile; fi
  for __nextterm_file in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
    if [ -r "$__nextterm_file" ]; then builtin source "$__nextterm_file"; break; fi
  done
  builtin unset __nextterm_file
fi
builtin unset __nextterm_inject

# Report command start (with its text), command end (with exit code), the working directory and the jobs left behind
# over a private OSC 6973, tagged with this tab's nonce, which lives in an unexported variable: programs started from
# this shell never see it, so nothing they print can pass for these marks.
if [[ $- == *i* && -n ${__nextterm_nonce-} && -z ${__nextterm_hooked-} ]]; then
  __nextterm_hooked=1
  __nextterm_armed=
  __nextterm_hnum=
  __nextterm_user_debug=

  __nextterm_b64() { builtin printf '%s' "$1" | command base64 | command tr -d '\n'; }

  # The newest history entry's number, in __nextterm_entry (number) and __nextterm_text (its line).
  __nextterm_newest() {
    local entry re='^ *([0-9]+)[*]? *(.*)$'
    entry=$(HISTTIMEFORMAT= builtin history 1 2>/dev/null)
    __nextterm_entry= __nextterm_text=
    if [[ $entry =~ $re ]]; then __nextterm_entry=${BASH_REMATCH[1]} __nextterm_text=${BASH_REMATCH[2]}; fi
  }

  # A command starts: its line (bash-preexec gives it; else history's newest entry, when the line went in), then the
  # standard mark where its output starts.
  __nextterm_preexec() {
    local line=
    if [[ $# -gt 0 ]]; then
      line=$1
    else
      __nextterm_newest
      if [[ -n $__nextterm_entry && $__nextterm_entry != "$__nextterm_hnum" ]]; then line=$__nextterm_text; fi
    fi
    builtin printf '\033]6973;%s;cmd;%s\007\033]133;C\007' "$__nextterm_nonce" "$(__nextterm_b64 "$line")"
  }

  # Jobs left behind (Ctrl-Z, `&`), so closing the tab can warn before they are killed.
  __nextterm_jobs() {
    local list line state count=0 summary= re='^\[[0-9]+\][-+ ]? +([A-Za-z]+)[^ ]*( \([^)]*\))? +(.*)$'
    list=$(builtin jobs 2>/dev/null)
    while IFS= read -r line; do
      [[ $line =~ $re ]] || continue
      case ${BASH_REMATCH[1]} in
        Running) state=running ;;
        Stopped) state=suspended ;;
        *) continue ;;
      esac
      line=${BASH_REMATCH[3]}
      line=${line% &}
      count=$((count + 1))
      summary="${summary:+$summary
}$line ($state)"
    done <<< "$list"
    builtin printf '\033]6973;%s;jobs;%s;%s\007' "$__nextterm_nonce" "$count" "$(__nextterm_b64 "$summary")"
  }

  # At each prompt, first: the command ended (its status first, before anything changes it), the folder and the jobs,
  # then the standard marks: the command ended, and a prompt starts here. $? stays the command's for what runs next.
  __nextterm_precmd() {
    local ret=$?
    __nextterm_armed=
    builtin printf '\033]6973;%s;end;%s\007' "$__nextterm_nonce" "$ret"
    builtin printf '\033]6973;%s;cwd;%s\007' "$__nextterm_nonce" "$(__nextterm_b64 "$PWD")"
    __nextterm_jobs
    builtin printf '\033]133;D;%s\007\033]133;A;cl=line\007' "$ret"
    return $ret
  }

  # At the end of PS1, as the prompt is drawn: the line typed starts here (OSC 133 B). Again at each prompt, as a theme
  # may set PS1 anew in its own PROMPT_COMMAND.
  __nextterm_ps1() {
    local b='\[\e]133;B\a\]'
    if [[ $PS1 != *"$b" ]]; then PS1="${PS1//"$b"/}$b"; fi
  }

  # Restores $? and $_ for the user's own DEBUG trap: $? is the status given, $_ the last argument.
  __nextterm_restore() { return "$1"; }

  # The DEBUG trap: before every simple command. The first one after the prompt (armed, at the end of PROMPT_COMMAND)
  # starts the line; not one run by completion or a key binding, nor PROMPT_COMMAND itself after an empty line. The
  # user's own trap runs after, as before.
  __nextterm_debug() {
    local ret=$? last=$1
    if [[ -n $__nextterm_armed && -z ${COMP_LINE-} && -z ${READLINE_LINE+x} ]]; then
      __nextterm_armed=
      [[ $BASH_COMMAND == __nextterm_precmd ]] || __nextterm_preexec
    fi
    if [[ -n $__nextterm_user_debug ]]; then
      __nextterm_restore "$ret" "$last"
      builtin eval "$__nextterm_user_debug"
    fi
  }

  # At each prompt, last: PS1's mark, ours back first and last in PROMPT_COMMAND if something moved them, then armed for
  # the next line, its history number noted, so a line kept out of the history is not named by an older one.
  __nextterm_prompt() {
    __nextterm_ps1
    __nextterm_order
    __nextterm_newest
    __nextterm_hnum=$__nextterm_entry
    __nextterm_armed=1
  }

  # Ours first and last in PROMPT_COMMAND, a string or (bash 5.1) an array, everything else in it as it was. Not
  # exported: a bash started from this one would find no such functions.
  __nextterm_order() {
    local declared exported='^declare -[a-zA-Z]*x'
    declared=$(builtin declare -p PROMPT_COMMAND 2>/dev/null)
    if [[ $declared =~ $exported ]]; then builtin export -n PROMPT_COMMAND; fi
    if [[ $declared == "declare -a"* ]]; then
      local c
      local -a kept=()
      [[ ${PROMPT_COMMAND[0]-} == __nextterm_precmd && ${PROMPT_COMMAND[${#PROMPT_COMMAND[@]}-1]} == __nextterm_prompt ]] && return 0
      for c in "${PROMPT_COMMAND[@]}"; do
        if [[ $c != __nextterm_precmd && $c != __nextterm_prompt ]]; then kept+=("$c"); fi
      done
      PROMPT_COMMAND=(__nextterm_precmd ${kept[@]+"${kept[@]}"} __nextterm_prompt)
    else
      local pc=${PROMPT_COMMAND-} want
      pc=${pc//__nextterm_precmd/}
      pc=${pc//__nextterm_prompt/}
      while [[ $pc == [$' \t\n;']* ]]; do pc=${pc:1}; done
      while [[ $pc == *[$' \t\n;'] ]]; do pc=${pc%?}; done
      want=__nextterm_precmd$'\n'"${pc:+$pc$'\n'}"__nextterm_prompt
      if [[ ${PROMPT_COMMAND-} != "$want" ]]; then PROMPT_COMMAND=$want; fi
    fi
  }

  if [[ -n ${bash_preexec_imported-}${__bp_imported-} ]]; then
    # bash-preexec owns the DEBUG trap and PROMPT_COMMAND: ours go in its lists, precmd first (it gives each function
    # the command's $?) and PS1's mark last.
    __nextterm_bp_ps1() {
      __nextterm_ps1
      local f
      local -a kept=()
      [[ ${precmd_functions[${#precmd_functions[@]}-1]} == __nextterm_bp_ps1 ]] && return 0
      for f in "${precmd_functions[@]}"; do
        if [[ $f != __nextterm_bp_ps1 ]]; then kept+=("$f"); fi
      done
      precmd_functions=(${kept[@]+"${kept[@]}"} __nextterm_bp_ps1)
    }
    precmd_functions=(__nextterm_precmd ${precmd_functions[@]+"${precmd_functions[@]}"} __nextterm_bp_ps1)
    preexec_functions+=(__nextterm_preexec)
  else
    # The DEBUG trap the user's files set (or a plugin of theirs), kept and run after ours.
    __nextterm_trap=$(builtin trap -p DEBUG)
    if [[ -n $__nextterm_trap ]]; then
      builtin eval "__nextterm_words=($__nextterm_trap)"
      __nextterm_user_debug=${__nextterm_words[2]-}
      builtin unset __nextterm_words
    fi
    builtin unset __nextterm_trap
    builtin trap '__nextterm_debug "$_"' DEBUG
    __nextterm_order
  fi
else
  builtin unset __nextterm_nonce
fi
"""#
}
