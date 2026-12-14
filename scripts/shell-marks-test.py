#!/usr/bin/env python3
"""Runs the shipped bash and fish integrations, and zsh's partial-line mark, in a real pty and checks the marks they
emit: the private OSC 6973 marks with the tab's nonce and the standard prompt marks (OSC 133) Copy Output, Select
Output and read_tab's last_command find commands by.

Runs:
- zsh with the shipped .zshenv: the `eol` mark comes before zsh's PROMPT_SP `%` after output with no newline at its end,
  a PROMPT_EOL_MARK of the user's is kept, and an exported one gets no mark (the nonce would reach programs);
- every bash found (/bin/bash, bash 3.2, and later ones: Homebrew's, NT_BASH), started as Next Term starts it
  (BashIntegrationScript.launch), in a home folder of its own: plain, and with a hostile config (nounset, a
  PROMPT_COMMAND and a DEBUG trap of the user's, HISTCONTROL=ignoreboth); with bash-preexec too when NT_BASH_PREEXEC
  names its file;
- fish when one is found (NT_FISH, or on PATH), started with the integration's data folder in XDG_DATA_DIRS.

This script plays Next Term's part: it starts the shells as a tab does and reads the marks.
"""
import base64, os, pty, re, select, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

def literal(path, name):
    src = open(os.path.join(ROOT, path)).read()
    return src.split(name + ' = #"""\n', 1)[1].split('"""#', 1)[0]

ZSHENV = literal("Sources/NextTermCore/ShellIntegration.swift", "zshenvScript")
BASH = literal("Sources/NextTermCore/BashIntegrationScript.swift", "script")
FISH = literal("Sources/NextTermCore/FishIntegrationScript.swift", "script")
NONCE = "0123456789abcdef0123456789abcdef"
SLOW = float(os.environ.get("ZSH_TEST_SLOW", "1"))

failures = []
def check(cond, msg, detail=""):
    print(("PASS " if cond else "FAIL ") + msg + ("" if cond or not detail else " — " + detail))
    if not cond:
        failures.append(msg)

def skip(msg):
    print("SKIP " + msg)

def b64(text):
    return base64.b64encode(text.encode()).decode()

def unb64(field):
    try:
        return base64.b64decode(field).decode()
    except Exception:
        return None

class Shell:
    """A shell in a pty, read as Next Term reads it."""
    def __init__(self, argv, env, cwd, settle=2.0):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(cwd)
            os.execve(argv[0], argv[1:], env)
        self.buf = b""
        self.answered = 0
        self.read_for(settle)

    def read_for(self, seconds):
        end = time.time() + seconds * SLOW
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.02)
            if r:
                try:
                    self.buf += os.read(self.fd, 65536)
                except OSError:
                    return
                # The terminal's answer to a primary device attributes query, as Next Term's terminal gives it: fish 4
                # asks at startup and waits for it.
                asked = self.buf.count(b"\x1b[0c") + self.buf.count(b"\x1b[c")
                while self.answered < asked:
                    os.write(self.fd, b"\x1b[?62;22c")
                    self.answered += 1

    def send(self, data, wait=0.8):
        os.write(self.fd, data.encode() if isinstance(data, str) else data)
        self.read_for(wait)

    def run(self, line, wait=1.0):
        """Types `line` and Return; returns the offset where its output starts in `buf`."""
        start = len(self.buf)
        self.send(line + "\r", wait)
        return start

    def text(self, since=0):
        return self.buf[since:].decode("utf-8", "replace")

    def events(self, since=0):
        """Both kinds of mark, in order: ('nt', nonce, kind, fields) and ('133', action, fields)."""
        out = []
        for m in re.finditer(r"\x1b\](6973|133);(.*?)(?:\x07|\x1b\\)", self.buf[since:].decode("latin1")):
            parts = m.group(2).split(";")
            if m.group(1) == "6973":
                out.append(("nt", parts[0], parts[1] if len(parts) > 1 else "", parts[2:]))
            else:
                out.append(("133", parts[0], parts[1:]))
        return out

    def marks(self, since=0):
        """The private marks as (kind, value), cmd and cwd decoded."""
        out = []
        for e in self.events(since):
            if e[0] != "nt":
                continue
            kind, fields = e[2], e[3]
            if kind in ("cmd", "cwd"):
                value = unb64(fields[0]) if fields else None
            elif kind == "jobs":
                value = fields[0] + ":" + (unb64(fields[1]) if len(fields) > 1 else "")
            else:
                value = ";".join(fields)
            out.append((kind, value))
        return out

    def sequence(self, since=0):
        """Marks as short names in order: cmd, C, end, D, A, B, eol, cwd, jobs."""
        out = []
        for e in self.events(since):
            out.append(e[2] if e[0] == "nt" else e[1])
        return out

    def plain(self, since=0):
        t = self.text(since)
        t = re.sub(r"\x1b\].*?(?:\x07|\x1b\\)", "", t)
        return re.sub(r"\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b[()][0-9A-B]|\x1b[=>]", "", t)

    def close(self):
        try:
            os.write(self.fd, b"\x03exit\r")
            self.read_for(0.8)
            os.kill(self.pid, 9)
        except OSError:
            pass
        try:
            os.waitpid(self.pid, 0)
        except OSError:
            pass

