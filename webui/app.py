"""
Small dashboard for the claude-dev container.

- Talks to supervisord's XML-RPC interface to list every `claude-<repo>`
  program and its live status, and to start/stop/restart them.
- Tails each program's log file looking for the Remote Control session
  URL that `claude remote-control` prints on startup.
- Renders a QR code for that URL server-side (Claude Code doesn't draw
  an ASCII QR code in a headless/non-TTY terminal, so we make our own
  from the same URL it prints).
- Lists and manages the tmux sessions behind the browser terminal
  (:7681) -- creating, renaming, and closing them here works the same as
  doing it from a shell; opening one in the browser attaches to whatever's
  already running, same as reconnecting to one you started there.
- Each `claude-<repo>` program is a Remote Control *server* hosting any
  number of sessions (up to CLAUDE_CAPACITY). Session status isn't read
  here; the Claude app shows it.
- "Removing" a repo stops its server and adds it to
  workspace/.devtools/removed-repos.txt so gen-supervisor-repos.sh skips
  it from then on -- the repo folder itself is never touched. This process
  runs as 'dev' with no sudo rights beyond apt-get/apt (see Dockerfile),
  so applying that change goes through gen-supervisor-repos.sh (needs no
  root -- it only touches dev-owned paths) plus supervisord's XML-RPC
  reloadConfig/removeProcessGroup, the RPC equivalent of `supervisorctl
  reread && update`.
- "Check for updates" / "Update & restart" run scripts/update-self.sh, which
  fast-forwards the /opt/app checkout this very process is running from and
  then (for the restart) shuts supervisord down so Docker's restart policy
  brings the whole container back on the new code.
- /files (files.py) is a file manager + text editor for /workspace: upload,
  download, create, rename, delete, edit.
- Requires the same WEB_TOKEN as the browser terminal (HTTP Basic Auth,
  username 'dev') whenever one is set -- this page can start/stop repo
  sessions and manage terminal sessions, not just view them, so it needs
  the same gate the terminal already has. Matches the terminal's own
  opt-out: if WEB_TOKEN is unset, this stays unauthenticated too, same as
  today. (entrypoint.sh normalizes the deprecated TTYD_TOKEN name into
  WEB_TOKEN before this process ever starts, so only the new name needs
  to be checked here.)
"""

import hmac
import io
import os
import re
import secrets
import subprocess
import threading
import time
import xmlrpc.client
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import addrepo
import files
import qrcode
import term
from flask import Flask, Response, abort, jsonify, redirect, render_template, request, url_for

app = Flask(__name__)
# Uploads through the file manager (/files); raise if you move bigger things.
app.config["MAX_CONTENT_LENGTH"] = 2 * 1024**3
app.register_blueprint(files.bp)
app.register_blueprint(addrepo.bp)
term.init(app)


@app.before_request
def require_auth():
    token = os.environ.get("WEB_TOKEN")
    if not token:
        return None
    auth = request.authorization
    if not auth or auth.username != "dev" or not hmac.compare_digest(auth.password or "", token):
        return Response(
            "Authentication required.",
            401,
            {"WWW-Authenticate": 'Basic realm="claude-dev dashboard"'},
        )
    return None

SUPERVISOR_RPC = "http://127.0.0.1:9001/RPC2"
LOG_DIR = Path("/var/log/claude-sessions")
WORKSPACE = Path("/workspace")
SCRIPTS_DIR = Path("/opt/scripts")
APP_DIR = Path("/opt/app")
UPDATE_SCRIPT = SCRIPTS_DIR / "update-self.sh"
AGENT_CONFIG_DIR = Path("/agent-config")
AGENT_CONFIG_KINDS = ("skills", "rules", "agents", "commands")
AGENT_CONFIG_SCRIPT = SCRIPTS_DIR / "sync-agent-config.sh"
# update-self.sh --check exits with this when origin has newer commits.
UPDATE_AVAILABLE_EXIT = 10
TRUSTED_OWNERS_FILE = WORKSPACE / ".devtools" / "trusted-owners.txt"
OWNER_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,38}$")
REMOVED_REPOS_FILE = WORKSPACE / ".devtools" / "removed-repos.txt"
# Optional egress filter (scripts/setup-egress.sh): status file written at
# container start, the allowlist the proxy re-reads on change, and the
# proxy's log, where blocked requests show up as "DENY host:port".
EGRESS_STATUS_FILE = Path("/run/egress-status")
EGRESS_ALLOWLIST_FILE = WORKSPACE / ".devtools" / "egress-allowlist.txt"
EGRESS_LOG_FILE = LOG_DIR / "egress.log"
EGRESS_ENTRY_RE = re.compile(r"^(\*\.)?[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$")

