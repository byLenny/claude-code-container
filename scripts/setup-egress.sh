#!/bin/bash
# Optional egress filter, applied at container start (as root, from
# entrypoint.sh) only when EGRESS_FILTER=1 -- see
# docker-compose.egress-filter.yml. Two layers:
#
#  1. egress-proxy.py: a localhost HTTP(S) proxy that only forwards to
#     hosts in /workspace/.devtools/egress-allowlist.txt (editable from the
#     dashboard). Sessions are pointed at it via HTTP(S)_PROXY.
#  2. iptables: the 'dev' user (every Claude session and terminal) may only
#     talk to loopback, so a tool that ignores the proxy settings simply
#     fails instead of bypassing the allowlist. Needs the NET_ADMIN
#     capability; without it the filter degrades to proxy-only (advisory),
#     which the dashboard reports.
#
# Root-owned processes (this entrypoint's apt step) are not filtered.
set -euo pipefail

GENERATED_DIR=/etc/supervisor/generated
LOG_DIR=/var/log/claude-sessions
CONF="$GENERATED_DIR/egress-proxy.conf"
STATUS=/run/egress-status
ALLOWLIST=/workspace/.devtools/egress-allowlist.txt

rm -f "$CONF" "$STATUS"

if [ "${EGRESS_FILTER:-0}" != "1" ]; then
    echo "    Egress filter off (set up via docker-compose.egress-filter.yml)."
    exit 0
fi

mkdir -p "$GENERATED_DIR" "$LOG_DIR" "$(dirname "$ALLOWLIST")"
if [ ! -e "$ALLOWLIST" ]; then
    cat > "$ALLOWLIST" <<'LIST'
# Hosts Claude sessions may reach. One per line; "*.example.com" matches
# subdomains. Edited from the dashboard or by hand; applied immediately.
# Only ports 80 and 443 are ever allowed.

# Anthropic / Claude Code / Remote Control
*.anthropic.com
claude.ai
*.claude.ai
claude.com
*.claude.com

# GitHub (git over https, gh, release downloads)
github.com
*.github.com
*.githubusercontent.com

# Other git hosts
gitlab.com
*.gitlab.com
bitbucket.org
*.bitbucket.org
codeberg.org

# JavaScript: npm, Yarn, Node.js
registry.npmjs.org
registry.yarnpkg.com
nodejs.org

# Python
pypi.org
files.pythonhosted.org

# Java / Kotlin / Scala: SDKMAN, Maven Central, Gradle
api.sdkman.io
*.sdkman.io
repo1.maven.org
repo.maven.apache.org
services.gradle.org
downloads.gradle.org
plugins.gradle.org

# Rust (crates.io)
crates.io
index.crates.io
static.crates.io

# Go
proxy.golang.org
sum.golang.org
go.dev
dl.google.com

# Ruby
rubygems.org
index.rubygems.org
*.rubygems.org

# PHP (Composer)
packagist.org
repo.packagist.org

# .NET (NuGet)
api.nuget.org
*.nuget.org

# Dart / Elixir
pub.dev
hex.pm
repo.hex.pm

# Container images (Docker Hub, GitHub Container Registry)
registry-1.docker.io
auth.docker.io
production.cloudflare.docker.com
ghcr.io

# Debian packages
deb.debian.org
security.debian.org
LIST
    chown dev:dev "$ALLOWLIST"
fi

cat > "$CONF" <<EOF2
[program:egress-proxy]
command=python3 /opt/scripts/egress-proxy.py
user=egress
autostart=true
autorestart=true
startretries=1000
environment=HTTP_PROXY="",HTTPS_PROXY="",http_proxy="",https_proxy=""
stdout_logfile=${LOG_DIR}/egress.log
stderr_logfile=${LOG_DIR}/egress.log
stdout_logfile_maxbytes=1MB
stdout_logfile_backups=1
EOF2

apply_rules() {
    local ipt=$1
    "$ipt" -N EGRESS_DEV 2>/dev/null || "$ipt" -F EGRESS_DEV
    "$ipt" -A EGRESS_DEV -o lo -j ACCEPT
    # replies on connections the dashboard/terminal accepted
    "$ipt" -A EGRESS_DEV -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    "$ipt" -A EGRESS_DEV -j REJECT
    "$ipt" -C OUTPUT -m owner --uid-owner dev -j EGRESS_DEV 2>/dev/null ||
        "$ipt" -I OUTPUT 1 -m owner --uid-owner dev -j EGRESS_DEV
}

enforced=1
apply_rules iptables 2>/dev/null || enforced=0
if [ -e /proc/net/if_inet6 ]; then
    apply_rules ip6tables 2>/dev/null || enforced=0
fi

if [ "$enforced" -eq 1 ]; then
    echo enforced > "$STATUS"
    echo "    Egress filter ON and enforced: 'dev' can only reach the allowlist via the proxy."
else
    echo proxy-only > "$STATUS"
    echo "    !! Egress filter is proxy-only: iptables rules could not be applied"
    echo "       (is NET_ADMIN granted? see docker-compose.egress-filter.yml)."
    echo "       Tools that ignore HTTP(S)_PROXY are NOT blocked."
fi
chmod 644 "$STATUS"
