#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCH="${1:-arm64}"
OUTPUT_DIR="${2:-$SCRIPT_DIR/out}"

die() {
    echo "build-deb.sh: $*" >&2
    exit 1
}

# The deb version is <base>+g<sha8>[.dirty]: the hand-bumped semver from
# pyproject.toml plus the commit that was built, so two commits can never
# share a version. Only HEAD is used because the image build checks this repo
# out with depth 2, where tags and commit counts are not available.
BASE_VERSION=$(grep '^version' "$SCRIPT_DIR/pyproject.toml" | head -1 | sed 's/.*"\(.*\)".*/\1/' || true)
[[ "$BASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "pyproject.toml version '${BASE_VERSION}' is not a plain x.y.z version"

# Git variables inherited from a hook or "git rebase --exec" of another
# repository would make every git call below answer for that repository.
while IFS= read -r git_var; do
    unset "$git_var"
done < <(git rev-parse --local-env-vars)

# An empty prefix means SCRIPT_DIR is the top of its own repository. Without
# this, a copy without .git placed inside another checkout would silently pick
# up the commit of the enclosing repository.
GIT_PREFIX=$(git -C "$SCRIPT_DIR" rev-parse --show-prefix 2>/dev/null) \
    || die "$SCRIPT_DIR is not a git checkout, cannot compute the version"
[ -z "$GIT_PREFIX" ] \
    || die "$SCRIPT_DIR is not the top of its own git checkout, cannot compute the version"

GIT_HEAD=$(git -C "$SCRIPT_DIR" rev-parse HEAD) \
    || die "cannot resolve HEAD in $SCRIPT_DIR"
GIT_SHA8=$(printf '%s' "$GIT_HEAD" | cut -c1-8)
[[ "$GIT_SHA8" =~ ^[0-9a-f]{8}$ ]] \
    || die "unexpected commit hash '${GIT_HEAD}'"

VERSION="${BASE_VERSION}+g${GIT_SHA8}"

# Only tracked files count: the image build drops an untracked
# repository-info.txt into the checkout. A log_redactor submodule that is not
# at the pinned commit, or has modified tracked files, counts as dirty too.
DIFF_STATUS=0
git -C "$SCRIPT_DIR" diff --quiet --ignore-submodules=untracked HEAD -- || DIFF_STATUS=$?
case "$DIFF_STATUS" in
    0) ;;
    1) VERSION="${VERSION}.dirty" ;;
    *) die "git diff failed in $SCRIPT_DIR (exit ${DIFF_STATUS})" ;;
esac

echo "Building meticulous-watcher ${VERSION} for ${ARCH}"

docker build \
    -f "$SCRIPT_DIR/Dockerfile.deb" \
    --platform "linux/$ARCH" \
    --build-arg VERSION="$VERSION" \
    --build-arg ARCH="$ARCH" \
    --output "type=local,dest=$OUTPUT_DIR" \
    "$SCRIPT_DIR"

DEB="$OUTPUT_DIR/meticulous-watcher_${VERSION}_${ARCH}.deb"
[ -f "$DEB" ] || die "the build did not produce $DEB"

# The file name changes with every commit, and the image build installs the
# newest meticulous-watcher_*_<arch>.deb by mtime, which a cached Docker layer
# can make older than a deb left behind by an earlier build.
for stale in "$OUTPUT_DIR"/meticulous-watcher_*_"${ARCH}".deb; do
    [ "$stale" = "$DEB" ] || rm -f -- "$stale"
done

echo "Built: $DEB"
