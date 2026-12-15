#!/bin/bash
# Regenerates one supervisord program per git repo under /workspace.
# Safe to re-run any time (e.g. after cloning a new repo) — call
# `rescan-repos` afterwards to pick it up without a container restart.
set -euo pipefail

WORKSPACE=/workspace
GENERATED_DIR=/etc/supervisor/generated
CLAUDE_HOME=/home/dev/.claude
LOG_DIR=/var/log/claude-sessions
# Repos listed here (one name per line, see removed-repos.txt) get a
# folder left alone on disk but no supervisor program -- this is how the
# dashboard's "Remove" button (which never deletes files) stays durable
# across a rescan/restart instead of the repo's still-existing .git dir
# just resurrecting the session immediately. Edit the file directly to
# bring a repo back.
REMOVED_FILE="$WORKSPACE/.devtools/removed-repos.txt"

mkdir -p "$GENERATED_DIR" "$LOG_DIR" "$(dirname "$REMOVED_FILE")"
touch "$REMOVED_FILE"

AUTHENTICATED=0
if find "$CLAUDE_HOME" -maxdepth 1 -iname '*credential*' -o -iname '*.session*' 2>/dev/null | grep -q .; then
    AUTHENTICATED=1
fi
# REPO_SERVERS=ondemand (default): servers start when you tap "Start Claude"
# on the dashboard (and the webui stops them again when idle). "always"
# starts every repo's server at boot and keeps it running.
REPO_SERVERS="${REPO_SERVERS:-ondemand}"
case "$REPO_SERVERS" in
    always | ondemand) ;;
    *)
        echo "  ! REPO_SERVERS must be 'ondemand' or 'always' -- using ondemand"
        REPO_SERVERS=ondemand
        ;;
esac
AUTOSTART=$([ "$AUTHENTICATED" -eq 1 ] && [ "$REPO_SERVERS" = always ] && echo true || echo false)

# Only clear out previously-generated *repo* programs. claude-terminal.conf
# is managed separately by gen-supervisor-terminal.sh — a blanket `rm *.conf`
# here would delete it every time this runs (every boot, plus every
# rescan-repos/clone-repo), silently killing the browser terminal.
find "$GENERATED_DIR" -maxdepth 1 -name 'claude-*.conf' ! -name 'claude-terminal.conf' -delete

# Maximum concurrent sessions per repo server (not for the whole container).
CAPACITY="${CLAUDE_CAPACITY:-4}"
if ! [[ "$CAPACITY" =~ ^[1-9][0-9]*$ ]]; then
    echo "  ! CLAUDE_CAPACITY must be a positive whole number — using 4"
    CAPACITY=4
fi

count=0
for dir in "$WORKSPACE"/*/; do
    repo="$(basename "$dir")"
    [ "$repo" = ".devtools" ] && continue
    [ -d "$dir/.git" ] || continue
    if [ "$repo" = "terminal" ]; then
        echo "  ! skipping repo named 'terminal' — that name is reserved for" \
             "the browser terminal's own supervisor program"
        continue
    fi
    if grep -qxF "$repo" "$REMOVED_FILE"; then
        echo "  - ${repo} (removed — edit $REMOVED_FILE to bring it back)"
        continue
    fi

    cat > "$GENERATED_DIR/claude-${repo}.conf" <<EOF
[program:claude-${repo}]
command=claude remote-control --spawn worktree --name "${repo}" --capacity ${CAPACITY}
directory=${dir%/}
user=dev
autostart=${AUTOSTART}
autorestart=true
startretries=1000
environment=HOME="/home/dev"
stdout_logfile=${LOG_DIR}/${repo}.log
stderr_logfile=${LOG_DIR}/${repo}.log
stopsignal=INT
EOF
    echo "  + ${repo}"
    count=$((count + 1))
done
echo "${count} repo server(s) configured (mode=${REPO_SERVERS}, autostart=${AUTOSTART}, capacity=${CAPACITY})"
