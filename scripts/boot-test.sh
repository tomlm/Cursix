#!/usr/bin/env bash
#
# Boots a Conchix rootfs in QEMU.
#
# Boots the kernel directly out of the rootfs rather than installing a
# bootloader, so this works on a plain tarball and tests the thing actually
# worth testing first: that the machine comes up, kmscon takes the tty, and
# login offers a shell.
#
# kmscon needs KMS, so the graphical console is where Conch will appear.
# --serial additionally wires a serial console, which is the only way to read
# boot messages when something fails before kmscon starts.
#
#   ./scripts/boot-test.sh --rootfs dist/conchix-rootfs.tar
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ROOTFS=""
DISK="$REPO_ROOT/dist/conchix-boot.img"
SIZE="4G"
MEMORY="2048"
SERIAL_ONLY="no"
KEEP="no"

usage() {
    cat <<'EOF'
Usage: boot-test.sh --rootfs <tarball> [options]

  --rootfs <path>   rootfs tarball from build-rootfs.sh (required)
  --disk <path>     scratch disk image to build (default: dist/conchix-boot.img)
  --size <size>     disk size (default: 4G)
  --memory <MB>     guest memory (default: 2048)
  --serial          headless; boot messages on the terminal, no KMS console
  --keep            reuse an existing disk instead of rebuilding it
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rootfs) ROOTFS="$2"; shift 2 ;;
        --disk) DISK="$2"; shift 2 ;;
        --size) SIZE="$2"; shift 2 ;;
        --memory) MEMORY="$2"; shift 2 ;;
        --serial) SERIAL_ONLY="yes"; shift ;;
        --keep) KEEP="yes"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ -z "$ROOTFS" ]]; then
    echo "error: --rootfs is required" >&2
    usage
    exit 1
fi

for tool in qemu-system-x86_64 virt-make-fs; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool not installed" >&2
        echo "  apt-get install qemu-system-x86 libguestfs-tools" >&2
        exit 1
    fi
done

mkdir -p "$(dirname "$DISK")"

# virt-make-fs builds the filesystem without root or loop devices, which keeps
# this runnable as an ordinary user.
if [[ "$KEEP" != "yes" || ! -f "$DISK" ]]; then
    echo ":: building $DISK from $ROOTFS"
    rm -f "$DISK"
    virt-make-fs --format=raw --type=ext4 --size="$SIZE" "$ROOTFS" "$DISK"
fi

# The kernel and initrd have to come out of the image, since nothing installed
# a bootloader to find them.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo ":: extracting kernel and initrd"
tar -xf "$ROOTFS" -C "$WORK" --wildcards './boot/vmlinuz-*' './boot/initrd.img-*' 2>/dev/null \
  || tar -xf "$ROOTFS" -C "$WORK" --wildcards 'boot/vmlinuz-*' 'boot/initrd.img-*'

KERNEL="$(find "$WORK/boot" -name 'vmlinuz-*' | sort | tail -1)"
INITRD="$(find "$WORK/boot" -name 'initrd.img-*' | sort | tail -1)"

if [[ -z "$KERNEL" || -z "$INITRD" ]]; then
    echo "error: no kernel/initrd in the rootfs; is linux-image-amd64 in packages.list?" >&2
    exit 1
fi

echo ":: kernel  $(basename "$KERNEL")"
echo ":: initrd  $(basename "$INITRD")"

QEMU_ARGS=(
    -m "$MEMORY"
    -smp 2
    -drive "file=$DISK,format=raw,if=virtio"
    -kernel "$KERNEL"
    -initrd "$INITRD"
    -netdev user,id=net0
    -device virtio-net-pci,netdev=net0
)

# KVM when the host offers it; without it this is slow but still boots.
if [[ -e /dev/kvm && -r /dev/kvm ]]; then
    QEMU_ARGS+=(-enable-kvm -cpu host)
else
    echo ":: /dev/kvm unavailable — emulating, expect this to be slow"
fi

if [[ "$SERIAL_ONLY" == "yes" ]]; then
    QEMU_ARGS+=(-nographic -append "root=/dev/vda rw console=ttyS0 systemd.log_level=info")
else
    # virtio-gpu gives kmscon the KMS device it needs.
    QEMU_ARGS+=(-device virtio-gpu-pci -serial mon:stdio -append "root=/dev/vda rw console=tty1 console=ttyS0")
fi

echo ":: starting qemu"
exec qemu-system-x86_64 "${QEMU_ARGS[@]}"
