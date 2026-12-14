import Foundation

/// The fish integration (see ShellIntegration), written as `fish/vendor_conf.d/next-term-shell-integration.fish` in a
/// data folder of its own (ShellIntegration.fishDataDirectory). A local fish tab starts with that folder first in
/// `XDG_DATA_DIRS`, the place fish itself offers for this: at startup it sources the `vendor_conf.d` files of every folder
/// there. None of the user's files is edited, and the script puts `XDG_DATA_DIRS` back as it was before anything else.
///
/// fish 4 and later write the standard prompt marks (OSC 133 A, B, C, D) themselves; fish 3, or a fish with them turned
/// off (`no-mark-prompt`), gets A, C and D from here. Either way the script sends Next Term's private marks with the tab's
/// nonce: `cmd` from fish_preexec; `eol` from fish_postexec, before fish draws its `⏎` after output with no newline at
/// its end; `end`, `cwd` and `jobs` at each prompt.
///
/// It is one raw literal: scripts/shell-marks-test.py reads it from here and runs it in a real fish when there is one.
public enum FishIntegrationScript {
    /// `XDG_DATA_DIRS` as the user had it: `=` and its value, or `-` where it was not set.
    public static let userDataDirsVariable = "NEXTTERM_FISH_XDG"

    /// What a fish tab adds to its environment so fish finds the integration in `dataDirectory`.
    public static func environment(dataDirectory: String, environment: [String: String]) -> [String: String] {
        let user = environment["XDG_DATA_DIRS"]
        // Unset, fish reads /usr/local/share and /usr/share: kept after ours.
        return ["XDG_DATA_DIRS": dataDirectory + ":" + (user ?? "/usr/local/share:/usr/share"),
                userDataDirsVariable: user.map { "=" + $0 } ?? "-"]
    }

    public static let script = #"""
# Next Term shell integration for fish.
# Next Term starts fish with this file's data folder first in XDG_DATA_DIRS, and fish sources the vendor_conf.d files
# of every folder there. XDG_DATA_DIRS goes back as it was first, so the programs fish runs never see ours.
if set -q NEXTTERM_FISH_XDG
    if test "$NEXTTERM_FISH_XDG" = -
        set -e XDG_DATA_DIRS
    else
        set -gx XDG_DATA_DIRS (string replace -r '^=' '' -- "$NEXTTERM_FISH_XDG")
    end
    set -e NEXTTERM_FISH_XDG
end
# The tab's nonce out of the environment, so nothing fish starts can see it. It lives in an unexported variable:
# nothing a program prints can pass for these marks.
set -g __nextterm_nonce "$NEXTTERM_NONCE"
set -e NEXTTERM_NONCE

if status is-interactive; and test -n "$__nextterm_nonce"; and not set -q __nextterm_hooked
    set -g __nextterm_hooked 1
    set -g __nextterm_ret 0
    # The standard prompt marks: fish 4 and later write them, unless turned off (no-mark-prompt); fish 3 writes none.
    set -g __nextterm_osc133 0
    status test-feature mark-prompt 2>/dev/null
    switch $status
        case 1
            set __nextterm_osc133 1
        case 2
            string match -qr '^[0-3]\.' -- $version; and set __nextterm_osc133 1
    end

    function __nextterm_b64
        printf '%s' "$argv[1]" | command base64 | command tr -d '\n'
    end

    # A command starts: its line, then the standard mark where its output starts.
    function __nextterm_preexec --on-event fish_preexec
        set -l line (__nextterm_b64 "$argv[1]")
        printf '\e]6973;%s;cmd;%s\a' $__nextterm_nonce "$line"
        test $__nextterm_osc133 = 1; and printf '\e]133;C\a'
    end

    # It ended: its status, kept for the prompt, and where its output ended, before fish draws its ⏎ after output with
    # no newline at its end.
    function __nextterm_postexec --on-event fish_postexec
        set -g __nextterm_ret $status
        printf '\e]6973;%s;eol;\a' $__nextterm_nonce
        test $__nextterm_osc133 = 1; and printf '\e]133;D;%s\a' $__nextterm_ret
    end

    # Jobs left behind (Ctrl-Z, `&`), so closing the tab can warn before they are killed. `jobs` prints a tab-separated
    # table whose last two columns are the state and the command (job, group, and on some systems CPU, before them).
    function __nextterm_jobs
        set -l summary
        for line in (jobs 2>/dev/null)
            set -l fields (string split \t -- $line)
            test (count $fields) -ge 4; or continue
            set -l command (string replace -r ' &$' '' -- $fields[-1])
            switch $fields[-2]
                case running
                    set -a summary "$command (running)"
                case stopped
                    set -a summary "$command (suspended)"
            end
        end
        set -l list (__nextterm_b64 (string join \n -- $summary))
        printf '\e]6973;%s;jobs;%s;%s\a' $__nextterm_nonce (count $summary) "$list"
    end

    # At each prompt: the last command's status, the folder and the jobs, then the mark where a prompt starts.
    function __nextterm_prompt --on-event fish_prompt
        printf '\e]6973;%s;end;%s\a' $__nextterm_nonce $__nextterm_ret
        set -l dir (__nextterm_b64 "$PWD")
        printf '\e]6973;%s;cwd;%s\a' $__nextterm_nonce "$dir"
        __nextterm_jobs
        test $__nextterm_osc133 = 1; and printf '\e]133;A;cl=line\a'
    end
else
    set -e __nextterm_nonce
end
"""#
}
