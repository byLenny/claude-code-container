#!/bin/bash
# Bound to prefix+y in tmux.conf (and the "Last out" key-bar button): copy
# the output of the last finished shell command to the clipboard.
#
# Finds shell prompts in the pane's scrollback (dev@host:/path$ style) and
# takes the text between the previous prompt and the current one. If a
# command is still running, takes everything after the latest prompt.
# Goes out as OSC 52 (tmux load-buffer -w), which the browser terminal's
# key-bar script writes to the real clipboard.
set -euo pipefail

PANE="${1:-}"
[ -n "$PANE" ] || exit 0

OUT=$(tmux capture-pane -p -J -t "$PANE" -S - | awk '
    { line[NR] = $0 }
    $0 ~ /^[^[:space:]]+@[^[:space:]]+:[^$#]*[$#]( |$)/ { prompt[++n] = NR }
    END {
        if (n < 1) exit 1
        last = NR
        while (last > 0 && line[last] == "") last--
        if (prompt[n] == last && n >= 2) { from = prompt[n-1]; to = prompt[n] - 1 }
        else { from = prompt[n]; to = last }
        for (i = from + 1; i <= to; i++) print line[i]
    }') || {
    tmux display-message "Copy last output: no shell prompt found"
    exit 0
}

# Drop trailing blank lines.
OUT=$(printf '%s\n' "$OUT" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')
if [ -z "$OUT" ]; then
    tmux display-message "Copy last output: last command printed nothing"
    exit 0
fi

printf '%s\n' "$OUT" | tmux load-buffer -w -
tmux display-message "Copied last output ($(printf '%s\n' "$OUT" | wc -l) lines)"
