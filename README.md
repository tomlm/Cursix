# Conchix

Pronounced *conk-ix*.

A minimal Debian distribution that boots straight to [kmscon](https://www.freedesktop.org/wiki/Software/kmscon/)
with [Conch](https://github.com/tomlm/Conch) as the windowing shell. No X, no Wayland,
no desktop environment — the console *is* the desktop, and terminal applications are
the apps.

## Status

Early. **Nothing boots yet.**

| | |
|---|---|
| Debian packaging (`packaging/`) | working — builds `conch_<version>_<arch>.deb` |
| Image recipe | not started — nothing blocks it |
| kmscon / autologin config | not started |
| QEMU boot test | not started |

## How this relates to Conch

Conch is just the shell, and knows nothing about any distribution. It ships to NuGet
as a .NET global tool:

```sh
dotnet tool install --global Conch
```

Everything distro-shaped lives here: Debian packaging, the systemd unit, kmscon and
console configuration, branding, the image recipe.

### Why this repo does not use `dotnet tool install`

A global tool is framework-dependent. Installing one needs the .NET **SDK**, and
running it needs the **runtime** — several hundred megabytes on the image purely to
start a shell.

So `packaging/build-deb.sh` publishes Conch self-contained and packages that instead.
The resulting image carries no .NET at all. The cost is ~111 MB installed / ~36 MB
compressed for the shell, and that the package has to be built from a Conch checkout
rather than pulled from NuGet.

## Building the package

```sh
./packaging/build-deb.sh --version 0.1.0 --conch-src ../Conch
```

Or from a tree published elsewhere — cross-publishing from Windows works:

```sh
dotnet publish ../Conch/src/Conch/Conch.csproj -c Release -r linux-x64 --self-contained -o /tmp/pub
./packaging/build-deb.sh --version 0.1.0 --publish-dir /tmp/pub
```

Needs `dpkg-deb` and ideally `fakeroot`, so Linux or WSL. CI does both architectures
in `.github/workflows/BuildPackage.yml`, checking out Conch at a ref you choose.

### What lands where

| Path | |
|---|---|
| `/usr/lib/conch/` | self-contained publish, including the seed `Tools/` catalog |
| `/usr/bin/conch` | wrapper that execs the payload |
| `/lib/systemd/system/conch@.service` | tty template unit, **not** enabled |
| `/usr/share/doc/conch/` | copyright, changelog |

`/usr/bin/conch` is a wrapper rather than a symlink on purpose:
`AppContext.BaseDirectory` has to resolve to `/usr/lib/conch` or the seeded catalog is
not found.

### The unit

`conch@.service` is a `getty`-style template, installed disabled. Enabling an instance
takes over that tty:

```sh
systemctl enable --now conch@tty1
```

`Restart=always` with no start limit: on an appliance a shell that gives up leaves a
dead console, which is worse than a restart loop visible in the journal. Override via
a drop-in or `/etc/default/conch`.

Under kmscon the unit is not used directly — kmscon owns the tty and launches Conch as
the session. The unit is what makes Conch usable on a plain Linux console with no
kmscon at all.

### Expected lintian findings

Not defects:

- `embedded-library` and `unstripped-binary-or-object` on the .NET native shims —
  prebuilt binaries from NuGet, the cost of a self-contained publish.
- `systemd-service-file-refers-to-unusual-wantedby-target getty.target` — that is the
  point of the unit.

## Planned layout

```
packaging/    Debian package (done)
image/        image recipe and package selection
config/       kmscon, getty autologin, os-release, issue, motd
scripts/      build and QEMU boot-test entry points
docs/         design notes
```

## Open questions

- **Which user runs the shell.** kmscon has to log in as someone, and that choice is
  the privilege model. As root, the registrations' `sudo apt-get` lines just work, at
  the cost of a shell running as root — which is what the package currently assumes,
  there being no dedicated `conch` user. As an unprivileged user, either they type a
  password into the install window (Conch runs the command in a real pty, so an
  interactive prompt already works), or the image adds a sudoers rule scoped to apt,
  or goes further with polkit or a privileged helper. A decision to encode, not a
  prerequisite: the recipe can start with root and tighten later.
- **Debian base.** trixie vs testing pins the `libssl`/`libicu` alternatives in
  `packaging/debian/control.in`.
- **Catalog.** Baked into the image, pinned to a revision, or fetched at runtime.
- **Startup time.** Conch takes ~12 s from process start to catalog load on Linux,
  against ~1–2 s on Windows. Measured under a synthetic pty, so it needs confirming on
  a real console — but it matters for something that boots into this.
- **Recovery.** What the machine does when the shell exits or crashes.

## License

MIT. See [LICENSE](LICENSE).
