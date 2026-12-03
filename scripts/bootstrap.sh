#!/bin/bash
# Runs as 'dev' at every container start (from entrypoint.sh).
#
# Two kinds of setup, kept apart on purpose:
#
#  * Every start: git identity. ~/.gitconfig lives in the container's own
#    filesystem, not in a volume, so it is lost on container recreation and
#    must be re-applied from GIT_USER_NAME / GIT_USER_EMAIL each time.
#
#  * Once only: seeding ~/.claude/CLAUDE.md (user-level memory template).
#    ~/.claude is the claude-config volume, so this persists. A sentinel
#    file records that seeding ran, so a CLAUDE.md you later edit OR delete
#    is never recreated or clobbered. Delete the sentinel to re-seed (an
#    existing CLAUDE.md is still never overwritten).
set -euo pipefail

CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SENTINEL="$CLAUDE_HOME/.bootstrapped"
MEMORY="$CLAUDE_HOME/CLAUDE.md"

mkdir -p "$CLAUDE_HOME"

# --- every start: git identity -------------------------------------------
if [ -n "${GIT_USER_NAME:-}" ]; then
    git config --global user.name "$GIT_USER_NAME"
fi
if [ -n "${GIT_USER_EMAIL:-}" ]; then
    git config --global user.email "$GIT_USER_EMAIL"
fi
if [ -n "${GIT_USER_NAME:-}${GIT_USER_EMAIL:-}" ]; then
    echo "    Git identity set from GIT_USER_NAME / GIT_USER_EMAIL."
fi

# --- once: seed the user-level CLAUDE.md ---------------------------------
if [ -e "$SENTINEL" ]; then
    echo "    Already bootstrapped ($SENTINEL) — leaving $CLAUDE_HOME as is."
    exit 0
fi

if [ -e "$MEMORY" ]; then
    echo "    $MEMORY already exists — not overwriting it."
else
    cat > "$MEMORY" <<'TEMPLATE'
# Environment notes (seeded once by claude-dev; edit freely)

You are running inside the claude-dev Docker container, as the non-root
user `dev`.

- Repos live in `/workspace/<name>`. Each has its own Remote Control server;
  sessions started from the app get their own git worktree.
- `sudo` is limited to `apt-get` and `apt`. To keep a package across
  container rebuilds, run `add-package <pkg>` and then `install-packages`
  instead of installing it ad hoc.
- `git` and `gh` are authenticated if the operator set `GH_TOKEN`.
- Docker is only available if the operator mounted the Docker socket.
- Anything outside `/workspace` and `~/.claude` is lost when the container
  is recreated.
TEMPLATE
    echo "    Seeded $MEMORY."
fi

date -u +%Y-%m-%dT%H:%M:%SZ > "$SENTINEL"
