#!/bin/bash
# Usage: add-package <name> [<name> ...]
#
# Installs packages and adds them to the approved list, so they are re-applied
# when the container is recreated. No human approval step by default; set
# PACKAGE_APPROVAL=manual (in .env) to only queue them for `install-packages`.
# Names are apt packages by default; prefix with an ecosystem for language packages:
#
#   add-package ffmpeg npm:typescript pip:httpie cargo:ripgrep go:golang.org/x/tools/cmd/goimports
#
# Ecosystems: apt (default), npm, pip, cargo, go, gem, composer, dotnet, sdk
# (SDKMAN: maven, gradle, kotlin, extra JDKs, ...). Pin a version with @
# (pip uses ==). Language packages need their toolchain, which is itself a
# request: add-package golang-go
#
set -euo pipefail
# shellcheck source=packages-lib.sh
source "$(dirname "$(readlink -f "$0")")/packages-lib.sh"

if [ "$#" -eq 0 ]; then
    echo "Usage: add-package <name> [<name> ...]"
    echo "       default is apt; prefix with one of: ${KINDS[*]:1}"
    echo "       e.g. add-package ffmpeg npm:typescript cargo:ripgrep sdk:maven"
    exit 1
fi

ensure_lists

queued=0
bad=0
for arg in "$@"; do
    if ! entry_valid "$arg"; then
        echo "  ! invalid package name, skipped: $arg" >&2
        bad=$((bad + 1))
        continue
    fi
    entry=$(entry_canon "$arg")
    if grep -qxF -- "$entry" "$PACKAGES_FILE"; then
        echo "  (already approved) $entry"
    elif grep -qxF -- "$entry" "$PENDING_FILE"; then
        echo "  (already queued) $entry"
    else
        echo "$entry" >> "$PENDING_FILE"
        echo "  + $entry"
        queued=$((queued + 1))
    fi
done

rc=0
if [ "$queued" -gt 0 ]; then
    echo ""
    if [ "${PACKAGE_APPROVAL:-auto}" = manual ]; then
        echo "Queued $queued package(s) in $PENDING_FILE."
        echo "Nothing is installed yet: they need the user's approval. Ask the user"
        echo "to run 'install-packages' in a terminal to review and install them."
    else
        bash "$(dirname "$(readlink -f "$0")")/install-packages.sh" --auto || rc=1
    fi
fi

[ "$bad" -eq 0 ] && [ "$rc" -eq 0 ]
