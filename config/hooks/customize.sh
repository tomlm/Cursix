#!/usr/bin/env bash
#
# Runs inside the freshly built rootfs, after packages are installed.
# Invoked by mmdebstrap's --customize-hook with the rootfs as $1.
#
set -euo pipefail

ROOT="$1"
CONCH_USER="${CONCH_USER:-conch}"
CONCH_TTY="${CONCH_TTY:-tty1}"

echo ":: customizing rootfs as $CONCH_USER on $CONCH_TTY"

# ---------------------------------------------------------------- the user ---
# Conch is a login shell, so the account owns the session. Membership of sudo is
# what lets an app registration's `sudo apt-get` line succeed after the user
# types their password; no sudoers drop-in is involved.
chroot "$ROOT" useradd \
    --create-home \
    --shell /usr/bin/conch \
    --groups sudo \
    --comment "Conchix" \
    "$CONCH_USER"

# A known first password that must be changed on first login. An image cannot
# ship a secret, and leaving the account passwordless would let anyone with
# physical access straight in — which is exactly what choosing login over
# autologin was meant to prevent.
chroot "$ROOT" sh -c "echo '${CONCH_USER}:conchix' | chpasswd"
chroot "$ROOT" passwd --expire "$CONCH_USER"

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
