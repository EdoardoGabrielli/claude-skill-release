#!/bin/bash
# with_public_ci.sh — flip GitHub repo to public, run a command, flip back.
#
# Usage:
#   ./with_public_ci.sh <owner/repo> <command...>
#
# Example:
#   ./with_public_ci.sh EdoardoGabrielli/scripta-magtool ./scripts/bump_version.sh 1.0.27
#
# Behaviour:
#   - Records original visibility, flips public.
#   - Runs the wrapped command (which typically pushes a tag → triggers CI).
#   - ALWAYS restores the original visibility on exit (trap on EXIT/INT/TERM),
#     even if the wrapped command fails or the user hits Ctrl-C.
#
# This script intentionally does NOT poll CI — that's the orchestrator's job.
# Its single responsibility: never leave the repo public by accident.

set -e

REPO="${1:?owner/repo required}"
shift

# Capture starting visibility so we restore exactly (don't assume 'private').
ORIG_VIS=$(gh repo view "$REPO" --json visibility -q .visibility)
echo "[with_public_ci] repo=$REPO original_visibility=$ORIG_VIS"

restore() {
    local code=$?
    if [ "$ORIG_VIS" != "PUBLIC" ]; then
        echo "[with_public_ci] restoring visibility -> ${ORIG_VIS,,}"
        gh api -X PATCH "repos/$REPO" \
            -f "visibility=${ORIG_VIS,,}" \
            >/dev/null
        echo "[with_public_ci] visibility restored to ${ORIG_VIS,,}"
    else
        echo "[with_public_ci] repo was already public; leaving as-is"
    fi
    exit $code
}
trap restore EXIT INT TERM

if [ "$ORIG_VIS" != "PUBLIC" ]; then
    echo "[with_public_ci] flipping repo to public"
    gh api -X PATCH "repos/$REPO" \
        -f "visibility=public" \
        >/dev/null
    # GitHub needs a few seconds to propagate the visibility change
    # across its infrastructure. Without this delay, CI runners that
    # start immediately after a push may fail to checkout because the
    # repo isn't yet reachable as public.
    echo "[with_public_ci] waiting 10s for visibility propagation..."
    sleep 10
fi

echo "[with_public_ci] running: $*"
"$@"
