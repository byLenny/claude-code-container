"""Task store for the agent board.

A tiny JSON file (workspace/.devtools/board.json, bind-mounted so it
survives container recreation) shared by two processes: the dashboard
(adds/cancels/deletes tasks) and scripts/board-worker.py (runs them).
Every read-modify-write holds an flock and saves atomically, so neither
can clobber the other.
"""

import fcntl
import json
import os
import secrets
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

BOARD_FILE = Path(os.environ.get("BOARD_FILE", "/workspace/.devtools/board.json"))
TASK_ID_RE = r"^[0-9a-f]{8}$"
MAX_PROMPT = 4000

# todo -> running -> done | failed | cancelled
ACTIVE = ("todo", "running")


@contextmanager
def _locked():
    BOARD_FILE.parent.mkdir(parents=True, exist_ok=True)
    with open(BOARD_FILE.with_suffix(".lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def _read() -> dict:
    try:
        data = json.loads(BOARD_FILE.read_text())
    except (OSError, ValueError):
        data = {}
    data.setdefault("paused", False)
    data.setdefault("tasks", [])
    return data


def _write(data: dict) -> None:
    fd, tmp = tempfile.mkstemp(dir=BOARD_FILE.parent, prefix=".board-")
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=1)
    os.chmod(tmp, 0o644)
    os.replace(tmp, BOARD_FILE)


def load() -> dict:
    with _locked():
        return _read()


def update(fn) -> object:
    """Run fn(data) under the lock, then save. Returns fn's result."""
    with _locked():
        data = _read()
        result = fn(data)
        _write(data)
        return result


def find(data: dict, task_id: str) -> dict | None:
    return next((t for t in data["tasks"] if t["id"] == task_id), None)


def add_task(repo: str, prompt: str) -> str:
    task_id = secrets.token_hex(4)

    def _add(data: dict) -> None:
        data["tasks"].append(
            {
                "id": task_id,
                "repo": repo,
                "prompt": prompt[:MAX_PROMPT],
                "status": "todo",
                "created": time.time(),
            }
        )

    update(_add)
    return task_id


def request_cancel(task_id: str) -> None:
    """todo -> cancelled right away; running -> flagged for the worker,
    which owns the process and kills it."""

    def _cancel(data: dict) -> None:
        task = find(data, task_id)
        if not task:
            return
        if task["status"] == "todo":
            task.update(status="cancelled", finished=time.time())
        elif task["status"] == "running":
            task["cancel_requested"] = True

    update(_cancel)


def delete_task(task_id: str) -> None:
    def _delete(data: dict) -> None:
        task = find(data, task_id)
        if task and task["status"] not in ACTIVE:
            data["tasks"].remove(task)

    update(_delete)


def retry_task(task_id: str) -> None:
    def _retry(data: dict) -> None:
        task = find(data, task_id)
        if task and task["status"] in ("failed", "cancelled"):
            data["tasks"].append(
                {
                    "id": secrets.token_hex(4),
                    "repo": task["repo"],
                    "prompt": task["prompt"],
                    "status": "todo",
                    "created": time.time(),
                }
            )

    update(_retry)


def toggle_paused() -> None:
    update(lambda data: data.update(paused=not data["paused"]))
