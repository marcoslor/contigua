#!/usr/bin/env bash
# check-ratchets.sh — debt may only go down. Three monotonic gates:
#
#   1. scripts/check-rules.sh --all never counts more findings per rule (or in
#      total) than scripts/ratchets-baseline.json records. A count that dropped
#      prints TIGHTEN so the next change can record it with --update-baseline.
#   2. docs/specs/*.md requirement rows whose ID no test cites never exceed the
#      recorded `max_uncited_rows`.
#   3. A new XCTSkip( or @Ignore in macos/Tests or an Android test (app or core) carries
#      an issue id (#123) on its line or the line before (R-SKIP-1), so a
#      quarantined test always has an owner.
#
#   scripts/check-ratchets.sh [--base REF] [--update-baseline]
#
# --update-baseline only tightens: a ceiling never rises above the value in
# scripts/ratchets-baseline.json (or in the --base copy). Python 3.9 stdlib
# only; run from any directory in the checkout.
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
    echo "check-ratchets: not in a git checkout" >&2
    exit 2
}
cd "$ROOT" || exit 2

exec python3 - "$@" <<'PY'
import argparse
import glob
import json
import os
import re
import subprocess
import sys

BASELINE = "scripts/ratchets-baseline.json"
SPEC_DIR = "docs/specs"
SPEC_EXCLUDE = {"README.md", "TEMPLATE.md", "CONVENTIONS.md"}
TEST_GLOBS = (
    "macos/Tests/**/*.swift",
    "android/app/src/test/**/*.kt",
    "android/core/src/test/**/*.kt",
    "android/core/src/testFixtures/**/*.kt",
    "macos/scripts/**/*.sh",
    "tools/**/*.py",
    "tools/**/*.sh",
    "web/test/*.ts",
    "web/e2e/*.test.ts",
    "meet/*_test.go",
)
ID_ROW = re.compile(r"^\|\s*(?:`)?([A-Z][A-Z0-9]*-\d+)(?:`)?\s*\|")
TOKEN = re.compile(r"[A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)*")
COUNT = re.compile(r"^\s{2}(R-[A-Z0-9]+(?:-[A-Z0-9]+)+)\s+(\d+)\s*$")
TOTAL = re.compile(r"^check-rules --all:\s+(\d+) findings\b")
ISSUE = re.compile(r"#\d+")
HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
XCTSKIP = re.compile(r"XCTSkip\s*\(")
IGNORE = re.compile(r"@Ignore\b")

FAILS = []
HINTS = []


def die(message, code=2):
    print("check-ratchets: " + message, file=sys.stderr)
    sys.exit(code)