def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("BASH_", "NEXTTERM_", "HIST", "PROMPT_", "PS1", "ENV"))}
    env.update(HOME=home, TERM="xterm-256color", COLORTERM="truecolor", TERM_PROGRAM="NextTerm",
               LANG=os.environ.get("LANG") or "en_US.UTF-8", NEXTTERM_NONCE=NONCE, BASH_SILENCE_DEPRECATION_WARNING="1")
    env.pop("XDG_DATA_DIRS", None)
    return env

# --- zsh: the partial-line mark ---

def zsh_checks(label, rc, expect_eol=True, marker="%"):
    home = tempfile.mkdtemp(prefix="nt-marks-zsh-")
    zdot = os.path.join(home, "integration")
    user = os.path.join(home, "user")
    os.makedirs(zdot)
    os.makedirs(user)
    open(os.path.join(zdot, ".zshenv"), "w").write(ZSHENV)
    open(os.path.join(user, ".zshrc"), "w").write("HISTFILE=$ZDOTDIR/.zsh_history\nPROMPT='%1~ %# '\n" + rc)
    env = base_env(home)
    env.update(ZDOTDIR=zdot, NEXTTERM_USER_ZDOTDIR=user)
    sh = Shell(["/bin/zsh", "-zsh"], env, home)
    start = sh.run("printf 'no newline'")
    seq = sh.sequence(start)
    raw = sh.text(start)
    if expect_eol:
        # eol, then zsh's own mark (inverse `%` by default), then precmd's end: the mark comes before the `%`.
        eol = raw.find(f"\x1b]6973;{NONCE};eol;\x07")
        end = raw.find(f"\x1b]6973;{NONCE};end;0\x07")
        check(seq[:1] == ["cmd"] and "eol" in seq and seq.index("eol") < seq.index("end"),
              f"[zsh {label}] `eol` comes after the command started and before its end mark", str(seq))
        out = raw.find("no newline", raw.find("\x1b]133;C"))
        mark = raw.find(marker, eol)
        check(0 <= out < eol and eol < mark < end, f"[zsh {label}] at the end of the output, before zsh's partial-line mark",
              repr(raw[out:end + 60]))
        sh.run("printf 'with newline\\n'")
        check(sh.plain().count("with newline") >= 2, f"[zsh {label}] output with a newline as before")
    else:
        check("eol" not in seq, f"[zsh {label}] no `eol` mark", str(seq))
    probe = sh.run('print -r -- "EOL=[$PROMPT_EOL_MARK] ENVN=$(env | grep -c 0123456789abcdef)"')
    sh.close()
    shutil.rmtree(home, ignore_errors=True)
    return sh.plain(probe)

shown = zsh_checks("default", "")
check("EOL=[%{" in shown and "%B%S%#%s%b]" in shown and "ENVN=0" in shown,
      "[zsh default] PROMPT_EOL_MARK is zsh's default after the mark, and the nonce reaches no program", shown[-200:])
shown = zsh_checks("own PROMPT_EOL_MARK", "PROMPT_EOL_MARK='<no newline>'\n", marker="<")
check(shown.count("<no newline>") >= 1 and "%B%S" not in shown, "[zsh own PROMPT_EOL_MARK] the user's mark is kept, after ours",
      shown[-200:])
