#!/usr/bin/env python3
"""Doc gardener: links, design status banners and spec gap counts.

Python 3.9+ standard library only. Run from anywhere:

    python3 scripts/check-docs.py
    python3 scripts/check-docs.py --fail-on-clarifications

It checks:
  * every relative Markdown link in AGENTS.md, README.md, docs/*.md,
    docs/specs/*.md and docs/design/*.md resolves to an existing file
    (external URLs and #fragments are ignored);
  * every docs/design/*.md has a `> **Status:` banner directly below its
    `# Title`, and no non-archived design doc claims "no code was written";
  * reports [NEEDS CLARIFICATION] and untested counts across docs/specs/*.md
    (informational unless --fail-on-clarifications is passed).
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import List, Tuple

LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\n]+)\)")
INLINE_CODE_RE = re.compile(r"`[^`\n]*`")
EXTERNAL_PREFIXES = ("http://", "https://", "mailto:", "tel:", "ftp://")
STATUS_PREFIX = "> **Status:"
ARCHIVED_MARK = "archived"
UNWRITTEN_CLAIM = "no code was written"


def doc_files(root: Path) -> List[Path]:
    """The Markdown files the gardener owns."""
    files = [root / "AGENTS.md", root / "README.md"]
    files += sorted((root / "docs").glob("*.md"))
    files += sorted((root / "docs" / "specs").glob("*.md"))
    files += sorted((root / "docs" / "design").glob("*.md"))
    return [path for path in files if path.is_file()]


def link_path(raw: str) -> str:
    """The target of a Markdown link, without an optional title or fragment."""
    target = raw.strip()
    if target.startswith("<") and ">" in target:
        target = target[1 : target.index(">")]
    else:
        target = target.split()[0] if target.split() else ""
    return target.split("#", 1)[0]


def iter_links(path: Path):
    """Yield (line_number, target) for real links, skipping fenced/inline code."""
    in_fence = False
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.lstrip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        visible = INLINE_CODE_RE.sub("", line)
        for match in LINK_RE.finditer(visible):
            target = link_path(match.group(1))
            if target:
                yield number, target


def check_links(root: Path) -> List[str]:
    """Every relative Markdown link must point at an existing path."""
    errors: List[str] = []
    for path in doc_files(root):
        for line, target in iter_links(path):
            if target.startswith("#") or target.startswith(EXTERNAL_PREFIXES):
                continue
            if target.startswith("/"):
                resolved = root / target.lstrip("/")
            else:
                resolved = path.parent / target
            if not resolved.exists():
                errors.append(
                    "{}:{}: link target does not exist: {}".format(
                        path.relative_to(root), line, target
                    )
                )
    return errors


def status_of(design: Path) -> Tuple[bool, str]:
    """Return (has_a_status_banner, status_text)."""
    lines = [line for line in design.read_text(encoding="utf-8").splitlines() if line.strip()]
    if len(lines) < 2 or not lines[0].startswith("# "):
        return False, ""
    if not lines[1].startswith(STATUS_PREFIX):
        return False, ""
    return True, lines[1]


def check_design_status(root: Path) -> List[str]:
    """Banners are mandatory; only archived docs may keep the old proposal claim."""
    errors: List[str] = []
    for design in sorted((root / "docs" / "design").glob("*.md")):
        has_banner, status = status_of(design)
        name = design.relative_to(root)
        if not has_banner:
            errors.append("{}: missing a '> **Status:' banner below the title".format(name))
            continue
        if ARCHIVED_MARK not in status.lower():
            body = design.read_text(encoding="utf-8").lower()
            if UNWRITTEN_CLAIM in body:
                errors.append(
                    "{}: non-archived design still claims 'no code was written'".format(name)
                )
    return errors


SPEC_META_DOCS = {"README.md", "CONVENTIONS.md", "TEMPLATE.md"}


def spec_counts(root: Path) -> Tuple[int, int, int]:
    """(surface spec files, [NEEDS CLARIFICATION] occurrences, untested occurrences)."""
    specs = [
        p for p in sorted((root / "docs" / "specs").glob("*.md"))
        if p.name not in SPEC_META_DOCS
    ]
    clarifications = 0
    untested = 0
    for spec in specs:
        text = spec.read_text(encoding="utf-8")
        clarifications += text.count("[NEEDS CLARIFICATION]")
        untested += len(re.findall(r"\buntested\b", text, re.IGNORECASE))
    return len(specs), clarifications, untested


def run(root: Path, fail_on_clarifications: bool) -> int:
    link_errors = check_links(root)
    status_errors = check_design_status(root)
    spec_total, clarifications, untested = spec_counts(root)
    designs = len(list((root / "docs" / "design").glob("*.md")))
    banners = designs - sum(
        1 for error in status_errors if "missing a '> **Status:'" in error
    )

    print("docs: {} design docs, {} specs".format(designs, spec_total))
    print("links: {} broken".format(len(link_errors)))
    print("design status: {}/{} banners, {} other status errors".format(
        banners, designs, len(status_errors) - (designs - banners)
    ))
    print("specs: {} [NEEDS CLARIFICATION], {} untested".format(
        clarifications, untested
    ))

    for error in link_errors + status_errors:
        print("FAIL: " + error)

    failed = bool(link_errors or status_errors)
    if fail_on_clarifications and clarifications:
        print("FAIL: {} [NEEDS CLARIFICATION] (--fail-on-clarifications)".format(clarifications))
        failed = True

    print("PASS" if not failed else "FAIL")
    return 1 if failed else 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Check Contigua's docs.")
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="repository root (default: the script's parent directory)",
    )
    parser.add_argument(
        "--fail-on-clarifications",
        action="store_true",
        help="exit non-zero when a spec carries [NEEDS CLARIFICATION]",
    )
    args = parser.parse_args(argv)
    return run(args.root.resolve(), args.fail_on_clarifications)


if __name__ == "__main__":
    sys.exit(main())
