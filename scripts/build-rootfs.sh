#!/usr/bin/env bash
#
# Builds a Conchix root filesystem with mmdebstrap.
#
# Emits a filesystem image directly. mmdebstrap can do that itself, which avoids
# libguestfs: virt-make-fs builds an appliance from the host's kernel, and a
# host without one in /boot — WSL, most containers — cannot run it.
#
# Which filesystems are on offer depends on the mmdebstrap version: 1.4.3, which
# Ubuntu 24.04 ships, does ext2 but not ext4. The supported list is read back
# from mmdebstrap rather than assumed.
#
# The result is a bare filesystem, not a partitioned disk. QEMU boots the kernel
# out of it directly, which is enough to test the session model long before
# bootloaders and partition tables are worth dealing with.
#
#   ./scripts/fetch-kmscon.sh
#   ./scripts/build-rootfs.sh --conch-deb dist/conch_0.1.0_amd64.deb
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SUITE="trixie"
ARCH="amd64"
MIRROR="http://deb.debian.org/debian"
SECURITY_MIRROR="http://security.debian.org/debian-security"
CONCH_DEB=""
KMSCON_DIR="$REPO_ROOT/dist/kmscon"
STOCK_KMSCON=""
OUT=""
BOOT_DIR="$REPO_ROOT/dist/boot"
SIZE="8G"
CONCH_TTY="tty1"
FORMAT=""
KEYRING=""
BOOT_DIR_SET=""

usage() {
    cat <<'EOF'
Usage: build-rootfs.sh --conch-deb <path> [options]

  --conch-deb <path>   conch .deb to install (required; see packaging/build-deb.sh)
  --kmscon-dir <dir>   where the kmscon and libtsm4 .debs are (default: dist/kmscon;
                       see scripts/fetch-kmscon.sh)
  --stock-kmscon       install trixie-backports' kmscon instead, without OSC 22
                       pointer shapes
  --suite <name>       Debian suite (default: trixie)
  --arch <arch>        Debian architecture (default: amd64)
  --tty <ttyN>         tty kmscon takes over (default: tty1)
  --size <size>        grow the filesystem to this size (default: 8G)
  --format <fmt>       ext4, ext2 or tar; default is the best this mmdebstrap has
  --keyring <path>     archive keyring, if the host's predates the suite
  --boot-dir <dir>     where to put kernel/initrd (default: beside the image)
  --out <path>         output image (default: dist/conchix.<format>)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --conch-deb) CONCH_DEB="$2"; shift 2 ;;
        --kmscon-dir) KMSCON_DIR="$2"; shift 2 ;;
        --stock-kmscon) STOCK_KMSCON=1; shift ;;
        --suite) SUITE="$2"; shift 2 ;;
        --arch) ARCH="$2"; shift 2 ;;
        --tty) CONCH_TTY="$2"; shift 2 ;;
        --size) SIZE="$2"; shift 2 ;;
        --format) FORMAT="$2"; shift 2 ;;
        --keyring) KEYRING="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --boot-dir) BOOT_DIR="$2"; BOOT_DIR_SET=1; shift 2 ;;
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

