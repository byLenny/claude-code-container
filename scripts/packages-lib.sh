#!/bin/bash
# Shared helpers for add-package, install-packages and slim-packages.
# Sourced, never run directly.
#
# Two lists live in the bind-mounted /workspace/.devtools (so they survive
# container recreation):
#
#   packages.txt          APPROVED. Re-applied on every container boot with no
#                         prompt, so only things a human reviewed belong here.
#   packages.pending.txt  REQUESTED. What add-package queues -- by a session or
#                         by hand. Nothing here is ever installed until a human
#                         approves it by running `install-packages` in a TTY.
#
# Entry syntax, one per line:   [kind:]name[@version]
#
#   kind     language / ecosystem            installs with
#   -------  ------------------------------  -----------------------------------
#   apt      system packages (the default)   apt-get install
#   npm      Node.js                         npm install -g
#   pip      Python                          pip install --user
#   cargo    Rust                            cargo install
#   go       Go                              go install <module/path>@version
#   gem      Ruby                            gem install
#   composer PHP                             composer global require
#   dotnet   .NET                            dotnet tool install --global
#   sdk      JVM tooling via SDKMAN          sdk install (maven, gradle, kotlin,
#                                            scala, groovy, extra JDKs, ...)
#
# Version pins use @ for every kind except pip, which keeps its own ==/>=
# syntax. The "already installed?" check only looks at the name.
#
# Language packages need their toolchain. Toolchains are themselves just
# reviewed requests (apt: cargo, golang-go, ruby, composer, ...) and install-packages
# processes apt entries first, so one approval can cover toolchain + packages.
#
# Everything installs into dev's home (see the ENV block in the Dockerfile for
# CARGO_HOME, GOBIN, GEM_HOME, COMPOSER_HOME, ... and the matching PATH).
# That's lost when the container is recreated, which is why persistence is the
# approved list being replayed on boot rather than a volume.
#
# To add an ecosystem: append it to KINDS, then add one block each to
# toolchain_ok/toolchain_hint, entry_name, entry_installed, entry_describe and
# install_one below.

DEVTOOLS_DIR=/workspace/.devtools
PACKAGES_FILE="$DEVTOOLS_DIR/packages.txt"
PENDING_FILE="$DEVTOOLS_DIR/packages.pending.txt"

DEV_HOME=/home/dev
GOBIN="${GOBIN:-$DEV_HOME/go/bin}"

# apt must stay first: install_all walks KINDS in order, so toolchains land
# before the packages that need them.
KINDS=(apt npm pip cargo go gem composer dotnet sdk)
KIND_RE=$(
    IFS='|'
    echo "${KINDS[*]}"
)

# Queue up behind a concurrent apt/dpkg run (another session installing at the
# same moment, or boot) instead of failing on the lock.
# shellcheck disable=SC2034 # used by install-packages.sh, which sources this
APT_OPTS=(-o DPkg::Lock::Timeout=120)

# One valid entry: optional kind prefix, then a name that can't start with '-'
# (so it can never be read as an option) and has no shell metacharacters.
ENTRY_RE='^(('"$KIND_RE"'):)?[A-Za-z0-9@][A-Za-z0-9@._+/=<>!~,-]*$'

entry_valid() { [[ "$1" =~ $ENTRY_RE ]]; }

# Canonical form: a leading "apt:" is dropped so "ffmpeg" and "apt:ffmpeg"
# compare equal in the lists.
entry_canon() {
    case "$1" in
        apt:*) printf '%s\n' "${1#apt:}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

entry_kind() {
    if [[ "$1" =~ ^($KIND_RE): ]]; then
        echo "${BASH_REMATCH[1]}"
    else
        echo apt
    fi
}

# The part after the kind prefix, i.e. what gets handed to the installer.
entry_spec() {
    if [[ "$1" =~ ^($KIND_RE): ]]; then
        printf '%s\n' "${1#*:}"
    else
        printf '%s\n' "$1"
    fi
}

# Package name with any version pin removed.
entry_name() {
    local spec
    spec=$(entry_spec "$1")
    case "$(entry_kind "$1")" in
        # strip a trailing @version, but not the leading @ of a scoped package
        npm) printf '%s\n' "$spec" | sed -E 's/^(@?[^@]+)@.*/\1/' ;;
        pip) printf '%s\n' "$spec" | sed -E 's/[=<>!~; [].*//' ;;
        apt) printf '%s\n' "$spec" ;;
        *) printf '%s\n' "${spec%%@*}" ;;
    esac
}

