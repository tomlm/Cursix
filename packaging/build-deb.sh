#!/usr/bin/env bash
#
# Builds the conch .deb that a Conchix image installs.
#
# Conch is published to NuGet as a .NET global tool, which is the right shape for a
# developer on an existing machine and the wrong shape for an appliance: a global
# tool is framework-dependent, so the image would have to carry the .NET runtime,
# and the SDK as well just to run `dotnet tool install`.
#
# The image gets a self-contained publish instead, packaged as a .deb with no .NET
# dependency at all. That needs a Conch checkout to publish from.
#
#   ./packaging/build-deb.sh --version 0.1.0 --conch-src ../Conch
#   ./packaging/build-deb.sh --version 0.1.0 --publish-dir /tmp/pub
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=""
ARCH="amd64"
RID=""
PUBLISH_DIR=""
CONCH_SRC=""
OUT_DIR="$REPO_ROOT/dist"

usage() {
    cat <<'EOF'
Usage: build-deb.sh --version <x.y.z> (--conch-src <dir> | --publish-dir <dir>) [options]

  --version <x.y.z>     Package version (required)
  --conch-src <dir>     Path to a Conch checkout; publishes it self-contained
  --publish-dir <dir>   Use an existing self-contained publish tree instead
  --arch <amd64|arm64>  Debian architecture (default: amd64)
  --out <dir>           Where to write the .deb (default: ./dist)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --arch) ARCH="$2"; shift 2 ;;
        --publish-dir) PUBLISH_DIR="$2"; shift 2 ;;
        --conch-src) CONCH_SRC="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ -z "$VERSION" ]]; then
    echo "error: --version is required" >&2
    usage
    exit 1
fi

if [[ -z "$PUBLISH_DIR" && -z "$CONCH_SRC" ]]; then
    echo "error: one of --conch-src or --publish-dir is required" >&2
    usage
    exit 1
fi

case "$ARCH" in
    amd64) RID="linux-x64" ;;
    arm64) RID="linux-arm64" ;;
    *) echo "error: unsupported arch '$ARCH' (expected amd64 or arm64)" >&2; exit 1 ;;
esac

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# ---------------------------------------------------------------- publish ----
if [[ -z "$PUBLISH_DIR" ]]; then
    CSPROJ="$CONCH_SRC/src/Conch/Conch.csproj"
    if [[ ! -f "$CSPROJ" ]]; then
        echo "error: $CSPROJ not found; is --conch-src a Conch checkout?" >&2
        exit 1
    fi

    PUBLISH_DIR="$STAGE/publish"
    echo ":: publishing $RID from $CONCH_SRC"
    dotnet publish "$CSPROJ" \
        -c Release \
        -r "$RID" \
        --self-contained true \
        -p:Version="$VERSION" \
        -o "$PUBLISH_DIR" \
        --nologo
fi

if [[ ! -f "$PUBLISH_DIR/Conch" ]]; then
    echo "error: $PUBLISH_DIR/Conch not found; is this a linux publish tree?" >&2
    exit 1
fi

if [[ ! -d "$PUBLISH_DIR/Tools" ]]; then
    echo "error: $PUBLISH_DIR/Tools missing; the seed catalog must ship with the app" >&2
    exit 1
fi

# ------------------------------------------------------------------ stage ----
ROOT="$STAGE/root"
install -d "$ROOT/DEBIAN"
install -d "$ROOT/usr/lib/conch"
install -d "$ROOT/usr/bin"
install -d "$ROOT/lib/systemd/system"
install -d "$ROOT/usr/share/doc/conch"

cp -r "$PUBLISH_DIR"/. "$ROOT/usr/lib/conch/"

# A publish tree built on Windows arrives with every file executable. Normalise to
# data permissions, then restore the bit on the things that actually run.
find "$ROOT/usr/lib/conch" -type d -exec chmod 0755 {} +
find "$ROOT/usr/lib/conch" -type f -exec chmod 0644 {} +
chmod 0755 "$ROOT/usr/lib/conch/Conch"
[ -f "$ROOT/usr/lib/conch/createdump" ] && chmod 0755 "$ROOT/usr/lib/conch/createdump"

# A wrapper rather than a symlink: AppContext.BaseDirectory must resolve to the
# payload directory so the seeded Tools catalog is found.
cat > "$ROOT/usr/bin/conch" <<'WRAPPER'
#!/bin/sh
# Conch is a login shell here, and login(1) execs a login shell with no arguments
# of its own, so anything the machine wants to pass has to come from config.
# /etc/default/conch is the same file conch@.service reads as its EnvironmentFile.
[ -r /etc/default/conch ] && . /etc/default/conch
# Only when starting the shell, which login and conch@.service do with no arguments:
# `conch open notes.md` from a script must reach Conch as exactly that, not prefixed
# with --session. CONCH_ARGS is deliberately unquoted: a list of arguments, not one.
if [ "$#" -eq 0 ]; then
    exec /usr/lib/conch/Conch ${CONCH_ARGS:-}
fi
exec /usr/lib/conch/Conch "$@"
WRAPPER
chmod 0755 "$ROOT/usr/bin/conch"

# The commands programs use to open a file or link "in the right app". Conchix has no
# desktop for xdg-open to ask, so both hand the request to the running Conch, which
# opens it in a window the way Files would. Installed here and linked into /usr/bin by
# postinst only where nothing else is: xdg-utils, if someone installs it, replaces the
# link rather than fighting over the file.
install -d "$ROOT/usr/lib/conch/shims"
for shim in xdg-open start; do
    cat > "$ROOT/usr/lib/conch/shims/$shim" <<'SHIM'
#!/bin/sh
# Opens files and links in a Conch window, with the app chosen for their type.
exec /usr/bin/conch open "$@"
SHIM
    chmod 0755 "$ROOT/usr/lib/conch/shims/$shim"
done

install -m 0644 "$SCRIPT_DIR/conch@.service" "$ROOT/lib/systemd/system/conch@.service"
install -m 0644 "$SCRIPT_DIR/debian/copyright" "$ROOT/usr/share/doc/conch/copyright"

printf 'conch (%s) unstable; urgency=medium\n\n  * Release %s.\n\n -- Tom Laird-McConnell <thermous@iciclecreek.com>  %s\n' \
    "$VERSION" "$VERSION" "$(date -R)" \
    | gzip -9n > "$ROOT/usr/share/doc/conch/changelog.gz"
chmod 0644 "$ROOT/usr/share/doc/conch/changelog.gz"

INSTALLED_KB="$(du -sk "$ROOT" | cut -f1)"

sed -e "s/@VERSION@/$VERSION/g" \
    -e "s/@ARCH@/$ARCH/g" \
    -e "s/@INSTALLED_SIZE@/$INSTALLED_KB/g" \
    "$SCRIPT_DIR/debian/control.in" > "$ROOT/DEBIAN/control"

install -m 0755 "$SCRIPT_DIR/debian/postinst" "$ROOT/DEBIAN/postinst"
install -m 0755 "$SCRIPT_DIR/debian/prerm" "$ROOT/DEBIAN/prerm"

# ------------------------------------------------------------------ build ----
mkdir -p "$OUT_DIR"
DEB="$OUT_DIR/conch_${VERSION}_${ARCH}.deb"

if command -v fakeroot >/dev/null 2>&1; then
    fakeroot dpkg-deb --build --root-owner-group "$ROOT" "$DEB"
else
    dpkg-deb --build --root-owner-group "$ROOT" "$DEB"
fi

echo
echo ":: built $DEB ($(du -h "$DEB" | cut -f1))"
