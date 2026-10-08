#!/usr/bin/env bash
#
# Fetches Conchix's kmscon packages into dist/kmscon, for build-rootfs.sh.
#
# Conchix runs a fork of kmscon (github.com/tomlm/kmscon) rather than the
# trixie-backports package, for OSC 22 mouse pointer shapes: Conch changes the
# pointer to a hand over links, an I-beam over text and resize arrows on window
# edges. The fork's "Conchix packages" workflow publishes kmscon and the libtsm
# it needs as release assets; this downloads the pair for one architecture.
#
# Needs no root, and no gh: the GitHub API is read with curl.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REPO="tomlm/kmscon"
ARCH="amd64"
TAG=""
OUT_DIR="$REPO_ROOT/dist/kmscon"

usage() {
    cat <<'EOF'
Usage: fetch-kmscon.sh [options]

  --arch <arch>   Debian architecture (default: amd64)
  --tag <tag>     release to fetch (default: the latest release)
  --repo <owner/name>  repository with the releases (default: tomlm/kmscon)
  --out <dir>     where to put the .debs (default: dist/kmscon)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch) ARCH="$2"; shift 2 ;;
        --tag) TAG="$2"; shift 2 ;;
        --repo) REPO="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ -n "$TAG" ]]; then
    API="https://api.github.com/repos/$REPO/releases/tags/$TAG"
else
    API="https://api.github.com/repos/$REPO/releases/latest"
fi

AUTH=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

RELEASE="$(curl -fsSL ${AUTH[@]+"${AUTH[@]}"} -H "Accept: application/vnd.github+json" "$API")"
URLS="$(printf '%s\n' "$RELEASE" |
    sed -n 's/.*"browser_download_url": *"\([^"]*\)".*/\1/p' |
    grep -E "/(kmscon|libtsm4)_[^/]*_${ARCH}\.deb$" || true)"

if [[ "$(printf '%s\n' "$URLS" | grep -c .)" -ne 2 ]]; then
    echo "error: expected a kmscon and a libtsm4 .deb for $ARCH in ${TAG:-the latest release} of $REPO" >&2
    echo "  found: ${URLS:-nothing}" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR"/kmscon_*_"$ARCH".deb "$OUT_DIR"/libtsm4_*_"$ARCH".deb
for url in $URLS; do
    # The version's "+" arrives URL-encoded. apt reads the version from the
    # package, not the file name, so this is only for whoever lists the directory.
    name="$(basename "$url" | sed 's/%2B/+/g')"
    echo ":: $name"
    curl -fsSL -o "$OUT_DIR/$name" "$url"
done

echo ":: kmscon packages for $ARCH in $OUT_DIR"
