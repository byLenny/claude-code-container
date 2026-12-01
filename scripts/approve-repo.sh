#!/bin/bash
# Answer Remote Control's interactive prompts (workspace trust and the
# one-time "Enable Remote Control?") for a repo. The supervised server has no
# terminal to ask on, so this runs it once in yours, then starts it again.
#
# Usage: approve-repo <name>   (as 'dev', from a terminal)
set -euo pipefail

SUPERVISORCTL=(supervisorctl -c /etc/supervisor/conf.d/supervisord.conf)

if [ "$#" -ne 1 ] || ! [[ "$1" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    echo "Usage: approve-repo <name>   (a folder name under /workspace)" >&2
    exit 1
fi
NAME="$1"
TARGET="/workspace/$NAME"

if [ "$(id -un)" != "dev" ] || [ ! -t 0 ]; then
    echo "Run this as 'dev' from a terminal:" >&2
    echo "  docker exec -it claude-dev sudo -u dev approve-repo $NAME" >&2
    exit 1
fi
if [ ! -d "$TARGET/.git" ]; then
    echo "$TARGET is not a git repo." >&2
    exit 1
fi

# Two servers in one folder make Claude Code archive sessions, so stop the
# supervised one first.
"${SUPERVISORCTL[@]}" stop "claude-$NAME" || true

echo "Answer 'y' to any prompts. Once the session link appears, press Ctrl+C."
# A no-op trap (not an ignore) lets Ctrl+C stop claude while this script
# carries on to restart the supervised server.
trap ':' INT
cd "$TARGET"
claude remote-control --spawn worktree --name "$NAME" || true
trap - INT

echo "Starting the supervised server..."
"${SUPERVISORCTL[@]}" start "claude-$NAME" || \
    echo "Could not start it — check /var/log/claude-sessions/$NAME.log" >&2
