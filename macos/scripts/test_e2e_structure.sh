#!/usr/bin/env bash
# test_e2e_structure.sh — the e2e suite's layout holds together, without
# building or launching anything (runs on Linux too):
#
#   - check-e2e.sh, e2e-checks.sh, vm-e2e.sh, vm-common.sh and every
#     e2e/*.sh parse (`bash -n`);
#   - sourcing e2e/lib.sh, e2e-checks.sh and every module the way check-e2e.sh
#     does prints nothing, sets no trap, starts no job and runs no command at
#     a module's top level (the modules are sourced with an empty PATH);
#   - no function is defined twice across those files (a later module would
#     silently replace the earlier definition);
#   - every name in ALL_CHECKS resolves to its check_<name> function, and every
#     check_* function is either in ALL_CHECKS or one of the known helpers;
#   - vm-e2e.sh copies e2e/ into the guest, rejects an unknown check, and takes
#     every valid one (its `--check` rehearsal when the VM exists).
#
#   bash macos/scripts/test_e2e_structure.sh
set -uo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
MACOS="$(cd "$SCRIPTS/.." && pwd)"
ROOT="$(cd "$MACOS/.." && pwd)"
E2E="$SCRIPTS/e2e"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/e2e-structure.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# check_* functions that are not entries of ALL_CHECKS on purpose: a check
# family's shared body, a probe kept for a person to run, and the end-of-`all`
# leftovers check.
NOT_LISTED="check_cover_bar check_input_global check_mirror_band check_orphans"

pass=0
failed=0
ok() { pass=$((pass + 1)); echo "PASS $*"; }
bad() { failed=$((failed + 1)); echo "FAIL $*"; }

modules=()
for f in "$E2E"/*.sh; do
    [ -f "$f" ] && [ "$f" != "$E2E/lib.sh" ] && modules+=("$f")
done
[ -f "$E2E/lib.sh" ] && ok "e2e/lib.sh exists" || bad "e2e/lib.sh is missing"
[ "${#modules[@]}" -gt 0 ] && ok "${#modules[@]} check modules in e2e/" || bad "no check modules in e2e/"

# --- syntax -------------------------------------------------------------------
for f in "$SCRIPTS/check-e2e.sh" "$SCRIPTS/e2e-checks.sh" "$SCRIPTS/vm-e2e.sh" \
         "$SCRIPTS/vm-common.sh" "$E2E/lib.sh" ${modules[@]+"${modules[@]}"}; do
    name="${f#"$SCRIPTS"/}"
    if err="$(bash -n "$f" 2>&1)"; then ok "bash -n $name"; else bad "bash -n $name: $err"; fi
done

# --- sourcing is clean ----------------------------------------------------------
# A host without shasum (some Linux images) still sources lib.sh: the helper
# binary names only need some hash.
shim=""
command -v shasum >/dev/null 2>&1 || shim='shasum() { cksum "$@"; }'
cat > "$WORK/source.sh" <<EOF
set -uo pipefail
MACOS="$MACOS"
ROOT="$ROOT"
$shim
# Compared, not expected empty: a container's init leaves an ignored signal.
traps_before="\$(trap -p)"
. "$E2E/lib.sh"
. "$SCRIPTS/e2e-checks.sh"
saved_path="\$PATH"
PATH=""
for m in "$E2E"/*.sh; do
    [ "\$m" = "$E2E/lib.sh" ] || . "\$m"
done
PATH="\$saved_path"
echo "rc=\$? pass=\$PASS fail=\$FAIL jobs=\$(jobs -p | wc -l | tr -d ' ') trap=[\$([ "\$(trap -p)" = "\$traps_before" ] || trap -p)]" > "$WORK/state"
declare -F | awk '{ print \$3 }' > "$WORK/functions"
printf '%s\n' "\${ALL_CHECKS[@]}" > "$WORK/checks"
EOF
out="$(cd "$WORK" && bash "$WORK/source.sh" 2>&1)"
rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then
    ok "sourcing lib.sh, e2e-checks.sh and every module prints nothing"
else
    bad "sourcing printed or failed (exit $rc): $(printf '%s' "$out" | head -5)"
fi
state="$(cat "$WORK/state" 2>/dev/null)"
[ "$state" = "rc=0 pass=0 fail=0 jobs=0 trap=[]" ] \
    && ok "sourcing sets no trap, starts no job and leaves PASS/FAIL at 0" \
    || bad "sourcing left state behind: ${state:-none}"
[ -z "$(ls -A "$WORK" | grep -vxE 'source\.sh|state|functions|checks')" ] \
    && ok "sourcing wrote no file in its directory" \
    || bad "sourcing wrote files: $(ls -A "$WORK" | tr '\n' ' ')"

# --- definitions ------------------------------------------------------------------
dups="$(cat "$SCRIPTS/check-e2e.sh" "$SCRIPTS/e2e-checks.sh" "$E2E"/*.sh \
    | sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)\(\) *\{.*/\1/p' | sort | uniq -d)"
