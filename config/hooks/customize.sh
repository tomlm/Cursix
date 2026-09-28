#!/usr/bin/env bash
#
# Runs inside the freshly built rootfs, after packages are installed.
# Invoked by mmdebstrap's --customize-hook with the rootfs as $1.
#
set -euo pipefail

ROOT="$1"
CONCH_TTY="${CONCH_TTY:-tty1}"
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo ":: customizing rootfs, kmscon on $CONCH_TTY, account created at first boot"

# ------------------------------------------------------------- first boot ---
# No account is baked into the image. Shipping one means shipping its password
# too, so every machine built from the image would start life with the same
# credentials — and anyone booting it has to be told a username they have no way
# of guessing. The account is created on the machine instead, once, before
# anything offers a login prompt.
#
# Conch is the login shell, so the account owns the session. Membership of sudo
# is what lets an app registration's `sudo apt-get` line succeed after the user
# types their password; no sudoers drop-in is involved. firstboot.sh sets both.
install -D -m 0755 "$HOOK_DIR/../firstboot/conchix-firstboot.sh" \
    "$ROOT/usr/lib/conchix/firstboot.sh"
install -D -m 0644 "$HOOK_DIR/../firstboot/conchix-firstboot.service" \
    "$ROOT/lib/systemd/system/conchix-firstboot.service"
chroot "$ROOT" systemctl enable conchix-firstboot.service

# ------------------------------------------------------------------ console ---
# kmscon takes over the first tty; getty keeps the rest. That is the recovery
# path: if Conch fails to start, Alt+F2 still reaches an ordinary login.
chroot "$ROOT" systemctl disable "getty@${CONCH_TTY}.service" || true
chroot "$ROOT" systemctl enable "kmsconvt@${CONCH_TTY}.service"

# Draw the mouse pointer in software.
#
# Consolonia leaves the pointer to the terminal whenever the console looks like a
# GUI terminal, which it decides from DISPLAY being set or the output not being a
# tty. kmscon satisfies that test -- it presents as a pts with TERM=xterm-256color
# -- so Consolonia assumes a pointer is already being drawn for it. What kmscon
# actually has is a hardware DRM cursor plane, which is not the same thing and does
# not behave like a windowing pointer.
#
# Read by /usr/bin/conch, which is a login shell here and so receives no arguments
# of its own, and by conch@.service, which already declares this as its
# EnvironmentFile.
cat > "$ROOT/etc/default/conch" <<'DEFAULTS'
# Arguments passed to Conch by /usr/bin/conch and conch@.service.
CONCH_ARGS="--software-cursor"
DEFAULTS
chmod 0644 "$ROOT/etc/default/conch"

# ------------------------------------------------------------------ locale ---
# UTF-8 is not optional here: Conch draws its windows with box-drawing
# characters, and the app catalog is full of TUIs that assume it.
echo "en_US.UTF-8 UTF-8" > "$ROOT/etc/locale.gen"
chroot "$ROOT" locale-gen
chroot "$ROOT" sh -c "echo 'LANG=en_US.UTF-8' > /etc/default/locale"

# ------------------------------------------------------------- networking ---
chroot "$ROOT" systemctl enable systemd-networkd.service
chroot "$ROOT" systemctl enable systemd-resolved.service

cat > "$ROOT/etc/systemd/network/10-dhcp.network" <<'NET'
[Match]
Name=en* eth*

[Network]
DHCP=yes
NET

# ---------------------------------------------------------------- hostname ---
echo "conchix" > "$ROOT/etc/hostname"
cat > "$ROOT/etc/hosts" <<'HOSTS'
127.0.0.1	localhost
127.0.1.1	conchix
::1		localhost ip6-localhost ip6-loopback
HOSTS

# ------------------------------------------------------------------ tidy up ---
rm -f "$ROOT"/tmp/*.deb
chroot "$ROOT" apt-get clean
rm -rf "$ROOT"/var/lib/apt/lists/*

echo ":: customization complete"