# Conchix's kmscon is a fork (github.com/tomlm/kmscon) that draws the mouse
# pointer shapes Conch asks for with OSC 22. It needs libtsm 4.8, newer than
# trixie-backports has, so the fork's release ships both, built for trixie.
KMSCON_DEBS=()
if [[ -z "$STOCK_KMSCON" ]]; then
    shopt -s nullglob
    KMSCON_DEBS=("$KMSCON_DIR"/kmscon_*_"$ARCH".deb "$KMSCON_DIR"/libtsm4_*_"$ARCH".deb)
    shopt -u nullglob
    if [[ ${#KMSCON_DEBS[@]} -ne 2 ]]; then
        echo "error: need one kmscon and one libtsm4 .deb for $ARCH in $KMSCON_DIR" >&2
        echo "  run ./scripts/fetch-kmscon.sh --arch $ARCH, or pass --stock-kmscon" >&2
        exit 1
    fi
fi

if ! command -v mmdebstrap >/dev/null 2>&1; then
    echo "error: mmdebstrap not installed (apt-get install mmdebstrap)" >&2
    exit 1
fi

# An invalid format makes mmdebstrap print the list it accepts and exit before
# doing any work, which is the only place that list is available.
# The probe deliberately fails, so its status must not reach set -e.
SUPPORTED_FORMATS="$(mmdebstrap --format=__probe__ 2>&1 | sed -n 's/^E: invalid format\. Choose from //p' | tr -d ' ' || true)"
if [[ -z "$SUPPORTED_FORMATS" ]]; then
    SUPPORTED_FORMATS="tar,ext2"
fi

format_supported() {
    case ",${SUPPORTED_FORMATS}," in
        *",$1,"*) return 0 ;;
        *) return 1 ;;
    esac
}

if [[ -z "$FORMAT" ]]; then
    # ext4 where it exists, ext2 otherwise. For a boot test the difference is
    # journalling, which nothing here depends on.
    if format_supported ext4; then FORMAT="ext4"; else FORMAT="ext2"; fi
fi

if ! format_supported "$FORMAT"; then
    echo "error: this mmdebstrap ($(mmdebstrap --version 2>/dev/null | head -1)) does not support --format=$FORMAT" >&2
    echo "  it accepts: ${SUPPORTED_FORMATS//,/, }" >&2
    exit 1
fi

if [[ -z "$OUT" ]]; then
    # CONCHIX_BUILD_DIR lets a machine with no room on the repo's drive say so once,
    # in the environment, rather than passing --out to every build. boot-test.sh
    # looks there first for the same reason.
    if [[ -n "${CONCHIX_BUILD_DIR:-}" ]]; then
        mkdir -p "$CONCHIX_BUILD_DIR"
        OUT="$CONCHIX_BUILD_DIR/conchix.$FORMAT"
    else
        OUT="$REPO_ROOT/dist/conchix.$FORMAT"
    fi
fi

# Verifying a Debian archive needs Debian's keyring, and a host carries whichever
# one was current when it was released. Ubuntu 24.04 has 2023.4, whose newest keys
# are bookworm's, so trixie fails to verify and mmdebstrap's own first apt-get
# update dies with NO_PUBKEY — which reads like a network fault, not a stale file.
FETCHED_KEYRING="$REPO_ROOT/dist/keyring/usr/share/keyrings/debian-archive-keyring.gpg"
if [[ -z "$KEYRING" && -f "$FETCHED_KEYRING" ]]; then
    KEYRING="$FETCHED_KEYRING"
    echo ":: using fetched keyring $(basename "$KEYRING")"
fi

if [[ -z "$KEYRING" && ! -f /usr/share/keyrings/debian-archive-keyring.gpg ]]; then
    echo "error: no Debian archive keyring available" >&2
    echo "  run ./scripts/fetch-keyring.sh (no root needed), or" >&2
    echo "  apt-get install debian-archive-keyring if the host's covers $SUITE" >&2
    exit 1
fi

# mmdebstrap shells out for the filesystem itself, and only says so after it has
# already started. Check here so a missing package is reported in a second
# rather than after a bootstrap.
case "$FORMAT" in
    ext2|ext4)
        if ! command -v genext2fs >/dev/null 2>&1; then
            echo "error: --format=$FORMAT needs genext2fs (apt-get install genext2fs)" >&2
            exit 1
        fi
        ;;
    squashfs)
        if ! command -v mksquashfs >/dev/null 2>&1; then
            echo "error: --format=squashfs needs mksquashfs (apt-get install squashfs-tools)" >&2
            exit 1
        fi
        ;;
esac

CONCH_DEB="$(cd "$(dirname "$CONCH_DEB")" && pwd)/$(basename "$CONCH_DEB")"
CONCH_DEB_NAME="$(basename "$CONCH_DEB")"

OUT_DIR="$(dirname "$OUT")"
mkdir -p "$OUT_DIR"

# Keep the kernel and initrd beside the image, so --out moves the whole build.
# copy-out places /boot *inside* its target, so the hook is given the parent and
# the directory it creates is this one.
if [[ -z "$BOOT_DIR_SET" ]]; then
    BOOT_DIR="$OUT_DIR/boot"
fi
mkdir -p "$BOOT_DIR"
rm -rf "${BOOT_DIR:?}/"*

# The image is written in full before it is sparsified, so the shortfall shows up
# minutes in, as a confusing ftruncate failure from genext2fs rather than
# anything about disk space. Check first.
AVAIL_KB="$(df -Pk "$OUT_DIR" | awk 'NR==2 {print $4}')"
NEEDED_KB=$((3 * 1024 * 1024))
if [[ -n "$AVAIL_KB" && "$AVAIL_KB" -lt "$NEEDED_KB" ]]; then
    echo "error: only $((AVAIL_KB / 1024)) MB free on $OUT_DIR; the build needs about 3 GB" >&2
    echo "  build somewhere roomier with --out, e.g. --out ~/conchix/conchix.ext2" >&2
    exit 1
fi