def git(*args):
    proc = subprocess.run(["git", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          encoding="utf-8", errors="replace")
    return proc.returncode, proc.stdout


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


def load_json(text):
    try:
        value = json.loads(text)
    except (ValueError, TypeError):
        return None
    return value if isinstance(value, dict) else None


def load_baseline():
    baseline = load_json(read_text(BASELINE))
    if baseline is None:
        die("%s is missing or not a JSON object" % BASELINE)
    return baseline


def base_baseline(base):
    if not base:
        return None
    rc, out = git("show", "%s:%s" % (base, BASELINE))
    if rc != 0:
        return None
    return load_json(out)


# --- 1. rule debt ------------------------------------------------------------

def rule_counts():
    proc = subprocess.run(["bash", "scripts/check-rules.sh", "--all"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          encoding="utf-8", errors="replace")
    if proc.returncode != 0:
        die("scripts/check-rules.sh --all failed:\n" + proc.stderr.strip())
    counts = {}
    total = None
    for line in proc.stdout.splitlines():
        m = COUNT.match(line)
        if m:
            counts[m.group(1)] = int(m.group(2))
            continue
        m = TOTAL.match(line)
        if m:
            total = int(m.group(1))
    if total is None:
        die("could not read the finding count from scripts/check-rules.sh --all")
    return counts, total


def check_rules_ratchet(baseline):
    ceilings = baseline.get("check_rules_all")
    if not isinstance(ceilings, dict):
        die("%s has no check_rules_all object" % BASELINE)
    counts, total = rule_counts()
    rules = [r for r in sorted(set(counts) | set(ceilings)) if r != "total"]
    for rule in rules:
        ceiling = ceilings.get(rule, 0)
        count = counts.get(rule, 0)
        if not isinstance(ceiling, int):
            die("%s: ceiling for %s is not a number" % (BASELINE, rule))
        if count > ceiling:
            FAILS.append("RATCHET %s count %d exceeds ceiling %d; fix the new finding "
                         "or open an issue (ceilings never rise)" % (rule, count, ceiling))
        elif count < ceiling:
            HINTS.append("TIGHTEN: %s dropped %d -> %d; run "
                         "scripts/check-ratchets.sh --update-baseline"
                         % (rule, ceiling, count))
    ceiling = ceilings.get("total", 0)
    if total > ceiling:
        FAILS.append("RATCHET total count %d exceeds ceiling %d; fix the new finding "
                     "or open an issue (ceilings never rise)" % (total, ceiling))
    elif total < ceiling:
        HINTS.append("TIGHTEN: total dropped %d -> %d; run "
                     "scripts/check-ratchets.sh --update-baseline" % (ceiling, total))
    return counts, total


def check_baseline_loosened(base, baseline):
    old = base_baseline(base)
    if old is None:
        return
    old_rules = old.get("check_rules_all")
    new_rules = baseline.get("check_rules_all")
    if isinstance(old_rules, dict):
        if not isinstance(new_rules, dict):
            FAILS.append("BASELINE check_rules_all was removed; ratchets only go down")
        else:
            for key in sorted(old_rules):
                before = old_rules[key]
                after = new_rules.get(key)
                if not isinstance(before, int):
                    continue
                if after is None:
                    FAILS.append("BASELINE %s ceiling was removed; ratchets only go down"
                                 % key)
                elif not isinstance(after, int):
                    FAILS.append("BASELINE %s ceiling is not a number" % key)
                elif after > before:
                    FAILS.append("BASELINE %s ceiling loosened %d -> %d; ratchets only "
                                 "go down" % (key, before, after))
    old_spec = old.get("spec_coverage")
    new_spec = baseline.get("spec_coverage")
    if isinstance(old_spec, dict):
        before = old_spec.get("max_uncited_rows")
        after = (new_spec or {}).get("max_uncited_rows") if isinstance(new_spec, dict) else None
        if isinstance(before, int):
            if after is None:
                FAILS.append("BASELINE max_uncited_rows was removed; ratchets only go down")
            elif not isinstance(after, int):
                FAILS.append("BASELINE max_uncited_rows is not a number")
            elif after > before:
                FAILS.append("BASELINE max_uncited_rows loosened %d -> %d; ratchets "
                             "only go down" % (before, after))


# --- 2. spec coverage --------------------------------------------------------

def spec_rows():
    rows = []
    for path in sorted(glob.glob(os.path.join(SPEC_DIR, "*.md"))):
        if os.path.basename(path) in SPEC_EXCLUDE:
            continue
        for number, line in enumerate(read_text(path).split("\n"), 1):
            if "~~" in line:
                continue
            m = ID_ROW.match(line)
            if m:
                rows.append((path, number, m.group(1)))
    return rows


def cited_tokens():
    tokens = set()
    for pattern in TEST_GLOBS:
        for path in glob.glob(pattern, recursive=True):
            tokens.update(TOKEN.findall(read_text(path)))
    return tokens


def uncited_rows():
    tokens = cited_tokens()
    return [row for row in spec_rows() if row[2] not in tokens]


def check_spec_ratchet(baseline):
    coverage = baseline.get("spec_coverage")
    if not isinstance(coverage, dict):
        die("%s has no spec_coverage object" % BASELINE)
    ceiling = coverage.get("max_uncited_rows")
    if not isinstance(ceiling, int):
        die("%s: spec_coverage.max_uncited_rows is not a number" % BASELINE)
    uncited = uncited_rows()
    if len(uncited) > ceiling:
        FAILS.append("SPEC %d requirement rows are uncited, ceiling %d; cite the new "
                     "ID in a test (or record a reviewed baseline)" % (len(uncited), ceiling))
        for path, number, ident in uncited[:int(os.environ.get("PD_RATCHET_SHOW", "10"))]:
            print("%s:%d: SPEC-1 row %s is not cited by any test" % (path, number, ident))
    elif len(uncited) < ceiling:
        HINTS.append("TIGHTEN: spec coverage dropped %d -> %d uncited rows; run "
                     "scripts/check-ratchets.sh --update-baseline" % (ceiling, len(uncited)))
    return len(uncited)


# --- 3. quarantine needs an issue --------------------------------------------

def parse_diff(text):
    files = {}
    cur = None
    new_no = 0
    for raw in text.split("\n"):
        if raw.startswith("diff --git "):
            cur = files.setdefault(raw.rsplit(" b/", 1)[-1], {})
            continue
        if cur is None:
            continue
        m = HUNK.match(raw)
        if m:
            count = int(m.group(2)) if m.group(2) is not None else 1
            new_no = int(m.group(1)) + (1 if count == 0 else 0)
            continue
        if raw.startswith("+"):
            cur[new_no] = raw[1:]
            new_no += 1
    return files


def is_quarantine_file(path):
    return ((path.startswith("macos/Tests/") and path.endswith(".swift"))
            or (path.startswith(("android/app/src/test/", "android/core/src/test/",
                                 "android/core/src/testFixtures/")) and path.endswith(".kt")))


def added_lines(base):
    rc, diff = git("diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames",
                   base, "--")
    if rc:
        die("git diff against %s failed" % base)
    files = parse_diff(diff)
    _, others = git("ls-files", "--others", "--exclude-standard")
    for path in others.splitlines():
        if is_quarantine_file(path):
            lines = read_text(path).split("\n")
            files[path] = {i: text for i, text in enumerate(lines, 1)}
    return {path: info for path, info in files.items()
            if is_quarantine_file(path) and info}


def code_views(lines):
    """Each line with comments removed and string contents blanked."""
    views = []
    in_block = False
    for line in lines:
        out = []
        i = 0
        while i < len(line):
            if in_block:
                end = line.find("*/", i)
                if end < 0:
                    i = len(line)
                else:
                    in_block = False
                    i = end + 2
                continue
            if line.startswith("//", i):
                break
            if line.startswith("/*", i):
                in_block = True
                i += 2
                continue
            ch = line[i]
            if ch == '"':
                out.append(" ")
                i += 1
                while i < len(line):
                    if line[i] == "\\":
                        i += 2
                    elif line[i] == '"':
                        i += 1
                        break
                    else:
                        i += 1
                continue
            out.append(ch)
            i += 1
        views.append("".join(out))
    return views


def check_quarantine(base):
    for path, added in sorted(added_lines(base).items()):
        lines = read_text(path).split("\n")
        views = code_views(lines)
        for number in sorted(added):
            if number < 1 or number > len(views):
                continue
            code = views[number - 1]
            if not (XCTSKIP.search(code) or IGNORE.search(code)):
                continue
            here = lines[number - 1]
            before = lines[number - 2] if number >= 2 else ""
            if ISSUE.search(here) or ISSUE.search(before):
                continue
            FAILS.append("%s:%d: R-SKIP-1 a new %s needs an issue id (#123) on its "
                         "line or the line before" % (
                             path, number,
                             "XCTSkip" if XCTSKIP.search(code) else "@Ignore"))


# --- update ------------------------------------------------------------------

def update_baseline(base, counts, total, uncited):
    baseline = load_json(read_text(BASELINE)) or {}
    old_rules = baseline.get("check_rules_all")
    if not isinstance(old_rules, dict):
        old_rules = {}
    base_rules = {}
    base_doc = base_baseline(base) if base else None
    if isinstance(base_doc, dict) and isinstance(base_doc.get("check_rules_all"), dict):
        base_rules = base_doc["check_rules_all"]

    merged = {}
    current = dict(counts)
    current["total"] = total
    for key in sorted(set(old_rules) | set(base_rules) | set(current)):
        values = [v for v in (old_rules.get(key), base_rules.get(key)) if isinstance(v, int)]
        ceiling = min(values) if values else current.get(key, 0)
        if key in current:
            if current[key] > ceiling:
                FAILS.append("CANNOT RAISE %s: current %d is above ceiling %d; fix the "
                             "debt instead of recording it" % (key, current[key], ceiling))
            merged[key] = min(ceiling, current[key])
        else:
            merged[key] = ceiling

    old_spec = baseline.get("spec_coverage")
    old_max = old_spec.get("max_uncited_rows") if isinstance(old_spec, dict) else None
    base_max = None
    if isinstance(base_doc, dict) and isinstance(base_doc.get("spec_coverage"), dict):
        base_max = base_doc["spec_coverage"].get("max_uncited_rows")
    values = [v for v in (old_max, base_max) if isinstance(v, int)]
    ceiling = min(values) if values else uncited
    if uncited > ceiling:
        FAILS.append("CANNOT RAISE max_uncited_rows: current %d is above ceiling %d; "
                     "cite the new rows" % (uncited, ceiling))
    merged_spec = {"max_uncited_rows": min(ceiling, uncited)}

    document = {"check_rules_all": merged, "spec_coverage": merged_spec}
    with open(BASELINE, "w", encoding="utf-8") as fh:
        json.dump(document, fh, indent=2, sort_keys=True)
        fh.write("\n")
    for key in sorted(set(old_rules) | set(merged)):
        before = old_rules.get(key)
        after = merged[key]
        if before != after:
            print("ratchets-baseline.json: %s %s -> %d" % (
                key, "none" if before is None else before, after))
    if old_max != merged_spec["max_uncited_rows"]:
        print("ratchets-baseline.json: max_uncited_rows %s -> %d" % (
            "none" if old_max is None else old_max, merged_spec["max_uncited_rows"]))


# --- main --------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(prog="check-ratchets.sh")
    parser.add_argument("--base", default="main",
                        help="ref to compare against for quarantine and baseline "
                             "loosening (default main)")
    parser.add_argument("--update-baseline", action="store_true",
                        help="lower ceilings to today's counts; never raises one")
    args = parser.parse_args()

    base = args.base
    if base:
        rc, _ = git("rev-parse", "--verify", "--quiet", base + "^{commit}")
        if rc:
            if args.update_baseline:
                base = None
            else:
                die("base '%s' not found; pass --base REF" % base)

    baseline = load_baseline()
    if args.update_baseline:
        counts, total = rule_counts()
        uncited = len(uncited_rows())
        update_baseline(base, counts, total, uncited)
        for line in HINTS:
            print(line)
        if FAILS:
            for line in FAILS:
                print(line)
            print("check-ratchets: FAIL (--update-baseline)")
            return 1
        print("check-ratchets: baseline updated (tightened)")
        return 0

    check_rules_ratchet(baseline)
    check_spec_ratchet(baseline)
    check_baseline_loosened(base, baseline)
    check_quarantine(base)

    for line in HINTS:
        print(line)
    for line in FAILS:
        print(line)
    if FAILS:
        print("check-ratchets: FAIL (base %s): %d problem%s" % (
            base, len(FAILS), "" if len(FAILS) == 1 else "s"))
        return 1
    print("check-ratchets: PASS (base %s)" % base)
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
