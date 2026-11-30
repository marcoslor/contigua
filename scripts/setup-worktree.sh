#!/bin/bash
# Seed this checkout's macos/.build from a warm checkout with APFS clones, so a
# fresh worktree starts with the resolved dependency checkouts, repositories and
# module cache instead of fetching and unpacking them again.
#
# Swift Build records absolute paths in its task store, so a .build copied to
# another checkout is a dependency cache, not an incremental build: the first
# build there may still compile the package (the toolchain here has no
# content-addressed build cache with path prefix mapping). Nothing is ever
# rewritten inside the seed: SwiftPM revalidates it and rebuilds what differs.
#
#   scripts/setup-worktree.sh [--from <source-checkout>] [--dry-run] [--copy]
#
# The source defaults to the main worktree (`git worktree list --porcelain`).
# Only runs when this checkout has no macos/.build: an existing build is never
# touched. A clone is copy-on-write (no bytes) and is skipped, not copied, when
# the volume or platform cannot do it; --copy forces the slow byte copy.
set -euo pipefail

usage() {
    cat <<'EOF'
usage: scripts/setup-worktree.sh [--from <source-checkout>] [--dry-run] [--copy]

Seed macos/.build for this checkout from a warm checkout.

  --from <dir>  checkout whose macos/.build to clone
                (default: the main worktree)
  --dry-run     print what would happen; change nothing
  --copy        copy bytes when cloning is unavailable (slow, gigabytes)
  -h, --help    show this help
EOF
}

from=
dry_run=0
force_copy=0
while [ $# -gt 0 ]; do
    case "$1" in
        --from)
            [ $# -ge 2 ] || { echo "setup-worktree: --from needs a directory" >&2; usage >&2; exit 2; }
            from=$2
            shift 2
            ;;
        --from=*)
            from=${1#--from=}
            shift
            ;;
        --dry-run)
            dry_run=1
            shift
            ;;
        --copy)
            force_copy=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "setup-worktree: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ -n "$from" ] && [ ! -d "$from" ]; then
    echo "setup-worktree: source checkout is not a directory: $from" >&2
    exit 2
fi

script_dir=$(cd "$(dirname "$0")" && pwd)
target=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null) || {
    echo "setup-worktree: not in a git checkout" >&2
    exit 2
}

source_label="main worktree"
if [ -z "$from" ]; then
    from=$(git -C "$target" worktree list --porcelain \
        | sed -n 's/^worktree //p' | sed -n '1p')
    [ -n "$from" ] || {
        echo "setup-worktree: no main worktree found" >&2
        exit 2
    }
else
    source_label="configured checkout"
fi
from=$(cd "$from" && pwd)

src="$from/macos/.build"
dst="$target/macos/.build"

if [ ! -d "$target/macos" ]; then
    echo "setup-worktree: not a Contigua checkout (no macos/)" >&2
    exit 2
fi

# Already built (or previously seeded): leave it alone, always.
if [ -e "$dst" ]; then
    echo "setup-worktree: macos/.build already exists; left untouched"
    exit 0
fi

if [ ! -d "$src" ]; then
    echo "setup-worktree: $source_label has no macos/.build; nothing to seed"
    exit 0
fi

if [ "$dry_run" -eq 1 ]; then
    if [ "$force_copy" -eq 1 ]; then
        echo "setup-worktree: would copy macos/.build from the $source_label"
    else
        echo "setup-worktree: would clone macos/.build from the $source_label (copy-on-write)"
    fi
    exit 0
fi

tmp="$target/macos/.build.setup-tmp.$$"
cleanup() {
    if [ -n "${tmp:-}" ]; then
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

seeded=0
if [ "$force_copy" -eq 0 ] && [ "$(uname -s)" = "Darwin" ]; then
    # clonefile(2): same volume only, and only on a clone-capable filesystem
    # (APFS). A partial clone is discarded below.
    if cp -cR "$src" "$tmp" 2>/dev/null; then
        seeded=1
    else
        rm -rf "$tmp"
    fi
elif [ "$force_copy" -eq 0 ]; then
    echo "setup-worktree: copy-on-write clones need macOS/APFS; skipped (pass --copy to copy)"
    exit 0
fi

if [ "$seeded" -eq 0 ]; then
    if [ "$force_copy" -eq 1 ]; then
        echo "setup-worktree: cloning unavailable; copying macos/.build (slow)"
        cp -R "$src" "$tmp"
    else
        rm -rf "$tmp"
        echo "setup-worktree: volume cannot clone (not APFS); skipped (pass --copy to copy)"
        exit 0
    fi
fi

if [ ! -d "$tmp" ]; then
    echo "setup-worktree: seed produced no macos/.build; nothing changed" >&2
    exit 1
fi

mv "$tmp" "$dst"
tmp=
echo "setup-worktree: seeded macos/.build from the $source_label"
