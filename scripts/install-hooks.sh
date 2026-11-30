#!/usr/bin/env bash
# install-hooks.sh — install this repository's git pre-commit hook. The hook
# lives in the shared git dir, so it covers the main checkout and every
# worktree. It:
#   - runs scripts/check-rules.sh, scripts/check-ratchets.sh and
#     scripts/check-format.sh --base HEAD (the lines this commit adds) and
#     blocks the commit on a failure, as Tier 0 would in review;
#   - prints a reminder, never a block, when the Mac holds more than 15
#     worktrees or more than 50 leaked test plists (scripts/gc-machine.sh
#     --count), pointing at scripts/gc-machine.sh.
# A branch without scripts/check-rules.sh (an old one) commits unchecked.
#
#   scripts/install-hooks.sh [--force]
#
# An existing pre-commit hook that is not this one is left alone unless
# --force is given. Re-running replaces this hook with the current version.
set -euo pipefail

FORCE=0
case "${1:-}" in
    "") ;;
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: $(basename "$0") [--force]" >&2; exit 2 ;;
esac

MARKER="# contigua-pre-commit"
COMMON="$(git rev-parse --path-format=absolute --git-common-dir)"
HOOKS="$(git config --get core.hooksPath || true)"
[ -n "$HOOKS" ] || HOOKS="$COMMON/hooks"
HOOK="$HOOKS/pre-commit"
mkdir -p "$HOOKS"

if [ -e "$HOOK" ] && ! grep -Fq "$MARKER" "$HOOK" && [ "$FORCE" != 1 ]; then
    echo "install-hooks: $HOOK exists and is not ours; pass --force to replace it" >&2
    exit 1
fi

cat > "$HOOK" <<'HOOK'
#!/usr/bin/env bash
# contigua-pre-commit (scripts/install-hooks.sh): the Tier 0 gates on what
# this commit adds, then a machine-hygiene reminder that never blocks.
ROOT="$(git rev-parse --show-toplevel)" || exit 0
for gate in check-rules.sh check-ratchets.sh check-format.sh; do
    [ -f "$ROOT/scripts/$gate" ] || continue
    bash "$ROOT/scripts/$gate" --base HEAD || {
        echo "pre-commit: scripts/$gate failed; fix the lines above (git commit --no-verify skips it)" >&2
        exit 1
    }
done
if [ -x "$ROOT/scripts/gc-machine.sh" ]; then
    counts="$("$ROOT/scripts/gc-machine.sh" --count 2>/dev/null || true)"
    worktrees="$(printf '%s\n' "$counts" | sed -n 's/^worktrees //p')"
    plists="$(printf '%s\n' "$counts" | sed -n 's/^test-plists //p')"
    if [ "${worktrees:-0}" -gt 15 ] || [ "${plists:-0}" -gt 50 ]; then
        echo "pre-commit: this Mac holds ${worktrees:-0} worktrees and ${plists:-0} leaked test plists;" \
             "see scripts/gc-machine.sh (dry run first, then --apply)" >&2
    fi
fi
exit 0
HOOK
chmod +x "$HOOK"
echo "install-hooks: installed $HOOK"
