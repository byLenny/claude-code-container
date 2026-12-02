#!/bin/bash
# Claude Code hook (Stop + Notification events), installed into
# ~/.claude/settings.json by install-hooks.sh. Claude passes event JSON on
# stdin; this turns it into a push notification via notify.sh.
#
# Must never fail or block a session: every problem exits 0 quietly, and
# the actual send runs in the background.
#
# NOTIFY_EVENTS   comma list of: stop (Claude finished), input (Claude needs
#                 permission). Default: stop,input
# NOTIFY_COOLDOWN minimum seconds between notifications per session
#                 (default 30), so a flurry of turns doesn't spam you.

[ -n "${NOTIFY_URLS:-}" ] || exit 0

INPUT=$(cat)
field() { printf '%s' "$INPUT" | jq -r "$1 // empty" 2>/dev/null; }

EVENT=$(field .hook_event_name)
SESSION=$(field .session_id)
CWD=$(field .cwd)
TRANSCRIPT=$(field .transcript_path)

case "$EVENT" in
    Stop)
        want=stop
        # Claude is continuing because a Stop hook told it to; not done yet.
        [ "$(field .stop_hook_active)" = "true" ] && exit 0
        ;;
    Notification)
        want=input
        # idle_prompt fires ~60s after a Stop we already notified about.
        [ "$(field .notification_type)" = "idle_prompt" ] && exit 0
        ;;
    *) exit 0 ;;
esac

case ",${NOTIFY_EVENTS:-stop,input}," in
    *",$want,"*) ;;
    *) exit 0 ;;
esac

# Per-session cooldown, keyed by session id.
STATE_DIR=/tmp/claude-notify
mkdir -p "$STATE_DIR" 2>/dev/null
STAMP="$STATE_DIR/${SESSION:-unknown}.$want"
NOW=$(date +%s)
LAST=$(stat -c %Y "$STAMP" 2>/dev/null || echo 0)
[ $((NOW - LAST)) -ge "${NOTIFY_COOLDOWN:-30}" ] || exit 0
touch "$STAMP"

# Repo name = first path component under /workspace (worktrees included).
REPO=${CWD#/workspace/}
REPO=${REPO%%/*}
[ -n "$REPO" ] || REPO=claude-dev

if [ "$want" = stop ]; then
    TITLE="$REPO: finished"
    # Best effort: first line of Claude's last text reply, from the
    # transcript (JSONL). Falls back to a generic message.
    BODY=""
    if [ -f "$TRANSCRIPT" ]; then
        BODY=$(tail -n 100 "$TRANSCRIPT" 2>/dev/null | jq -rs '
            [ .[] | select(.type == "assistant")
              | .message.content[]? | select(.type == "text") | .text ]
            | last // empty' 2>/dev/null | head -c 300)
    fi
    [ -n "$BODY" ] || BODY="Claude finished and is waiting for you."
else
    TITLE="$REPO: needs input"
    BODY=$(field .message)
    [ -n "$BODY" ] || BODY="Claude needs your attention."
fi

nohup timeout 20 /opt/scripts/notify.sh "$TITLE" "$BODY" >/dev/null 2>&1 &
exit 0
