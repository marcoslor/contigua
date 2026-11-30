#!/usr/bin/env bash
# gc-machine.sh — remove what tests, e2e runs and agents left on this Mac.
# Dry run by default: it prints what it would remove. --apply removes it.
#
#   scripts/gc-machine.sh [--apply] [--days N] [--verbose]
#   scripts/gc-machine.sh --count        two numbers for the pre-commit hook
#
# Allow-list, never a deny-list: an item goes only when it matches one of the
# shapes below. Everything else stays, and these always stay, whatever they
# look like: /Applications/Contigua.app; ~/Library/Application Support/Contigua
# (no hyphen: the person's profile) and its Caches and Logs twins; the app's
# own defaults app.contigua.mac.plist and its .share, .files and .controls
# suites; a harness profile someone runs by hand (e2e, dev, a name without the
# tests' random suffix); ~/.t3/worktrees/*; ~/dev/pd-wt/proto; the main
# checkout and the one this runs in; a dirty worktree; a branch with an open
# pull request; an unmerged branch.
#
#   git worktrees     clean, not locked, its branch merged into main and with
#                     no open pull request: `git worktree remove` (never
#                     --force), then `git branch -d`
#   local branches    merged into main (an ancestor of it: `git branch -d`
#                     refuses anything else), not checked out, no open PR.
#                     A squash-merged branch is not an ancestor and stays.
#   test plists       in ~/Library/Preferences: <bundle>.mac.<test profile>,
#                     <bundle>.tests.* and <bundle>.test.*, and the bare
#                     <label>-<UUID> suites old unit tests used; <bundle> is
#                     app.contigua or the project's former dev.pocketdeck
#   test profile dirs Contigua-<test profile> in Application Support, Caches
#                     and Logs. A test profile is <label>-<8 hex>, as
#                     TestDefaults.profile(prefix:) makes them, or one of the
#                     few fixed names older tests used
#   test defaults     $TMPDIR/contigua-test-defaults-* older than an hour
#                     (macos/Tests/ContiguaTests/TestDefaultsSupport.swift)
#   e2e work dirs     /tmp/contigua-e2e-* older than an hour, but none while
#                     /tmp/contigua-e2e.lock names a live process, and never
#                     /tmp/contigua-e2e-tools
#   agent scratch     <main checkout>/.agent/<dir> with nothing in it changed
#                     for --days N (default 7); files at the top of .agent and
#                     budgets, _retired and __pycache__ stay
#   registrations     macos/scripts/sweep-test-registrations.sh (--dry-run
#                     unless --apply)
#   ghost displays    macos/scripts/clean-ghost-displays.sh, reported only
#                     (deleting them needs an administrator)
#   git metadata      `git worktree prune`
#
# Open pull requests come from `gh pr list`; when gh cannot say, the git steps
# are skipped. Prints counts per step (names only with --verbose). Exit 0, or
# 2 on a usage error.
#
# For tests, every location can be moved: CONTIGUA_GC_PREFS_DIR,
# CONTIGUA_GC_APPSUPPORT_DIR, CONTIGUA_GC_CACHES_DIR, CONTIGUA_GC_LOGS_DIR,
# CONTIGUA_GC_TMP_DIR (the e2e dirs and lock), CONTIGUA_GC_TESTDEFAULTS_DIR,
# CONTIGUA_GC_AGENT_DIR, CONTIGUA_GC_REPO (the checkout whose worktrees and
# branches are cleaned), CONTIGUA_GC_MAIN (default main), CONTIGUA_GC_OPEN_PRS
# (branch names, instead of asking gh), CONTIGUA_GC_GH (the gh to ask),
# CONTIGUA_GC_PROTECT (extra worktree
# paths to keep, colon-separated) and CONTIGUA_GC_SKIP_SYSTEM=1 (no
# registration sweep or display report).

set -uo pipefail

APPLY=0
DAYS=7
VERBOSE=0
COUNT_ONLY=0

usage() { echo "usage: $(basename "$0") [--apply] [--days N] [--verbose] | --count" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --apply) APPLY=1 ;;
        --days)
            [ $# -ge 2 ] || usage
            case "$2" in ''|*[!0-9]*) usage ;; esac
            DAYS="$2"; shift ;;
        --verbose|-v) VERBOSE=1 ;;
        --count) COUNT_ONLY=1 ;;
        -h|--help) sed -n '2,58p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) usage ;;
    esac
    shift
done

HERE="$(cd "$(dirname "$0")" && pwd)"
HOME_DIR="${HOME:-/Users/$(id -un)}"
# git prints resolved paths (/private/var, not /var): compare against both.
HOME_REAL="$(cd "$HOME_DIR" 2>/dev/null && pwd -P || printf '%s' "$HOME_DIR")"
GH="${CONTIGUA_GC_GH:-gh}"
LIB="$HOME_DIR/Library"
PREFS="${CONTIGUA_GC_PREFS_DIR:-$LIB/Preferences}"
APPSUPPORT="${CONTIGUA_GC_APPSUPPORT_DIR:-$LIB/Application Support}"
CACHES="${CONTIGUA_GC_CACHES_DIR:-$LIB/Caches}"
LOGS="${CONTIGUA_GC_LOGS_DIR:-$LIB/Logs}"
TMP_ROOT="${CONTIGUA_GC_TMP_DIR:-/tmp}"
TESTDEFAULTS="${CONTIGUA_GC_TESTDEFAULTS_DIR:-${TMPDIR:-/tmp}}"
TESTDEFAULTS="${TESTDEFAULTS%/}"
REPO="${CONTIGUA_GC_REPO:-$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)}"
MAIN_REF="${CONTIGUA_GC_MAIN:-main}"
MAIN_CHECKOUT="$(git -C "$REPO" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gc-machine.XXXXXX")" || { echo "gc: no temp dir" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT

# --- the shapes ---------------------------------------------------------------

# A test profile: <label>-<8 hex> (TestDefaults.profile(prefix:)), or a fixed
# name an older test used. A hand-run harness profile (e2e, dev, rigleft-a)
# has neither shape.
PROFILE_RE='[a-z][a-z0-9-]*-[0-9a-f]{8}|ftest|settings-placement-tests|clipboard-sync-tests|unit-profile-test'
UUID_RE='[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}'
BUNDLE_RE='(app\.contigua|dev\.pocketdeck)'
BARE_RE='dockautotests|savealltests|settings-sidebar-test|settings-sidebar-test-other|notify-click-tests|notify-mute-tests|focus-tests|deck-placement|control-intent-tests|deckzoom-fresh|deckzoom-stored'
PLIST_RE="^(${BUNDLE_RE}\\.mac\\.(${PROFILE_RE})|${BUNDLE_RE}\\.tests?\\.[A-Za-z0-9._-]+|(${BARE_RE})-${UUID_RE})\\.plist\$"
# Belt and braces: these never go even if a shape above changed to match them.
PROTECTED_PLIST_RE="^${BUNDLE_RE}\\.mac(\\.(share|files|controls))?\\.plist\$"
DIR_RE="^Contigua-(${PROFILE_RE})\$"

say() { printf '%s\n' "$*"; }
verb() { [ "$VERBOSE" = 1 ] && printf '    %s\n' "$*"; return 0; }

# report STEP N KEPT — one summary line.
report() {
    local what="would remove"
    [ "$APPLY" = 1 ] && what="removed"
    if [ -n "${3:-}" ]; then
        say "gc: $1: $what $2 (kept $3)"
    else
        say "gc: $1: $what $2"
    fi
}

# list_matching DIR ERE OUT — names in DIR (top level only) matching ERE.
list_matching() {
    : > "$3"
    [ -d "$1" ] || return 0
    ls -1A "$1" 2>/dev/null | grep -E "$2" > "$3" || true
}

# remove_listed DIR LIST — rm -rf each listed name inside DIR (apply only).
remove_listed() {
    [ "$APPLY" = 1 ] || return 0
    [ -s "$2" ] || return 0
    (cd "$1" && tr '\n' '\0' < "$2" | xargs -0 rm -rf --) 2>/dev/null || true
}

count_lines() { if [ -s "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

# --- worktrees and branches -----------------------------------------------------

# worktree_rows — "path<TAB>branch<TAB>locked" for every worktree, the main
# checkout first.
worktree_rows() {
    git -C "$REPO" worktree list --porcelain 2>/dev/null | awk '
        /^worktree / { if (p != "") print p "\t" b "\t" l; p = substr($0, 10); b = ""; l = 0; next }
        /^branch /   { b = substr($0, 8); sub("^refs/heads/", "", b); next }
        /^locked/    { l = 1; next }
        END          { if (p != "") print p "\t" b "\t" l }'
}

is_protected_worktree() {
    local p="${1%/}" extra
    case "$p" in
        "$HOME_DIR"/.t3/worktrees/*|"$HOME_DIR/dev/pd-wt/proto") return 0 ;;
        "$HOME_REAL"/.t3/worktrees/*|"$HOME_REAL/dev/pd-wt/proto") return 0 ;;
    esac
    [ "$p" = "${REPO%/}" ] && return 0
    [ "$p" = "${MAIN_CHECKOUT%/}" ] && return 0
    local IFS=:
    for extra in ${CONTIGUA_GC_PROTECT:-}; do
        [ -n "$extra" ] && [ "$p" = "${extra%/}" ] && return 0
    done
    return 1
}

OPEN_PRS_KNOWN=1
OPEN_PRS="$WORK/open-prs"
load_open_prs() {
    if [ "${CONTIGUA_GC_OPEN_PRS+set}" = set ]; then
        printf '%s\n' $CONTIGUA_GC_OPEN_PRS > "$OPEN_PRS"
    elif command -v "$GH" >/dev/null 2>&1 \
        && (cd "$REPO" && "$GH" pr list --state open --limit 500 --json headRefName \
                --jq '.[].headRefName') > "$OPEN_PRS" 2>/dev/null; then
        :
    else
        OPEN_PRS_KNOWN=0
        : > "$OPEN_PRS"
    fi
}

has_open_pr() { grep -Fxq -- "$1" "$OPEN_PRS"; }

is_merged() {
    local sha
    sha="$(git -C "$REPO" rev-parse --verify --quiet "refs/heads/$1^{commit}")" || return 1
    git -C "$REPO" merge-base --is-ancestor "$sha" "$MAIN_REF" 2>/dev/null
}

clean_worktrees() {
    local path branch locked removed=0 kept=0
    : > "$WORK/checked-out"
    while IFS="$(printf '\t')" read -r path branch locked; do
        [ -n "$path" ] || continue
        [ -n "$branch" ] && printf '%s\n' "$branch" >> "$WORK/checked-out"
        if is_protected_worktree "$path" || [ "$locked" = 1 ] || [ ! -d "$path" ] \
            || [ -z "$branch" ] || [ "$branch" = "$MAIN_REF" ] || has_open_pr "$branch" \
            || ! is_merged "$branch" \
            || [ -n "$(git -C "$path" status --porcelain 2>/dev/null || echo dirty)" ]; then
            kept=$((kept + 1))
            continue
        fi
        verb "worktree $path ($branch)"
        if [ "$APPLY" = 1 ]; then
            if git -C "$REPO" worktree remove "$path" >/dev/null 2>&1; then
                git -C "$REPO" branch -d "$branch" >/dev/null 2>&1 || true
                removed=$((removed + 1))
            else
                kept=$((kept + 1))
            fi
        else
            removed=$((removed + 1))
        fi
    done < <(worktree_rows)
    report "merged clean worktrees" "$removed" "$kept"
}

clean_branches() {
    local branch removed=0 kept=0 current
    current="$(git -C "$REPO" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
    while IFS= read -r branch; do
        [ -n "$branch" ] || continue
        if [ "$branch" = "$MAIN_REF" ] || [ "$branch" = "$current" ] \
            || grep -Fxq -- "$branch" "$WORK/checked-out" || has_open_pr "$branch" \
            || ! is_merged "$branch"; then
            kept=$((kept + 1))
            continue
        fi
        verb "branch $branch"
        if [ "$APPLY" = 1 ]; then
            if git -C "$REPO" branch -d "$branch" >/dev/null 2>&1; then
                removed=$((removed + 1))
            else
                kept=$((kept + 1))
            fi
        else
            removed=$((removed + 1))
        fi
    done < <(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null)
    report "merged local branches" "$removed" "$kept"
}

# --- files ------------------------------------------------------------------------

clean_plists() {
    list_matching "$PREFS" "$PLIST_RE" "$WORK/plists.all"
    grep -Ev "$PROTECTED_PLIST_RE" "$WORK/plists.all" > "$WORK/plists" || true
    if [ "$VERBOSE" = 1 ]; then while IFS= read -r n; do verb "$n"; done < "$WORK/plists"; fi
    report "test plists" "$(count_lines "$WORK/plists")"
    remove_listed "$PREFS" "$WORK/plists"
}

clean_profile_dirs() {
    local dir label total=0
    for dir in "$APPSUPPORT" "$CACHES" "$LOGS"; do
        label="$(basename "$dir")"
        list_matching "$dir" "$DIR_RE" "$WORK/dirs"
        grep -Fxv "Contigua" "$WORK/dirs" > "$WORK/dirs.safe" || true
        if [ "$VERBOSE" = 1 ]; then while IFS= read -r n; do verb "$label/$n"; done < "$WORK/dirs.safe"; fi
        total=$((total + $(count_lines "$WORK/dirs.safe")))
        remove_listed "$dir" "$WORK/dirs.safe"
    done
    report "test profile folders" "$total"
}

# old_entries DIR GLOB MINUTES OUT — top-level entries of DIR named GLOB whose
# own mtime is older than MINUTES.
old_entries() {
    : > "$4"
    [ -d "$1" ] || return 0
    find "$1" -mindepth 1 -maxdepth 1 -name "$2" -mmin +"$3" -print 2>/dev/null \
        | sed 's|.*/||' > "$4" || true
}

clean_test_defaults() {
    old_entries "$TESTDEFAULTS" 'contigua-test-defaults-*' 60 "$WORK/td"
    if [ "$VERBOSE" = 1 ]; then while IFS= read -r n; do verb "$n"; done < "$WORK/td"; fi
    report "test defaults folders" "$(count_lines "$WORK/td")"
    remove_listed "$TESTDEFAULTS" "$WORK/td"
}

clean_e2e_tmp() {
    local holder
    holder="$(cat "$TMP_ROOT/contigua-e2e.lock/pid" 2>/dev/null || true)"
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
        say "gc: e2e work dirs: skipped (an e2e run holds the lock)"
        return
    fi
    old_entries "$TMP_ROOT" 'contigua-e2e-*' 60 "$WORK/e2e.all"
    grep -Fxv "contigua-e2e-tools" "$WORK/e2e.all" > "$WORK/e2e" || true
    if [ "$VERBOSE" = 1 ]; then while IFS= read -r n; do verb "$n"; done < "$WORK/e2e"; fi
    report "e2e work dirs" "$(count_lines "$WORK/e2e")"
    remove_listed "$TMP_ROOT" "$WORK/e2e"
}

clean_agent_scratch() {
    local agent="${CONTIGUA_GC_AGENT_DIR:-${MAIN_CHECKOUT:-$REPO}/.agent}" d name
    : > "$WORK/agent"
    if [ -d "$agent" ]; then
        for d in "$agent"/*/; do
            [ -d "$d" ] || continue
            d="${d%/}"
            name="$(basename "$d")"
            case "$name" in budgets|_retired|__pycache__) continue ;; esac
            # Old only when nothing inside, the folder included, changed lately.
            [ -z "$(find "$d" -mtime -"$DAYS" -print 2>/dev/null | head -n 1)" ] || continue
            printf '%s\n' "$name" >> "$WORK/agent"
        done
    fi
    if [ "$VERBOSE" = 1 ]; then while IFS= read -r n; do verb ".agent/$n"; done < "$WORK/agent"; fi
    report "agent scratch older than $DAYS days" "$(count_lines "$WORK/agent")"
    [ -d "$agent" ] && remove_listed "$agent" "$WORK/agent"
}

# --- system ---------------------------------------------------------------------

system_steps() {
    if [ "${CONTIGUA_GC_SKIP_SYSTEM:-0}" = 1 ] || [ "$(uname -s)" != Darwin ]; then
        say "gc: registrations and ghost displays: skipped"
        return
    fi
    local sweep="$REPO/macos/scripts/sweep-test-registrations.sh"
    local ghosts="$REPO/macos/scripts/clean-ghost-displays.sh" n
    if [ -x "$sweep" ]; then
        if [ "$APPLY" = 1 ]; then "$sweep"; else "$sweep" --dry-run; fi | sed 's/^/gc: /'
    fi
    if [ -x "$ghosts" ]; then
        n="$("$ghosts" 2>/dev/null | grep -c '\.icc' || true)"
        say "gc: ghost display profiles: ${n:-0} (report only: macos/scripts/clean-ghost-displays.sh --apply, as an administrator)"
    fi
}

prune_git() {
    local n
    if [ "$APPLY" = 1 ]; then
        n="$(git -C "$REPO" worktree prune --verbose 2>&1 | grep -c . || true)"
    else
        n="$(git -C "$REPO" worktree prune --dry-run --verbose 2>&1 | grep -c . || true)"
    fi
    report "stale worktree entries" "${n:-0}"
}

# --- main -----------------------------------------------------------------------

if [ "$COUNT_ONLY" = 1 ]; then
    list_matching "$PREFS" "$PLIST_RE" "$WORK/plists"
    say "worktrees $(git -C "$REPO" worktree list 2>/dev/null | grep -c .)"
    say "test-plists $(count_lines "$WORK/plists")"
    exit 0
fi

[ "$APPLY" = 1 ] || say "gc: dry run (pass --apply to remove)"
if [ -n "$REPO" ] && git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
    load_open_prs
    if [ "$OPEN_PRS_KNOWN" = 1 ]; then
        clean_worktrees
        clean_branches
    else
        say "gc: worktrees and branches: skipped (gh cannot list open pull requests)"
    fi
else
    say "gc: worktrees and branches: skipped (not in a git checkout)"
fi
clean_plists
clean_profile_dirs
clean_test_defaults
clean_e2e_tmp
clean_agent_scratch
system_steps
[ -n "$REPO" ] && prune_git
exit 0
