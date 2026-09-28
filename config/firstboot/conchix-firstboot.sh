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

username=""
while [[ -z "$username" ]]; do
    read -r -p "  Username: " username

    # Debian's own rule for a valid account name.
    if [[ ! "$username" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
        echo "  Lowercase letters, digits, dash and underscore; must not start with a digit."
        username=""
        continue
    fi

    if getent passwd "$username" >/dev/null 2>&1; then
        echo "  That account already exists."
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
