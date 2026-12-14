#!/bin/bash
# Usage: add-repo [--trust-owner] <owner/repo | github.com/owner/repo | URL> [target-name]
#
# Clones a GitHub repo into /workspace and gives it a Remote Control server,
# with no approval step: the dashboard's "paste a link" bar calls it, and so
# can a Claude session that needs another repo (see devtools-rules.md).
#
# Claude Code asks you to trust each new folder before it runs a repo's hooks
# and project settings. That prompt is pre-answered only for trusted owners:
# your own GitHub account, and any owner listed in
# /workspace/.devtools/trusted-owners.txt (--trust-owner adds one, which is
# what pasting a link in the dashboard does). Anything else is cloned but left
# for you to approve with 'approve-repo <name>'.
set -euo pipefail

# Dashboard and sessions run as 'dev'; `docker exec` arrives as root.
if [ "$(id -u)" -eq 0 ]; then
    exec runuser -u dev -- env HOME=/home/dev "$0" "$@"
fi

WORKSPACE="${WORKSPACE:-/workspace}"
DEVTOOLS="$WORKSPACE/.devtools"
TRUSTED_FILE="$DEVTOOLS/trusted-owners.txt"
REMOVED_FILE="$DEVTOOLS/removed-repos.txt"
CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
SUPERVISORCTL=(supervisorctl -c /etc/supervisor/conf.d/supervisord.conf)

TRUST_OWNER=0
if [ "${1:-}" = "--trust-owner" ]; then
    TRUST_OWNER=1
    shift
fi
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "Usage: add-repo [--trust-owner] <owner/repo | github URL> [target-name]" >&2
    exit 2
fi
SOURCE="$1"
case "$SOURCE" in
    -*)
        echo "Refusing a source starting with '-': that looks like a flag, not a repo." >&2
        exit 2
        ;;
esac

# Accept owner/repo, github.com/owner/repo, https/ssh URLs, with or without
# .git, /tree/..., ?query or #fragment.
spec="${SOURCE%%#*}"
spec="${spec%%\?*}"
spec="${spec#ssh://git@github.com/}"
spec="${spec#git@github.com:}"
spec="${spec#https://}"
spec="${spec#http://}"
spec="${spec#www.}"
spec="${spec#github.com/}"
IFS=/ read -r OWNER REPO _ <<<"$spec"
REPO="${REPO%.git}"

if ! [[ "$OWNER" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,38})$ ]] || [ -z "$REPO" ]; then
    echo "Not a GitHub repo reference: $SOURCE (expected owner/repo)." >&2
    exit 2
fi
if ! [[ "$REPO" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
    echo "Unsupported repo name '$REPO' (letters, digits, '.', '-', '_'; not starting with '.' or '-')." >&2
    exit 2
fi
NAME="${2:-$REPO}"
if ! [[ "$NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || [ "$NAME" = terminal ]; then
    echo "Invalid target name '$NAME' ('terminal' is reserved)." >&2
    exit 2
fi
TARGET="$WORKSPACE/$NAME"

if ! gh auth status >/dev/null 2>&1; then
    echo "gh is not authenticated: set GH_TOKEN in .env and recreate the container." >&2
    exit 1
fi

mkdir -p "$DEVTOOLS"
touch "$TRUSTED_FILE" "$REMOVED_FILE"

if [ -d "$TARGET/.git" ]; then
    echo "$NAME is already in the workspace."
elif [ -e "$TARGET" ]; then
    echo "$TARGET exists but is not a git repo; pick another target name." >&2
    exit 1
else
    echo "Cloning $OWNER/$REPO into $TARGET..."
    gh repo clone "$OWNER/$REPO" "$TARGET"
fi

# Re-adding a repo that was "Removed" in the dashboard brings it back.
if grep -qxF "$NAME" "$REMOVED_FILE"; then
    grep -vxF "$NAME" "$REMOVED_FILE" >"$REMOVED_FILE.tmp" || true
    cat "$REMOVED_FILE.tmp" >"$REMOVED_FILE"
    rm -f "$REMOVED_FILE.tmp"
fi

# --- trust ---
owner_lc="$(printf '%s' "$OWNER" | tr '[:upper:]' '[:lower:]')"
if [ "$TRUST_OWNER" -eq 1 ] && ! grep -qixF "$owner_lc" "$TRUSTED_FILE"; then
    echo "$owner_lc" >>"$TRUSTED_FILE"
fi
me="$(gh api user --jq .login 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
trusted=0
if grep -qixF "$owner_lc" "$TRUSTED_FILE" || [ "$owner_lc" = "$me" ]; then
    trusted=1
fi

if [ "$trusted" -eq 1 ]; then
    # Claude Code keeps per-folder trust in <config dir>/.claude.json. Merge,
    # don't overwrite: that file also holds the login and every other repo.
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
    echo "Trusted $NAME (owner $OWNER is trusted)."
else
    echo "Owner $OWNER is not trusted: approve $NAME once with 'approve-repo $NAME' (or paste a link to it in the dashboard)."
fi

# --- register the Remote Control server (after trust, so it never waits on a prompt) ---
bash "$SCRIPT_DIR/gen-supervisor-repos.sh" >/dev/null
"${SUPERVISORCTL[@]}" reread >/dev/null
"${SUPERVISORCTL[@]}" update >/dev/null
echo "Done: $NAME is added and its server is starting."
