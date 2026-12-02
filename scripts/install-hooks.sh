#!/bin/bash
# Idempotently register notify-hook.sh as a Stop and Notification hook in
# the 'dev' user's Claude Code settings, preserving everything else in the
# file. Runs as 'dev' at every container start (settings live in the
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

jq --arg cmd "$HOOK" '
    def ours: (.hooks // []) | any(.command == $cmd);
    def add: map(select(ours | not)) + [{hooks: [{type: "command", command: $cmd, timeout: 15}]}];
    .hooks = (.hooks // {})
    | .hooks.Stop = ((.hooks.Stop // []) | add)
    | .hooks.Notification = ((.hooks.Notification // []) | add)
' "$SETTINGS" > "$TMP"

mv "$TMP" "$SETTINGS"
trap - EXIT
echo "    Notification hooks registered in $SETTINGS."
