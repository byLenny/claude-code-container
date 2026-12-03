#!/bin/bash
# Send a push notification through Apprise (https://github.com/caronc/apprise)
# to every service listed in NOTIFY_URLS. Usage:
#   notify "Title" "Body text"
#   notify --test
# NOTIFY_URLS holds one or more Apprise URLs separated by spaces or commas,
# e.g. ntfy://my-topic  or  pbul://<token>  -- see .env.example.
set -euo pipefail

if [ "${1:-}" = "--test" ]; then
    set -- "claude-dev test" "Push notifications are working."
fi

TITLE="${1:-}"
BODY="${2:-}"
if [ -z "$TITLE" ] || [ -z "$BODY" ]; then
    echo "Usage: notify \"Title\" \"Body\"   |   notify --test" >&2
    exit 2
fi

if [ -z "${NOTIFY_URLS:-}" ]; then
    echo "NOTIFY_URLS is not set -- add it to .env (see .env.example)." >&2
    exit 1
fi

# Split on commas/whitespace into separate arguments on purpose.
# shellcheck disable=SC2046
exec apprise -t "$TITLE" -b "$BODY" $(printf '%s' "$NOTIFY_URLS" | tr ',' ' ')