# The @version of an entry whose kind pins with @ (empty when unpinned).
# npm and pip pass their whole spec to the installer instead, so: always empty.
entry_version() {
    local spec
    case "$(entry_kind "$1")" in
        npm | pip) return 0 ;;
    esac
    spec=$(entry_spec "$1")
    case "$spec" in
        *@*) printf '%s\n' "${spec#*@}" ;;
    esac
}

# Non-comment, non-blank lines of a list file.
read_entries() {
    grep -vE '^\s*(#|$)' "$1" 2>/dev/null || true
}

# Run a command as 'dev'. entrypoint.sh (and `docker exec` without -u) run as
# root, but language-package installs must land owned by dev, since sessions
# run as dev.
as_dev() {
    if [ "$(id -u)" -eq 0 ]; then
        runuser -u dev -- env HOME="$DEV_HOME" "$@"
    else
        "$@"
    fi
}

# Run a snippet in a bash that has SDKMAN loaded (it's a shell function, not a
# binary). Extra args become $1.. inside the snippet.
as_dev_sdk() {
    local snippet="$1"
    shift
    # shellcheck disable=SC2016 # $HOME must expand in the inner bash, not here
    as_dev bash -c 'source "$HOME/.sdkman/bin/sdkman-init.sh" && '"$snippet" _ "$@"
}

# ---- toolchains ---------------------------------------------------------

toolchain_ok() {
    case "$1" in
        apt) command -v apt-get >/dev/null 2>&1 ;;
        npm) command -v npm >/dev/null 2>&1 ;;
        pip) command -v pip3 >/dev/null 2>&1 ;;
        cargo) command -v cargo >/dev/null 2>&1 ;;
        go) command -v go >/dev/null 2>&1 ;;
        gem) command -v gem >/dev/null 2>&1 ;;
        composer) command -v composer >/dev/null 2>&1 ;;
        dotnet) command -v dotnet >/dev/null 2>&1 ;;
        sdk) [ -r "$DEV_HOME/.sdkman/bin/sdkman-init.sh" ] ;;
    esac
}

toolchain_hint() {
    case "$1" in
        cargo) echo "no Rust toolchain: queue 'add-package cargo' (Debian's is old; for a current Rust install rustup from a terminal)" ;;
        go) echo "no Go toolchain: queue 'add-package golang-go'" ;;
        gem) echo "no Ruby toolchain: queue 'add-package ruby'" ;;
        composer) echo "no Composer: queue 'add-package composer'" ;;
        dotnet) echo "no .NET SDK (it isn't in Debian's repos): install it from Microsoft's apt repo first" ;;
        sdk) echo "SDKMAN is missing from this image" ;;
        *) echo "$1 is not available in this image" ;;
    esac
}

# ---- installed? ---------------------------------------------------------
# Output is captured before grepping: `cmd | grep -q` can kill cmd with
# SIGPIPE, which `set -o pipefail` then reports as "not installed".

entry_installed() {
    local name out
    name=$(entry_name "$1")
    case "$(entry_kind "$1")" in
        apt) dpkg -s "$name" >/dev/null 2>&1 ;;
        npm) as_dev npm ls -g --depth=0 "$name" >/dev/null 2>&1 ;;
        pip) as_dev pip3 show "$name" >/dev/null 2>&1 ;;
        cargo)
            out=$(as_dev cargo install --list 2>/dev/null) || return 1
            grep -q "^${name} v" <<<"$out"
            ;;
        go)
            # the binary is named after the last path element, minus a /vN suffix
            local bin
            bin=$(printf '%s\n' "$name" | sed -E 's#/v[0-9]+$##; s#.*/##')
            [ -x "$GOBIN/$bin" ]
            ;;
        gem) as_dev gem list -i -e "$name" >/dev/null 2>&1 ;;
        composer) as_dev composer global show "$name" >/dev/null 2>&1 ;;
        dotnet)
            out=$(as_dev dotnet tool list --global 2>/dev/null) || return 1
            out=$(awk 'NR>2 {print $1}' <<<"$out")
            grep -qixF -- "$name" <<<"$out"
            ;;
        sdk)
            local ver
            ver=$(entry_version "$1")
            if [ -n "$ver" ]; then
                [ -d "$DEV_HOME/.sdkman/candidates/$name/$ver" ]
            else
                compgen -G "$DEV_HOME/.sdkman/candidates/$name/*" >/dev/null
            fi
            ;;
    esac
}

