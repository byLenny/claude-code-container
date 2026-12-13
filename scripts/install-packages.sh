#!/bin/bash
# Usage: install-packages [--yes]
#
#   (no flag)  Review what's been queued with add-package: lists each request
#              with a short description, asks once, then installs it and moves
#              it to the approved list. Needs a terminal.
#   --auto     Non-interactive approve + install of everything queued. What
#              add-package calls by default, so sessions don't wait on a human.
#   --yes      Non-interactive: re-apply the already-APPROVED list only. This is
#              what entrypoint.sh runs on every boot. It never approves, and
#              never installs, anything still waiting in the pending list.
#
# Entry syntax and the supported ecosystems: see packages-lib.sh.
set -euo pipefail
# shellcheck source=packages-lib.sh
source "$(dirname "$(readlink -f "$0")")/packages-lib.sh"

BOOT=0
AUTO=0
case "${1:-}" in
    "") ;;
    --yes) BOOT=1 ;;
    --auto) AUTO=1 ;;
    *)
        echo "Usage: install-packages [--yes|--auto]" >&2
        exit 2
        ;;
esac

ensure_lists

INSTALLED_OK=()
INSTALL_FAILED=()

apt_install() {
    sudo apt-get "${APT_OPTS[@]}" install -y --no-install-recommends "$@"
}

install_apt_group() {
    local e specs=()
    for e in "$@"; do specs+=("$(entry_spec "$e")"); done
    if apt_install "${specs[@]}"; then
        INSTALLED_OK+=("$@")
    elif [ "$#" -gt 1 ]; then
        # One bad name fails the whole apt-get run, so retry one at a time:
        # only the typo gets rejected, not everything queued with it.
        for e in "$@"; do
            if apt_install "$(entry_spec "$e")"; then
                INSTALLED_OK+=("$e")
            else
                INSTALL_FAILED+=("$e")
            fi
        done
    else
        INSTALL_FAILED+=("$@")
    fi
}

# Installs every entry given, apt first (KINDS order) so toolchains requested
# alongside language packages exist by the time those run. Fills INSTALLED_OK
# and INSTALL_FAILED.
install_all() {
    local kind entry hint group
    INSTALLED_OK=()
    INSTALL_FAILED=()
    for kind in "${KINDS[@]}"; do
        group=()
        for entry in "$@"; do
            if [ "$(entry_kind "$entry")" = "$kind" ]; then
                group+=("$entry")
            fi
        done
        [ "${#group[@]}" -gt 0 ] || continue

        if [ "$kind" = apt ]; then
            install_apt_group "${group[@]}"
            continue
        fi

        if ! toolchain_ok "$kind"; then
            hint=$(toolchain_hint "$kind")
            echo "  ! skipping ${#group[@]} $kind package(s) — $hint" >&2
            INSTALL_FAILED+=("${group[@]}")
            continue
        fi
        for entry in "${group[@]}"; do
            echo "==> $entry"
            if install_one "$entry"; then
                INSTALLED_OK+=("$entry")
            else
                INSTALL_FAILED+=("$entry")
            fi
        done
    done
}

# Entries from the given list that aren't installed yet.
not_installed() {
    local entry
    for entry in "$@"; do
        entry_installed "$entry" || printf '%s\n' "$entry"
    done
}

has_apt() {
    local entry
    for entry in "$@"; do
        [ "$(entry_kind "$entry")" = apt ] && return 0
    done
    return 1
}

# Drop the given entries from the pending list. Re-reads the file rather than
# trusting an earlier snapshot, so a request queued meanwhile isn't lost.
drop_pending() {
    [ "$#" -gt 0 ] || return 0
    local tmp
    tmp=$(mktemp)
    grep -vxFf <(printf '%s\n' "$@") "$PENDING_FILE" >"$tmp" || true
    cat "$tmp" >"$PENDING_FILE"
    rm -f "$tmp"
}

