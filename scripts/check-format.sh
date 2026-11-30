#!/usr/bin/env bash
# check-format.sh — formatting and AST linting on the lines a change adds, never
# on legacy lines. Swift uses the `swift format` bundled with Apple Swift 6.x and
# the repository's .swift-format (no new dependency). Kotlin uses ktlint when it
# is already on PATH and is skipped otherwise.
#
#   scripts/check-format.sh [--base REF] [--fix] [--require-swift-format]
#
# --base REF      compare against REF (default main)
# --fix           rewrite the changed Swift files with `swift format format -i`
# --require-swift-format  fail instead of SKIP when `swift format` is absent
#
# Only diagnostics on lines added or changed in the diff are reported, so a
# legacy line never fails a change that leaves it alone. Exit 1 on a finding, 0
# otherwise (including a clean SKIP). Python 3.9 stdlib only; run from any
# directory in the checkout.
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
    echo "check-format: not in a git checkout" >&2
    exit 2
}
cd "$ROOT" || exit 2

exec python3 - "$@" <<'PY'
import argparse
import json
import os
import re
import shutil
import subprocess
import sys

CONFIG = ".swift-format"
HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
DIAG = re.compile(r"^(.*?):(\d+):(\d+): (?:warning|error): \[([A-Za-z0-9]+)\] (.*)$")
ERROR = re.compile(r"^(.*?):(\d+):(\d+): error: (.*)$")

FAILS = []


def die(message, code=2):
    print("check-format: " + message, file=sys.stderr)
    sys.exit(code)


def git(*args):
    proc = subprocess.run(["git", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          encoding="utf-8", errors="replace")
    return proc.returncode, proc.stdout


def parse_diff(text):
    files = {}
    cur = None
    new_no = 0
    for raw in text.split("\n"):
        if raw.startswith("diff --git "):
            cur = files.setdefault(os.path.normpath(raw.rsplit(" b/", 1)[-1]), set())
            continue
        if cur is None:
            continue
        m = HUNK.match(raw)
        if m:
            count = int(m.group(2)) if m.group(2) is not None else 1
            new_no = int(m.group(1)) + (1 if count == 0 else 0)
            continue
        if raw.startswith("+"):
            cur.add(new_no)
            new_no += 1
    return files


def added_lines(base):
    rc, diff = git("diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames", base, "--")
    if rc:
        die("git diff against %s failed" % base)
    files = parse_diff(diff)
    _, others = git("ls-files", "--others", "--exclude-standard")
    for path in others.splitlines():
        if path.endswith((".swift", ".kt", ".kts")):
            path = os.path.normpath(path)
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    count = len(fh.read().split("\n"))
            except OSError:
                count = 0
            files[path] = set(range(1, count + 1))
    return {path: lines for path, lines in files.items() if lines}


def lint_rules():
    try:
        with open(CONFIG, encoding="utf-8") as fh:
            document = json.load(fh)
    except (OSError, ValueError) as exc:
        die("cannot read %s: %s" % (CONFIG, exc))
    rules = document.get("rules") or {}
    return {name for name, enabled in rules.items() if enabled}


def swift_format_available():
    if shutil.which("swift") is None:
        return False
    proc = subprocess.run(["swift", "format", "--version"], stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL)
    return proc.returncode == 0


def run_lint(paths, rules, changed):
    proc = subprocess.run(
        ["swift", "format", "lint", "--configuration", CONFIG,
         "--no-color-diagnostics", *paths],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        encoding="utf-8", errors="replace")
    text = proc.stdout + proc.stderr
    seen = set()
    parsed_any = False
    for line in text.splitlines():
        m = DIAG.match(line)
        if m:
            path = os.path.normpath(m.group(1))
            number = int(m.group(2))
            rule = m.group(4)
            message = m.group(5)
            parsed_any = True
            if path not in changed or number not in changed[path] or rule not in rules:
                continue
            finding = (path, number, rule, message)
            if finding in seen:
                continue
            seen.add(finding)
            FAILS.append("%s:%d: swift-format [%s] %s" % (path, number, rule, message))
            continue
        m = ERROR.match(line)
        if m:
            parsed_any = True
            FAILS.append("%s:%d: swift-format parse error: %s"
                         % (os.path.normpath(m.group(1)), int(m.group(2)), m.group(4)))
    if proc.returncode != 0 and not parsed_any:
        FAILS.append("swift-format failed: %s" % text.strip())
    return bool(seen)


def run_fix(paths):
    proc = subprocess.run(
        ["swift", "format", "format", "--in-place", "--configuration", CONFIG, *paths],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        encoding="utf-8", errors="replace")
    if proc.returncode != 0:
        die("swift format format failed:\n" + (proc.stderr or proc.stdout).strip())


def run_ktlint(paths, changed):
    proc = subprocess.run(["ktlint", *paths], stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, encoding="utf-8", errors="replace")
    text = proc.stdout + proc.stderr
    for line in text.splitlines():
        m = re.match(r"^(.*?):(\d+):(\d+): (.*)$", line)
        if not m:
            continue
        path = os.path.normpath(m.group(1))
        number = int(m.group(2))
        if path not in changed or number not in changed[path]:
            continue
        FAILS.append("%s:%d: ktlint %s" % (path, number, m.group(4)))
    if proc.returncode != 0 and not FAILS:
        die("ktlint failed:\n" + text.strip())


def main():
    parser = argparse.ArgumentParser(prog="check-format.sh")
    parser.add_argument("--base", default="main", help="ref to compare against (default main)")
    parser.add_argument("--fix", action="store_true",
                        help="format the changed Swift files in place")
    parser.add_argument("--require-swift-format", action="store_true",
                        help="fail when `swift format` is not installed")
    args = parser.parse_args()

    rc, _ = git("rev-parse", "--verify", "--quiet", args.base + "^{commit}")
    if rc:
        die("base '%s' not found; pass --base REF" % args.base)
    if not os.path.isfile(CONFIG):
        die("%s is missing at the repository root" % CONFIG)

    have_swift_format = swift_format_available()
    if not have_swift_format:
        notice = ("SKIP: `swift format` not found (Apple Swift 6 toolchain); "
                  "Swift formatting and AST linting not run")
        if args.require_swift_format:
            print(notice)
            FAILS.append("swift format is required but was not found")
        else:
            print(notice)

    changed = added_lines(args.base)
    swift_paths = sorted(p for p in changed if p.endswith(".swift"))
    kotlin_paths = sorted(p for p in changed if p.endswith((".kt", ".kts")))

    if have_swift_format and swift_paths:
        if args.fix:
            run_fix(swift_paths)
            changed = added_lines(args.base)
            swift_paths = sorted(p for p in changed if p.endswith(".swift"))
        if swift_paths:
            run_lint(swift_paths, lint_rules(), changed)

    if kotlin_paths:
        if shutil.which("ktlint") is None:
            print("ktlint not installed; skipped (no third-party dependency added "
                  "without maintainer approval)")
        else:
            run_ktlint(kotlin_paths, changed)

    for line in FAILS:
        print(line)
    if FAILS:
        print("check-format: FAIL (base %s): %d finding%s" % (
            args.base, len(FAILS), "" if len(FAILS) == 1 else "s"))
        return 1
    print("check-format: PASS (base %s, %d Swift file%s, %d Kotlin file%s)" % (
        args.base, len(swift_paths), "" if len(swift_paths) == 1 else "s",
        len(kotlin_paths), "" if len(kotlin_paths) == 1 else "s"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
