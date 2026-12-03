"""Tiny allowlist-enforcing HTTP/HTTPS forward proxy (stdlib only).

Part of the optional egress filter (see docker-compose.egress-filter.yml).
Clients speak plain HTTP proxy protocol: CONNECT for https, absolute-URI
requests for http. A request is forwarded only if its destination host is
in the allowlist file and the port is 80 or 443; everything else gets a
403 and a "DENY host:port" line on stdout (supervisord logs it, and the
dashboard offers a one-click allow).

Allowlist file: one entry per line, '#' comments.
  example.com      exact host
  *.example.com    any subdomain (not example.com itself)
The file is re-read whenever its mtime changes, so edits apply at once.

Connections are refused if the host resolves to a loopback, link-local
(cloud metadata), unspecified or multicast address, so an allowlisted name
can't be used to reach services on this box or its host.
"""

import asyncio
import ipaddress
import os
import socket
import sys
from pathlib import Path
from urllib.parse import urlsplit

ALLOWLIST = Path(os.environ.get("EGRESS_ALLOWLIST", "/workspace/.devtools/egress-allowlist.txt"))
LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = int(os.environ.get("EGRESS_PORT", "3128"))
ALLOWED_PORTS = {80, 443}
MAX_HEAD = 64 * 1024
CONNECT_TIMEOUT = 15

_cache = {"mtime": None, "entries": []}


def load_entries() -> list[str]:
    try:
        mtime = ALLOWLIST.stat().st_mtime
    except OSError:
        return []  # no file == nothing allowed (fail closed)
    if mtime != _cache["mtime"]:
        entries = []
        for line in ALLOWLIST.read_text(errors="ignore").splitlines():
            line = line.split("#", 1)[0].strip().lower()
            if line:
                entries.append(line)
        _cache.update(mtime=mtime, entries=entries)
    return _cache["entries"]


def host_allowed(host: str) -> bool:
    host = host.lower().rstrip(".")
    for entry in load_entries():
        if entry.startswith("*."):
            if host.endswith(entry[1:]) and len(host) > len(entry) - 1:
                return True
        elif host == entry:
            return True
    return False


def address_blocked(addr: str) -> bool:
    ip = ipaddress.ip_address(addr.split("%", 1)[0])
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return ip.is_loopback or ip.is_link_local or ip.is_unspecified or ip.is_multicast


def split_hostport(target: str, default_port: int) -> tuple[str, int]:
    if target.startswith("["):  # [v6]:port
        host, _, rest = target[1:].partition("]")
        return host, int(rest[1:]) if rest.startswith(":") else default_port
    host, sep, port = target.rpartition(":")
    if not sep:
        return target, default_port
    return host, int(port)


async def reply(writer: asyncio.StreamWriter, status: str, body: str = "") -> None:
    data = body.encode()
    writer.write(
        f"HTTP/1.1 {status}\r\nContent-Length: {len(data)}\r\nConnection: close\r\n\r\n".encode() + data
    )
    await writer.drain()


async def pipe(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        while chunk := await reader.read(65536):
            writer.write(chunk)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except OSError:
            pass


async def open_upstream(host: str, port: int):
    loop = asyncio.get_running_loop()
    infos = await loop.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    addrs = [info[4][0] for info in infos]
    if not addrs or any(address_blocked(a) for a in addrs):
        raise PermissionError("destination resolves to a blocked address")
    return await asyncio.wait_for(asyncio.open_connection(addrs[0], port), CONNECT_TIMEOUT)


async def handle(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 30)
        if len(head) > MAX_HEAD:
            return
        lines = head.decode("latin-1").split("\r\n")
        method, target, _version = lines[0].split(" ", 2)
        if method.upper() == "CONNECT":
            host, port = split_hostport(target, 443)
        else:
            parts = urlsplit(target)
            if not parts.hostname:
                await reply(writer, "400 Bad Request", "proxy requests need an absolute URL\n")
                return
            host, port = parts.hostname, parts.port or 80
        if port not in ALLOWED_PORTS or not host_allowed(host):
            print(f"DENY {host}:{port}", flush=True)
            await reply(writer, "403 Forbidden", f"egress filter: {host}:{port} is not allowlisted\n")
            return
        try:
            up_reader, up_writer = await open_upstream(host, port)
        except PermissionError:
            print(f"BLOCKED {host}:{port} (private/loopback address)", flush=True)
            await reply(writer, "403 Forbidden", "egress filter: blocked destination address\n")
            return
        except (OSError, TimeoutError):
            await reply(writer, "502 Bad Gateway", "egress filter: upstream connect failed\n")
            return
        if method.upper() == "CONNECT":
            writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            await writer.drain()
        else:
            path = parts.path or "/"
            if parts.query:
                path += "?" + parts.query
            kept = [ln for ln in lines[1:] if ln and not ln.lower().startswith(("proxy-", "connection:"))]
            request = "\r\n".join([f"{method} {path} HTTP/1.1", *kept, "Connection: close", "", ""])
            up_writer.write(request.encode("latin-1"))
            await up_writer.drain()
        await asyncio.gather(pipe(reader, up_writer), pipe(up_reader, writer))
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, ValueError, ConnectionError, TimeoutError):
        pass
    finally:
        try:
            writer.close()
        except OSError:
            pass


async def main() -> None:
    server = await asyncio.start_server(handle, LISTEN_HOST, LISTEN_PORT)
    print(f"egress proxy listening on {LISTEN_HOST}:{LISTEN_PORT}, allowlist {ALLOWLIST}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
