FROM debian:12-slim

ENV DEBIAN_FRONTEND=noninteractive
# "full" (default) preloads build-essential and JDK 17/21/latest. "slim"
# skips both for a much smaller image; install what a task needs on demand
# (add-package build-essential; sdk install java <version>). Set via
# IMAGE_VARIANT in .env -- see .env.example.
ARG IMAGE_VARIANT=full
# Bump deliberately for a newer ttyd release — checked against its
# published SHA256SUMS below, since (unlike the apt sources above) this
# is an unsigned GitHub release binary, not a gpg-verified repo.
ARG TTYD_VERSION=1.7.7

# --- Base toolchain -----------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
        git tmux curl wget ca-certificates sudo gnupg \
        python3 python3-pip python3-venv \
        ripgrep jq unzip zip less shellcheck iptables \
        supervisor \
    && curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

RUN if [ "$IMAGE_VARIANT" = "full" ]; then \
        apt-get update \
        && apt-get install -y --no-install-recommends build-essential \
        && rm -rf /var/lib/apt/lists/*; \
    fi

# --- Docker CLI only (no daemon) — used only if /var/run/docker.sock is  --
# bind-mounted at runtime via docker-compose.docker-access.yml. Installing
# the CLI here doesn't grant access on its own; entrypoint.sh checks for
# the socket and wires up group membership at container start.
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
        > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends docker-ce-cli \
    && rm -rf /var/lib/apt/lists/*

# --- GitHub CLI — used to authenticate git clones with GH_TOKEN ---------
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli.gpg \
    && chmod a+r /etc/apt/keyrings/githubcli.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# --- Headless browser tool: Playwright MCP + Chromium (full variant only) --
# Gives each Claude session a browser it can drive as an MCP tool (see
# scripts/install-mcp.sh, which registers it at start). Installed globally
# under /usr/local via an explicit --prefix because NPM_CONFIG_PREFIX
# (set further down, for 'dev') would otherwise redirect a root install.
# Chromium goes to a shared path so 'dev' can use what root installed.
# --with-deps pulls Chromium's system libraries via apt.
#
# UNVERIFIED: written without being able to run this build -- check it
# builds, then pin PLAYWRIGHT_MCP_VERSION to the version it resolved
# ("latest" here) like CLAUDE_CODE_VERSION is pinned.
ARG PLAYWRIGHT_MCP_VERSION=latest
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/pw-browsers
RUN if [ "$IMAGE_VARIANT" = "full" ]; then \
        npm install -g --prefix /usr/local "@playwright/mcp@${PLAYWRIGHT_MCP_VERSION}" \
        && apt-get update \
        && (cd /usr/local/lib/node_modules/@playwright/mcp \
            && npx --no-install playwright install --with-deps chromium) \
        && chmod -R a+rX /opt/pw-browsers \
        && rm -rf /var/lib/apt/lists/* \
        && playwright-mcp --help >/dev/null; \
    fi

# --- ttyd — browser-based terminal, gated by WEB_TOKEN ---------------------
# General-purpose multi-session shell access as 'dev' (see
# scripts/gen-supervisor-terminal.sh and scripts/terminal-attach.sh), used
# for the one-time Claude Code login among other things.
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
        amd64) TTYD_ARCH=x86_64 ;; \
        arm64) TTYD_ARCH=aarch64 ;; \
        armhf) TTYD_ARCH=armhf ;; \
        *) echo "Unsupported architecture for ttyd: $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/tsl0922/ttyd/releases/download/${TTYD_VERSION}/ttyd.${TTYD_ARCH}" \
        -o /usr/local/bin/ttyd; \
    curl -fsSL "https://github.com/tsl0922/ttyd/releases/download/${TTYD_VERSION}/SHA256SUMS" \
        -o /tmp/ttyd.sha256sums; \
    grep -E "[[:space:]]ttyd\.${TTYD_ARCH}\$" /tmp/ttyd.sha256sums \
        | sed "s#ttyd\.${TTYD_ARCH}#/usr/local/bin/ttyd#" \
        | sha256sum -c -; \
    rm -f /tmp/ttyd.sha256sums; \
    chmod +x /usr/local/bin/ttyd

# --- Non-root user with scoped sudo for package management --------------
# 'egress' runs the optional egress-filter proxy (scripts/egress-proxy.py);
# a separate uid so the iptables rule that confines 'dev' doesn't also
# confine the proxy itself.
RUN useradd -r -s /usr/sbin/nologin egress \
    && useradd -m -s /bin/bash dev \
    && echo "dev ALL=(ALL) NOPASSWD: /usr/bin/apt-get, /usr/bin/apt" > /etc/sudoers.d/dev-apt \
    && chmod 0440 /etc/sudoers.d/dev-apt

# `sudo -u dev <cmd>` (the documented login command, e.g.
# `docker exec -it claude-dev sudo -u dev claude`) does NOT set HOME to
# dev's home directory by default -- that only happens if the caller
# passes -H, or always_set_home is enabled, and neither is true out of
# the box. Without it, HOME stays whatever the invoking user's (root's)
# HOME was, i.e. /root -- so anything keyed off $HOME (npm's per-user
# .npmrc, Claude Code's own ~/.claude config dir, etc.) silently resolves
# to the wrong place when reached via sudo instead of `su`. Force it on
# globally so `sudo -u dev` behaves the way the docs assume.
RUN echo "Defaults always_set_home" > /etc/sudoers.d/always-set-home \
    && chmod 0440 /etc/sudoers.d/always-set-home

# --- Claude Code CLI — installed as 'dev' into a 'dev'-owned npm prefix --
# nodesource's npm has no non-root global prefix by default, so a plain
# `npm install -g` here would land under root-owned system dirs — exactly
# what makes `claude doctor` report auto-update as blocked and `claude
# install`/`npm install -g npm` fail with a permission error when run
# later from inside the running container as 'dev'. Pointing npm's global
# prefix at dev's own home instead means dev can manage global packages at
# runtime with no root/sudo involved.
#
# `sudo -u dev claude` (see README/SETUP) resets PATH to sudo's own
# secure_path, which doesn't include ~dev/.npm-global/bin, so the install
# below also symlinks the binary into /usr/local/bin — on every relevant
# PATH/secure_path, so `claude` resolves no matter how dev's shell was
# reached.
#
# The version is pinned and updates are blocked, so a release that changes
# CLI flags can't break the unattended servers. To upgrade, bump
# CLAUDE_CODE_VERSION, check the flags in gen-supervisor-repos.sh, and
# rebuild. env_keep carries DISABLE_UPDATES, CLAUDE_CONFIG_DIR and (when
# the optional egress filter sets them) the proxy variables through
# `sudo -u dev`, which would otherwise drop them.
#
# CLAUDE_CONFIG_DIR moves .claude.json (account details and per-repo trust)
# from ~/.claude.json into ~/.claude, the claude-config volume, so it
# survives container recreation.
#
# The prefix is also persisted in dev's own ~/.npmrc below, not just the
# env var above — belt-and-suspenders against any invocation path
# (present or future) that inherits dev's HOME correctly but not the
# rest of the container's environment.
ARG CLAUDE_CODE_VERSION=2.1.333
ENV NPM_CONFIG_PREFIX=/home/dev/.npm-global
ENV PATH="${NPM_CONFIG_PREFIX}/bin:${PATH}"
RUN mkdir -p "${NPM_CONFIG_PREFIX}" \
    && chown -R dev:dev "${NPM_CONFIG_PREFIX}" \
    && su -s /bin/bash -c "npm config set prefix ${NPM_CONFIG_PREFIX}" dev \
    && su -s /bin/bash -c "npm install -g @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" dev \
    && ln -sf "${NPM_CONFIG_PREFIX}/bin/claude" /usr/local/bin/claude \
    && echo 'Defaults env_keep += "DISABLE_UPDATES CLAUDE_CONFIG_DIR HTTP_PROXY HTTPS_PROXY http_proxy https_proxy NO_PROXY no_proxy"' > /etc/sudoers.d/keep-claude-env \
    && chmod 0440 /etc/sudoers.d/keep-claude-env
ENV DISABLE_UPDATES=1
ENV CLAUDE_CONFIG_DIR=/home/dev/.claude

# --- SDKMAN + JDKs (17, 21 LTS + current latest) -------------------------
# Non-LTS Java releases (18-20, 22-24, ...) get pulled from every
# distributor once the next one supersedes them — none of them are
# downloadable from anywhere anymore. Only the LTS releases plus whatever's
# currently latest stay realistically installable long-term, so that's what
# this preloads. Bump these identifiers periodically; see current ones with:
#   curl -s https://api.sdkman.io/2/candidates/java/linux/versions/list
ARG JDK17_VERSION=17.0.20-tem
ARG JDK21_VERSION=21.0.12+1.1-tem
ARG JDK_LATEST_VERSION=26.0.2+1.1-tem
RUN export IMAGE_VARIANT="${IMAGE_VARIANT}" JDK17_VERSION="${JDK17_VERSION}" JDK21_VERSION="${JDK21_VERSION}" JDK_LATEST_VERSION="${JDK_LATEST_VERSION}" \
    && su -s /bin/bash -c ' \
        set -e; \
        curl -s https://get.sdkman.io | bash; \
        CONFIG="$HOME/.sdkman/etc/config"; \
        if grep -q "^sdkman_auto_answer=" "$CONFIG"; then \
            sed -i "s/^sdkman_auto_answer=.*/sdkman_auto_answer=true/" "$CONFIG"; \
        else \
            echo "sdkman_auto_answer=true" >> "$CONFIG"; \
        fi; \
        source "$HOME/.sdkman/bin/sdkman-init.sh"; \
        if [ "$IMAGE_VARIANT" = "full" ]; then \
            sdk install java "$JDK17_VERSION"; \
            sdk install java "$JDK21_VERSION"; \
            sdk install java "$JDK_LATEST_VERSION"; \
            sdk default java "$JDK21_VERSION"; \
        fi \
    ' dev

