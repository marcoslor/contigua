#!/usr/bin/env bash
# test-gc-machine.sh — the proof for scripts/gc-machine.sh. It builds a fake
# home (Preferences, Application Support, Caches, Logs), a fake /tmp, a fake
# .agent folder and a scratch git repo with worktrees and branches in a temp
# dir, runs the script against them through its CONTIGUA_GC_* overrides, and
# checks that a dry run removes nothing, --apply removes exactly the
# allow-listed items, and every protected item survives. Nothing here touches
# this checkout or the real home. Runs on macOS and Linux.
#
#   scripts/test-gc-machine.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GC="$HERE/gc-machine.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/gc-machine-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

pass=0
failed=0
OUT=""
CODE=0

ok() { pass=$((pass + 1)); echo "PASS $1"; }
bad() {
    failed=$((failed + 1))
    echo "FAIL $1"
    printf '%s\n' "$OUT" | sed 's/^/     | /'
}

OLD=202001010000
UUID=0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D

# fixture — a fresh fake machine under $WORK/<name>; sets the paths below.
fixture() {
    F="$WORK/$1"
    H="$F/home"
    PREFS="$H/Library/Preferences"
    APPS="$H/Library/Application Support"
    CACHES="$H/Library/Caches"
    LOGS="$H/Library/Logs"
    TMPD="$F/tmp"
    TD="$F/td"
    AGENT="$F/agent"
    REPO="$F/repo"
    mkdir -p "$PREFS" "$APPS" "$CACHES" "$LOGS" "$TMPD" "$TD" "$AGENT"

    # Preferences: test shapes (go) and protected or foreign names (stay).
    for n in app.contigua.mac.unit-pairing-1a2b3c4d dev.pocketdeck.mac.panel-test-deadbeef \
        app.contigua.mac.ftest app.contigua.tests.chrome.$UUID app.contigua.test.intents-battery-$UUID \
        dev.pocketdeck.tests.density.windows.$UUID dockautotests-$UUID settings-sidebar-test-other-$UUID; do
        printf 'x' > "$PREFS/$n.plist"
    done
    for n in app.contigua.mac app.contigua.mac.share app.contigua.mac.files app.contigua.mac.controls \
        dev.pocketdeck.mac app.contigua.mac.e2e app.contigua.mac.dev app.contigua.mac.rigleft-a \
        com.example.other dockautotests settings-sidebar-test-notauuid; do
        printf 'x' > "$PREFS/$n.plist"
    done

    # Profile folders: the person's (Contigua), a harness one (e2e), a test one.
    for d in "$APPS" "$CACHES" "$LOGS"; do
        mkdir -p "$d/Contigua" "$d/Contigua-e2e" "$d/Contigua-unit-front-0badc0de/x" "$d/Other-unit-x-12345678"
    done

    # e2e work dirs: old (goes), old tools (stays), fresh (stays).
    mkdir -p "$TMPD/contigua-e2e-47123" "$TMPD/contigua-e2e-tools" "$TMPD/contigua-e2e-48000"
    touch -t "$OLD" "$TMPD/contigua-e2e-47123" "$TMPD/contigua-e2e-tools"

    # Test defaults folders: old (goes), fresh (stays: a run may be using it).
    mkdir -p "$TD/contigua-test-defaults-chrome-$UUID" "$TD/contigua-test-defaults-menu-$UUID"
    touch -t "$OLD" "$TD/contigua-test-defaults-chrome-$UUID"

    # .agent: old scratch goes; root files, kept names, fresh and partly
    # fresh dirs stay.
    mkdir -p "$AGENT/oldrun" "$AGENT/newrun" "$AGENT/mixed" "$AGENT/budgets" "$AGENT/_retired" "$AGENT/__pycache__"
    for d in oldrun mixed budgets _retired __pycache__; do
        printf 'x' > "$AGENT/$d/f"
        touch -t "$OLD" "$AGENT/$d/f" "$AGENT/$d"
    done
    printf 'x' > "$AGENT/newrun/f"
    printf 'x' > "$AGENT/mixed/fresh"
    touch -t "$OLD" "$AGENT/mixed"
    printf 'x' > "$AGENT/heavy.sh"
    touch -t "$OLD" "$AGENT/heavy.sh"

    # The repo: main, and worktrees/branches of every kind.
    mkdir -p "$REPO"
    (
        cd "$REPO" || exit 1
        git init -q -b main
        git config user.name test
        git config user.email test@example.invalid
        git config commit.gpgsign false
        echo base > f && git add f && git commit -qm base
        for b in wt-merged wt-dirty wt-pr wt-locked wt-protected br-merged br-pr; do
            git branch "$b"
        done
        git checkout -q -b wt-unmerged && echo u > u && git add u && git commit -qm u
        git checkout -q -b br-unmerged && echo v > v && git add v && git commit -qm v
        git checkout -q main
        mkdir -p "$F/wts" "$H/.t3/worktrees"
        for b in wt-merged wt-dirty wt-pr wt-locked wt-unmerged; do
            git worktree add -q "$F/wts/$b" "$b"
        done
        git worktree add -q "$H/.t3/worktrees/wt-protected" wt-protected
        git worktree lock "$F/wts/wt-locked"
        echo dirty > "$F/wts/wt-dirty/new-file"
    )
}

