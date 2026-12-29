#!/usr/bin/env bash
# test-check-ratchets.sh — the proof for scripts/check-ratchets.sh. Every case
# builds a scratch git repo in a temp dir: baseline pass, a rising rule count, a
# loosened baseline, an uncited spec row, a cited one, a quarantined test with
# and without an issue id, and --update-baseline tightening only. Nothing here
# touches this checkout.
#
#   scripts/test-check-ratchets.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK="$HERE/check-ratchets.sh"
RULES="$HERE/check-rules.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/check-ratchets-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

SRC=macos/Sources/Contigua
TESTS=macos/Tests/ContiguaTests
KT_TEST=android/app/src/test/java/x
CORE_TEST=android/core/src/test/java/x

pass=0
failed=0
OUT=""
CODE=0
REPO=""

ok() { pass=$((pass + 1)); echo "PASS $1"; }
bad() {
    failed=$((failed + 1))
    echo "FAIL $1"
    printf '%s\n' "$OUT" | sed 's/^/     | /'
}

BASELINE='{
  "check_rules_all": {
    "R-CHECK-1": 0,
    "R-KEY-1": 0,
    "R-KEY-2": 0,
    "R-PRIV-1": 0,
    "R-SUPP-1": 0,
    "R-SWIFT-1": 0,
    "R-SWIFT-2": 0,
    "R-SWIFT-3": 0,
    "R-SWIFT-4": 0,
    "R-SWIFT-5": 0,
    "R-TEST-1": 0,
    "total": 0
  },
  "spec_coverage": {
    "max_uncited_rows": 0
  }
}'

SPEC='# Demo

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| DEMO-1 | THE demo SHALL work. | K2 `DemoTests.testWork` |
'

new_repo() {
    REPO="$WORK/$1"
    mkdir -p "$REPO/scripts" "$REPO/docs/specs" "$REPO/$SRC" "$REPO/$TESTS" \
        "$REPO/$KT_TEST" "$REPO/$CORE_TEST" "$REPO/macos/scripts" "$REPO/tools"
    cd "$REPO" || exit 1
    git init -q -b main
    git config user.name test
    git config user.email test@example.invalid
    git config commit.gpgsign false
    cp "$CHECK" scripts/check-ratchets.sh
    cp "$RULES" scripts/check-rules.sh
    printf '%s\n' "$BASELINE" > scripts/ratchets-baseline.json
    printf '%s\n' "$SPEC" > docs/specs/demo.md
    printf 'let base = 1\n' > "$SRC/Base.swift"
    printf 'final class DemoTests {}\nlet demo = "DEMO-1"\n' > "$TESTS/DemoTests.swift"
    printf 'class BaseTest\n' > "$KT_TEST/BaseTest.kt"
    git add -A
    git commit -qm base
}

run_check() {
    OUT="$(cd "$REPO" && bash scripts/check-ratchets.sh "$@" 2>&1)"
    CODE=$?
}

exit_is() {
    if [ "$CODE" = "$2" ]; then ok "$1"; else bad "$1 (exit $CODE, want $2)"; fi
}

has() {
    if printf '%s\n' "$OUT" | grep -Eq -- "$2"; then
        ok "$1"
    else
        bad "$1 (missing /$2/)"
    fi
}

# --- baseline ---------------------------------------------------------------

new_repo baseline
run_check
exit_is "passes at the recorded baseline" 0
has "summary says PASS" "^check-ratchets: PASS"

# --- a rule count may not rise ----------------------------------------------

new_repo ruleup
printf 'DispatchQueue.main.async {}\n' >> "$SRC/Base.swift"
run_check
exit_is "fails when a rule count rises above its ceiling" 1
has "names the rule and both numbers" "R-SWIFT-3 count 1 exceeds ceiling 0"

# --- the baseline file may not be loosened relative to base ------------------

new_repo loosen
python3 - <<'PY'
import json
p = "scripts/ratchets-baseline.json"
doc = json.load(open(p))
doc["check_rules_all"]["total"] = 5
json.dump(doc, open(p, "w"), indent=2, sort_keys=True)
open(p, "a").write("\n")
PY
run_check
exit_is "fails when the baseline is loosened relative to --base" 1
has "says a ceiling only goes down" "total ceiling loosened 0 -> 5"

new_repo loosentight
python3 - <<'PY'
import json
p = "scripts/ratchets-baseline.json"
doc = json.load(open(p))
doc["check_rules_all"]["R-TEST-1"] = 5
doc["check_rules_all"]["total"] = 5
json.dump(doc, open(p, "w"), indent=2, sort_keys=True)
open(p, "a").write("\n")
PY
git add -A
git commit -qm loose
run_check
exit_is "a tighter baseline than base passes" 0

# --- spec coverage -----------------------------------------------------------

new_repo specuncited
printf '| DEMO-2 | THE demo SHALL also work. | review |\n' >> docs/specs/demo.md
run_check
exit_is "fails when an uncited spec row is added past the ceiling" 1
has "names the uncited row" "DEMO-2 is not cited by any test"

new_repo speccited
printf '| DEMO-3 | THE demo SHALL work again. | K2 `DemoTests.testAgain` |\n' \
    >> docs/specs/demo.md
printf 'func testAgain() { _ = "DEMO-3" }\n' >> "$TESTS/DemoTests.swift"
run_check
exit_is "passes when a new spec row is cited in a test" 0