# JAVA_HOME/PATH set at the image level (not just dev's .bashrc) so java
# works in every context: interactive shells, Claude Code's own bash tool,
# and supervisord-spawned Remote Control sessions alike. Points at SDKMAN's
# "current" symlink, i.e. whatever `sdk default java` last set (21 above) —
# switch it per-session with `sdk use java <version>` if you need 17 or the
# latest instead.
ENV JAVA_HOME=/home/dev/.sdkman/candidates/java/current
ENV PATH="${JAVA_HOME}/bin:${PATH}"

# --- Where reviewed language packages land (see scripts/packages-lib.sh) ----
# add-package / install-packages install per-ecosystem packages into dev's
# home -- no root needed, no system dirs touched -- and these point each
# ecosystem's tool at a fixed spot and put the resulting binaries on PATH, so
# a tool installed by one session works in every other one, and in
# supervisord-spawned sessions that never source a profile. Nothing here
# installs a toolchain (cargo, go, ruby, composer, dotnet): those are
# requested on demand like any other package. pip --user and the symlinks
# SDKMAN-installed tools get both end up in ~/.local/bin.
ENV CARGO_HOME=/home/dev/.cargo \
    GOBIN=/home/dev/go/bin \
    GEM_HOME=/home/dev/.gem \
    COMPOSER_HOME=/home/dev/.composer \
    DOTNET_CLI_HOME=/home/dev \
    DOTNET_CLI_TELEMETRY_OPTOUT=1