# gc ARGS... — the script against the fixture.
gc() {
    OUT="$(cd "$REPO" && HOME="$H" \
        CONTIGUA_GC_PREFS_DIR="$PREFS" CONTIGUA_GC_APPSUPPORT_DIR="$APPS" \
        CONTIGUA_GC_CACHES_DIR="$CACHES" CONTIGUA_GC_LOGS_DIR="$LOGS" \
        CONTIGUA_GC_TMP_DIR="$TMPD" CONTIGUA_GC_TESTDEFAULTS_DIR="$TD" \
        CONTIGUA_GC_AGENT_DIR="$AGENT" CONTIGUA_GC_REPO="$REPO" \
        CONTIGUA_GC_OPEN_PRS="${OPEN_PRS-wt-pr br-pr}" CONTIGUA_GC_SKIP_SYSTEM=1 \
        bash "$GC" "$@" 2>&1)"
    CODE=$?
}

# gc_nogh ARGS... — as gc, but gh cannot list pull requests.
gc_nogh() {
    OUT="$(cd "$REPO" && HOME="$H" \
        CONTIGUA_GC_PREFS_DIR="$PREFS" CONTIGUA_GC_APPSUPPORT_DIR="$APPS" \
        CONTIGUA_GC_CACHES_DIR="$CACHES" CONTIGUA_GC_LOGS_DIR="$LOGS" \
        CONTIGUA_GC_TMP_DIR="$TMPD" CONTIGUA_GC_TESTDEFAULTS_DIR="$TD" \
        CONTIGUA_GC_AGENT_DIR="$AGENT" CONTIGUA_GC_REPO="$REPO" \
        CONTIGUA_GC_GH="$WORK/no-such-gh" CONTIGUA_GC_SKIP_SYSTEM=1 \
        bash "$GC" "$@" 2>&1)"
    CODE=$?
}

has() { if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing: $2)"; fi; }
gone() { if [ -e "$2" ]; then bad "$1 (still there: $2)"; else ok "$1"; fi; }
says() { if printf '%s\n' "$OUT" | grep -Eq "$2"; then ok "$1"; else bad "$1 (want /$2/)"; fi; }
exit_is() { if [ "$CODE" = "$2" ]; then ok "$1"; else bad "$1 (exit $CODE, want $2)"; fi; }
branch_exists() { git -C "$REPO" rev-parse --verify --quiet "refs/heads/$1" >/dev/null; }
has_branch() { if branch_exists "$2"; then ok "$1"; else bad "$1 (branch $2 gone)"; fi; }
no_branch() { if branch_exists "$2"; then bad "$1 (branch $2 still there)"; else ok "$1"; fi; }

# snapshot — every path in the fixture, for "a dry run changes nothing".
snapshot() { (cd "$F" && find . | LC_ALL=C sort; git -C "$REPO" for-each-ref --format='%(refname)' | LC_ALL=C sort); }

# --- dry run ------------------------------------------------------------------

fixture dry
before="$(snapshot)"
gc
exit_is "dry run exits 0" 0
says "dry run says so" "^gc: dry run"
says "dry run counts the eight test plists" "test plists: would remove 8$"
says "dry run counts three test profile folders" "test profile folders: would remove 3$"
says "dry run counts one merged clean worktree" "merged clean worktrees: would remove 1 "
says "dry run counts one merged branch" "merged local branches: would remove 1 "
says "dry run counts one e2e dir" "e2e work dirs: would remove 1$"
says "dry run counts one test defaults folder" "test defaults folders: would remove 1$"
says "dry run counts one agent dir" "agent scratch older than 7 days: would remove 1$"
if [ "$(snapshot)" = "$before" ]; then ok "a dry run changes nothing"; else bad "a dry run changed the fixture"; fi

# --- apply --------------------------------------------------------------------

fixture apply
gc --apply
exit_is "--apply exits 0" 0
says "--apply says removed" "test plists: removed 8$"
for n in app.contigua.mac.unit-pairing-1a2b3c4d dev.pocketdeck.mac.panel-test-deadbeef app.contigua.mac.ftest \
    app.contigua.tests.chrome.$UUID app.contigua.test.intents-battery-$UUID \
    dev.pocketdeck.tests.density.windows.$UUID dockautotests-$UUID settings-sidebar-test-other-$UUID; do
    gone "test plist $n removed" "$PREFS/$n.plist"