# ---- description, for the review prompt ---------------------------------
# One line, or empty if it can't be found (offline, unknown name).
# Only the package name is sent to the registry.

http_json() {
    curl -fsSL --max-time 10 -A claude-dev-container "$1" 2>/dev/null
}

entry_describe() {
    local name
    name=$(entry_name "$1")
    case "$(entry_kind "$1")" in
        apt) apt-cache show "$name" 2>/dev/null | grep -m1 '^Description:' | sed 's/^Description: //' || true ;;
        npm) as_dev npm view "$name" description 2>/dev/null | head -n1 || true ;;
        pip) http_json "https://pypi.org/pypi/${name}/json" | jq -r '.info.summary // empty' 2>/dev/null || true ;;
        cargo) http_json "https://crates.io/api/v1/crates/${name}" | jq -r '.crate.description // empty' 2>/dev/null || true ;;
        gem) http_json "https://rubygems.org/api/v1/gems/${name}.json" | jq -r '.info // empty' 2>/dev/null | head -n1 || true ;;
        composer) http_json "https://repo.packagist.org/p2/${name}.json" | jq -r --arg n "$name" '.packages[$n][0].description // empty' 2>/dev/null || true ;;
        dotnet) http_json "https://azuresearch-usnc.nuget.org/query?q=packageid:${name}&take=1" | jq -r '.data[0].description // empty' 2>/dev/null | head -n1 || true ;;
        go) echo "Go module: check the import path" ;;
        sdk) echo "SDKMAN candidate" ;;
    esac
}

# ---- install ------------------------------------------------------------
# Installs ONE non-apt entry. Succeeds only if the install did.

install_one() {
    local entry="$1" kind spec name ver args=()
    kind=$(entry_kind "$entry")
    spec=$(entry_spec "$entry")
    name=$(entry_name "$entry")
    ver=$(entry_version "$entry")
    case "$kind" in
        npm) as_dev npm install -g "$spec" ;;
        pip) as_dev pip3 install --user --break-system-packages "$spec" ;;
        cargo)
            [ -n "$ver" ] && args=(--version "$ver")
            as_dev cargo install --locked "${args[@]}" "$name"
            ;;
        go) as_dev go install "$name@${ver:-latest}" ;;
        gem)
            [ -n "$ver" ] && args=(-v "$ver")
            as_dev gem install --no-document "${args[@]}" "$name"
            ;;
        composer) as_dev composer global require --no-interaction "$name${ver:+:$ver}" ;;
        dotnet)
            [ -n "$ver" ] && args=(--version "$ver")
            as_dev dotnet tool install --global "${args[@]}" "$name"
            ;;
        sdk)
            [ -n "$ver" ] && args=("$ver")
            as_dev_sdk 'sdk install "$@"' "$name" "${args[@]}" || return 1
            link_sdk_bins "$name"
            ;;
    esac
}

# SDKMAN only puts a candidate on PATH inside a shell that sourced its init
# script, and the unattended Remote Control sessions don't. Link its binaries
# into ~/.local/bin (already on PATH). They point through the candidate's
# "current" symlink, so `sdk default` / `sdk use` still switch versions.
# Skipped for java: JAVA_HOME/PATH already cover it, and an extra JDK must not
# shadow the default one.
link_sdk_bins() {
    local name="$1" f
    [ "$name" = java ] && return 0
    as_dev mkdir -p "$DEV_HOME/.local/bin"
    for f in "$DEV_HOME/.sdkman/candidates/$name/current/bin/"*; do
        [ -f "$f" ] && [ -x "$f" ] || continue
        as_dev ln -sf "$f" "$DEV_HOME/.local/bin/$(basename "$f")"
    done
}

# Make sure both list files exist and are dev-owned. Never recreates them via
# mv, so ownership (and any bind-mount inode) is preserved.
ensure_lists() {
    mkdir -p "$DEVTOOLS_DIR"
    touch "$PACKAGES_FILE" "$PENDING_FILE"
    if [ "$(id -u)" -eq 0 ]; then
        chown dev:dev "$PACKAGES_FILE" "$PENDING_FILE" 2>/dev/null || true
    fi
}
