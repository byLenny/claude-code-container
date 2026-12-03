#!/bin/bash
set -euo pipefail

WORKSPACE=/workspace
DEVTOOLS_DIR="$WORKSPACE/.devtools"
PACKAGES_FILE="$DEVTOOLS_DIR/packages.txt"
GENERATED_DIR=/etc/supervisor/generated
CLAUDE_HOME=/home/dev/.claude
LOG_DIR=/var/log/claude-sessions

mkdir -p "$DEVTOOLS_DIR" "$GENERATED_DIR" "$LOG_DIR"
touch "$PACKAGES_FILE"
chown -R dev:dev "$DEVTOOLS_DIR" "$LOG_DIR"

# Back-compat: this used to be called TTYD_TOKEN, before it also gated the
# web dashboard rather than just the browser terminal. Accept the old name
# for now so an existing .env doesn't silently lose its login (and expose
# the dashboard's controls) on upgrade -- rename it to WEB_TOKEN in .env
# when convenient; this fallback will be removed eventually.
if [ -z "${WEB_TOKEN:-}" ] && [ -n "${TTYD_TOKEN:-}" ]; then
    export WEB_TOKEN="$TTYD_TOKEN"
    echo "!! TTYD_TOKEN is deprecated — rename it to WEB_TOKEN in .env." >&2
fi

echo "==> [1/7] Checking GitHub authentication"
# Ahead of the self-update below, so it can reach a private fork too.
if [ -n "${GH_TOKEN:-}" ]; then
    # gh reads GH_TOKEN from the environment automatically — this just
    # wires plain `git clone`/`git push` over https to use it too, so
    # both `gh repo clone` and Claude Code's own git commands work.
    su -s /bin/bash -c 'gh auth setup-git' dev && \
        echo "    GH_TOKEN found — gh and git are authenticated for the 'dev' user." || \
        echo "    !! GH_TOKEN is set but 'gh auth setup-git' failed — check the token is valid."
else
    echo "    No GH_TOKEN set — clone-repo/list-repos and private-repo git"
    echo "    clones won't work until one is added to .env. Public repos"
    echo "    over https still work without it."
fi

echo "==> [2/7] Self-update from origin"
# /opt/app is a git checkout of this project (see the Dockerfile); pull the
# branch it tracks so a plain container restart picks up new commits without
# a rebuild. Never fatal -- offline, the image's own copy is used. Set
# AUTO_UPDATE=0 in .env to skip this on boot (the dashboard's update button
# and `update-self` still work). ENTRYPOINT_REEXEC stops the re-exec below
# from looping.
if [ "${AUTO_UPDATE:-1}" = "0" ]; then
    echo "    AUTO_UPDATE=0 — skipping."
elif [ -n "${ENTRYPOINT_REEXEC:-}" ]; then
    echo "    (just updated before the re-exec)"
else
    entrypoint_before=$(sha256sum /opt/entrypoint.sh)
    # Proxy variables (set by the optional egress filter) are unset: the
    # proxy isn't running yet, so this step goes direct, like the package one.
    su -s /bin/bash -c 'env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy bash /opt/scripts/update-self.sh --boot' dev || \
        echo "!! Self-update failed — continuing with the code already here."
    # This script may itself have just been replaced, and bash reads it
    # incrementally -- start over from the new copy rather than continuing
    # with a stale one.
    if [ "$(sha256sum /opt/entrypoint.sh)" != "$entrypoint_before" ]; then
        echo "    entrypoint.sh changed — restarting it."
        ENTRYPOINT_REEXEC=1 exec /opt/entrypoint.sh
    fi
fi

echo "==> [3/7] Re-applying approved packages from $PACKAGES_FILE"
# Non-interactive: this file only ever contains packages that were already
# reviewed via install-packages.sh, so re-provisioning them on every boot
# (needed because plain container recreation loses anything installed ad hoc)
# does not need another confirmation prompt. Requests queued with add-package
# live in packages.pending.txt instead and are NOT touched here: --yes never
# approves anything. It only reports how many are waiting.
# Proxy variables (set by the optional egress filter) are unset here: the
# proxy isn't running yet, and this root-side step is deliberately direct.
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy \
    bash /opt/scripts/install-packages.sh --yes || \
    echo "!! Some approved packages failed to install — check the list for typos or a missing toolchain."
