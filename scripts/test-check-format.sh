#!/usr/bin/env bash
# test-check-format.sh — the proof for scripts/check-format.sh. Scratch git
# repos in a temp dir show that a newly added Swift lint violation fails, an
# untouched legacy violation on another line does not, clean code and --fix
# pass, an untracked file is inspected, and a missing ktlint is a clear skip.
# Nothing here touches this checkout.
#
#   scripts/test-check-format.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK="$HERE/check-format.sh"
FORMAT="$HERE/../.swift-format"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/check-format-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if ! swift format --version >/dev/null 2>&1; then
    echo "test-check-format: SKIP (swift format not installed)"
    exit 0
fi

SRC=macos/Sources/Contigua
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

new_repo() {
    REPO="$WORK/$1"
    mkdir -p "$REPO/scripts" "$REPO/$SRC" "$REPO/android/app/src/main/java/x"
    cd "$REPO" || exit 1
    git init -q -b main
    git config user.name test
    git config user.email test@example.invalid
    git config commit.gpgsign false
    cp "$CHECK" scripts/check-format.sh
    cp "$FORMAT" .swift-format
    # A legacy semicolon on line 1: never touched below, never flagged.
    printf 'let legacy = 1;\nlet clean = 2\n' > "$SRC/Base.swift"
    git add -A
    git commit -qm base
}

run_check() {
    OUT="$(cd "$REPO" && bash scripts/check-format.sh "$@" 2>&1)"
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

lacks() {
    if printf '%s\n' "$OUT" | grep -Eq -- "$2"; then
        bad "$1 (unexpected /$2/)"
    else
        ok "$1"
    fi
}

# --- pass cases --------------------------------------------------------------

new_repo clean
printf 'let added = 3\n' >> "$SRC/Base.swift"
run_check
exit_is "clean added code passes" 0
has "summary says PASS" "^check-format: PASS"
lacks "the untouched legacy semicolon is not reported" "Base\\.swift:1:"

new_repo untouched
sed -i.bak 's/^let clean = 2$/let clean = 20/' "$SRC/Base.swift" && rm -f "$SRC/Base.swift.bak"
run_check
exit_is "an unrelated edit leaves the legacy line alone" 0
lacks "no finding on the legacy line" "Base\\.swift:1:"

new_repo nothing
run_check
exit_is "no changed files passes" 0

# --- new violations fail -----------------------------------------------------

new_repo semicolon
printf 'let x = 1; let y = 2\n' >> "$SRC/Base.swift"
run_check
exit_is "a new semicolon fails" 1
has "names DoNotUseSemicolons on the added line" "Base\\.swift:3:.*\\[DoNotUseSemicolons\\]"
lacks "does not report the legacy line" "Base\\.swift:1:"

new_repo parens
printf 'if (clean == 2) { print(clean) }\n' >> "$SRC/Base.swift"
run_check
exit_is "new parentheses around a condition fail" 1
has "names NoParensAroundConditions" "\\[NoParensAroundConditions\\]"

new_repo untracked
printf 'let a = 1; let b = 2\n' > "$SRC/New.swift"
run_check
exit_is "an untracked Swift file is inspected" 1
has "flags the untracked file" "New\\.swift:1:.*\\[DoNotUseSemicolons\\]"

# --- --fix rewrites only the changed file and then passes --------------------

new_repo fix
printf 'let x = 1; let y = 2\n' >> "$SRC/Base.swift"
run_check --fix
exit_is "--fix succeeds" 0
if grep -q ';' "$SRC/Base.swift"; then
    bad "--fix left a semicolon in the changed file"
else
    ok "--fix rewrote the changed file"
fi
run_check
exit_is "the fixed tree passes a second check" 0

# --- Kotlin is skipped without a third-party dependency ----------------------

new_repo kotlin
printf 'fun x() { }\n' > android/app/src/main/java/x/New.kt
run_check
if command -v ktlint >/dev/null 2>&1; then
    ok "ktlint is installed, so the Kotlin path ran"
else
    exit_is "a Kotlin-only change passes when ktlint is absent" 0
    has "prints the ktlint skip note" "ktlint not installed; skipped"
fi

echo
if [ "$failed" -gt 0 ]; then
    echo "test-check-format: FAIL ($failed of $((pass + failed)) checks failed)"
    exit 1
fi
echo "test-check-format: PASS ($pass checks)"
