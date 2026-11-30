#!/usr/bin/env python3
"""Supply-chain pins: mise.toml's tool versions and every workflow `uses:`.

Proves issue #314 part B: the non-Xcode dev tools are pinned in one file, and
every GitHub Action runs from a 40-hex commit SHA (not a movable tag), with the
tag in a comment so Dependabot and a reviewer can read the version at a glance.

Python 3.9 standard library only (docs/CONTRIBUTING.md): tomllib where it
exists, a small TOML subset parser otherwise.
"""

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MISE = os.path.join(ROOT, "mise.toml")
WORKFLOWS = os.path.join(ROOT, ".github", "workflows")
DEPENDABOT = os.path.join(ROOT, ".github", "dependabot.yml")

REQUIRED_TOOLS = ("java", "python", "just", "gitleaks")
# owner/repo[/sub/path]@<40 lowercase hex>, e.g. actions/checkout@<sha>.
SHA_PIN = re.compile(r"^[A-Za-z0-9_.\-]+/[A-Za-z0-9_.\-]+(?:/[A-Za-z0-9_.\-]+)*@[0-9a-f]{40}$")
TAG_COMMENT = re.compile(r"^v?[0-9][0-9A-Za-z.\-]*$")
USES_LINE = re.compile(r"^[ \t]*(?:-[ \t]*)?uses:[ \t]*(\S.*?)[ \t]*$")
JUST_VERSION = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
GITLEAKS_ENV = re.compile(r"^[ \t]*GITLEAKS_VERSION:[ \t]*['\"]?([0-9][0-9.]*)['\"]?[ \t]*$", re.MULTILINE)

FAILED = []


def check(name, actual, expected):
    if actual != expected:
        FAILED.append(name)
        print("SUPPLY-CHAIN FAIL: %s: expected %r, got %r" % (name, expected, actual))
    else:
        print("SUPPLY-CHAIN PASS: %s" % name)


def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def uncomment(line):
    """Drop a TOML `#` comment, keeping `#` inside a quoted string."""
    out = []
    quoted = False
    for char in line:
        if char == '"':
            quoted = not quoted
        elif char == "#" and not quoted:
            break
        out.append(char)
    return "".join(out)


def parse_toml_subset(text):
    """Tables and `key = "string"` pairs: what mise.toml uses, and no more."""
    data = {}
    table = data
    for number, raw in enumerate(text.splitlines(), 1):
        line = uncomment(raw).strip()
        if not line:
            continue
        if line.startswith("[") and line.endswith("]"):
            table = data.setdefault(line[1:-1].strip(), {})
            continue
        key, sep, value = line.partition("=")
        if not sep:
            raise ValueError("line %d is not `key = value`" % number)
        key, value = key.strip(), value.strip()
        if value.startswith('"') and value.endswith('"') and len(value) >= 2:
            table[key] = value[1:-1]
        else:
            raise ValueError("line %d is not a quoted string" % number)
    return data


def load_mise():
    text = read(MISE)
    try:
        import tomllib  # Python 3.11+
    except ImportError:
        return parse_toml_subset(text)
    return tomllib.loads(text)


def workflow_files():
    names = sorted(n for n in os.listdir(WORKFLOWS) if n.endswith((".yml", ".yaml")))
    return [os.path.join(WORKFLOWS, n) for n in names]


def action_refs(path):
    """(line number, ref, tag comment or '') for every `uses:` in one workflow."""
    refs = []
    for number, raw in enumerate(read(path).splitlines(), 1):
        match = USES_LINE.match(raw.rstrip("\n"))
        if not match:
            continue
        value, _, comment = match.group(1).partition("#")
        refs.append((number, value.strip(), comment.strip()))
    return refs


def check_mise():
    try:
        config = load_mise()
    except (OSError, ValueError) as error:
        check("mise.toml parses", str(error), "")
        return
    check("mise.toml parses", True, True)

    tools = config.get("tools", {})
    for name in REQUIRED_TOOLS:
        check("mise.toml pins %s" % name, bool(tools.get(name)), True)

    check("mise.toml pins the CI JDK (temurin-17)",
          str(tools.get("java", "")).startswith("temurin-17"), True)
    check("mise.toml pins Python 3.12",
          str(tools.get("python", "")).startswith("3.12"), True)
    check("mise.toml pins an exact just version",
          bool(JUST_VERSION.match(str(tools.get("just", "")))), True)

    ci = os.path.join(WORKFLOWS, "ci.yml")
    versions = GITLEAKS_ENV.findall(read(ci)) if os.path.exists(ci) else []
    check("ci.yml names a GITLEAKS_VERSION", len(versions), 1)
    if versions:
        check("mise.toml pins the gitleaks version CI scans with",
              str(tools.get("gitleaks", "")), versions[0])


def check_dependabot():
    if not os.path.exists(DEPENDABOT):
        check("dependabot.yml exists", False, True)
        return
    check("dependabot.yml exists", True, True)
    text = read(DEPENDABOT)
    check("dependabot.yml watches github-actions",
          bool(re.search(r"package-ecosystem:\s*github-actions\b", text)), True)
    check("dependabot.yml has a schedule interval",
          bool(re.search(r"interval:\s*(?:daily|weekly|monthly)\b", text)), True)


def check_workflows():
    paths = workflow_files()
    check("workflows exist", bool(paths), True)

    pinned = 0
    for path in paths:
        name = os.path.basename(path)
        refs = action_refs(path)
        check("%s has actions to pin" % name, bool(refs), True)
        for number, ref, comment in refs:
            where = "%s:%d" % (name, number)
            if ref.startswith("./"):
                continue  # a local action in this repository
            check("%s pins a 40-hex commit SHA" % where, bool(SHA_PIN.match(ref)), True)
            check("%s names the tag in a comment" % where,
                  bool(TAG_COMMENT.match(comment)), True)
            pinned += 1

    check("every workflow file has a pinned action", pinned >= len(paths), True)
    print("SUPPLY-CHAIN: %d pinned actions in %d workflows" % (pinned, len(paths)))


def main():
    for path in (MISE, WORKFLOWS):
        if not os.path.exists(path):
            check("required path exists: %s" % os.path.relpath(path, ROOT), False, True)
            print("SUPPLY-CHAIN FAILED: %d" % len(FAILED))
            return 1
    check_dependabot()
    check_mise()
    check_workflows()
    if FAILED:
        print("SUPPLY-CHAIN FAILED: %d" % len(FAILED))
        return 1
    print("SUPPLY-CHAIN PASS: all")
    return 0


if __name__ == "__main__":
    sys.exit(main())
