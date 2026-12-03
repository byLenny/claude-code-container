#!/bin/bash
# Keeps a folder of agent rules and skills -- /agent-config, bind-mounted
# from ./agent-config on the host -- in sync with a git remote, and makes
# Claude Code pick its contents up.
#
#   sync-agent-config              pull (if it's a repo), then link
#   sync-agent-config --no-pull    only link; never touches the network
#
# Layout of the folder (it mirrors ~/.claude; every kind is optional):
#
#   skills/<name>/SKILL.md     one folder per skill
#   rules/<name>.md            always-on instructions, every repo
#   agents/<name>.md           subagent definitions
#   commands/<name>.md         slash commands
#
# Each entry is symlinked into ~/.claude/<kind>/ (the claude-config volume),
# so editing a file in /agent-config takes effect without re-running this,
# and only a *new* or *removed* entry needs a re-link. Entries that already
# exist there and weren't made by this script (the managed rules/devtools.md,
# a skill you installed by hand) are left alone, with a warning.
#
# Getting a repo in there, either way:
#   - clone it yourself into ./agent-config on the host, or
#   - set AGENT_CONFIG_REPO ("owner/repo" or a full URL, plus optionally
#     AGENT_CONFIG_BRANCH) in .env and this clones it into the folder the
#     first time, while the folder is still empty.
# After that it is a plain git checkout: edit, commit and push from inside
# the container (GH_TOKEN covers private repos) or from the host. A pull
# is fast-forward only and skipped while there are uncommitted changes, so
# local work is never overwritten or merged behind your back.
set -euo pipefail
shopt -s nullglob

SRC="${AGENT_CONFIG_DIR:-/agent-config}"
CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
KINDS=(skills rules agents commands)

pull=1
for arg in "$@"; do
    case "$arg" in
        --no-pull) pull=0 ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [ ! -d "$SRC" ]; then
    echo "$SRC isn't mounted (see docker-compose.yml) — nothing to sync."
    exit 0
fi

# The folder usually belongs to whoever created it on the host, not to 'dev'.
if ! git config --global --get-all safe.directory 2>/dev/null | grep -qxF "$SRC"; then
    git config --global --add safe.directory "$SRC"
fi

g() { git -C "$SRC" "$@"; }
is_repo() { g rev-parse --git-dir >/dev/null 2>&1; }

# --- clone into an empty folder ---------------------------------------------
repo="${AGENT_CONFIG_REPO:-}"
if [ -n "$repo" ] && ! is_repo; then
    if [ -n "$(ls -A "$SRC")" ]; then
        echo "!! AGENT_CONFIG_REPO is set but $SRC isn't empty and isn't a git repo —" >&2
        echo "!! not cloning over it. Empty the folder, or clone into it yourself." >&2
    else
        case "$repo" in
            *://*|git@*) url="$repo" ;;
            *) url="https://github.com/${repo%.git}.git" ;;
        esac
        echo "Cloning $url into $SRC..."
        clone_args=()
        if [ -n "${AGENT_CONFIG_BRANCH:-}" ]; then
            clone_args=(--branch "$AGENT_CONFIG_BRANCH")
        fi
        timeout 120 git clone --quiet "${clone_args[@]}" "$url" "$SRC"
    fi
fi

# --- pull -------------------------------------------------------------------
if is_repo && [ "$pull" -eq 1 ]; then
    before=$(g rev-parse --short HEAD 2>/dev/null || echo none)
    if ! g diff --quiet || ! g diff --cached --quiet; then
        echo "!! $SRC has uncommitted changes — not pulling. Commit or stash them."
    elif ! g rev-parse --abbrev-ref '@{upstream}' >/dev/null 2>&1; then
        echo "$SRC has no upstream branch — not pulling."
    elif timeout 60 git -C "$SRC" pull --ff-only --quiet; then
        after=$(g rev-parse --short HEAD)
        if [ "$before" = "$after" ]; then
            echo "Agent config is up to date ($after)."
        else
            echo "Agent config updated $before -> $after."
        fi
    else
        echo "!! Could not fast-forward $SRC (offline, diverged, or no access?) —" >&2
        echo "!! using what's already there." >&2
    fi
fi

# --- link into ~/.claude ----------------------------------------------------
summary=()
for kind in "${KINDS[@]}"; do
    dest="$CLAUDE_HOME/$kind"
    mkdir -p "$dest"
    count=0

    # Drop links we made earlier whose target has since been removed/renamed.
    for link in "$dest"/*; do
        [ -L "$link" ] || continue
        [ -e "$link" ] && continue
        case "$(readlink "$link")" in
            "$SRC"/*) rm -f "$link"; echo "Removed stale link $kind/$(basename "$link")." ;;
        esac
    done

    for entry in "$SRC/$kind"/*; do
        # A skill is a folder; everything else is a file (commands may also
        # be folders, for namespacing).
        if [ "$kind" = skills ] && [ ! -d "$entry" ]; then
            continue
        fi
        link="$dest/$(basename "$entry")"
        if [ -L "$link" ]; then
            current=$(readlink "$link")
            if [ "$current" != "$entry" ]; then
                case "$current" in
                    "$SRC"/*) ln -sfn "$entry" "$link" ;;
                    *) echo "!! $kind/$(basename "$entry") already links elsewhere — skipping." >&2; continue ;;
                esac
            fi
        elif [ -e "$link" ]; then
            echo "!! $link already exists and isn't managed here — skipping." >&2
            continue
        else
            ln -s "$entry" "$link"
        fi
        count=$((count + 1))
    done
    summary+=("$count $kind")
done

echo "Linked into $CLAUDE_HOME: ${summary[*]}."