new_repo speccitedcore
printf '| DEMO-5 | THE core SHALL work. | K1 `CoreTest` |\n' >> docs/specs/demo.md
printf 'class CoreTest { fun a() = "DEMO-5" }\n' > "$CORE_TEST/CoreTest.kt"
run_check
exit_is "a row cited only in a core Kotlin test is cited" 0

for test in web/test/demo.test.ts web/e2e/demo.test.ts meet/demo_test.go; do
    new_repo "speccited-${test//\//-}"
    printf '| DEMO-6 | THE page SHALL work. | `%s` |\n' "$test" >> docs/specs/demo.md
    mkdir -p "$(dirname "$test")"
    printf '// DEMO-6\n' > "$test"
    run_check
    exit_is "a row cited only in $test is cited" 0
done

new_repo specstruck
printf '| ~~DEMO-4~~ | THE removed row SHALL not count. | — |\n' >> docs/specs/demo.md
run_check
exit_is "a struck-through removed row is not counted" 0

# --- quarantine: XCTSkip and @Ignore need an issue ---------------------------

new_repo skip
printf 'func flaky() throws {\n    try XCTSkip("waiting")\n}\n' >> "$TESTS/DemoTests.swift"
run_check
exit_is "fails on a new XCTSkip without an issue id" 1
has "flags R-SKIP-1" "R-SKIP-1"

new_repo skipissue
printf 'func flaky() throws {\n    try XCTSkip("waiting #123")\n}\n' >> "$TESTS/DemoTests.swift"
run_check
exit_is "a new XCTSkip with #123 on its line passes" 0

new_repo ignore
printf '// #123 the emulator cannot draw yet\n@Ignore\nfun flaky() {}\n' >> "$KT_TEST/BaseTest.kt"
run_check
exit_is "a new @Ignore with #123 on the line before passes" 0

new_repo ignorebad
printf '@Ignore\nfun flaky() {}\n' >> "$KT_TEST/BaseTest.kt"
run_check
exit_is "fails on a new @Ignore without an issue id" 1
has "flags the @Ignore" "R-SKIP-1"

new_repo skipcore
printf '@Ignore\nfun flaky() {}\n' > "$CORE_TEST/CoreTest.kt"
run_check
exit_is "fails on a new @Ignore without an issue id in a core test" 1
has "flags the core @Ignore" "R-SKIP-1"

new_repo untracked
printf 'func flaky() throws {\n    try XCTSkip("waiting")\n}\n' > "$TESTS/NewTests.swift"
run_check
exit_is "an untracked new test file is inspected too" 1
has "flags the untracked XCTSkip" "R-SKIP-1"

new_repo skipcomment
printf '// XCTSkip("this is only a comment")\nlet x = 1\n' >> "$TESTS/DemoTests.swift"
run_check
exit_is "an XCTSkip in a comment is not a skip" 0

# --- --update-baseline only tightens ----------------------------------------

new_repo tighten
python3 - <<'PY'
import json
p = "scripts/ratchets-baseline.json"
doc = json.load(open(p))
doc["check_rules_all"]["R-TEST-1"] = 5
doc["check_rules_all"]["total"] = 10
doc["spec_coverage"]["max_uncited_rows"] = 4
json.dump(doc, open(p, "w"), indent=2, sort_keys=True)
open(p, "a").write("\n")
PY
git add -A
git commit -qm loose
run_check --update-baseline
exit_is "--update-baseline succeeds when every count dropped" 0
python3 - <<'PY'
import json
doc = json.load(open("scripts/ratchets-baseline.json"))
assert doc["check_rules_all"]["R-TEST-1"] == 0, doc["check_rules_all"]
assert doc["check_rules_all"]["total"] == 0, doc["check_rules_all"]
assert doc["spec_coverage"]["max_uncited_rows"] == 0, doc["spec_coverage"]
PY
if [ $? = 0 ]; then ok "--update-baseline tightens every dropped ceiling"; else bad "--update-baseline did not tighten"; fi

new_repo neverraise
printf 'DispatchQueue.main.async {}\n' >> "$SRC/Base.swift"
run_check --update-baseline
exit_is "--update-baseline fails instead of raising a ceiling" 1
python3 - <<'PY'
import json
doc = json.load(open("scripts/ratchets-baseline.json"))
assert doc["check_rules_all"]["R-SWIFT-3"] == 0, doc["check_rules_all"]
assert doc["check_rules_all"]["total"] == 0, doc["check_rules_all"]
PY
if [ $? = 0 ]; then ok "--update-baseline left the ceiling where it was"; else bad "--update-baseline raised a ceiling"; fi

new_repo loosenedupdate
python3 - <<'PY'
import json
p = "scripts/ratchets-baseline.json"
doc = json.load(open(p))
doc["check_rules_all"]["total"] = 5
json.dump(doc, open(p, "w"), indent=2, sort_keys=True)
open(p, "a").write("\n")
PY
run_check --update-baseline
exit_is "--update-baseline re-tightens a loosened baseline" 0
python3 - <<'PY'
import json
doc = json.load(open("scripts/ratchets-baseline.json"))
assert doc["check_rules_all"]["total"] == 0, doc["check_rules_all"]
PY
if [ $? = 0 ]; then ok "--update-baseline restored the base ceiling"; else bad "--update-baseline kept a loosened ceiling"; fi

echo
if [ "$failed" -gt 0 ]; then
    echo "test-check-ratchets: FAIL ($failed of $((pass + failed)) checks failed)"
    exit 1
fi
echo "test-check-ratchets: PASS ($pass checks)"
