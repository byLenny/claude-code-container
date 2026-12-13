"""
File manager + editor for /workspace, served under /files.

JSON API used by templates/files.html: list, upload (multipart, with
drag-and-drop), download, read/save text files, new file/folder, rename/move,
delete. Every path is resolved and must stay inside /workspace. Auth is the
app-wide WEB_TOKEN check in app.py (before_request covers blueprints too).
"""

import mimetypes
import shutil
import time
from pathlib import Path

from flask import Blueprint, abort, jsonify, render_template, request, send_file
from werkzeug.utils import secure_filename

WORKSPACE = Path("/workspace")
MAX_EDIT_BYTES = 2 * 1024 * 1024  # larger/binary files are download-only

bp = Blueprint("files", __name__, url_prefix="/files")


@bp.before_request
def same_origin_only():
    """Browsers send cached Basic Auth on cross-site form posts; refuse any
    state-changing request whose Origin isn't this host."""
    origin = request.headers.get("Origin")
    if request.method != "GET" and origin and origin.split("://", 1)[-1] != request.host:
        abort(403)


def resolve(rel: str) -> Path:
    """Map a workspace-relative path to an absolute one, 404/400 if it escapes."""
    root = WORKSPACE.resolve()
    target = (root / (rel or "").lstrip("/")).resolve()
    if target != root and root not in target.parents:
        abort(400, "Path escapes the workspace")
    return target


def rel_of(path: Path) -> str:
    rel = path.relative_to(WORKSPACE.resolve()).as_posix()
    return "" if rel == "." else rel


def error(message: str, status: int = 400):
    return jsonify(error=message), status


@bp.errorhandler(400)
@bp.errorhandler(403)
@bp.errorhandler(404)
def json_error(exc):
    return error(getattr(exc, "description", str(exc)), exc.code or 400)


def is_text(path: Path) -> bool:
    try:
        with open(path, "rb") as fh:
            return b"\0" not in fh.read(8192)
    except OSError:
        return False


@bp.route("/")
def page():
    return render_template("files.html")


@bp.route("/api/list")
def api_list():
    folder = resolve(request.args.get("path", ""))
    if not folder.is_dir():
        return error("Not a folder", 404)
    entries = []
    for child in folder.iterdir():
        try:
            st = child.stat()
        except OSError:
            continue
        is_dir = child.is_dir()
        entries.append(
            {
                "name": child.name,
                "dir": is_dir,
                "size": None if is_dir else st.st_size,
                "mtime": int(st.st_mtime),
                "link": child.is_symlink(),
            }
        )
    entries.sort(key=lambda e: (not e["dir"], e["name"].lower()))
    return jsonify(path=rel_of(folder), entries=entries)


@bp.route("/api/download")
def api_download():
    target = resolve(request.args.get("path", ""))
    if not target.is_file():
        abort(404, "Not a file")
    return send_file(target, as_attachment=True, download_name=target.name)


@bp.route("/api/raw")
def api_raw():
    """Inline view (images, PDFs...). Served as an attachment-safe type so
    uploaded HTML can't run script in the dashboard's origin."""
    target = resolve(request.args.get("path", ""))
    if not target.is_file():
        abort(404, "Not a file")
    mime = mimetypes.guess_type(target.name)[0] or "application/octet-stream"
    if not mime.startswith(("image/", "video/", "audio/")) and mime != "application/pdf":
        mime = "text/plain"
    resp = send_file(target, mimetype=mime)
    resp.headers["Content-Security-Policy"] = "sandbox; default-src 'none'; style-src 'unsafe-inline'"
    resp.headers["X-Content-Type-Options"] = "nosniff"
    return resp


@bp.route("/api/read")
def api_read():
    target = resolve(request.args.get("path", ""))
    if not target.is_file():
        return error("Not a file", 404)
    size = target.stat().st_size
    if size > MAX_EDIT_BYTES:
        return error(f"File is too large to edit here ({size} bytes); download it instead.", 413)
    if not is_text(target):
        return error("Binary file -- download it instead.", 415)
    return jsonify(
        path=rel_of(target),
        content=target.read_bytes().decode("utf-8", errors="replace"),  # keep CRLF as-is
        mtime=int(target.stat().st_mtime),
    )


@bp.route("/api/write", methods=["POST"])
def api_write():
    data = request.get_json(silent=True) or {}
    target = resolve(data.get("path", ""))
    content = data.get("content")
    if not isinstance(content, str) or target.is_dir():
        return error("Bad request")
    if not target.parent.is_dir():
        return error("Parent folder does not exist", 404)
    # newline="" keeps whatever line endings the editor sent (no translation)
    with open(target, "w", encoding="utf-8", newline="") as fh:
        fh.write(content)
    return jsonify(ok=True, mtime=int(target.stat().st_mtime))


@bp.route("/api/upload", methods=["POST"])
def api_upload():
    folder = resolve(request.form.get("path", ""))
    if not folder.is_dir():
        return error("Not a folder", 404)
    overwrite = request.form.get("overwrite") == "1"
    saved, skipped = [], []
    for upload in request.files.getlist("files"):
        name = secure_filename(upload.filename or "")
        if not name:
            continue
        dest = folder / name
        if dest.exists() and not overwrite:
            skipped.append(name)
            continue
        upload.save(dest)
        saved.append(name)
    return jsonify(saved=saved, skipped=skipped)


@bp.route("/api/mkdir", methods=["POST"])
def api_mkdir():
    data = request.get_json(silent=True) or {}
    target = resolve(data.get("path", ""))
    try:
        target.mkdir(parents=False, exist_ok=False)
    except FileExistsError:
        return error("Already exists", 409)
    except OSError as exc:
        return error(str(exc))
    return jsonify(ok=True)


@bp.route("/api/newfile", methods=["POST"])
def api_newfile():
    data = request.get_json(silent=True) or {}
    target = resolve(data.get("path", ""))
    try:
        with open(target, "x", encoding="utf-8"):
            pass
    except FileExistsError:
        return error("Already exists", 409)
    except OSError as exc:
        return error(str(exc))
    return jsonify(ok=True)


@bp.route("/api/rename", methods=["POST"])
def api_rename():
    data = request.get_json(silent=True) or {}
    src, dst = resolve(data.get("from", "")), resolve(data.get("to", ""))
    if src == WORKSPACE.resolve():
        return error("Cannot rename the workspace root")
    if not src.exists() and not src.is_symlink():
        return error("Source not found", 404)
    if dst.exists():
        return error("Destination already exists", 409)
    if not dst.parent.is_dir():
        return error("Destination folder does not exist", 404)
    try:
        shutil.move(str(src), str(dst))
    except OSError as exc:
        return error(str(exc))
    return jsonify(ok=True)


@bp.route("/api/delete", methods=["POST"])
def api_delete():
    data = request.get_json(silent=True) or {}
    # Don't .resolve() the final component: deleting a symlink must remove
    # the link, not what it points at.
    root = WORKSPACE.resolve()
    parent = resolve(str(Path(data.get("path", "")).parent))
    name = Path(data.get("path", "")).name
    target = parent / name
    if not name or target == root:
        return error("Refusing to delete the workspace root")
    try:
        if target.is_symlink() or target.is_file():
            target.unlink()
        elif target.is_dir():
            shutil.rmtree(target)
        else:
            return error("Not found", 404)
    except OSError as exc:
        return error(str(exc))
    return jsonify(ok=True, at=int(time.time()))
