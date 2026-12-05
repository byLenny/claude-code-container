#!/bin/bash
# Regenerates the supervisord program for the browser-based terminal
# (ttyd) — a general-purpose interactive shell as the 'dev' user, in
# /workspace. Only generated if WEB_TOKEN is set, since that's the only
# thing gating access to a full shell over HTTP. (entrypoint.sh has
# already normalized the old TTYD_TOKEN name into WEB_TOKEN by the time
# this runs, so this script only needs to know about the new name.)
set -euo pipefail

GENERATED_DIR=/etc/supervisor/generated
LOG_DIR=/var/log/claude-sessions
CONF="$GENERATED_DIR/claude-terminal.conf"

mkdir -p "$GENERATED_DIR" "$LOG_DIR"
rm -f "$CONF"

if [ -z "${WEB_TOKEN:-}" ]; then
    echo "    WEB_TOKEN not set — browser terminal disabled. Use"
    echo "    'docker exec -it claude-dev sudo -u dev bash' instead, or"
    echo "    set WEB_TOKEN in .env to enable http://<host>:7681."
    exit 0
fi

# Embedded directly into a generated INI file below, so restrict the
# charset to avoid breaking supervisord's config parser (';' starts a
# comment, '%' triggers its own expansion syntax, etc.).
if ! [[ "$WEB_TOKEN" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "    !! WEB_TOKEN contains characters other than letters, digits,"
    echo "       '-' or '_' — refusing to enable the browser terminal."
    echo "       Change it in .env to a plain token and restart."
    exit 0
fi

# Sessions are backed by tmux (see terminal-attach.sh), a separate daemon
# ttyd's connection doesn't own, so a session keeps running -- and stays
# reachable by name -- independent of any one ttyd connection. --url-arg
# lets each connection's URL (?arg=<session>&arg=<folder>, wired up by
# the dashboard) pick which session terminal-attach.sh attaches to (or
# creates); no args at all falls back to the original single "main"
# session in /workspace. Multiple sessions this way means multiple
# people can genuinely be connected at once (each to their own session,
# or several to the same one) -- so --once is dropped too; ttyd now runs
# directly as dev (no su needed, since there's no longer a fixed command
# that has to run as root first) and spawns terminal-attach.sh fresh per
# connection.
# Client-side xterm.js options (-t key=value). Readable font size on a phone,
# deep scrollback for Claude Code output, and no "leave page?" prompt or
# resize overlay getting in the way of touch use. Theme values are JSON.
TTYD_CLIENT_OPTS="-t fontSize=15 -t scrollback=20000 -t cursorBlink=true -t disableLeaveAlert=true -t disableResizeOverlay=true -t titleFixed=claude-dev"
TTYD_CLIENT_OPTS="$TTYD_CLIENT_OPTS -t rightClickSelectsWord=true -t macOptionIsMeta=true"

# Touch key bar: ttyd's page has no Esc/Tab/Ctrl/arrows on a phone, and
# `-I` replaces the whole page. So grab ttyd's own page from a throwaway
# loopback instance, splice scripts/terminal-keybar.html in before </body>,
# and serve that. Any failure just falls back to the stock page.
INDEX="$GENERATED_DIR/ttyd-index.html"
INDEX_OPT=""
rm -f "$INDEX"
PROBE_PORT=17699
/usr/local/bin/ttyd -i lo -p "$PROBE_PORT" /bin/true >/dev/null 2>&1 &
PROBE_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
    curl -fs --compressed "http://127.0.0.1:${PROBE_PORT}/" -o "$INDEX.orig" 2>/dev/null && break
    sleep 0.3
done
kill "$PROBE_PID" 2>/dev/null || true
wait "$PROBE_PID" 2>/dev/null || true
if [ -s "$INDEX.orig" ] && grep -q '</body>' "$INDEX.orig" && [ -f /opt/scripts/terminal-keybar.html ]; then
    # python, not sed/awk: ttyd's page is likely one minified line, and the
    # snippet is full of characters sed would need escaped.
    python3 - "$INDEX.orig" /opt/scripts/terminal-keybar.html "$INDEX" <<'PY'
import sys
page = open(sys.argv[1], encoding="utf-8").read()
snippet = open(sys.argv[2], encoding="utf-8").read()
open(sys.argv[3], "w", encoding="utf-8").write(page.replace("</body>", snippet + "</body>", 1))
PY
    chmod 644 "$INDEX"
    INDEX_OPT="-I $INDEX"
    echo "    Touch key bar injected into the browser terminal page."
else
    echo "    Could not build the touch key bar page — using ttyd's stock page."
fi
rm -f "$INDEX.orig"

cat > "$CONF" <<EOF
[program:claude-terminal]
command=/usr/local/bin/ttyd --url-arg --writable -p 7681 -c "dev:${WEB_TOKEN}" ${TTYD_CLIENT_OPTS} ${INDEX_OPT} /opt/scripts/terminal-attach.sh
directory=/workspace
user=dev
autostart=true
autorestart=true
startretries=1000
environment=HOME="/home/dev"
stdout_logfile=${LOG_DIR}/terminal.log
stderr_logfile=${LOG_DIR}/terminal.log
stopsignal=INT
EOF

echo "    WEB_TOKEN set — browser terminal enabled at http://<host>:7681"
echo "    (username 'dev', password is WEB_TOKEN). This is a full interactive"
echo "    shell as 'dev' — same access any Claude Code session already has."
echo "    Each tmux-backed session survives closing the tab -- reconnect (or"
echo "    open one from the dashboard) to pick up where you left off. Typing"
echo "    'exit' at the shell prompt (not inside 'claude') ends that session"
echo "    for good instead of just detaching from it."
