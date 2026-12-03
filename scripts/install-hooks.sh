#!/bin/bash
# Idempotently register notify-hook.sh as a Stop and Notification hook, and
# environment-info.sh as a SessionStart hook (its stdout becomes session
# context, telling Claude what this container can do), in the 'dev' user's
# Claude Code settings, preserving everything else in the file. Runs as 'dev' at every container start (settings live in the
# claude-config volume, so this has to merge, not overwrite).
set -euo pipefail

SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
HOOK=/opt/scripts/notify-hook.sh

mkdir -p "$(dirname "$SETTINGS")"
[ -s "$SETTINGS" ] || echo '{}' > "$SETTINGS"

if ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
    echo "    !! $SETTINGS is not valid JSON -- leaving it alone, no notification hooks installed." >&2
    exit 0
fi

TMP=$(mktemp "$SETTINGS.XXXXXX")
trap 'rm -f "$TMP"' EXIT

jq --arg cmd "$HOOK" --arg env /opt/scripts/environment-info.sh '
    def ours: (.hooks // []) | any(.command == $cmd);
    def add: map(select(ours | not)) + [{hooks: [{type: "command", command: $cmd, timeout: 15}]}];
    .hooks = (.hooks // {})
    | .hooks.Stop = ((.hooks.Stop // []) | add)
    | .hooks.Notification = ((.hooks.Notification // []) | add)
    | .hooks.SessionStart = ((.hooks.SessionStart // []) | map(select((.hooks // []) | any(.command == $env) | not))
        + [{hooks: [{type: "command", command: $env, timeout: 10}]}])
' "$SETTINGS" > "$TMP"

mv "$TMP" "$SETTINGS"
trap - EXIT
echo "    Hooks registered in $SETTINGS."
