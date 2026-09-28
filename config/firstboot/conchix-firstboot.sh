#!/usr/bin/env bash
#
# Creates the machine's account on first boot.
#
# The image ships with no user at all. Baking one in means shipping its password
# too, which is either published in a README or generated and lost; either way
# every machine from the image starts out with the same credentials. Asking once,
# on the machine, avoids that.
#
# Runs on the console before kmscon takes the tty, and marks itself done so it
# never runs twice.
#
set -uo pipefail

STAMP="/var/lib/conchix/firstboot-done"
SHELL_PATH="/usr/bin/conch"

if [[ -e "$STAMP" ]]; then
    exit 0
fi

# If an account already exists, someone has been here before. Do not prompt.
if getent passwd 1000 >/dev/null 2>&1; then
    mkdir -p "$(dirname "$STAMP")"
    touch "$STAMP"
    exit 0
fi

# stdio comes from the unit, which binds it to /dev/console. Redirecting to a
# specific tty here would undo that and hide the prompts on a serial console.

# The console is still carrying kernel messages at this point, and they arrive in
# the middle of whatever is on screen — including halfway through a prompt. Quiet
# them for as long as we need the screen, and put them back afterwards so a later
# problem is not silently swallowed.
PREVIOUS_LOGLEVEL="$(cut -d'	' -f1 /proc/sys/kernel/printk 2>/dev/null || echo 7)"
restore_console() {
    dmesg -n "${PREVIOUS_LOGLEVEL:-7}" 2>/dev/null || true
}
trap restore_console EXIT
dmesg -n 1 2>/dev/null || true

banner() {
    # Clear and redraw rather than printing more: by the time a boot has finished
    # the screen is full of kernel output, and anything appended to it is lost in
    # the scroll. Reprinting on each retry keeps the question visible next to it.
    printf '\033[H\033[2J\033[3J'
    cat <<'BANNER'

  ┌────────────────────────────────────────────┐
  │                                            │
  │                 Conchix                    │
  │                                            │
  │   A terminal application shell.            │
  │   Let's create your account.               │
  │                                            │
  └────────────────────────────────────────────┘

BANNER
    if [[ -n "${1:-}" ]]; then
        printf '  %s\n\n' "$1"
    fi
}

username=""
notice=""
while [[ -z "$username" ]]; do
    banner "$notice"
    notice=""

    read -r -p "  Username: " username

    if [[ -z "$username" ]]; then
        continue
    fi

    # Debian's own rule for a valid account name.
    if [[ ! "$username" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
        notice="Lowercase letters, digits, dash and underscore, not starting with a digit."
        username=""
        continue
    fi

    if getent passwd "$username" >/dev/null 2>&1; then
        notice="That account already exists."
        username=""
    fi
done

read -r -p "  Full name (optional): " fullname

echo
if ! useradd --create-home --shell "$SHELL_PATH" --groups sudo \
        --comment "${fullname:-Conchix}" "$username"; then
    echo "  Could not create the account. Dropping to a shell so you can fix it."
    exec /bin/bash --login
fi

# passwd handles confirmation, strength policy and retries; reimplementing any of
# that here would only get it wrong.
until passwd "$username"; do
    echo "  Let's try that again."
done

mkdir -p "$(dirname "$STAMP")"
printf 'created %s on %s\n' "$username" "$(date -Iseconds)" > "$STAMP"

cat <<'DONE'

  Account created. Conchix will start now.

DONE
sleep 2
