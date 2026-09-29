#!/usr/bin/env bash
#
# Boots a Conchix filesystem image in QEMU.
#
# Boots the kernel directly rather than installing a bootloader, so this works on
# the bare ext4 image build-rootfs.sh produces and tests the thing worth testing
# first: that the machine comes up, kmscon takes the tty, login works, and Conch
# starts as the user's shell.
#
#   ./scripts/boot-test.sh                 # graphical console, where Conch appears
#   ./scripts/boot-test.sh --serial        # headless, for reading boot failures
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

IMAGE=""
BOOT_DIR=""
MEMORY="2048"
CPUS="2"
SERIAL_ONLY="no"

# Where build-rootfs.sh is likely to have left an image, best first. dist/ is the
# default output, but it often sits on a small or slow filesystem — on WSL that is
# the Windows drive — so a build is commonly redirected elsewhere. Looking in the
# usual places means the common case needs no flags at all.
#
# CONCHIX_BUILD_DIR comes first so a machine with no room on the repo's drive can
# say so once, in the environment, rather than passing --image to every command.
# Export it alongside the build:
#
#   export CONCHIX_BUILD_DIR=/mnt/h/temp/conchix
default_image() {
    local candidate
    for candidate in \
        ${CONCHIX_BUILD_DIR:+"$CONCHIX_BUILD_DIR/conchix.ext4"} \
        ${CONCHIX_BUILD_DIR:+"$CONCHIX_BUILD_DIR/conchix.ext2"} \
        "$REPO_ROOT/dist/conchix.ext4" \
        "$REPO_ROOT/dist/conchix.ext2" \
        "$HOME/conchix/conchix.ext4" \
        "$HOME/conchix/conchix.ext2"
    do
        # Size matters: a build that runs out of disk leaves a zero-byte image
        # behind, and picking that up sends QEMU at an empty file instead of
        # saying there is nothing to boot.
        if [[ -f "$candidate" && "$(stat -c %s "$candidate" 2>/dev/null || echo 0)" -gt $((64 * 1024 * 1024)) ]]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    return 1
}

usage() {
    cat <<'EOF'
Usage: boot-test.sh [options]

  --image <path>    image from build-rootfs.sh (default: found in dist/ or ~/conchix)
  --boot <dir>      directory holding vmlinuz/initrd (default: beside the image)
  --memory <MB>     guest memory (default: 2048)
  --cpus <n>        guest cpus (default: 2)
  --serial          headless; boot messages on this terminal, no KMS console
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --image) IMAGE="$2"; shift 2 ;;
        --boot) BOOT_DIR="$2"; shift 2 ;;
        --memory) MEMORY="$2"; shift 2 ;;
        --cpus) CPUS="$2"; shift 2 ;;
        --serial) SERIAL_ONLY="yes"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
    echo "error: qemu-system-x86_64 not installed (apt-get install qemu-system-x86)" >&2
    exit 1
fi

if [[ -z "$IMAGE" ]]; then
    if ! IMAGE="$(default_image)"; then
        echo "error: no image found in dist/ or ~/conchix" >&2
        echo "  build one first:" >&2
        echo "    ./scripts/build-rootfs.sh --conch-deb dist/conch_<version>_amd64.deb" >&2
        echo "  or point at one with --image" >&2
        exit 1
    fi
fi

if [[ ! -f "$IMAGE" ]]; then
    echo "error: $IMAGE not found; run build-rootfs.sh first" >&2
    exit 1
fi

# The kernel is copied out beside the image, so follow it there unless told otherwise.
if [[ -z "$BOOT_DIR" ]]; then
    BOOT_DIR="$(dirname "$IMAGE")/boot"
fi

KERNEL="$(find "$BOOT_DIR" -name 'vmlinuz-*' 2>/dev/null | sort | tail -1 || true)"
INITRD="$(find "$BOOT_DIR" -name 'initrd.img-*' 2>/dev/null | sort | tail -1 || true)"

if [[ -z "$KERNEL" || -z "$INITRD" ]]; then
    echo "error: no kernel/initrd under $BOOT_DIR" >&2
    echo "  build-rootfs.sh copies them out of the image; is linux-image-amd64 in packages.list?" >&2
    exit 1
fi

echo ":: image   $(basename "$IMAGE") ($(du -h "$IMAGE" | cut -f1))"
echo ":: kernel  $(basename "$KERNEL")"
echo ":: initrd  $(basename "$INITRD")"

QEMU_ARGS=(
    -m "$MEMORY"
    -smp "$CPUS"
    -drive "file=$IMAGE,format=raw,if=virtio"
    -kernel "$KERNEL"
    -initrd "$INITRD"
    -netdev "user,id=net0"
    -device "virtio-net-pci,netdev=net0"
)

# Without KVM this still boots, slowly enough to be annoying but not useless.
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    QEMU_ARGS+=(-enable-kvm -cpu host)
    echo ":: kvm     enabled"
else
    echo ":: kvm     unavailable — emulating, expect this to be slow"
    if [[ -e /dev/kvm ]]; then
        echo "           (/dev/kvm exists but is not accessible; try: sudo usermod -aG kvm \$USER)"
    fi
fi

# The image is a bare filesystem with no partition table, so the root device is
# the whole disk rather than a partition on it.
if [[ "$SERIAL_ONLY" == "yes" ]]; then
    QEMU_ARGS+=(
        -nographic
        -append "root=/dev/vda rw console=ttyS0 systemd.log_level=info"
    )
else
    # kmscon needs a KMS device; virtio-gpu provides one. Boot messages are
    # mirrored to this terminal so a failure before kmscon starts is still visible.
    #
    # tty1 comes last on purpose. The kernel makes the final console= the primary
    # /dev/console, and anything that talks to the console rather than to a getty
    # — the first-boot account setup, most obviously — follows it. With ttyS0 last
    # the setup prompts land in the launching terminal while the QEMU window sits
    # at a blank screen waiting for an answer that appears to be nowhere.
    #
    # quiet keeps the screen clear for what the machine actually wants to say —
    # the account prompt on a first boot, the login after that. The serial line
    # still carries everything, so --serial remains the place to diagnose a boot.
    #
    # -vga none leaves virtio-gpu as the only display. Without it QEMU also
    # creates its default VGA adapter, so the guest sees two DRM devices and
    # kmscon picks whichever it finds first — in practice the emulated bochs
    # card, which is the slower of the two to blit into.
    QEMU_ARGS+=(
        -vga none
        -device "virtio-gpu-pci"
        -serial "mon:stdio"
        -append "root=/dev/vda rw console=ttyS0 console=tty1 quiet loglevel=3"
    )
fi

echo ":: starting qemu (Ctrl-A X to quit a serial console)"
exec qemu-system-x86_64 "${QEMU_ARGS[@]}"