done
for n in app.contigua.mac app.contigua.mac.share app.contigua.mac.files app.contigua.mac.controls \
    dev.pocketdeck.mac app.contigua.mac.e2e app.contigua.mac.dev app.contigua.mac.rigleft-a \
    com.example.other dockautotests settings-sidebar-test-notauuid; do
    has "protected plist $n kept" "$PREFS/$n.plist"
done
for d in "$APPS" "$CACHES" "$LOGS"; do
    label="$(basename "$d")"
    gone "$label test profile folder removed" "$d/Contigua-unit-front-0badc0de"
    has "$label person's Contigua folder kept" "$d/Contigua"
    has "$label harness profile folder kept" "$d/Contigua-e2e"
    has "$label foreign folder kept" "$d/Other-unit-x-12345678"
done
gone "old e2e work dir removed" "$TMPD/contigua-e2e-47123"
has "e2e tools dir kept" "$TMPD/contigua-e2e-tools"
has "fresh e2e work dir kept" "$TMPD/contigua-e2e-48000"
gone "old test defaults folder removed" "$TD/contigua-test-defaults-chrome-$UUID"
has "fresh test defaults folder kept" "$TD/contigua-test-defaults-menu-$UUID"
gone "old agent scratch removed" "$AGENT/oldrun"
has "fresh agent scratch kept" "$AGENT/newrun"
has "agent dir with a fresh file kept" "$AGENT/mixed"
has "agent budgets kept" "$AGENT/budgets"
has "agent _retired kept" "$AGENT/_retired"
has "agent __pycache__ kept" "$AGENT/__pycache__"
has "agent root file kept" "$AGENT/heavy.sh"
gone "merged clean worktree removed" "$F/wts/wt-merged"
no_branch "its branch deleted" wt-merged
has "dirty worktree kept" "$F/wts/wt-dirty/new-file"
has "open-PR worktree kept" "$F/wts/wt-pr"
has "locked worktree kept" "$F/wts/wt-locked"
has "unmerged worktree kept" "$F/wts/wt-unmerged"
has "~/.t3/worktrees worktree kept" "$H/.t3/worktrees/wt-protected"
has "main checkout kept" "$REPO/f"
no_branch "merged branch deleted" br-merged
has_branch "open-PR branch kept" br-pr
has_branch "unmerged branch kept" br-unmerged
has_branch "main kept" main
has_branch "checked-out branches kept" wt-dirty

# A second --apply finds nothing more.
gc --apply
says "a second --apply removes no plist" "test plists: removed 0$"
says "a second --apply removes no worktree" "merged clean worktrees: removed 0 "

# --- e2e lock -----------------------------------------------------------------

fixture lock
mkdir -p "$TMPD/contigua-e2e.lock"
echo $$ > "$TMPD/contigua-e2e.lock/pid"
gc --apply
says "a live e2e lock skips the e2e dirs" "e2e work dirs: skipped"
has "old e2e dir kept under a live lock" "$TMPD/contigua-e2e-47123"
has "the lock itself kept" "$TMPD/contigua-e2e.lock/pid"
# A lock whose process is gone is no lock.
sh -c 'exit 0' & dead=$!
wait "$dead"
echo "$dead" > "$TMPD/contigua-e2e.lock/pid"
gc --apply
gone "a dead e2e lock does not protect old dirs" "$TMPD/contigua-e2e-47123"
has "the stale lock is left to check-e2e.sh" "$TMPD/contigua-e2e.lock"

# --- --days -------------------------------------------------------------------

fixture days
gc --apply --days 100000
has "--days N keeps scratch younger than N days" "$AGENT/oldrun"
says "--days N is reported" "older than 100000 days: removed 0$"

# --- no gh: git steps skipped -----------------------------------------------------

fixture nogh
gc_nogh --apply
says "without gh the git steps are skipped" "worktrees and branches: skipped"
has "without gh a merged worktree is kept" "$F/wts/wt-merged"
has_branch "without gh a merged branch is kept" br-merged
gone "without gh the plists still go" "$PREFS/dockautotests-$UUID.plist"

# --- --count and usage ------------------------------------------------------------

fixture count
gc --count
says "--count prints the test plists" "^test-plists 8$"
says "--count prints the worktrees" "^worktrees 7$"
has "--count removes nothing" "$PREFS/dockautotests-$UUID.plist"

gc --bogus
exit_is "an unknown flag is a usage error" 2
gc --days abc
exit_is "a non-number --days is a usage error" 2

echo
if [ "$failed" -gt 0 ]; then
    echo "test-gc-machine: FAIL ($failed of $((pass + failed)) checks failed)"
    exit 1
fi
echo "test-gc-machine: PASS ($pass checks)"
