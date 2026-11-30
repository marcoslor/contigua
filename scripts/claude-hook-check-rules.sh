#!/usr/bin/env bash
# claude-hook-check-rules.sh — the PostToolUse hook in .claude/settings.json.
# After an agent edits or writes a file, run scripts/check-rules.sh --base HEAD
# and report only that file's findings: exit 2 with them on stderr (the agent
# sees them; the edit itself already happened), exit 0 when the file is clean,
# is outside the checkout, or the check cannot run. Findings in other files
# are not this edit's business and are never reported here.
set -uo pipefail

ROOT="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}"
[ -n "$ROOT" ] && [ -x "$ROOT/scripts/check-rules.sh" ] || exit 0

FILE="$(python3 -c 'import json, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
print((data.get("tool_input") or {}).get("file_path") or "")' 2>/dev/null)" || exit 0
[ -n "$FILE" ] || exit 0

# The path as check-rules prints it: relative to the checkout.
ROOT_REAL="$(cd "$ROOT" && pwd -P)"
DIR_REAL="$(cd "$(dirname "$FILE")" 2>/dev/null && pwd -P)" || exit 0
case "$DIR_REAL/" in
    "$ROOT_REAL"/*) REL="${DIR_REAL#"$ROOT_REAL"/}/$(basename "$FILE")"; REL="${REL#/}" ;;
    *) exit 0 ;;
esac
[ "$DIR_REAL" = "$ROOT_REAL" ] && REL="$(basename "$FILE")"

FINDINGS="$(cd "$ROOT" && scripts/check-rules.sh --base HEAD 2>/dev/null | grep -F -- "$REL:" | grep -v ' REVIEW ')"
[ -n "$FINDINGS" ] || exit 0
{
    echo "check-rules on $REL:"
    printf '%s\n' "$FINDINGS"
} >&2
exit 2
