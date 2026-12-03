#!/bin/bash
# Prints a short, secret-free summary of what this container can do right
# now: toolchains, enabled features, and how to extend them. Used two ways:
#   - as a Claude Code SessionStart hook (stdout becomes session context),
#     registered by install-hooks.sh, so Claude knows its own environment;
#   - by the dashboard's "Environment" panel.
# Reports only yes/no and counts, never tokens or URLs.
set -uo pipefail

WORKSPACE=${WORKSPACE:-/workspace}
have() { command -v "$1" >/dev/null 2>&1; }
ver() { "$@" 2>&1 | head -n1; }

echo "# Environment (claude-dev container)"
echo
echo "You run as user \`dev\` in a Docker container. Only \`$WORKSPACE\` and \`~/.claude\` persist across container recreation."
echo

repos=$(find "$WORKSPACE" -maxdepth 2 -name .git -prune 2>/dev/null | sed "s#^$WORKSPACE/##; s#/\.git\$##" | sort | paste -sd, -)
echo "## Repos"
echo "- in $WORKSPACE: ${repos:-none yet}"
echo "- each session works in its own git worktree of one repo; use \`/add-dir $WORKSPACE/<other>\` to reach another"
echo

echo "## Tools"
have node && echo "- node $(ver node --version), npm $(ver npm --version)"
have python3 && echo "- $(ver python3 --version), pip"
have git && echo "- $(ver git --version); gh CLI present; GitHub token configured: $([ -n "${GH_TOKEN:-}" ] && echo yes || echo no)"
if [ -d "$HOME/.sdkman/candidates/java" ]; then
    jdks=$(find "$HOME/.sdkman/candidates/java" -mindepth 1 -maxdepth 1 -type d ! -name current -printf '%f\n' 2>/dev/null | sort | paste -sd' ' -)
    echo "- Java via SDKMAN: ${jdks:-none installed (sdk install java <version>)}"
fi
if have gcc; then echo "- C/C++ toolchain: yes"; else echo "- C/C++ toolchain: no (add-package build-essential)"; fi
echo "- also: ripgrep, jq, tmux, shellcheck, curl, wget, zip/unzip"
if have docker && [ -S /var/run/docker.sock ]; then
    echo "- Docker: CLI + host socket available (can build/run containers)"
else
    echo "- Docker: not available (no socket mounted)"
fi
echo

echo "## Features"
case "$(cat /run/egress-status 2>/dev/null)" in
    enforced) echo "- Network: RESTRICTED to an allowlist ($(grep -cvE '^\s*(#|$)' "$WORKSPACE/.devtools/egress-allowlist.txt" 2>/dev/null || echo 0) entries, ports 80/443 via proxy). A blocked host fails with 403; ask the user to allow it in the dashboard's Network allowlist." ;;
    proxy-only) echo "- Network: allowlist proxy active but not firewall-enforced" ;;
    *) echo "- Network: unrestricted" ;;
esac
echo "- Push notifications: $([ -n "${NOTIFY_URLS:-}" ] && echo "on (you finishing or needing input pings the user's phone)" || echo off)"
if [ -d /agent-config ] && [ -n "$(ls -A /agent-config 2>/dev/null)" ]; then
    skills=$(find /agent-config/skills -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
    echo "- Agent config: /agent-config ($skills skills; its rules/, agents/, commands/ are linked into ~/.claude). $([ -e /agent-config/.git ] && echo "It is a git repo: edit there, then commit and push to share a change; \`sync-agent-config\` pulls updates." || echo "Not a git repo.")"
fi
echo "- Agent board: dashboard task queue runs headless sessions in worktrees on branch board/<id>"
if have playwright-mcp; then
    echo "- Headless browser: available as an MCP tool"
else
    echo "- Headless browser: not installed"
fi
echo

echo "## Extending"
echo "- apt packages: \`add-package <pkg>\` then \`install-packages\` (kept across rebuilds)"
echo "- Java: \`sdk install java <version>\` (lost if the container is recreated)"
echo "- Not allowed: sudo for anything except apt/apt-get"
