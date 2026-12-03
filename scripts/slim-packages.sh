#!/bin/bash
# Heuristic-based suggestion tool: scans every repo under /workspace for
# clues that an approved package is still needed (manifest files, README/CI
# mentions, Dockerfiles calling apt-get install <pkg>). Anything approved
# but never referenced anywhere is proposed as a removal candidate.
#
# This never uninstalls or edits packages.txt on its own — it only prints
# a suggested diff and, if you confirm, removes lines from packages.txt.
# The packages themselves stay installed until the next full rebuild.
set -euo pipefail
# shellcheck source=packages-lib.sh
source "$(dirname "$(readlink -f "$0")")/packages-lib.sh"
WORKSPACE=/workspace

ensure_lists
mapfile -t TRACKED < <(read_entries "$PACKAGES_FILE")

if [ "${#TRACKED[@]}" -eq 0 ]; then
    echo "Nothing approved yet."
    exit 0
fi

echo "Scanning repos under $WORKSPACE for references to approved packages..."
CANDIDATES=()
for entry in "${TRACKED[@]}"; do
    name=$(entry_name "$entry")
    # -F: names contain regex characters (. + etc.). --exclude-dir=.devtools:
    # the package lists live under /workspace too, and would otherwise match
    # every package against its own entry.
    if grep -rIlF --exclude-dir=.git --exclude-dir=.devtools -e "$name" "$WORKSPACE" >/dev/null 2>&1; then
        continue
    fi
    CANDIDATES+=("$entry")
done

if [ "${#CANDIDATES[@]}" -eq 0 ]; then
    echo "No unreferenced packages found — packages.txt looks lean already."
    exit 0
fi

echo ""
echo "These approved packages aren't mentioned anywhere in your repos"
echo "(Dockerfiles, READMEs, CI configs, lockfiles, etc.) — they may be"
echo "leftovers from a project you removed or a one-off tool:"
echo ""
for entry in "${CANDIDATES[@]}"; do
    echo "  - $entry"
done
echo ""
echo "This is a heuristic, not a guarantee — a package can be needed"
echo "without being named anywhere in the repo (e.g. a transitive build tool)."
read -rp "Remove these ${#CANDIDATES[@]} line(s) from packages.txt? [y/N] " confirm

if [[ "$confirm" =~ ^[Yy]$ ]]; then
    tmp=$(mktemp)
    # -x: whole-line match, so removing "git" can't also drop "gitk".
    grep -vxFf <(printf '%s\n' "${CANDIDATES[@]}") "$PACKAGES_FILE" >"$tmp" || true
    cat "$tmp" >"$PACKAGES_FILE"
    rm -f "$tmp"
    echo "Removed. Note: this only edits packages.txt — the packages stay"
    echo "installed in this container until it's rebuilt from scratch."
else
    echo "Left packages.txt unchanged."
fi