promote() {
    local entry
    for entry in "$@"; do
        grep -qxF -- "$entry" "$PACKAGES_FILE" || printf '%s\n' "$entry" >>"$PACKAGES_FILE"
    done
    drop_pending "$@"
}

report_failures() {
    [ "${#INSTALL_FAILED[@]}" -eq 0 ] && return 0
    echo ""
    echo "Failed (still in their list — check names, versions and toolchains):"
    printf '  - %s\n' "${INSTALL_FAILED[@]}"
}

# ---- boot: re-apply approved only ----------------------------------------
if [ "$BOOT" -eq 1 ]; then
    mapfile -t APPROVED < <(read_entries "$PACKAGES_FILE")
    mapfile -t TODO < <(not_installed "${APPROVED[@]}")
    if [ "${#TODO[@]}" -eq 0 ]; then
        echo "All approved packages are already installed."
    else
        echo "Re-applying ${#TODO[@]} approved package(s):"
        printf '  %s\n' "${TODO[@]}"
        if has_apt "${TODO[@]}"; then
            sudo apt-get "${APT_OPTS[@]}" update -qq
        fi
        install_all "${TODO[@]}"
        echo "Installed ${#INSTALLED_OK[@]} of ${#TODO[@]}."
        report_failures
    fi

    mapfile -t WAITING < <(read_entries "$PENDING_FILE")
    if [ "${#WAITING[@]}" -gt 0 ]; then
        echo "${#WAITING[@]} package request(s) awaiting review — run 'install-packages' in a terminal."
    fi
    if [ "${#INSTALL_FAILED[@]}" -gt 0 ]; then
        exit 1
    fi
    exit 0
fi

# ---- interactive: review the queue ---------------------------------------
mapfile -t REQUESTED < <(read_entries "$PENDING_FILE")
if [ "${#REQUESTED[@]}" -eq 0 ]; then
    echo "No package requests awaiting review. Queue one with: add-package <name>"
    exit 0
fi

if has_apt "${REQUESTED[@]}"; then
    sudo apt-get "${APT_OPTS[@]}" update -qq
fi

echo "Queued with add-package:"
echo ""
for entry in "${REQUESTED[@]}"; do
    desc=$(entry_describe "$entry")
    note=""
    if entry_installed "$entry"; then
        note=" [already installed]"
    fi
    printf "  %-34s %s%s\n" "$entry" "${desc:-(no description found — check the name)}" "$note"
done
echo ""

if [ "$AUTO" -eq 0 ] && [ ! -t 0 ]; then
    echo "Approving needs a terminal, so nothing was installed. Run 'install-packages'"
    echo "from the browser terminal or: docker exec -it claude-dev install-packages"
    exit 0
fi

if [ "$AUTO" -eq 1 ]; then
    confirm=y
else
    echo "To approve only some, answer n, trim $PENDING_FILE, and rerun."
    read -rp "Install and approve these ${#REQUESTED[@]} package(s)? [y/N/d(iscard)] " confirm
fi
case "$confirm" in
    [Yy])
        mapfile -t TODO < <(not_installed "${REQUESTED[@]}")
        if [ "${#TODO[@]}" -gt 0 ]; then
            install_all "${TODO[@]}"
        else
            INSTALLED_OK=()
            INSTALL_FAILED=()
        fi
        # Approve what's now present: freshly installed, or already was.
        APPROVE=()
        for entry in "${REQUESTED[@]}"; do
            if entry_installed "$entry"; then
                APPROVE+=("$entry")
            fi
        done
        promote "${APPROVE[@]}"
        echo ""
        echo "Approved ${#APPROVE[@]} package(s); they'll be re-applied whenever the container is recreated."
        report_failures
        ;;
    [Dd])
        drop_pending "${REQUESTED[@]}"
        echo "Discarded ${#REQUESTED[@]} request(s). Nothing installed."
        ;;
    *)
        echo "Nothing installed. The requests stay queued."
        ;;
esac
