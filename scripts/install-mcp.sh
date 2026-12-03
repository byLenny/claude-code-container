#!/bin/bash
# Registers the Playwright MCP server (headless browser tool) in the 'dev'
# user's Claude Code config, at user scope, so every session -- including
# ones started from the Claude app -- gets its own browser: Claude Code
# launches one MCP server process per session, and --isolated keeps each
# one's profile in memory so concurrent sessions don't collide.
#
# Runs as 'dev' at every container start (the registration lives in the
# claude-config volume, but re-running keeps it matching the current
# proxy settings). A no-op unless the image has playwright-mcp, i.e. the
# 'full' IMAGE_VARIANT.
set -euo pipefail

if ! command -v playwright-mcp >/dev/null 2>&1; then
    # slim image (or no browser): drop any stale registration quietly
    claude mcp remove --scope user playwright >/dev/null 2>&1 || true
    echo "    No headless browser in this image (IMAGE_VARIANT=slim) — skipping."
    exit 0
fi

# --no-sandbox: Chromium's own sandbox needs privileges (user namespaces
# or SYS_ADMIN) a default container doesn't grant. The container is the
# isolation boundary here, but web content a session opens is untrusted.
args=(--headless --isolated --no-sandbox --browser chromium)

# With the egress filter on, Chromium must go through the allowlist proxy
# (the firewall blocks its direct connections), so pass it explicitly
# instead of relying on the browser to read the environment.
if [ -n "${HTTPS_PROXY:-}" ]; then
    args+=(--proxy-server "$HTTPS_PROXY")
fi

claude mcp remove --scope user playwright >/dev/null 2>&1 || true
claude mcp add --scope user playwright -- playwright-mcp "${args[@]}" >/dev/null
echo "    Playwright MCP registered (headless Chromium, one browser per session)."
