#!/usr/bin/env bash
#
# Builds a Conchix rootfs with mmdebstrap.
#
# Produces a tarball, not a bootable disk. That split is deliberate: the rootfs
# can be built unprivileged and boot-tested directly by QEMU with -kernel, which
# is enough to prove the session model works. Turning it into a partitioned disk
# with a bootloader is a separate step that needs root and loop devices.
#
#   ./scripts/build-rootfs.sh --conch-deb dist/conch_0.1.0_amd64.deb
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SUITE="trixie"
ARCH="amd64"
MIRROR="http://deb.debian.org/debian"
SECURITY_MIRROR="http://security.debian.org/debian-security"
CONCH_DEB=""
OUT="$REPO_ROOT/dist/conchix-rootfs.tar"
CONCH_USER="conch"
CONCH_TTY="tty1"

usage() {
    cat <<'EOF'
Usage: build-rootfs.sh --conch-deb <path> [options]

  --conch-deb <path>   conch .deb to install (required; see packaging/build-deb.sh)
  --suite <name>       Debian suite (default: trixie)
  --arch <arch>        Debian architecture (default: amd64)
  --user <name>        account Conch runs as (default: conch)
  --tty <ttyN>         tty kmscon takes over (default: tty1)
  --out <path>         output tarball (default: dist/conchix-rootfs.tar)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --conch-deb) CONCH_DEB="$2"; shift 2 ;;
        --suite) SUITE="$2"; shift 2 ;;
        --arch) ARCH="$2"; shift 2 ;;
        --user) CONCH_USER="$2"; shift 2 ;;
        --tty) CONCH_TTY="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ -z "$CONCH_DEB" ]]; then
    echo "error: --conch-deb is required" >&2
    usage
    exit 1
fi

if [[ ! -f "$CONCH_DEB" ]]; then
    echo "error: $CONCH_DEB not found" >&2
    exit 1
fi

if ! command -v mmdebstrap >/dev/null 2>&1; then
    echo "error: mmdebstrap not installed (apt-get install mmdebstrap)" >&2
    exit 1
fi

CONCH_DEB="$(cd "$(dirname "$CONCH_DEB")" && pwd)/$(basename "$CONCH_DEB")"
mkdir -p "$(dirname "$OUT")"

# Packages, minus comments and blanks.
PACKAGES="$(grep -vE '^\s*(#|$)' "$REPO_ROOT/image/packages.list" | tr '\n' ',' | sed 's/,$//')"

echo ":: suite=$SUITE arch=$ARCH user=$CONCH_USER tty=$CONCH_TTY"
echo ":: conch=$(basename "$CONCH_DEB")"

# kmscon is not in trixie proper — only in trixie-backports — so the backports
# source is added and kmscon is pulled from it explicitly with -t. Backports
# carry a low pin by default, so nothing else is dragged forward.
mmdebstrap \
    --arch="$ARCH" \
    --variant=important \
    --include="$PACKAGES" \
    --components=main \
    --customize-hook='copy-in '"$CONCH_DEB"' /tmp' \
    --customize-hook='chroot "$1" apt-get update' \
    --customize-hook='chroot "$1" apt-get install -y -t '"$SUITE"'-backports kmscon' \
    --customize-hook='chroot "$1" sh -c "apt-get install -y /tmp/$(basename '"$CONCH_DEB"')"' \
    --customize-hook='copy-in '"$REPO_ROOT"'/config/kmscon/kmscon.conf /etc/kmscon' \
    --customize-hook='copy-in '"$REPO_ROOT"'/config/branding/os-release /etc' \
    --customize-hook='copy-in '"$REPO_ROOT"'/config/branding/issue /etc' \
    --customize-hook='CONCH_USER='"$CONCH_USER"' CONCH_TTY='"$CONCH_TTY"' '"$REPO_ROOT"'/config/hooks/customize.sh "$1"' \
    "$SUITE" \
    "$OUT" \
    "deb $MIRROR $SUITE main" \
    "deb $MIRROR $SUITE-updates main" \
    "deb $MIRROR $SUITE-backports main" \
    "deb $SECURITY_MIRROR $SUITE-security main"

echo
echo ":: built $OUT ($(du -h "$OUT" | cut -f1))"
echo ":: boot it with ./scripts/boot-test.sh --rootfs $OUT"