[ -z "$dups" ] && ok "no function is defined twice" || bad "defined more than once: $(echo $dups)"

n_checks="$(grep -c . "$WORK/checks" 2>/dev/null || echo 0)"
[ "$n_checks" -gt 0 ] && ok "ALL_CHECKS has $n_checks checks" || bad "ALL_CHECKS is empty"
[ -z "$(sort "$WORK/checks" | uniq -d)" ] && ok "ALL_CHECKS names each check once" \
    || bad "ALL_CHECKS repeats: $(sort "$WORK/checks" | uniq -d | tr '\n' ' ')"
missing=""
while read -r c; do
    [ -n "$c" ] || continue
    fn="check_$(printf '%s' "$c" | tr - _)"
    grep -qx -- "$fn" "$WORK/functions" || missing="$missing $c"
done < "$WORK/checks"
[ -z "$missing" ] && ok "every ALL_CHECKS entry resolves to its check_<name>" \
    || bad "no check function for:$missing"
unlisted=""
for fn in $(grep '^check_' "$WORK/functions"); do
    c="$(printf '%s' "${fn#check_}" | tr _ -)"
    grep -qx -- "$c" "$WORK/checks" && continue
    case " $NOT_LISTED check_list " in *" $fn "*) continue ;; esac
    unlisted="$unlisted $fn"
done
[ -z "$unlisted" ] && ok "every check_* function is in ALL_CHECKS or a known helper" \
    || bad "check functions missing from ALL_CHECKS:$unlisted"
for f in ${modules[@]+"${modules[@]}"}; do
    grep -qE '^check_[a-z0-9_]+\(\) *\{' "$f" || bad "${f#"$SCRIPTS"/} defines no check"
done
ok "the dispatcher is $(wc -l < "$SCRIPTS/check-e2e.sh" | tr -d ' ') lines"

# --- vm-e2e.sh --------------------------------------------------------------------
# The guest gets the whole macos/ tree, so e2e/ goes with it; only build output
# is left out.
sync="$(grep -E 'rsync_to_guest "\$MACOS/" ' "$SCRIPTS/vm-e2e.sh")"
if [ -n "$sync" ] && ! printf '%s' "$sync" | grep -qE "exclude '?/?(scripts|e2e)"; then
    ok "vm-e2e.sh copies macos/ (and so scripts/e2e/) into the guest"
else
    bad "vm-e2e.sh does not copy scripts/e2e/ into the guest: ${sync:-no macos/ rsync}"
fi
out="$(bash "$SCRIPTS/vm-e2e.sh" --check no-such-check 2>&1)"
rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -q "unknown check 'no-such-check'" \
    && ok "vm-e2e.sh rejects an unknown check (exit 2)" \
    || bad "vm-e2e.sh took an unknown check (exit $rc): $out"
rejected=""
rehearsed=0
while read -r c; do
    [ -n "$c" ] || continue
    out="$(bash "$SCRIPTS/vm-e2e.sh" --check "$c" 2>&1)"
    rc=$?
    case "$rc" in
        0) rehearsed=$((rehearsed + 1)) ;;
        3) ;;   # no VM or ssh key on this host: the check name was accepted
        *) rejected="$rejected $c(exit $rc)" ;;
    esac
done < "$WORK/checks"
[ -z "$rejected" ] && ok "vm-e2e.sh accepts every ALL_CHECKS entry ($rehearsed rehearsed against the VM)" \
    || bad "vm-e2e.sh rejected:$rejected"

echo
if [ "$failed" -gt 0 ]; then
    echo "test_e2e_structure: FAIL ($failed of $((pass + failed)) checks failed)"
    exit 1
fi
echo "test_e2e_structure: PASS ($pass checks)"
