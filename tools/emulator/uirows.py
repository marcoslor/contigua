#!/usr/bin/env python3
"""The paired-Mac rows in a uiautomator dump, read by screen position.

The rig greps for "In touch" anywhere in the dump, which is exactly what
fails when the live Mac's row sits below the fold: uiautomator only dumps what
is drawn, so a row that is not on screen does not exist for the check. Reading
the rows in y order lets the section assert on the row nearest the top, which
is where a person looks first.

    uirows.py top <dump.xml>       # "<y>\t<status text>" of the topmost row
    uirows.py list <dump.xml>      # every row status, top to bottom
    uirows.py tap <dump.xml> <text>  # "x y" of the node with this text or description
    uirows.py --self-test          # the parser against inline dumps

Exit status is 0 when at least one row was found, 1 otherwise. Only the row's
status line is printed: never a Mac's name.
"""
import os
import re
import sys

# The page's own headline and the row's second line: "In touch", or the system's
# relative time ("5 minutes ago", "Yesterday", "Dec 3").
STATUS = re.compile(r"^(In touch|.* ago|Yesterday|[A-Z][a-z]{2} \d{1,2}(, \d{4})?|\d{1,2}/\d{1,2}/\d{4})$")
NODE = re.compile(r"<node\b[^>]*>")
BOUNDS = re.compile(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]")


def attr(tag, name):
    m = re.search(r'\b%s="([^"]*)"' % name, tag)
    return m.group(1) if m else ""


def rows(xml):
    """(y, x, status) for every drawn status line, top to bottom."""
    found = []
    for tag in NODE.findall(xml):
        text = attr(tag, "text")
        if not text or not STATUS.match(text):
            continue
        m = BOUNDS.search(attr(tag, "bounds"))
        if m:
            found.append((int(m.group(2)), int(m.group(1)), text))
    found.sort()
    return found


def centre(xml, want):
    """The middle of the first node whose text or description starts with want."""
    for tag in NODE.findall(xml):
        if attr(tag, "text").startswith(want) or attr(tag, "content-desc").startswith(want):
            m = BOUNDS.search(attr(tag, "bounds"))
            if m:
                a, b, c, d = map(int, m.groups())
                return (a + c) // 2, (b + d) // 2
    return None


DUMP = (
    '<hierarchy rotation="0"><node index="0" text="" bounds="[0,0][1080,2400]">'
    '<node text="Your Computers" bounds="[42,1651][285,1714]" />'
    '<node text="%(a)s" bounds="[189,%(ya)s][776,%(y1)s]" />'
    '<node text="%(b)s" bounds="[189,%(yb)s][776,%(y2)s]" />'
    '<node text="%(c)s" bounds="[189,%(yc)s][776,%(y3)s]" />'
    "</node></hierarchy>"
)


def self_test():
    stacked = DUMP % dict(
        a="In touch", ya=1772, y1=1835,
        b="Yesterday", yb=1964, y2=2027,
        c="21 hours ago", yc=2156, y3=2219,
    )
    got = rows(stacked)
    assert [r[2] for r in got] == [
        "In touch", "Yesterday", "21 hours ago",
    ], got
    assert got[0][0] == 1772, got

    # A dump where the live row was drawn below two stale ones must still be
    # read in y order, not in document order.
    shuffled = DUMP % dict(
        a="23 hours ago", ya=1772, y1=1835,
        b="Yesterday", yb=1964, y2=2027,
        c="In touch", yc=2156, y3=2219,
    )
    assert [r[2] for r in rows(shuffled)] == [
        "23 hours ago", "Yesterday", "In touch",
    ]
    assert centre(stacked, "Your Computers") == (163, 1682)
    assert centre(stacked, "Forget all") is None
    # A screen without the paired list has no rows, and that is not a crash.
    assert rows('<hierarchy><node text="Contigua" bounds="[0,0][10,10]" /></hierarchy>') == []
    print("SELF-TEST OK: uirows top-to-bottom status parsing")


def main(argv):
    if len(argv) == 2 and argv[1] == "--self-test":
        self_test()
        return 0
    if len(argv) == 4 and argv[1] == "tap":
        with open(argv[2], "r", encoding="utf-8", errors="replace") as fp:
            at = centre(fp.read(), argv[3])
        if at is None:
            return 1
        print("%d %d" % at)
        return 0
    if len(argv) != 3 or argv[1] not in ("top", "list"):
        print(__doc__.strip().splitlines()[0], file=sys.stderr)
        return 2
    path = argv[2]
    if not os.path.exists(path):
        print("uirows: no dump at %s" % path, file=sys.stderr)
        return 1
    with open(path, "r", encoding="utf-8", errors="replace") as fp:
        found = rows(fp.read())
    if not found:
        print("uirows: no paired-Mac row in the dump", file=sys.stderr)
        return 1
    for y, _x, text in found[:1] if argv[1] == "top" else found:
        print("%d\t%s" % (y, text))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
