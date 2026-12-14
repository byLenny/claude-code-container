"""
"Add by link": paste a GitHub repo or org link in the dashboard.

- A repo link (or several) is cloned in the background by scripts/add-repo.sh,
  the same command a Claude session uses when it needs another repo.
- An org/user link returns that owner's repos for a pick-list; picking some
  clones those. (Needs gh authenticated, i.e. GH_TOKEN.)
- Clones run a few at a time; progress and failures are kept in memory and
  shown on the dashboard until dismissed (or, once done, until they show up
  as repos).

Owners of pasted links are marked trusted (add-repo --trust-owner), which is
what lets their repos start without the folder-trust prompt.
"""

import json
import re
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from flask import Blueprint, abort, jsonify, request

WORKSPACE = Path("/workspace")
SCRIPT = Path("/opt/scripts/add-repo.sh")
MAX_PARALLEL = 3
MAX_PER_REQUEST = 200

OWNER_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$")
REPO_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$")

bp = Blueprint("addrepo", __name__, url_prefix="/repos")
_pool = ThreadPoolExecutor(max_workers=MAX_PARALLEL)
_lock = threading.Lock()
_jobs: dict[str, dict] = {}  # target name -> {slug, state, message, finished}


@bp.before_request
def same_origin_only():
    origin = request.headers.get("Origin")
    if request.method != "GET" and origin and origin.split("://", 1)[-1] != request.host:
        abort(403)


def parse_link(token: str) -> tuple[str, str | None] | None:
    """(owner, repo) for a repo reference, (owner, None) for an org/user link,
    None if it isn't a GitHub reference. Accepts owner/repo, github.com/...,
    https/ssh URLs, .git, /tree/..., ?query and #fragment."""
    spec = re.split(r"[?#]", token.strip(), maxsplit=1)[0]
    spec = re.sub(r"^(ssh://git@github\.com/|git@github\.com:|https?://(www\.)?|www\.)", "", spec)
    spec = re.sub(r"^github\.com/", "", spec).strip("/")
    spec = re.sub(r"^orgs/", "", spec)
    parts = spec.split("/")
    owner = parts[0]
    if not OWNER_RE.match(owner):
        return None
    if len(parts) == 1:
        return owner, None
    repo = parts[1].removesuffix(".git")
    if not REPO_RE.match(repo):
        return None
    return owner, repo


def _tail(path: Path, lines: int = 3) -> str:
    try:
        text = path.read_text(errors="replace").strip().splitlines()
    except OSError:
        return ""
    return " ".join(text[-lines:])


def _run(slug: str, name: str) -> None:
    with _lock:
        _jobs[name].update(state="cloning")
    try:
        proc = subprocess.run(
            ["bash", str(SCRIPT), "--trust-owner", slug, name],
            capture_output=True,
            text=True,
            timeout=900,
            check=False,
        )
        ok, out = proc.returncode == 0, (proc.stdout + proc.stderr).strip().splitlines()
    except (OSError, subprocess.TimeoutExpired) as exc:
        ok, out = False, [str(exc)]
    with _lock:
        _jobs[name].update(
            state="done" if ok else "failed",
            message=(out[-1] if out else ""),
            finished=time.time(),
        )


def start_add(owner: str, repo: str) -> bool:
    """Queue one clone; False if that target is already being added."""
    with _lock:
        job = _jobs.get(repo)
        if job and job["state"] in ("queued", "cloning"):
            return False
        _jobs[repo] = {"slug": f"{owner}/{repo}", "state": "queued", "message": "", "finished": 0}
    _pool.submit(_run, f"{owner}/{repo}", repo)
    return True


def pending_list() -> list[dict]:
    """Jobs to show on the dashboard: running, failed, and just-finished ones."""
    now = time.time()
    with _lock:
        for name in [n for n, j in _jobs.items() if j["state"] == "done" and now - j["finished"] > 20]:
            del _jobs[name]
        return [{"name": n, **j} for n, j in sorted(_jobs.items())]


@bp.route("/add", methods=["POST"])
def add():
    text = (request.get_json(silent=True) or {}).get("text", "")
    tokens = [t for t in re.split(r"[\s,]+", text) if t]
    if not tokens:
        return jsonify(error="Paste a GitHub repo or org link, or owner/repo."), 400
    parsed = [(t, parse_link(t)) for t in tokens]
    bad = [t for t, p in parsed if p is None]
    if bad:
        return jsonify(error=f"Not a GitHub link: {bad[0]}"), 400
    refs = [p for _, p in parsed if p]
    orgs = [p for p in refs if p[1] is None]
    if orgs:
        if len(refs) > 1:
            return jsonify(error="Paste either one org link or a list of repo links."), 400
        return org_repos(orgs[0][0])
    started = [f"{o}/{r}" for o, r in refs if r and start_add(o, r)]
    return jsonify(kind="repo", started=started)


def org_repos(owner: str):
    try:
        proc = subprocess.run(
            ["gh", "repo", "list", owner, "--limit", "500", "--json",
             "name,description,isArchived,isPrivate,isFork"],
            capture_output=True,
            text=True,
            timeout=40,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return jsonify(error="Could not list that owner's repos (is gh available?)."), 502
    if proc.returncode != 0:
        msg = (proc.stderr or "").strip().splitlines()
        return jsonify(error=f"GitHub said: {msg[-1] if msg else 'could not list repos'}"), 502
    try:
        repos = json.loads(proc.stdout)
    except ValueError:
        return jsonify(error="Unexpected answer from gh."), 502
    out = [
        {
            "name": r["name"],
            "description": r.get("description") or "",
            "archived": bool(r.get("isArchived")),
            "private": bool(r.get("isPrivate")),
            "fork": bool(r.get("isFork")),
            "present": (WORKSPACE / r["name"] / ".git").is_dir(),
        }
        for r in repos
        if REPO_RE.match(r.get("name", ""))
    ]
    out.sort(key=lambda r: (r["archived"], r["name"].lower()))
    return jsonify(kind="org", owner=owner, repos=out)


@bp.route("/add-selected", methods=["POST"])
def add_selected():
    data = request.get_json(silent=True) or {}
    owner, names = data.get("owner", ""), data.get("names", [])
    if not OWNER_RE.match(owner) or not isinstance(names, list) or not names:
        return jsonify(error="Pick at least one repo."), 400
    if len(names) > MAX_PER_REQUEST:
        return jsonify(error=f"At most {MAX_PER_REQUEST} at a time."), 400
    started = [f"{owner}/{n}" for n in names if isinstance(n, str) and REPO_RE.match(n) and start_add(owner, n)]
    return jsonify(kind="repo", started=started)


@bp.route("/pending/<name>/dismiss", methods=["POST"])
def dismiss(name: str):
    with _lock:
        if _jobs.get(name, {}).get("state") in ("failed", "done"):
            del _jobs[name]
    return jsonify(ok=True)