# A Windows drive reached over 9p is both slow and easy to fill. Worth saying so
# rather than letting it be discovered at the end of a bootstrap.
OUT_FSTYPE="$(findmnt -no FSTYPE --target "$OUT_DIR" 2>/dev/null || true)"
if [[ "$OUT_FSTYPE" == "9p" || "$OUT_FSTYPE" == "drvfs" || "$OUT_FSTYPE" == "cifs" ]]; then
    echo ":: warning: $OUT_DIR is $OUT_FSTYPE; builds there are slow." >&2
    echo "::          a native path via --out is considerably faster." >&2
fi

# Packages, minus comments and blanks. Carriage returns would become part of a
# package name and apt would fail to resolve it; .gitattributes pins these files
# to LF, and this strips any that slip through anyway.
PACKAGES="$(tr -d '\r' < "$REPO_ROOT/image/packages.list" | grep -vE '^\s*(#|$)' | tr '\n' ',' | sed 's/,$//')"

echo ":: suite=$SUITE arch=$ARCH tty=$CONCH_TTY format=$FORMAT"
echo ":: conch=$CONCH_DEB_NAME"

# The fork's packages are installed from files, and held so an apt upgrade
# cannot swap the stock kmscon back in. Their dependencies still come from the
# archive. --stock-kmscon takes kmscon from trixie-backports instead, explicitly
# with -t, since kmscon is not in trixie proper. Backports carry a low pin, so
# nothing else is dragged forward by their presence.
KMSCON_HOOKS=()
if [[ -n "$STOCK_KMSCON" ]]; then
    echo ":: kmscon=$SUITE-backports"
    KMSCON_HOOKS+=(--customize-hook='chroot "$1" apt-get install -y -t '"$SUITE"'-backports kmscon')
else
    KMSCON_COPY="copy-in"
    KMSCON_INSTALL="apt-get install -y"
    for deb in "${KMSCON_DEBS[@]}"; do
        deb="$(cd "$(dirname "$deb")" && pwd)/$(basename "$deb")"
        echo ":: kmscon package $(basename "$deb")"
        KMSCON_COPY+=" $deb"
        KMSCON_INSTALL+=" /tmp/$(basename "$deb")"
    done
    KMSCON_HOOKS+=(
        --customize-hook="$KMSCON_COPY /tmp"
        --customize-hook='chroot "$1" '"$KMSCON_INSTALL"
        --customize-hook='chroot "$1" apt-mark hold kmscon libtsm4'
    )
fi

MMDEBSTRAP_ARGS=()
if [[ -n "$KEYRING" ]]; then
    MMDEBSTRAP_ARGS+=(--keyring="$KEYRING")
fi

mmdebstrap \
    ${MMDEBSTRAP_ARGS[@]+"${MMDEBSTRAP_ARGS[@]}"} \
    --arch="$ARCH" \
    --variant=important \
    --format="$FORMAT" \
    --include="$PACKAGES" \
    --components=main \
    --customize-hook='copy-in '"$CONCH_DEB"' /tmp' \
    --customize-hook='chroot "$1" apt-get update' \
    "${KMSCON_HOOKS[@]}" \
    --customize-hook='chroot "$1" apt-get install -y /tmp/'"$CONCH_DEB_NAME" \
    --customize-hook='copy-in '"$REPO_ROOT"'/config/kmscon/kmscon.conf /etc/kmscon' \
    --customize-hook='copy-in '"$REPO_ROOT"'/config/branding/os-release /etc' \
    --customize-hook='copy-in '"$REPO_ROOT"'/config/branding/issue /etc' \
    --customize-hook='CONCH_TTY='"$CONCH_TTY"' '"$REPO_ROOT"'/config/hooks/customize.sh "$1"' \
    --customize-hook='copy-out /boot '"$(dirname "$BOOT_DIR")" \
    "$SUITE" \
    "$OUT" \
    "deb $MIRROR $SUITE main" \
    "deb $MIRROR $SUITE-updates main" \
    "deb $MIRROR $SUITE-backports main" \
    "deb $SECURITY_MIRROR $SUITE-security main"

# mmdebstrap sizes an ext4 image about 90% full, which leaves no room to install
# anything from inside Conch. Grow it before first boot.
if [[ "$FORMAT" == ext* ]]; then
    echo ":: growing $(basename "$OUT") to $SIZE"
    truncate -s "$SIZE" "$OUT"
    e2fsck -fp "$OUT" || true
    resize2fs "$OUT"
fi

KERNEL="$(find "$BOOT_DIR" -name 'vmlinuz-*' | sort | tail -1 || true)"
if [[ -z "$KERNEL" ]]; then
    echo "warning: no kernel copied out of /boot; boot-test.sh will not work" >&2
fi

echo
echo ":: built $OUT ($(du -h "$OUT" | cut -f1))"
echo ":: boot files in $BOOT_DIR"
echo ":: boot it with ./scripts/boot-test.sh"