ENV PATH="/home/dev/.local/bin:${CARGO_HOME}/bin:${GOBIN}:${GEM_HOME}/bin:${COMPOSER_HOME}/vendor/bin:/home/dev/.dotnet/tools:${PATH}"

# --- App files: a git checkout of this project's own main branch ----------
# The image clones the project rather than COPYing the build context, so
# every build gets the latest main -- and, because /opt/app stays a real
# checkout owned by 'dev', entrypoint.sh and the dashboard can fast-forward
# it later without a rebuild (scripts/update-self.sh). /opt/scripts,
# /opt/webui and /opt/entrypoint.sh are symlinks into it so every existing
# path keeps working.
#
# Consequence: local, uncommitted edits to this project are NOT in the
# image -- push them to a branch and build with --build-arg APP_BRANCH=<it>.
# Point APP_REPO at a fork the same way (public repos only: there is no
# token at build time).
#
# The ADD below is only a cache-buster. It fetches the branch's current
# commit id; BuildKit re-validates remote ADDs, so when the branch moves
# this layer and everything after it rebuilds, and otherwise they're cached.
ARG APP_REPO=byLenny/claude-code-container
ARG APP_BRANCH=main
ADD https://api.github.com/repos/${APP_REPO}/git/refs/heads/${APP_BRANCH} /tmp/app-ref.json
# .gitattributes asks for CRLF on checkout (the Windows-friendly default),
# and git applies that on Linux too -- so a plain clone would hand the
# container CRLF supervisord.conf, requirements.txt, templates and so on.
# $GIT_DIR/info/attributes outranks .gitattributes, so pin LF there, before
# the first checkout; update-self's later resets keep honouring it.
RUN git clone --no-checkout --branch "${APP_BRANCH}" "https://github.com/${APP_REPO}.git" /opt/app \
    && rm -f /tmp/app-ref.json \
    && printf '* text=auto eol=lf\n' > /opt/app/.git/info/attributes \
    && git -C /opt/app reset --hard --quiet \
    && git -C /opt/app rev-parse HEAD > /opt/app-build-rev \
    && git -C /opt/app config core.fileMode false \
    && pip3 install --break-system-packages --no-cache-dir -r /opt/app/webui/requirements.txt \
    && mkdir -p /var/log/claude-sessions /etc/supervisor/generated /etc/supervisor/conf.d \
    && ln -sfn /opt/app/scripts /opt/scripts \
    && ln -sfn /opt/app/webui /opt/webui \
    && ln -sf /opt/app/supervisord.conf /etc/supervisor/conf.d/supervisord.conf \
    && ln -sf /opt/app/entrypoint.sh /opt/entrypoint.sh \
    && chmod +x /opt/app/scripts/*.sh /opt/app/entrypoint.sh \
    && chown -R dev:dev /opt/app /var/log/claude-sessions /etc/supervisor/generated \
    && ln -sf /opt/scripts/add-package.sh /usr/local/bin/add-package \
    && ln -sf /opt/scripts/install-packages.sh /usr/local/bin/install-packages \
    && ln -sf /opt/scripts/slim-packages.sh /usr/local/bin/slim-packages \
    && ln -sf /opt/scripts/rescan-repos.sh /usr/local/bin/rescan-repos \
    && ln -sf /opt/scripts/clone-repo.sh /usr/local/bin/clone-repo \
    && ln -sf /opt/scripts/add-repo.sh /usr/local/bin/add-repo \
    && ln -sf /opt/scripts/list-repos.sh /usr/local/bin/list-repos \
    && ln -sf /opt/scripts/approve-repo.sh /usr/local/bin/approve-repo \
    && ln -sf /opt/scripts/notify.sh /usr/local/bin/notify \
    && ln -sf /opt/scripts/update-self.sh /usr/local/bin/update-self

WORKDIR /workspace
EXPOSE 8080 7681

ENTRYPOINT ["/opt/entrypoint.sh"]
