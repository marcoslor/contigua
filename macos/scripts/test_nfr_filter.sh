#!/usr/bin/env bash
# test_nfr_filter.sh — nfr.sh's K2 filter must name real XCTestCase classes.
#
# `swift test --filter` runs zero tests and still exits 0 for a token that names
# no class, so a stale token in K2_FILTER made the NFR gate look green while a
# suite never ran. This checks the guard, and that docs/NFR.md and K2_FILTER
# still agree. No swift, no build, no Mac: it runs on a Linux runner too.
#
#   bash macos/scripts/test_nfr_filter.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NFR="$ROOT/macos/scripts/nfr.sh"
DOC="$ROOT/docs/NFR.md"

FAILS=0
pass() { echo "PASS $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL $*"; }

# 1. The gate script still parses.
bash -n "$NFR" && pass "bash -n macos/scripts/nfr.sh" || fail "bash -n macos/scripts/nfr.sh"

# 2. The shipped filter names only real test classes.
out="$(bash "$NFR" --check-filter 2>&1)"
code=$?
[ "$code" = 0 ] && pass "--check-filter accepts K2_FILTER" || fail "--check-filter exit $code: $out"

k2_filter="$(bash "$NFR" --print-filter 2>/dev/null)" || k2_filter=""
if [ -n "$k2_filter" ]; then
    pass "K2_FILTER is a non-empty list"
else
    fail "K2_FILTER printed nothing"
fi

# 3. Every K2 class docs/NFR.md names is in the filter: the requirements table's
#    "Enforced by" column (a K2 clause, up to the next tier's) plus any prose
#    "K2 `Class`" reference.
doc_classes="$(
    awk '
    BEGIN { FS = "|" }
    /^\|/ && /K2 `/ {
        cell = $(NF - 1)
        n = split(cell, parts, ";")
        for (i = 1; i <= n; i++) {
            seg = parts[i]
            sub(/^[ \t]+/, "", seg)
            if (seg !~ /^K2 /) continue
            cut = 0
            m = split(" K1 | e2e | emulator | VM e2e | the emulator ", marks, "|")
            for (j = 1; j <= m; j++) {
                p = index(seg, marks[j])
                if (p > 0 && (cut == 0 || p < cut)) cut = p
            }
            if (cut > 0) seg = substr(seg, 1, cut - 1)
            while (match(seg, /`[^`]+`/)) {
                tok = substr(seg, RSTART + 1, RLENGTH - 2)
                sub(/\..*$/, "", tok)
                print tok
                seg = substr(seg, RSTART + RLENGTH)
            }
        }
    }' "$DOC"
    grep -oE 'K2 `[A-Za-z][A-Za-z0-9]*' "$DOC" | sed -E 's/^K2 `//'
)"
doc_classes="$(printf '%s\n' "$doc_classes" | sed '/^[[:space:]]*$/d' | sort -u)"

if [ -n "$doc_classes" ]; then
    pass "docs/NFR.md names $(printf '%s\n' "$doc_classes" | wc -l | tr -d ' ') distinct K2 test classes"
else
    fail "no K2 test class names found in docs/NFR.md"
fi
while read -r class; do
    [ -n "$class" ] || continue
    case "|$k2_filter|" in
        *"|$class|"*) pass "docs/NFR.md K2 class is in K2_FILTER: $class" ;;
        *) fail "docs/NFR.md names K2 class $class but K2_FILTER has no such token" ;;
    esac
done <<EOF
$doc_classes
EOF

# 4. A filter that names nothing is refused, and the message names it. One bad
#    token among good ones is refused too; a single real token passes.
if [ -n "$doc_classes" ]; then
    first="$(printf '%s\n' "$doc_classes" | head -1)"
    out="$(CONTIGUA_NFR_K2_FILTER="$first" bash "$NFR" --check-filter 2>&1)"
    code=$?
    [ "$code" = 0 ] && pass "a single real token passes --check-filter" || fail "a single real token failed: $out"
fi
out="$(CONTIGUA_NFR_K2_FILTER="DoesNotExistTests" bash "$NFR" --check-filter 2>&1)"
code=$?
[ "$code" != 0 ] && pass "a bogus token fails --check-filter" || fail "a bogus token passed --check-filter"
case "$out" in
    *DoesNotExistTests*) pass "the failure names the bogus token" ;;
    *) fail "the failure does not name the bogus token: $out" ;;
esac
out="$(CONTIGUA_NFR_K2_FILTER="BarContrastTests|DoesNotExistTests" bash "$NFR" --check-filter 2>&1)"
code=$?
[ "$code" != 0 ] && pass "one bogus token among real ones still fails" || fail "a bogus token hid behind real ones"

# 5. The bug this fixed: NFRTestLimits is the helper struct, not a test class.
#    It must be refused as a token and absent from K2_FILTER.
out="$(CONTIGUA_NFR_K2_FILTER="NFRTestLimits" bash "$NFR" --check-filter 2>&1)"
code=$?
[ "$code" != 0 ] && pass "the helper struct NFRTestLimits is not a test class" || fail "NFRTestLimits passed the filter check"
case "|$k2_filter|" in
    *"|NFRTestLimits|"*) fail "K2_FILTER still names the helper struct NFRTestLimits" ;;
    *) pass "K2_FILTER does not name the helper struct NFRTestLimits" ;;
esac

echo
if [ "$FAILS" -eq 0 ]; then
    echo "test_nfr_filter: PASS"
    exit 0
fi
echo "test_nfr_filter: FAIL ($FAILS check(s))"
exit 1
