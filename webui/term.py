"""
Reverse proxy for the browser terminal (ttyd), served under /term on the
dashboard's own port so the single-page UI can embed it in a tab (and so only
one port needs exposing behind Caddy/Tailscale). ttyd itself keeps listening on
:7681 too -- direct links still work.

ttyd's page builds its websocket and token URLs from window.location.pathname,
so serving it at /term/ makes it talk to /term/ws and /term/token, which this
module forwards to ttyd with the dev:WEB_TOKEN credentials ttyd expects. The
dashboard's own WEB_TOKEN login (app.py's before_request) gates all of it.
"""

import base64
import os
import threading
import urllib.error
import urllib.request

import websocket  # websocket-client
from flask import Blueprint, Response, abort, redirect, request
from flask_sock import Sock

TTYD = "127.0.0.1:7681"

bp = Blueprint("term", __name__, url_prefix="/term")
sock = Sock()


def init(app) -> None:
    # ttyd's client asks for the "tty" subprotocol and drops the socket if the
    # server doesn't pick it.
    app.config.setdefault("SOCK_SERVER_OPTIONS", {"subprotocols": ["tty"]})
    sock.init_app(app)
    app.register_blueprint(bp)


def upstream_auth() -> dict[str, str]:
    token = os.environ.get("WEB_TOKEN", "")
    return {"Authorization": "Basic " + base64.b64encode(f"dev:{token}".encode()).decode()}


def same_origin() -> bool:
    origin = request.headers.get("Origin")
    return not origin or origin.split("://", 1)[-1] == request.host


@bp.route("")
def no_slash():
    return redirect(request.full_path.replace("/term?", "/term/", 1).rstrip("?"))


@bp.route("/", defaults={"path": ""})
@bp.route("/<path:path>")
def proxy(path: str):
    if not os.environ.get("WEB_TOKEN"):
        abort(404)
    if path not in ("", "token"):
        abort(404)
    url = f"http://{TTYD}/{path}"
    if request.query_string:
        url += "?" + request.query_string.decode()
    req = urllib.request.Request(url, headers=upstream_auth())
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            body, status, ctype = resp.read(), resp.status, resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as exc:
        body, status, ctype = exc.read(), exc.code, exc.headers.get("Content-Type", "")
    except OSError:
        return Response("The browser terminal (ttyd) is not running.", 502)
    out = Response(body, status, {"Content-Type": ctype or "text/html"})
    out.headers["Cache-Control"] = "no-store"
    return out


@sock.route("/term/ws")
def ws_proxy(client):
    # Browsers send cached Basic Auth on cross-site websocket handshakes, and
    # this is a shell: refuse any page that isn't served from this host.
    if not os.environ.get("WEB_TOKEN") or not same_origin():
        client.close()
        return
    url = f"ws://{TTYD}/ws"
    if request.query_string:
        url += "?" + request.query_string.decode()
    try:
        up = websocket.create_connection(
            url,
            subprotocols=["tty"],
            header=[f"{k}: {v}" for k, v in upstream_auth().items()],
            timeout=10,
        )
    except (OSError, websocket.WebSocketException):
        client.close()
        return
    up.settimeout(None)

    def upstream_to_client() -> None:
        try:
            while True:
                opcode, data = up.recv_data()
                if opcode == websocket.ABNF.OPCODE_CLOSE:
                    break
                if opcode == websocket.ABNF.OPCODE_TEXT:
                    client.send(data.decode("utf-8", "replace"))
                else:
                    client.send(data)
        except Exception:  # noqa: BLE001, S110 -- either side hanging up ends the pump
            pass
        finally:
            try:
                client.close()
            except Exception:  # noqa: BLE001, S110 -- already closed
                pass

    threading.Thread(target=upstream_to_client, daemon=True).start()
    try:
        while True:
            msg = client.receive()
            if msg is None:
                break
            if isinstance(msg, str):
                up.send(msg)
            else:
                up.send_binary(msg)
    except Exception:  # noqa: BLE001, S110 -- client went away
        pass
    finally:
        up.close()
