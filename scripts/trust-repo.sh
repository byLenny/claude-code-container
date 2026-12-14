#!/bin/bash
# Usage: trust-repo <name>
#
# Pre-answers Claude Code's "trust this folder?" prompt for /workspace/<name>
# by recording it in <config dir>/.claude.json, so the repo's Remote Control
# server can start without a terminal. Used by add-repo (for trusted owners)
# and by the dashboard's Trust button. Trusting a folder lets Claude Code run
# that repo's hooks and project settings: only trust repos you'd run anyway.
set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    exec runuser -u dev -- env HOME=/home/dev "$0" "$@"
fi

WORKSPACE="${WORKSPACE:-/workspace}"
CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

if [ "$#" -ne 1 ] || ! [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
    echo "Usage: trust-repo <name>   (a folder name under $WORKSPACE)" >&2
    exit 2
fi
TARGET="$WORKSPACE/$1"
if [ ! -d "$TARGET/.git" ]; then
    echo "$TARGET is not a git repo." >&2
    exit 1
fi

# Merge, don't overwrite: the file also holds the login and every other repo.
python3 - "$CLAUDE_HOME/.claude.json" "$TARGET" <<'PY'
import json, os, sys
path, folder = sys.argv[1], sys.argv[2]
try:
    with open(path) as fh:
        data = json.load(fh)
except (OSError, ValueError):
    data = {}
data.setdefault("projects", {}).setdefault(folder, {})["hasTrustDialogAccepted"] = True
tmp = path + ".tmp"
with open(tmp, "w") as fh:
    json.dump(data, fh, indent=2)
os.replace(tmp, path)
PY
echo "Trusted $1."