# claude remote-control prints a claude.ai/code session link on startup
URL_RE = re.compile(r"https://claude\.ai/code/\S+")

# Output meaning the server is waiting on an answer it can't get without a
# terminal (see scripts/approve-repo.sh).
APPROVAL_MARKERS = ("Workspace not trusted", "Enable Remote Control?")

# tmux session names double as a `-t` target, where ':' and '.' are
# session:window.pane separators -- keep names unambiguous. Matches the
# same restriction terminal-attach.sh applies on the ttyd side.
SESSION_NAME_RE = re.compile(r"^[A-Za-z0-9_-]+$")


def get_supervisor_processes():
    try:
        server = xmlrpc.client.ServerProxy(SUPERVISOR_RPC)
        return server.supervisor.getAllProcessInfo()
    except Exception:  # noqa: BLE001 -- any RPC failure should just show an empty list
        return []


def supervisor_call(method: str, *args) -> bool:
    """Best-effort start/stop/restart -- the dashboard just re-polls real
    status afterwards, so a fault (already stopped, already running) isn't
    worth surfacing as an error."""
    try:
        server = xmlrpc.client.ServerProxy(SUPERVISOR_RPC)
        getattr(server.supervisor, method)(*args)
        return True
    except Exception:  # noqa: BLE001 -- see docstring
        return False


def mark_repo_removed(repo: str) -> None:
    """Add repo to removed-repos.txt (deduplicated) so
    gen-supervisor-repos.sh skips it on every future run -- durable across
    rescan-repos and container restarts, unlike just deleting its conf
    file once. The repo's folder is never touched; edit the file directly
    to bring one back."""
    REMOVED_REPOS_FILE.parent.mkdir(parents=True, exist_ok=True)
    existing = set()
    if REMOVED_REPOS_FILE.exists():
        existing = {line.strip() for line in REMOVED_REPOS_FILE.read_text().splitlines() if line.strip()}
    existing.add(repo)
    REMOVED_REPOS_FILE.write_text("".join(f"{name}\n" for name in sorted(existing)))


def refresh_repo_programs() -> None:
    """Regenerate claude-<repo> supervisor programs to match current
    /workspace contents and removed-repos.txt, then tell supervisord to
    pick up the change. 'dev' has no sudo rights to run supervisorctl
    itself (only apt-get/apt -- see Dockerfile), so this uses the XML-RPC
    equivalent of `supervisorctl reread && update` instead."""
    subprocess.run(["bash", str(SCRIPTS_DIR / "gen-supervisor-repos.sh")], check=False)
    try:
        server = xmlrpc.client.ServerProxy(SUPERVISOR_RPC)
        added, _changed, removed = server.supervisor.reloadConfig()[0]
        for group in removed:
            try:
                server.supervisor.stopProcessGroup(group)
            except xmlrpc.client.Fault:
                pass
            server.supervisor.removeProcessGroup(group)
        for group in added:
            server.supervisor.addProcessGroup(group)
    except Exception:  # noqa: BLE001, S110 -- best-effort; the page re-polls real status anyway
        pass


def find_session_url(repo: str) -> str | None:
    log_file = LOG_DIR / f"{repo}.log"
    if not log_file.exists():
        return None
    try:
        # session URL is printed once near startup; scan from the end
        # backwards is unnecessary for a small log, just read whole file
        text = log_file.read_text(errors="ignore")
    except OSError:
        return None
    matches = URL_RE.findall(text)
    return matches[-1] if matches else None


