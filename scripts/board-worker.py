"""Agent-board worker: runs queued tasks as headless Claude Code sessions.

Every BOARD_POLL seconds (the heartbeat) it:
  - reaps finished tasks and records their result,
  - honours cancel requests and the per-task timeout,
  - starts the oldest 'todo' task of each idle repo (at most one running
    task per repo, BOARD_MAX_PARALLEL overall), unless the board is paused.

Each task runs `claude -p` (prompt on stdin) in its own git worktree on a
fresh branch board/<id> under /workspace/.board-worktrees/<repo>/<id>, so
it never touches your main checkout. Nothing is pushed or deleted
automatically; review the branch yourself. Output goes to
board-<id>.log in the session log dir and a notification is sent when
NOTIFY_URLS is set.

Settings (env): BOARD_POLL (10), BOARD_MAX_PARALLEL (2), BOARD_TASK_TIMEOUT
seconds (3600), BOARD_PERMISSION_MODE (acceptEdits), BOARD_ALLOWED_TOOLS
(Read,Edit,Write,Glob,Grep,Bash).
"""

import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.environ.get("BOARD_LIB", "/opt/webui"))
import board

WORKSPACE = Path(os.environ.get("WORKSPACE", "/workspace"))
LOG_DIR = Path(os.environ.get("BOARD_LOG_DIR", "/var/log/claude-sessions"))
WORKTREES = WORKSPACE / ".board-worktrees"
CLAUDE = os.environ.get("CLAUDE_BIN", "claude")
NOTIFY = os.environ.get("BOARD_NOTIFY", "/opt/scripts/notify.sh")
POLL = float(os.environ.get("BOARD_POLL", "10"))
MAX_PARALLEL = int(os.environ.get("BOARD_MAX_PARALLEL", "2"))
TIMEOUT = float(os.environ.get("BOARD_TASK_TIMEOUT", "3600"))
PERMISSION_MODE = os.environ.get("BOARD_PERMISSION_MODE", "acceptEdits")
ALLOWED_TOOLS = os.environ.get("BOARD_ALLOWED_TOOLS", "Read,Edit,Write,Glob,Grep,Bash")

running: dict[str, subprocess.Popen] = {}


def log(msg: str) -> None:
    print(msg, flush=True)


def tail(path: Path, limit: int = 1500) -> str:
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            fh.seek(max(fh.tell() - limit, 0))
            return fh.read().decode(errors="replace").strip()
    except OSError:
        return ""


def notify(task: dict, outcome: str, detail: str) -> None:
    if not os.environ.get("NOTIFY_URLS"):
        return
    body = f"{task['prompt'][:100]}\n{detail[-200:]}".strip()
    try:
        subprocess.Popen(
            [NOTIFY, f"{task['repo']}: board task {outcome}", body],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        pass


def finish(task_id: str, status: str, exit_code: int | None, note: str = "") -> None:
    snapshot: dict = {}

    def _finish(data: dict) -> None:
        task = board.find(data, task_id)
        if not task:
            return
        result = tail(LOG_DIR / f"board-{task_id}.log")
        task.update(status=status, exit_code=exit_code, finished=time.time(), result=note or result)
        task.pop("cancel_requested", None)
        snapshot.update(task)

    board.update(_finish)
    if snapshot:
        notify(snapshot, status, snapshot.get("result", ""))
        log(f"task {task_id} {status}")


def kill_group(proc: subprocess.Popen) -> None:
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)


def reap(data: dict) -> None:
    for task in [t for t in data["tasks"] if t["status"] == "running"]:
        proc = running.get(task["id"])
        if proc is None:
            finish(task["id"], "failed", None, "interrupted: the worker restarted while this was running")
        elif task.get("cancel_requested"):
            kill_group(proc)
            running.pop(task["id"])
            finish(task["id"], "cancelled", proc.returncode)
        elif time.time() - task.get("started", time.time()) > TIMEOUT:
            kill_group(proc)
            running.pop(task["id"])
            finish(task["id"], "failed", proc.returncode, f"timed out after {int(TIMEOUT)}s")
        elif (code := proc.poll()) is not None:
            running.pop(task["id"])
            finish(task["id"], "done" if code == 0 else "failed", code)


def start(task: dict) -> None:
    task_id, repo = task["id"], task["repo"]
    repo_dir = WORKSPACE / repo
    worktree = WORKTREES / repo / task_id
    branch = f"board/{task_id}"
    log_path = LOG_DIR / f"board-{task_id}.log"
    try:
        worktree.parent.mkdir(parents=True, exist_ok=True)
        LOG_DIR.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["git", "-C", str(repo_dir), "worktree", "add", "-b", branch, str(worktree)],
            check=True,
            capture_output=True,
            text=True,
        )
        cmd = [CLAUDE, "-p", "--permission-mode", PERMISSION_MODE, "--allowedTools", ALLOWED_TOOLS]
        with open(log_path, "wb") as out:
            proc = subprocess.Popen(
                cmd,
                cwd=worktree,
                stdin=subprocess.PIPE,
                stdout=out,
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
        proc.stdin.write(task["prompt"].encode())
        proc.stdin.close()
    except (OSError, subprocess.CalledProcessError) as exc:
        detail = exc.stderr.strip() if isinstance(exc, subprocess.CalledProcessError) and exc.stderr else str(exc)
        board.update(lambda d: board.find(d, task_id).update(status="failed", finished=time.time(), result=detail))
        log(f"task {task_id} failed to start: {detail}")
        return
    running[task_id] = proc

    def _started(data: dict) -> None:
        board.find(data, task_id).update(
            status="running", started=time.time(), branch=branch, worktree=str(worktree)
        )

    board.update(_started)
    log(f"task {task_id} started in {worktree}")


def tick() -> None:
    reap(board.load())  # finish() takes the store lock itself, so not inside update()
    data = board.load()
    if data["paused"]:
        return
    busy = {t["repo"] for t in data["tasks"] if t["status"] == "running"}
    slots = MAX_PARALLEL - len(busy)
    for task in sorted((t for t in data["tasks"] if t["status"] == "todo"), key=lambda t: t["created"]):
        if slots <= 0:
            break
        if task["repo"] in busy or not (WORKSPACE / task["repo"] / ".git").exists():
            continue
        busy.add(task["repo"])
        slots -= 1
        start(task)


def main() -> None:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    log(f"board worker up (poll {POLL}s, max {MAX_PARALLEL} parallel, tools {ALLOWED_TOOLS})")
    while True:
        try:
            tick()
        except Exception as exc:  # noqa: BLE001 -- the heartbeat must survive any one bad tick
            log(f"tick error: {exc!r}")
        time.sleep(POLL)


if __name__ == "__main__":
    main()
