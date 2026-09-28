#!/usr/bin/env bash
#
# Fetches Debian's current archive keyring into dist/keyring.
#
# A host distribution ships the keyring that was current when it was released,
# so bootstrapping a newer Debian than the host knows about fails to verify:
# Ubuntu 24.04 carries 2023.4, whose newest keys are bookworm's, and trixie is
# signed with keys it has never seen.
#
# This needs no root — the .deb is unpacked into the working tree rather than
# installed — so it also works in CI.
#
# Bootstrapping trust has to start somewhere. That somewhere is HTTPS to the
# official mirror, which is the same basis debootstrap users rely on. The key
# fingerprints are printed so they can be compared against the published list at
# https://ftp-master.debian.org/keys.html before anything is built with them.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

VERSION="2025.1"
BASE="https://deb.debian.org/debian/pool/main/d/debian-archive-keyring"
OUT_DIR="$REPO_ROOT/dist/keyring"

usage() {
    cat <<'EOF'
Usage: fetch-keyring.sh [options]

  --version <v>   debian-archive-keyring version (default: 2025.1)
  --out <dir>     where to unpack it (default: dist/keyring)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

DEB="debian-archive-keyring_${VERSION}_all.deb"
URL="$BASE/$DEB"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo ":: fetching $URL"
if ! curl -fsSL "$URL" -o "$TMP/$DEB"; then
    echo "error: download failed" >&2
    echo "  check the current version at $BASE/" >&2
    exit 1
fi

echo ":: sha256 $(sha256sum "$TMP/$DEB" | cut -d' ' -f1)"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
dpkg-deb -x "$TMP/$DEB" "$OUT_DIR"

KEYRING="$OUT_DIR/usr/share/keyrings/debian-archive-keyring.gpg"
if [[ ! -f "$KEYRING" ]]; then
    echo "error: no keyring at $KEYRING after unpacking" >&2
    exit 1
fi

echo
echo ":: keys in $(basename "$KEYRING")"
gpg --no-default-keyring --keyring "$KEYRING" --list-keys --with-colons 2>/dev/null \
    | awk -F: '/^pub/{id=$5} /^uid/{printf "     %s  %s\n", id, $10}'

echo
echo ":: $KEYRING"
echo ":: build-rootfs.sh picks this up automatically; compare the fingerprints"
echo "   against https://ftp-master.debian.org/keys.html before relying on it."