def needs_approval(repo: str) -> bool:
    """True if the server's latest output is an unanswered trust or consent
    prompt, i.e. one printed after the last session URL."""
    try:
        text = (LOG_DIR / f"{repo}.log").read_text(errors="ignore")
    except OSError:
        return False
    blocked_at = max(text.rfind(marker) for marker in APPROVAL_MARKERS)
    urls = list(URL_RE.finditer(text))
    return blocked_at > (urls[-1].start() if urls else -1)


def count_worktrees(repo: str) -> int | None:
    """Worktrees besides the main checkout, or None if git can't say."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(WORKSPACE / repo), "worktree", "list", "--porcelain"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    total = sum(line.startswith("worktree ") for line in proc.stdout.splitlines())
    return max(total - 1, 0)


def egress_status() -> str | None:
    """'enforced', 'proxy-only', or None when the filter is off."""
    try:
        return EGRESS_STATUS_FILE.read_text().strip() or None
    except OSError:
        return None


def read_egress_allowlist() -> list[str]:
    try:
        lines = EGRESS_ALLOWLIST_FILE.read_text(errors="ignore").splitlines()
    except OSError:
        return []
    entries = (line.split("#", 1)[0].strip().lower() for line in lines)
    return [entry for entry in entries if entry]


def recent_egress_denials(limit: int = 10) -> list[str]:
    """Distinct hosts most recently blocked by the proxy that aren't
    allowlisted now, newest first."""
    try:
        lines = EGRESS_LOG_FILE.read_text(errors="ignore").splitlines()[-500:]
    except OSError:
        return []
    allowed = set(read_egress_allowlist())
    seen: list[str] = []
    for line in reversed(lines):
        if not line.startswith("DENY "):
            continue
        host = line[5:].rsplit(":", 1)[0].strip().lower()
        if host and host not in allowed and host not in seen:
            seen.append(host)
        if len(seen) >= limit:
            break
    return seen


def egress_edit(entry: str, add: bool) -> None:
    entry = entry.strip().lower()
    if not EGRESS_ENTRY_RE.match(entry):
        return
    try:
        lines = EGRESS_ALLOWLIST_FILE.read_text(errors="ignore").splitlines()
    except OSError:
        lines = []
    if add:
        if entry not in read_egress_allowlist():
            lines.append(entry)
    else:
        lines = [ln for ln in lines if ln.split("#", 1)[0].strip().lower() != entry]
    EGRESS_ALLOWLIST_FILE.parent.mkdir(parents=True, exist_ok=True)
    EGRESS_ALLOWLIST_FILE.write_text("".join(f"{ln}\n" for ln in lines))


def environment_info() -> str:
    """Output of environment-info.sh (also what Claude gets at session
    start), for the dashboard's Environment panel."""
    try:
        proc = subprocess.run(
            ["bash", str(SCRIPTS_DIR / "environment-info.sh")],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return "(environment info unavailable)"
    return proc.stdout.strip()


def running_version() -> str | None:
    """'<short sha> <subject>' of the checked-out commit this dashboard is
    running from, or None if /opt/app isn't a git checkout (older image)."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(APP_DIR), "log", "-1", "--format=%h %s"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout.strip() or None


def agent_config_status() -> dict | None:
    """What's in the agent-config folder: entry counts per kind and, if it's
    a git repo, the checked-out commit. None when the folder isn't mounted
    (an older compose file)."""
    if not AGENT_CONFIG_DIR.is_dir():
        return None
    counts = {}
    for kind in AGENT_CONFIG_KINDS:
        folder = AGENT_CONFIG_DIR / kind
        try:
            counts[kind] = sum(
                1
                for p in folder.iterdir()
                if not p.name.startswith(".") and (kind != "skills" or p.is_dir())
            )
        except OSError:
            counts[kind] = 0
    version = None
    try:
        proc = subprocess.run(
            ["git", "-C", str(AGENT_CONFIG_DIR), "log", "-1", "--format=%h %s"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if proc.returncode == 0:
            version = proc.stdout.strip() or None
    except (OSError, subprocess.TimeoutExpired):
        pass
    return {"counts": counts, "total": sum(counts.values()), "version": version}


def run_update_script(*args: str, script: Path = UPDATE_SCRIPT) -> tuple[int, str]:
    """Run update-self.sh (or another maintenance script), returning (exit
    code, combined output). A hang or a missing script is reported as a
    failure instead of raising."""
    try:
        proc = subprocess.run(
            ["bash", str(script), *args],
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, f"Could not run the update script: {exc}"
    return proc.returncode, (proc.stdout + proc.stderr).strip()


def list_workspace_repos() -> list[str]:
    if not WORKSPACE.is_dir():
        return []
    return sorted(
        p.name
        for p in WORKSPACE.iterdir()
        if p.is_dir() and p.name != ".devtools" and (p / ".git").is_dir()
    )


def git_summary(repo: str) -> dict | None:
    """Branch and number of changed paths for a repo's main checkout."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(WORKSPACE / repo), "status", "--porcelain=v2", "--branch"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    branch, changed = "", 0
    for line in proc.stdout.splitlines():
        if line.startswith("# branch.head "):
            branch = line[len("# branch.head "):]
        elif not line.startswith("#"):
            changed += 1
    return {"branch": branch, "changed": changed}


_update_state: dict = {
    "checked": 0.0, "available": False, "running": False, "current": "", "latest": "", "changes": [],
}


def parse_update_output(output: str) -> dict:
    """Pull the running and latest commit ids and the pending commit list out
    of update-self.sh --check output ('Update available: abc1234 -> def5678')."""
    m = re.search(r"Update available: (\w+) -> (\w+)", output)
    if not m:
        return {"current": "", "latest": "", "changes": []}
    changes = [ln.strip() for ln in output.splitlines() if re.match(r"^  [0-9a-f]{7,} ", ln)]
    return {"current": m.group(1), "latest": m.group(2), "changes": changes}


def update_available() -> bool:
    """Whether origin has newer commits, from a cached check (at most hourly,
    run in the background: update-self.sh --check talks to GitHub)."""
    if time.time() - _update_state["checked"] > 3600 and not _update_state["running"]:
        _update_state["running"] = True

        def check() -> None:
            code, out = run_update_script("--check")
            _update_state["available"] = code == UPDATE_AVAILABLE_EXIT
            _update_state.update(parse_update_output(out))
            _update_state["checked"] = time.time()
            _update_state["running"] = False

        threading.Thread(target=check, daemon=True).start()
    return _update_state["available"]


def blocked_items(sessions: list[dict]) -> list[dict]:
    """Things currently stopping work, each with its one-tap fix."""
    items = [{"kind": "trust", "repo": s["repo"]} for s in sessions if s["needs_approval"]]
    if egress_status():
        items += [{"kind": "host", "host": h} for h in recent_egress_denials(5)]
    if update_available():
        items.append({"kind": "update", **{k: _update_state[k] for k in ("current", "latest", "changes")}})
    return items


def list_tmux_sessions() -> list[dict]:
    try:
        proc = subprocess.run(
            ["tmux", "list-sessions", "-F", "#{session_name}\t#{session_windows}\t#{session_attached}"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return []
    if proc.returncode != 0:
        return []  # no tmux server running yet == no sessions
    sessions = []
    for line in proc.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) != 3:
            continue
        name, windows, attached = parts
        sessions.append({"name": name, "windows": windows, "attached": attached == "1"})
    sessions.sort(key=lambda s: s["name"])
    return sessions


def resolve_session_folder(raw: str) -> str:
    """Folder a new tmux session should start in. Not a security boundary
    (this is already a full 'dev' shell), just guards against a typo'd
    path silently landing somewhere confusing -- falls back to /workspace
    itself if the input is empty, escapes /workspace, or doesn't exist."""
    raw = (raw or "").strip().lstrip("/")
    candidate = (WORKSPACE / raw) if raw else WORKSPACE
    try:
        candidate = candidate.resolve()
        candidate.relative_to(WORKSPACE.resolve())
    except (OSError, ValueError):
        return str(WORKSPACE)
    return str(candidate) if candidate.is_dir() else str(WORKSPACE)


def dashboard_context() -> dict:
    sessions = []
    terminal_server = None
    for proc in get_supervisor_processes():
        name = proc.get("name", "")
        if not name.startswith("claude-"):
            continue
        repo = name[len("claude-"):]
        # claude-terminal is ttyd itself, not a repo server
        # ('terminal' is reserved in gen-supervisor-repos.sh).
        if repo == "terminal":
            terminal_server = proc.get("statename", "UNKNOWN")
            continue
        url = find_session_url(repo)
        sessions.append(
            {
                "repo": repo,
                "status": proc.get("statename", "UNKNOWN"),
                "url": url,
                "has_qr": url is not None,
                "needs_approval": needs_approval(repo),
                "worktrees": count_worktrees(repo),
                "git": git_summary(repo),
            }
        )
    sessions.sort(key=lambda s: s["repo"])
    terminal_enabled = bool(os.environ.get("WEB_TOKEN"))
    return {
        "sessions": sessions,
        "terminal_server": terminal_server,
        "terminal_enabled": terminal_enabled,
        "terminal_sessions": list_tmux_sessions() if terminal_enabled else [],
        "repo_names": list_workspace_repos(),
        "environment": environment_info(),
        "egress": egress_status(),
        "egress_allowlist": read_egress_allowlist(),
        "egress_denied": recent_egress_denials(),
        "version": running_version(),
        "agent_config": agent_config_status(),
        "pending_adds": addrepo.pending_list(),
        "trusted_owners": trusted_owners(),
        "update_info": {"latest": _update_state["latest"] if _update_state["available"] else ""},
        "blocked": blocked_items(sessions),
    }


@app.route("/")
def index():
    """The single-page shell: tabs, rail, and the dashboard as its first tab.
    Terminals, files and editors open as further tabs (static/shell.js)."""
    return render_template("shell.html", **dashboard_context())


@app.route("/dashboard")
def dashboard_fragment():
    """Just the dashboard tab's content, for the shell's 15s refresh."""
    return render_template("dashboard.html", **dashboard_context())


@app.route("/api/shell")
def shell_state():
    """Navigation rail data: terminal sessions and repos to open as tabs."""
    enabled = bool(os.environ.get("WEB_TOKEN"))
    return jsonify(
        terminal_enabled=enabled,
        terminals=[t["name"] for t in list_tmux_sessions()] if enabled else [],
        repos=list_workspace_repos(),
    )


@app.route("/qr/<repo>.png")
def qr_code(repo: str):
    url = find_session_url(repo)
    if not url:
        return Response(status=404)
    img = qrcode.make(url, box_size=8, border=2)
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    buf.seek(0)
    return Response(buf.read(), mimetype="image/png")


@app.route("/session/<repo>/<action>", methods=["POST"])
def control_session(repo: str, action: str):
    name = f"claude-{repo}"
    if action == "stop":
        supervisor_call("stopProcess", name)
    elif action == "start":
        supervisor_call("startProcess", name)
    elif action == "restart":
        supervisor_call("stopProcess", name)
        supervisor_call("startProcess", name)
    return redirect(url_for("index"))


@app.route("/session/<repo>/remove", methods=["POST"])
def remove_session(repo: str):
    # Only ever act on a name that's actually a workspace repo right now --
    # keeps this from being pointed at an arbitrary string.
    if repo in list_workspace_repos():
        supervisor_call("stopProcess", f"claude-{repo}")
        mark_repo_removed(repo)
        refresh_repo_programs()
    return redirect(url_for("index"))


def trusted_owners() -> list[str]:
    try:
        lines = TRUSTED_OWNERS_FILE.read_text().splitlines()
    except OSError:
        return []
    return sorted({ln.strip().lower() for ln in lines if ln.strip()})


@app.route("/settings/owners/<action>", methods=["POST"])
def owners_edit(action: str):
    same_origin_or_abort()
    owner = request.form.get("owner", "").strip().lower()
    if action in ("add", "remove") and OWNER_RE.match(owner):
        keep = [o for o in trusted_owners() if o != owner]
        if action == "add":
            keep.append(owner)
        TRUSTED_OWNERS_FILE.parent.mkdir(parents=True, exist_ok=True)
        TRUSTED_OWNERS_FILE.write_text("".join(f"{o}\n" for o in sorted(keep)))
    return redirect(url_for("index"))


# --- Idle reaper -------------------------------------------------------
# In on-demand mode a repo's Claude server is stopped after it has been
# quiet for IDLE_STOP_MINUTES. Best-effort heuristic, biased towards NOT
# stopping: a server counts as active if its log was written to recently,
# or if its process tree (server plus everything under it, read from /proc)
# used any CPU since the last check. Unverified against real Claude Code.
IDLE_STOP_MINUTES = int(os.environ.get("IDLE_STOP_MINUTES", "30") or 0)
REPO_SERVERS = os.environ.get("REPO_SERVERS", "ondemand")
_last_active: dict[str, float] = {}
_last_ticks: dict[str, int] = {}


def tree_cpu_ticks(root_pid: int) -> int | None:
    """Summed utime+stime of root_pid and all its descendants, or None if
    /proc can't be read."""
    kids: dict[int, list[int]] = {}
    ticks: dict[int, int] = {}
    try:
        entries = os.listdir("/proc")
    except OSError:
        return None
    for ent in entries:
        if not ent.isdigit():
            continue
        try:
            raw = Path(f"/proc/{ent}/stat").read_text()
        except OSError:
            continue
        # comm may contain spaces/parens: split after the last ')'
        rest = raw[raw.rindex(")") + 2:].split()
        pid, ppid = int(ent), int(rest[1])
        kids.setdefault(ppid, []).append(pid)
        ticks[pid] = int(rest[11]) + int(rest[12])
    total, stack = 0, [root_pid]
    while stack:
        pid = stack.pop()
        total += ticks.get(pid, 0)
        stack.extend(kids.get(pid, []))
    return total


def reap_idle_once(now: float | None = None) -> list[str]:
    """One pass of the idle check; returns the repos stopped."""
    now = time.time() if now is None else now
    stopped: list[str] = []
    live = set()
    for proc in get_supervisor_processes():
        name = proc.get("name", "")
        repo = name[len("claude-"):]
        if not name.startswith("claude-") or repo == "terminal":
            continue
        if proc.get("statename") != "RUNNING":
            continue
        live.add(repo)
        ticks = tree_cpu_ticks(int(proc.get("pid") or 0))
        try:
            log_age = now - (LOG_DIR / f"{repo}.log").stat().st_mtime
        except OSError:
            log_age = 0.0
        started = float(proc.get("start") or now)
        active = (
            ticks is None  # can't tell: don't stop
            or ticks != _last_ticks.get(repo, ticks)
            or log_age < 60
        )
        if ticks is not None:
            _last_ticks[repo] = ticks
        if active or repo not in _last_active:
            _last_active[repo] = max(_last_active.get(repo, 0), now if active else started)
        if now - _last_active[repo] >= IDLE_STOP_MINUTES * 60:
            supervisor_call("stopProcess", name)
            stopped.append(repo)
            _last_active.pop(repo, None)
    for gone in set(_last_active) - live:
        _last_active.pop(gone, None)
        _last_ticks.pop(gone, None)
    return stopped


def _reaper_loop() -> None:
    while True:
        time.sleep(60)
        try:
            reap_idle_once()
        except Exception:  # noqa: BLE001, S110 -- the reaper must never die
            pass


def start_reaper() -> None:
    if REPO_SERVERS == "ondemand" and IDLE_STOP_MINUTES > 0:
        threading.Thread(target=_reaper_loop, daemon=True).start()



def same_origin_or_abort() -> None:
    origin = request.headers.get("Origin")
    if origin and origin.split("://", 1)[-1] != request.host:
        abort(403)


def pull_repo(repo: str) -> tuple[bool, str]:
    try:
        proc = subprocess.run(
            ["git", "-C", str(WORKSPACE / repo), "pull", "--ff-only"],
            capture_output=True,
            text=True,
            timeout=90,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False, "timed out"
    lines = (proc.stdout + proc.stderr).strip().splitlines()
    return proc.returncode == 0, (lines[-1] if lines else "")


@app.route("/repos/bulk", methods=["POST"])
def repos_bulk():
    """Start/stop/restart/pull/remove several repos in one go."""
    same_origin_or_abort()
    data = request.get_json(silent=True) or {}
    action = data.get("action")
    known = set(list_workspace_repos())
    names = [n for n in data.get("names", []) if isinstance(n, str) and n in known]
    if action not in ("start", "stop", "restart", "pull", "remove") or not names:
        return jsonify(error="Pick an action and at least one repo."), 400

    def one(name: str) -> tuple[str, bool, str]:
        if action == "pull":
            ok, msg = pull_repo(name)
        elif action == "restart":
            supervisor_call("stopProcess", f"claude-{name}")
            ok, msg = supervisor_call("startProcess", f"claude-{name}"), ""
        elif action == "remove":
            supervisor_call("stopProcess", f"claude-{name}")
            mark_repo_removed(name)
            ok, msg = True, ""
        else:
            # A start/stop of something already in that state isn't a failure.
            supervisor_call("startProcess" if action == "start" else "stopProcess", f"claude-{name}")
            ok, msg = True, ""
        return name, ok, msg

    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(one, names))
    if action == "remove":
        refresh_repo_programs()
    return jsonify(
        action=action,
        results=[{"name": n, "ok": ok, "message": m} for n, ok, m in results],
    )


@app.route("/repos/<name>/trust", methods=["POST"])
def repo_trust(name: str):
    """One-tap fix for 'Needs approval': pre-answer the folder-trust prompt and
    restart that repo's server."""
    same_origin_or_abort()
    if name not in list_workspace_repos():
        return jsonify(error="Unknown repo."), 404
    code, output = run_update_script(name, script=SCRIPTS_DIR / "trust-repo.sh")
    if code != 0:
        return jsonify(error=output or "Could not trust that repo."), 500
    supervisor_call("stopProcess", f"claude-{name}")
    supervisor_call("startProcess", f"claude-{name}")
    return jsonify(ok=True)


@app.route("/terminal/new", methods=["POST"])
def new_terminal():
    name = re.sub(r"[^A-Za-z0-9_-]", "", request.form.get("name", ""))
    if not name:
        name = f"session-{secrets.token_hex(3)}"
    folder = resolve_session_folder(request.form.get("folder", ""))
    subprocess.run(["tmux", "new-session", "-d", "-s", name, "-c", folder], check=False)
    return redirect(url_for("index"))


@app.route("/terminal/<name>/rename", methods=["POST"])
def rename_terminal(name: str):
    new_name = re.sub(r"[^A-Za-z0-9_-]", "", request.form.get("new_name", ""))
    if SESSION_NAME_RE.match(name) and new_name and SESSION_NAME_RE.match(new_name):
        subprocess.run(["tmux", "rename-session", "-t", name, new_name], check=False)
    return redirect(url_for("index"))


@app.route("/terminal/<name>/close", methods=["POST"])
def close_terminal(name: str):
    if SESSION_NAME_RE.match(name):
        subprocess.run(["tmux", "kill-session", "-t", name], check=False)
    return redirect(url_for("index"))


@app.route("/egress/<action>", methods=["POST"])
def egress_change(action: str):
    if egress_status() and action in ("add", "remove"):
        egress_edit(request.form.get("host", ""), add=action == "add")
    return redirect(url_for("index"))


@app.route("/update/check", methods=["POST"])
def update_check():
    code, output = run_update_script("--check")
    return render_template(
        "update.html",
        mode="check",
        output=output,
        available=code == UPDATE_AVAILABLE_EXIT,
        failed=code not in (0, UPDATE_AVAILABLE_EXIT),
        version=running_version(),
    )


@app.route("/update/apply", methods=["POST"])
def update_apply():
    # On success the script has already scheduled the restart (a few seconds
    # out, so this response gets back first); on failure it hasn't.
    code, output = run_update_script("--restart")
    return render_template(
        "update.html",
        mode="apply",
        output=output,
        available=False,
        failed=code != 0,
        version=running_version(),
    )


@app.route("/agent-config/sync", methods=["POST"])
def agent_config_sync():
    code, output = run_update_script(script=AGENT_CONFIG_SCRIPT)
    return render_template(
        "update.html",
        mode="sync",
        output=output,
        available=False,
        failed=code != 0,
        version=running_version(),
    )


if __name__ == "__main__":
    # threaded=True so a slow supervisor/tmux call from one tab doesn't
    # block the read-only "/" polling every other open tab is doing.
    start_reaper()
    app.run(host="0.0.0.0", port=8080, threaded=True)
