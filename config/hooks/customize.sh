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

# The files build-rootfs.sh copies in arrive with whatever mode the checkout has, and
# a checkout on a Windows drive under WSL reports every file as 0777 -- which made
# kmscon.conf, os-release and issue writable by any user on the machine. They are
# root's files; say so.
chmod 0644 "$ROOT/etc/kmscon/kmscon.conf" "$ROOT/etc/os-release" "$ROOT/etc/issue"

# Tools > Display in Conch opens this, through its display-config role: it edits
# /etc/kmscon/kmscon.conf (font, size, resolution) and offers to restart kmscon. In
# /usr/bin rather than /usr/sbin because the user runs it; it asks sudo only to save.
install -D -m 0755 "$HOOK_DIR/../display/conchix-display" "$ROOT/usr/bin/conchix-display"

# ------------------------------------------------------------------ console ---
# kmscon takes over the first tty; getty keeps the rest. That is the recovery
# path: if Conch fails to start, Alt+F2 still reaches an ordinary login.
chroot "$ROOT" systemctl disable "getty@${CONCH_TTY}.service" || true
chroot "$ROOT" systemctl enable "kmsconvt@${CONCH_TTY}.service"

# ------------------------------------------------------------------ locale ---
# UTF-8 is not optional here: Conch draws its windows with box-drawing
# characters, and the app catalog is full of TUIs that assume it.
echo "en_US.UTF-8 UTF-8" > "$ROOT/etc/locale.gen"
chroot "$ROOT" locale-gen
chroot "$ROOT" sh -c "echo 'LANG=en_US.UTF-8' > /etc/default/locale"

# ------------------------------------------------------------- networking ---
# NetworkManager, so that nmtui can actually configure something. Conch's
# network-config role opens it from the status area, and systemd-networkd has no
# interactive front end to open -- networkctl reports and does not configure.
#
# systemd-networkd is deliberately NOT enabled. Both managing the same interface
# is a known way to get a link that flaps as they undo each other's addressing,
# and NetworkManager brings its own DHCP client, so there is nothing to keep.
chroot "$ROOT" systemctl enable NetworkManager.service
chroot "$ROOT" systemctl enable systemd-resolved.service

# No 10-dhcp.network any more: NetworkManager DHCPs a wired link by itself the
# moment it sees one, so the file would only be an inert copy of the truth that
# someone would later edit and wonder why nothing changed.

# Say which resolver to use rather than leaving it to detection. NetworkManager
# picks systemd-resolved when it finds it running, but that is a decision made at
# startup from whatever happens to be up at the time; stating it means DNS does
# not quietly change behaviour because of a boot ordering race.
mkdir -p "$ROOT/etc/NetworkManager/conf.d"
cat > "$ROOT/etc/NetworkManager/conf.d/10-resolved.conf" <<'NM'
[main]
dns=systemd-resolved
systemd-resolved=true
NM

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