shown = zsh_checks("exported PROMPT_EOL_MARK", "export PROMPT_EOL_MARK='~'\n", expect_eol=False)
check("ENVN=0" in shown and "EOL=[~]" in shown, "[zsh exported PROMPT_EOL_MARK] left as it is: the nonce stays out of the environment",
      shown[-200:])

# --- bash ---

def bash_launch(bash, script):
    """BashIntegrationScript.launch: bash 3.2 (/bin/bash) by --rcfile, a later one in posix mode with ENV."""
    if bash == "/bin/bash":
        return [bash, "bash", "--rcfile", script], {"NEXTTERM_BASH_INJECT": "rcfile"}
    return [bash, "-bash", "--posix"], {"NEXTTERM_BASH_INJECT": "posix", "ENV": script}

def bash_version(bash):
    try:
        return subprocess.run([bash, "-c", "echo $BASH_VERSION"], capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        return ""

HOSTILE = r"""
set -u
HISTCONTROL=ignoreboth
PROMPT_COMMAND='__user_pc=$((${__user_pc:-0} + 1))'
__user_dbg=0
trap '__user_last="$_"; __user_dbg=$((__user_dbg + 1))' DEBUG
"""

def bash_checks(bash, label, profile, extra_env=None):
    version = bash_version(bash)
    tag = f"bash {version.split('(')[0]} {label}"
    home = tempfile.mkdtemp(prefix="nt-marks-bash-")
    script = os.path.join(home, "integration", "next-term.bash")
    os.makedirs(os.path.dirname(script))
    open(script, "w").write(BASH)
    open(os.path.join(home, ".bash_profile"), "w").write("PS1='\\W \\$ '\n__profile=1\n" + profile)
    argv, added = bash_launch(bash, script)
    env = base_env(home)
    env.update(added)
    env.update(extra_env or {})
    sh = Shell(argv, env, home)
    first = sh.marks()
    check(("end", "0") in first and any(k == "cwd" for k, _ in first), f"[{tag}] the first prompt reports in (end, cwd)", str(first))
    check(all(e[1] == NONCE for e in sh.events() if e[0] == "nt"), f"[{tag}] every private mark carries the tab's nonce")
    check("A" in sh.sequence() and "B" in sh.sequence(), f"[{tag}] the prompt is marked (OSC 133 A, then B at PS1's end)",
          str(sh.sequence()))

    start = sh.run("echo hello there")
    seq = sh.sequence(start)
    marks = sh.marks(start)
    check(("cmd", "echo hello there") in marks, f"[{tag}] preexec reports the line", str(marks))
    check(seq[:2] == ["cmd", "C"] and seq.index("end") < seq.index("D") < seq.index("A") and seq[-1] == "B",
          f"[{tag}] cmd, C, then end, D, A, B in order", str(seq))
    raw = sh.text(start)
    c = raw.find("\x1b]133;C")
    check(0 <= c < raw.find("hello there\r\n", c) < raw.find("\x1b]133;D", c), f"[{tag}] the output is between C and D", repr(raw[c:c + 120]))

    start = sh.run("false")
    check(("end", "1") in sh.marks(start) and "\x1b]133;D;1\x07" in sh.text(start), f"[{tag}] `false` ends with status 1",
          str(sh.marks(start)))
    start = sh.run("")
    check("cmd" not in sh.sequence(start) and "C" not in sh.sequence(start), f"[{tag}] an empty line runs no command",
          str(sh.sequence(start)))
    start = sh.run("echo one; echo two")
    check([m for m in sh.marks(start) if m[0] == "cmd"] == [("cmd", "echo one; echo two")], f"[{tag}] a line of two commands is one",
          str(sh.marks(start)))
    start = sh.run("cd /tmp")
    check(("cwd", "/tmp") in sh.marks(start) or ("cwd", "/private/tmp") in sh.marks(start), f"[{tag}] cd reports the folder",
          str(sh.marks(start)))
    start = sh.run("printf 'no newline'")
    check("no newline" in sh.plain(start) and sh.sequence(start)[-1] == "B", f"[{tag}] output with no newline, then the prompt",
          str(sh.sequence(start)))
    start = sh.run("sleep 30 &")
    jobs = [v for k, v in sh.marks(start) if k == "jobs"]
    check(jobs[-1:] == ["1:sleep 30 (running)"], f"[{tag}] a background job is reported", str(jobs))
    sh.run("kill %1", 1.2)
    start = sh.run("true")
    check([v for k, v in sh.marks(start) if k == "jobs"][-1:] == ["0:"], f"[{tag}] and its end", str(sh.marks(start)))

    probe = sh.run('echo "NONCE_ENV=$(env | grep -c NEXTTERM_) ENV=${ENV-unset} POSIX=$(set -o | grep -c "posix.*on") '
                   'HF=${HISTFILE##*/} PROFILE=${__profile-} LOGIN=$(shopt -q login_shell && echo y || echo n)"')
    shown = sh.plain(probe)
    check("NONCE_ENV=0" in shown, f"[{tag}] nothing of Next Term's in the environment of programs", shown[-300:])
    check("ENV=unset" in shown and "POSIX=0" in shown, f"[{tag}] ENV put back and posix mode off", shown[-300:])
    check("HF=.bash_history" in shown and "PROFILE=1" in shown, f"[{tag}] the user's .bash_profile loaded, history in ~/.bash_history",
          shown[-300:])
    if bash != "/bin/bash":
        check("LOGIN=y" in shown, f"[{tag}] a login shell", shown[-300:])
    errors = [l for l in sh.plain().splitlines() if "__nextterm" in l or "next-term.bash" in l]
    sh.close()
    check(not errors, f"[{tag}] no errors from the integration", str(errors[:3]))
    shutil.rmtree(home, ignore_errors=True)
    return sh

def hostile_checks(bash):
    sh = bash_checks(bash, "hostile config", HOSTILE)
    # Its own PROMPT_COMMAND and DEBUG trap still run, and the trap sees $_ as it would have.
    sh2 = None
    home = tempfile.mkdtemp(prefix="nt-marks-bash-")
    script = os.path.join(home, "integration", "next-term.bash")
    os.makedirs(os.path.dirname(script))
    open(script, "w").write(BASH)
    open(os.path.join(home, ".bash_profile"), "w").write("PS1='\\W \\$ '\n" + HOSTILE)
    argv, added = bash_launch(bash, script)
    env = base_env(home)
    env.update(added)
    sh2 = Shell(argv, env, home)
    sh2.run("echo a b lastword")
    probe = sh2.run('echo "PC=$__user_pc DBG=$__user_dbg LAST=$__user_last"')
    shown = sh2.plain(probe)
    m = re.search(r"PC=(\d+) DBG=(\d+) LAST=(\S+)", shown)
    check(m is not None and int(m.group(1)) >= 2 and int(m.group(2)) >= 2, "[bash hostile] the user's PROMPT_COMMAND and DEBUG trap still run",
          shown[-200:])
    check(m is not None and m.group(3) == "lastword", "[bash hostile] the user's trap sees $_ as it would have", shown[-200:])
    start = sh2.run(" echo hidden")
    cmds = [v for k, v in sh2.marks(start) if k == "cmd"]
    check(cmds == [""], "[bash hostile] a line kept out of the history (ignorespace) is sent with no text, never an older line",
          str(cmds))
    sh2.run("echo same")
    start = sh2.run("echo same")
    cmds = [v for k, v in sh2.marks(start) if k == "cmd"]
    check(cmds == [""], "[bash hostile] a repeated line (ignoredups) too", str(cmds))
    sh2.close()
    shutil.rmtree(home, ignore_errors=True)

bashes = []
for candidate in [os.environ.get("NT_BASH", ""), "/bin/bash", "/opt/homebrew/bin/bash", "/usr/local/bin/bash"]:
    if candidate and os.path.exists(candidate) and os.path.realpath(candidate) not in [os.path.realpath(b) for b in bashes]:
        bashes.append(candidate)
for bash in bashes:
    bash_checks(bash, "plain", "")
    hostile_checks(bash)
    if os.environ.get("NT_BASH_PREEXEC"):
        sh = bash_checks(bash, "bash-preexec", f"source {os.environ['NT_BASH_PREEXEC']}\n")
    else:
        skip(f"[{bash}] with bash-preexec: NT_BASH_PREEXEC names no file")
if not any(b != "/bin/bash" for b in bashes):
    skip("bash 4 or later: none here")

# --- fish ---

def fish_checks(fish):
    version = subprocess.run([fish, "--version"], capture_output=True, text=True).stdout.strip()
    tag = version.replace("fish, version ", "fish ")
    home = tempfile.mkdtemp(prefix="nt-marks-fish-")
    data = os.path.join(home, "integration", "fish-data")
    vendor = os.path.join(data, "fish", "vendor_conf.d")
    os.makedirs(vendor)
    open(os.path.join(vendor, "next-term-shell-integration.fish"), "w").write(FISH)
    os.makedirs(os.path.join(home, ".config", "fish"))
    open(os.path.join(home, ".config", "fish", "config.fish"), "w").write("set -g __config 1\nfunction fish_greeting; end\n")
    env = base_env(home)
    env.update(XDG_DATA_DIRS=data + ":/usr/local/share:/usr/share", NEXTTERM_FISH_XDG="-")
    sh = Shell([fish, "-fish"], env, home, settle=3)
    first = sh.marks()
    check(("end", "0") in first and any(k == "cwd" for k, _ in first), f"[{tag}] the first prompt reports in", str(first))
    check("A" in sh.sequence(), f"[{tag}] the prompt is marked (OSC 133 A)", str(sh.sequence()))
    start = sh.run("echo hello there")
    seq = sh.sequence(start)
    check(("cmd", "echo hello there") in sh.marks(start), f"[{tag}] preexec reports the line", str(sh.marks(start)))
    check("C" in seq and seq.index("cmd") < seq.index("eol") < seq.index("end") and seq.index("C") < seq.index("D") < seq.index("A"),
          f"[{tag}] cmd, C, eol, D, then end and A at the prompt", str(seq))
    raw = sh.text(start)
    c = raw.find("\x1b]133;C")
    check(0 <= c < raw.find("hello there\r\n", c) < raw.find("\x1b]133;D", c), f"[{tag}] the output is between C and D", repr(raw[c:c + 120]))
    start = sh.run("false")
    check(("end", "1") in sh.marks(start), f"[{tag}] `false` ends with status 1", str(sh.marks(start)))
    start = sh.run("printf 'no newline'", 1.5)
    raw = sh.text(start)
    eol = raw.find(f"\x1b]6973;{NONCE};eol;\x07")
    out = raw.find("no newline", raw.find("\x1b]133;C"))
    mark = raw.find("⏎")
    check(0 <= out < eol and (mark < 0 or eol < mark), f"[{tag}] `eol` at the end of the output, before fish's ⏎", repr(raw[out:out + 200]))
    start = sh.run("sleep 30 &")
    jobs = [v for k, v in sh.marks(start) if k == "jobs"]
    check(jobs[-1:] == ["1:sleep 30 (running)"], f"[{tag}] a background job is reported", str(jobs))
    sh.run("kill %1", 1.2)
    start = sh.run("true")
    check([v for k, v in sh.marks(start) if k == "jobs"][-1:] == ["0:"], f"[{tag}] and its end", str(sh.marks(start)))
    probe = sh.run('echo "NONCE_ENV="(env | grep -c NEXTTERM_)" XDG="(set -q XDG_DATA_DIRS; and echo set; or echo unset)" CONFIG=$__config"')
    shown = sh.plain(probe)
    check("NONCE_ENV=0" in shown and "XDG=unset" in shown, f"[{tag}] XDG_DATA_DIRS put back, nothing of Next Term's in the environment",
          shown[-300:])
    check("CONFIG=1" in shown, f"[{tag}] the user's config.fish loaded", shown[-300:])
    errors = [l for l in sh.plain().splitlines() if "__nextterm" in l or "next-term-shell-integration" in l]
    check(not errors, f"[{tag}] no errors from the integration", str(errors[:3]))
    sh.close()
    shutil.rmtree(home, ignore_errors=True)

fishes = [f for f in os.environ.get("NT_FISH", "").split(":") if f and os.path.exists(f)]
if not fishes and shutil.which("fish"):
    fishes = [shutil.which("fish")]
for fish in fishes:
    fish_checks(fish)
if not fishes:
    skip("fish: none here (NT_FISH names fish binaries, separated by colons)")

print(f"\n{len(failures)} failure(s)" if failures else "\nall passed")
sys.exit(1 if failures else 0)
