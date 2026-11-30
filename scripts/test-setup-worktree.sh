#!/bin/bash
# Self-test for scripts/setup-worktree.sh. Portable across macOS (APFS clone)
# and Linux (no clonefile: skip, or --copy). Run from anywhere:
#
#   bash scripts/test-setup-worktree.sh
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/setup-worktree.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/setup-worktree-test.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

fails=0
pass() { echo "ok - $1"; }
fail() {
    echo "not ok - $1: $2"
    fails=$((fails + 1))
}

expect() {
    # expect <name> <exit-code> <actual-exit-code> [output]
    if [ "$2" -eq "$3" ]; then
        pass "$1"
    else
        fail "$1" "exit $3, wanted $2${4:+; output: $4}"
    fi
}

# --- syntax ------------------------------------------------------------------
if bash -n "$SCRIPT" 2>/dev/null; then
    pass "setup-worktree.sh parses"
else
    fail "setup-worktree.sh parses" "$(bash -n "$SCRIPT" 2>&1)"
fi

# --- fake main checkout and worktree -----------------------------------------
BASE="$TMP/base"
WT="$TMP/worktree"
git init -q "$BASE" || { echo "not ok - git init failed"; exit 1; }
mkdir -p "$BASE/scripts" "$BASE/macos"
cp "$SCRIPT" "$BASE/scripts/setup-worktree.sh"
git -C "$BASE" add -A
git -C "$BASE" -c user.email=test@example.invalid -c user.name=test \
    commit -qm "fixture" || { echo "not ok - git commit failed"; exit 1; }
git -C "$BASE" worktree add -q -b fixture "$WT" || {
    echo "not ok - git worktree add failed"
    exit 1
}
mkdir -p "$WT/macos"

# A tiny warm build tree: the clone test needs no real compiler output.
mkdir -p "$BASE/macos/.build/checkouts/warm"
echo module > "$BASE/macos/.build/checkouts/warm/Package.swift"

# --- dry run -----------------------------------------------------------------
out=$("$WT/scripts/setup-worktree.sh" --dry-run 2>&1)
expect "--dry-run exits 0" 0 $? "$out"
case "$out" in
    *clone*) pass "--dry-run names the clone" ;;
    *) fail "--dry-run names the clone" "$out" ;;
esac
if [ -e "$WT/macos/.build" ]; then
    fail "--dry-run changes nothing" "macos/.build appeared"
else
    pass "--dry-run changes nothing"
fi

# --- missing warm source -----------------------------------------------------
EMPTY="$TMP/empty"
mkdir -p "$EMPTY/macos"
out=$("$WT/scripts/setup-worktree.sh" --from "$EMPTY" 2>&1)
expect "missing warm .build exits 0" 0 $? "$out"
case "$out" in
    *nothing*) pass "missing warm .build is reported" ;;
    *) fail "missing warm .build is reported" "$out" ;;
esac
if [ -e "$WT/macos/.build" ]; then
    fail "missing warm .build seeds nothing" "macos/.build appeared"
else
    pass "missing warm .build seeds nothing"
fi

# --- real seed ---------------------------------------------------------------
if [ "$(uname -s)" = "Darwin" ]; then
    out=$("$WT/scripts/setup-worktree.sh" 2>&1)
    expect "seeding exits 0" 0 $? "$out"
    if [ -f "$WT/macos/.build/checkouts/warm/Package.swift" ]; then
        pass "seeding clones the warm .build"
    else
        fail "seeding clones the warm .build" "$out"
    fi
else
    out=$("$WT/scripts/setup-worktree.sh" 2>&1)
    expect "non-clone platform exits 0" 0 $? "$out"
    case "$out" in
        *skipped*) pass "non-clone platform skips with a message" ;;
        *) fail "non-clone platform skips with a message" "$out" ;;
    esac
    if [ -e "$WT/macos/.build" ]; then
        fail "non-clone platform copies nothing" "macos/.build appeared"
    else
        pass "non-clone platform copies nothing"
    fi
    out=$("$WT/scripts/setup-worktree.sh" --copy 2>&1)
    expect "--copy seeds on a non-clone platform" 0 $? "$out"
    if [ -f "$WT/macos/.build/checkouts/warm/Package.swift" ]; then
        pass "--copy writes the warm .build"
    else
        fail "--copy writes the warm .build" "$out"
    fi
fi

# --- idempotency -------------------------------------------------------------
if [ -d "$WT/macos/.build" ]; then
    echo keep > "$WT/macos/.build/local-marker"
    out=$("$WT/scripts/setup-worktree.sh" --copy 2>&1)
    expect "existing .build exits 0" 0 $? "$out"
    case "$out" in
        *already*) pass "existing .build is reported" ;;
        *) fail "existing .build is reported" "$out" ;;
    esac
    if [ "$(cat "$WT/macos/.build/local-marker" 2>/dev/null)" = "keep" ]; then
        pass "existing .build is not overwritten"
    else
        fail "existing .build is not overwritten" "marker lost"
    fi
else
    fail "idempotency" "no seeded .build to check"
fi

# --- usage errors ------------------------------------------------------------
"$WT/scripts/setup-worktree.sh" --bogus >/dev/null 2>&1
expect "unknown argument exits 2" 2 $?
"$WT/scripts/setup-worktree.sh" --from >/dev/null 2>&1
expect "--from without a value exits 2" 2 $?

# --- result ------------------------------------------------------------------
if [ "$fails" -ne 0 ]; then
    echo "$fails check(s) failed"
    exit 1
fi
echo "all setup-worktree checks passed"
