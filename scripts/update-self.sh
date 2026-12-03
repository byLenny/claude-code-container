#!/bin/bash
# Updates this container's own code (entrypoint, scripts/, webui/,
# supervisord.conf) to the latest commit of the branch it was built from --
# normally main -- and optionally restarts the container to apply it.
#
#   update-self                 fetch + apply the update, no restart
#   update-self --check         only report; exit 10 if an update is available
#   update-self --restart       fetch + apply, then restart the container
#   update-self --boot          used by entrypoint.sh: like the plain form,
#                               but never fails (an offline start must still
#                               come up with the code the image shipped with)
#
# The code lives in a git checkout at /opt/app (cloned at image build time;
# /opt/scripts, /opt/webui and /opt/entrypoint.sh point into it). Local
# changes in that checkout are discarded -- it is a deployment copy, not a
# place to edit.
#
# Restart works by shutting supervisord (PID 1) down: the container exits
# and `restart: unless-stopped` in docker-compose.yml brings it back, which
# re-runs entrypoint.sh against the updated code. Without a restart policy
# the container would just stop, so keep it.
#
# What an update cannot change is the image itself: the Dockerfile
# (toolchain, Claude Code version, Python deps). If those differ from what
# the image was built from, this says so -- fix with
# `docker compose up -d --build` on the host.
set -euo pipefail

# Overridable only so the script can be exercised against a scratch checkout.
APP_DIR="${APP_DIR:-/opt/app}"
BUILD_REV_FILE="${BUILD_REV_FILE:-/opt/app-build-rev}"
SUPERVISORCTL=(supervisorctl -c /etc/supervisor/conf.d/supervisord.conf)
CHECK_EXIT_UPDATE_AVAILABLE=10

usage() {
    sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'
}

check_only=0
restart=0
on_boot=0
for arg in "$@"; do
    case "$arg" in
        --check) check_only=1 ;;
        --restart) restart=1 ;;
        --boot) on_boot=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; usage >&2; exit 2 ;;
    esac
done
if [ "$check_only" -eq 1 ] && [ "$restart" -eq 1 ]; then
    echo "--check and --restart can't be combined." >&2
    exit 2
fi

g() { git -C "$APP_DIR" "$@"; }

# $1 is where the checkout is heading (HEAD after applying, origin/<branch>
# when only checking). Warns if the files the image bakes in differ from the
# ones it was built with.
warn_if_rebuild_needed() {
    local target="$1" build_rev
    build_rev=$(cat "$BUILD_REV_FILE" 2>/dev/null || true)
    [ -n "$build_rev" ] || return 0
    g cat-file -e "${build_rev}^{commit}" 2>/dev/null || return 0
    if ! g diff --quiet "$build_rev" "$target" -- Dockerfile webui/requirements.txt; then
        echo "!! The Dockerfile or webui/requirements.txt changed since this image was"
        echo "!! built (${build_rev:0:7}). Scripts and the dashboard update fine without"
        echo "!! it, but to pick up the rest, run on the host:"
        echo "!!     docker compose up -d --build"
    fi
}

if ! g rev-parse --git-dir >/dev/null 2>&1; then
    echo "!! $APP_DIR is not a git checkout — this image predates self-update;" >&2
    echo "!! rebuild it once with: docker compose up -d --build" >&2
    [ "$on_boot" -eq 1 ] && exit 0
    exit 1
fi

branch=$(g symbolic-ref --short HEAD)
echo "Checking origin/$branch for updates..."
# Bounded, so a flaky network can't hang container startup.
if ! timeout 30 git -C "$APP_DIR" fetch --quiet origin \
        "+refs/heads/$branch:refs/remotes/origin/$branch"; then
    echo "!! Could not fetch origin/$branch (offline, or no access?)." >&2
    if [ "$on_boot" -eq 1 ]; then
        echo "!! Continuing with the code already in the image." >&2
        exit 0
    fi
    exit 1
fi

current=$(g rev-parse HEAD)
latest=$(g rev-parse "origin/$branch")

if [ "$current" = "$latest" ]; then
    echo "Already up to date at ${current:0:7} ($(g log -1 --format=%s HEAD))."
    warn_if_rebuild_needed HEAD
    updated=0
else
    echo "Update available: ${current:0:7} -> ${latest:0:7}"
    g log --format='  %h %s' --max-count=20 "$current..$latest" || true
    if [ "$check_only" -eq 1 ]; then
        warn_if_rebuild_needed "origin/$branch"
        exit "$CHECK_EXIT_UPDATE_AVAILABLE"
    fi
    g reset --hard --quiet "origin/$branch"
    # Windows checkouts commit scripts as 100644, so git can't be trusted to
    # leave them executable.
    chmod +x "$APP_DIR"/scripts/*.sh "$APP_DIR"/entrypoint.sh
    echo "Updated to ${latest:0:7}."
    warn_if_rebuild_needed HEAD
    updated=1
fi

if [ "$check_only" -eq 1 ]; then
    exit 0
fi

if [ "$restart" -eq 1 ]; then
    echo "Restarting the container in a few seconds — every Remote Control server"
    echo "and terminal session in it stops and comes back up."
    # Detached, and delayed so the caller (the dashboard, a docker exec) can
    # report back first. 'dev' can't signal supervisord (root) directly, but
    # its XML-RPC interface is open on localhost -- see rescan-repos.sh.
    setsid bash -c 'sleep 3; exec "$@"' _ "${SUPERVISORCTL[@]}" shutdown \
        </dev/null >/dev/null 2>&1 &
elif [ "$updated" -eq 1 ] && [ "$on_boot" -eq 0 ]; then
    echo "Restart to apply it:  update-self --restart"
fi