rm -rf /var/lib/apt/lists/*

echo "==> [4/7] Checking for optional Docker socket access"
DOCKER_SOCK=/var/run/docker.sock
if [ -S "$DOCKER_SOCK" ]; then
    SOCK_GID=$(stat -c '%g' "$DOCKER_SOCK")
    GROUP_NAME=$(getent group "$SOCK_GID" | cut -d: -f1)
    if [ -z "$GROUP_NAME" ]; then
        GROUP_NAME=docker
        groupadd -g "$SOCK_GID" "$GROUP_NAME" 2>/dev/null || groupadd "$GROUP_NAME"
    fi
    usermod -aG "$GROUP_NAME" dev
    echo "    docker.sock detected (gid $SOCK_GID) — 'dev' added to group '$GROUP_NAME'."
    echo "    Claude Code inside this container can now build/run containers."
else
    echo "    (not mounted — this container has no Docker access. See"
    echo "     docker-compose.docker-access.yml to enable it.)"
fi

echo "==> [5/7] Checking Claude Code authentication"
mkdir -p "$CLAUDE_HOME"
# Tell every session how to ask for tools (add-package, reviewed by the user).
# A user-level rules file, so it applies in every repo without touching the
# user's own ~/.claude/CLAUDE.md. Overwritten on each boot: it's managed here.
mkdir -p "$CLAUDE_HOME/rules"
cp /opt/scripts/devtools-rules.md "$CLAUDE_HOME/rules/devtools.md"
chown -R dev:dev /home/dev
AUTHENTICATED=0
if find "$CLAUDE_HOME" -maxdepth 1 -iname '*credential*' -o -iname '*.session*' 2>/dev/null | grep -q .; then
    AUTHENTICATED=1
fi

if [ "$AUTHENTICATED" -eq 0 ]; then
    cat <<'EOF'

    ############################################################
    #  No saved Claude Code login found in the claude-config    #
    #  volume yet. Remote Control needs a one-time interactive  #
    #  OAuth login (headless tokens are not accepted for it).   #
    #                                                            #
    #  Run this once, either:                                    #
    #   - from the host:                                         #
    #       docker exec -it claude-dev sudo -u dev claude        #
    #       then run /login inside it.                           #
    #   - or, if WEB_TOKEN is set in .env, from the browser      #
    #       terminal at http://<host>:7681 (see SETUP.md), then  #
    #       run `claude` and /login inside it                    #
    #                                                            #
    #  Then restart, and approve each repo once with:            #
    #    docker exec -it claude-dev sudo -u dev approve-repo X   #
    ############################################################

EOF
else
    echo "    Found persisted login — sessions will authenticate automatically."
fi

# First-start defaults (git identity, user-level CLAUDE.md) -- see bootstrap.sh.
su -s /bin/bash -c 'bash /opt/scripts/bootstrap.sh' dev || \
    echo "    !! bootstrap.sh failed — continuing without first-start defaults."

# Agent rules and skills from /agent-config (a bind-mounted folder, usually a
# git repo) -- pulled and linked into ~/.claude. See sync-agent-config.sh.
# Proxy variables are unset (the egress proxy isn't up yet), and with
# AUTO_UPDATE=0 it only links, never touching the network.
ln -sf /opt/scripts/sync-agent-config.sh /usr/local/bin/sync-agent-config
if [ -d /agent-config ]; then
    # A folder created on the host is often root- or host-user-owned; 'dev'
    # has to be able to write it to pull into it and commit from it.
    su -s /bin/bash -c 'test -w /agent-config' dev || chown -R dev:dev /agent-config
    sync_args=""
    [ "${AUTO_UPDATE:-1}" = "0" ] && sync_args="--no-pull"
    su -s /bin/bash -c "env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy bash /opt/scripts/sync-agent-config.sh $sync_args" dev || \
        echo "    !! sync-agent-config failed — continuing without it."
fi

# Push-notification hooks (Stop / Notification) for every session. Merged
# into the persisted settings.json; they no-op unless NOTIFY_URLS is set.
su -s /bin/bash -c 'bash /opt/scripts/install-hooks.sh' dev || \
    echo "    !! Could not register notification hooks — push notifications won't fire."
su -s /bin/bash -c 'bash /opt/scripts/install-mcp.sh' dev || \
    echo "    !! Could not register the headless browser tool."
if [ -n "${NOTIFY_URLS:-}" ]; then
    echo "    Push notifications enabled (NOTIFY_URLS set). Test: docker exec -it claude-dev sudo -u dev notify --test"
fi

echo "==> [6/7] Configuring browser terminal"
bash /opt/scripts/gen-supervisor-terminal.sh

echo "==> [7/7] Generating one Remote Control server per repo in $WORKSPACE"
bash /opt/scripts/gen-supervisor-repos.sh

echo "==> Egress filter (optional)"
bash /opt/scripts/setup-egress.sh

exec /usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf
