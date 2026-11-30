#!/usr/bin/env bash
# nfr.sh — the non-functional gate (docs/NFR.md): the NFR K2 tests and the host
# e2e check `nfr`, one after the other. Every step takes the machine-wide lock
# (.work/heavy.sh, when the checkout has one) and gives it back before the next; nothing runs beside a build,
# an e2e run or another agent's heavy step.
#
#   macos/scripts/nfr.sh                 the whole gate
#   macos/scripts/nfr.sh --check-filter  only check that every K2_FILTER token
#                                        names a real XCTestCase (no build)
#   macos/scripts/nfr.sh --print-filter  print K2_FILTER (the self-test reads it)
#
# Environment: PD_E2E_PORT (default 47980) and PD_E2E_PROFILE (default nfr1);
# CONTIGUA_NFR_LIMITS overrides the limits file for both tiers;
# CONTIGUA_NFR_K2_FILTER overrides the K2 filter (the filter's self-test uses it).

set -uo pipefail

MACOS="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$MACOS/.." && pwd)"
# .work is gitignored, so a clone has no heavy.sh: then the steps run directly.
# Elsewhere it lives in the main checkout (CONTIGUA_HEAVY overrides).
_common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _common=""
MAIN="$ROOT"
[ -n "$_common" ] && MAIN="$(cd "$_common/.." 2>/dev/null && pwd)"
[ -n "$MAIN" ] || MAIN="$ROOT"
HEAVY="${CONTIGUA_HEAVY:-$MAIN/.work/heavy.sh}"
[ -x "$HEAVY" ] || HEAVY="$ROOT/.work/heavy.sh"
[ -x "$HEAVY" ] || HEAVY=""
PORT="${PD_E2E_PORT:-47980}"
PROFILE="${PD_E2E_PROFILE:-nfr1}"

# The tests that own an NFR requirement in docs/NFR.md. Every token must be the
# name of an XCTestCase class under macos/Tests/ContiguaTests: `swift test
# --filter` runs zero tests and still exits 0 for a token that names none, so a
# stale token made this gate look green while a whole suite never ran.
# `NFRTestLimits` is the helper struct in Tests/ContiguaTests/NFRTestLimits.swift,
# not a test class, so it is not in this list. Keep this list and docs/NFR.md's
# "Running the gate" section in step; macos/scripts/test_nfr_filter.sh checks both.
K2_FILTER="${CONTIGUA_NFR_K2_FILTER:-BarContrastTests|BandToneTests|BarTitleLayoutTests|FramedTitleViewTests|SettingsLayoutTests|LayoutTests|FrameWatchdogTests|ResizeCoalescerTests|WindowMemoryTests|HangingPeerTests|HonestSettingsTests|IconReferenceTests|ControlsRealPathTests}"
K2_TEST_DIR="$MACOS/Tests/ContiguaTests"

# Every XCTestCase class the test target declares, one per line, sorted unique.
# The declaration may carry `final`/`@MainActor` above it; only `class <Name>:
# XCTestCase` is read, so a helper struct never counts as a suite.
k2_test_classes() {
    [ -d "$K2_TEST_DIR" ] || return 1
    grep -rhoE 'class[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*:[[:space:]]*XCTestCase' "$K2_TEST_DIR" \
        | sed -E 's/.*class[[:space:]]+([A-Za-z_][A-Za-z0-9_]*).*/\1/' \
        | sort -u
}

# Every `|`-separated token in K2_FILTER names one of those classes. Exits 1,
# naming each token that does not, when one is stale or misspelled.
check_filter() {
    local classes token missing=0
    local -a tokens
    if ! classes="$(k2_test_classes)"; then
        echo "nfr: filter: no XCTestCase classes under $K2_TEST_DIR" >&2
        return 1
    fi
    IFS='|' read -r -a tokens <<< "$K2_FILTER"
    if [ "${#tokens[@]}" -eq 0 ]; then
        echo "nfr: filter: K2_FILTER is empty" >&2
        return 1
    fi
    for token in "${tokens[@]}"; do
        [ -n "$token" ] || continue
        if printf '%s\n' "$classes" | grep -Fxq -- "$token"; then
            echo "nfr: filter: $token"
        else
            echo "nfr: filter: $token names no XCTestCase under $K2_TEST_DIR (swift test --filter would run zero tests for it)" >&2
            missing=$((missing + 1))
        fi
    done
    if [ "$missing" -gt 0 ]; then
        echo "nfr: filter: $missing stale token(s); fix K2_FILTER and docs/NFR.md together" >&2
        return 1
    fi
    return 0
}

# After K2: every token ran at least one test case. XCTest writes each one as
# `Test Case '-[ContiguaTests.<Class> <method>]'`, so a suite that ran matches on
# its own class name; a suite the filter dropped matches nothing and is named.
check_ran_filter() { # check_ran_filter <swift test log>
    local log="$1" token ran missing=0
    local -a tokens
    IFS='|' read -r -a tokens <<< "$K2_FILTER"
    if [ "${#tokens[@]}" -eq 0 ]; then
        echo "nfr: K2: K2_FILTER is empty" >&2
        return 1
    fi
    for token in "${tokens[@]}"; do
        [ -n "$token" ] || continue
        ran="$(grep "^Test Case '" "$log" 2>/dev/null | grep -cE "[.]${token} ")" || true
        if [ "${ran:-0}" -gt 0 ]; then
            echo "nfr: K2: $token ran $ran test case(s)"
        else
            echo "nfr: K2: $token ran no test case; the filter dropped it silently" >&2
            missing=$((missing + 1))
        fi
    done
    if [ "$missing" -gt 0 ]; then
        echo "nfr: K2: $missing filter token(s) ran zero tests" >&2
        return 1
    fi
    return 0
}

usage() {
    cat <<'USAGE'
usage: nfr.sh                 the NFR gate: K2 NFR tests, then the e2e check `nfr`
       nfr.sh --check-filter  verify every K2_FILTER token names an XCTestCase
       nfr.sh --print-filter  print K2_FILTER
USAGE
}

ACTION=gate
while [ $# -gt 0 ]; do
    case "$1" in
        --check-filter) ACTION=check ;;
        --print-filter) ACTION=print ;;
        -h|--help) usage; exit 0 ;;
        *) echo "nfr.sh: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ "$ACTION" = "print" ]; then
    printf '%s\n' "$K2_FILTER"
    exit 0
fi
if [ "$ACTION" = "check" ]; then
    check_filter
    exit $?
fi

# The steps that failed, named in the summary: each fails for its own reason,
# and the summary must not send a reader to the wrong one.
failed=()
echo "== nfr: check-rules (changed lines, no build)"
if ! bash "$ROOT/scripts/check-rules.sh"; then
    failed+=("check-rules")
fi

# The drifted-token guard runs before the build: a filter that names nothing
# must fail here, not show up as a green K2 that ran no tests.
if ! check_filter; then
    failed+=("K2-filter")
    echo "nfr: FAIL in: $(IFS=,; echo "${failed[*]}") (K2_FILTER names a test class that does not exist; docs/NFR.md maps each requirement to its check)"
    exit 1
fi

echo "== nfr: K2 ($K2_FILTER)"
K2_LOG="$(mktemp "${TMPDIR:-/tmp}/contigua-nfr-k2.XXXXXX")"
trap 'rm -f "${K2_LOG:-}"' EXIT
# pipefail inside the subshell: a failed swift test must not be masked by tee.
if ! ${HEAVY:+"$HEAVY"} bash -c "set -o pipefail; cd '$MACOS' && swift test --filter '$K2_FILTER' 2>&1 | tee '$K2_LOG'"; then
    failed+=("K2")
fi
if ! check_ran_filter "$K2_LOG"; then
    failed+=("K2-filter")
fi
rm -f "$K2_LOG"

echo "== nfr: e2e ($PROFILE on port $PORT)"
if ! ${HEAVY:+"$HEAVY"} bash -c "cd '$MACOS' && PD_E2E_PORT='$PORT' PD_E2E_PROFILE='$PROFILE' bash scripts/check-e2e.sh nfr"; then
    failed+=("e2e")
fi

if [ "${#failed[@]}" = "0" ]; then
    echo "nfr: PASS"
    exit 0
fi
echo "nfr: FAIL in: $(IFS=,; echo "${failed[*]}") (see that step's output above; docs/NFR.md maps each requirement to its check)"
exit 1
