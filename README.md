# Conchix

Pronounced *conk-ix*.

A minimal Debian distribution that boots to [kmscon](https://www.freedesktop.org/wiki/Software/kmscon/),
logs in, and runs [Conch](https://github.com/tomlm/Conch) as the windowing shell. No X,
no Wayland, no desktop environment — the console *is* the desktop, and terminal
applications are the apps.

## Status

Early. **Nothing boots yet.**

| | |
|---|---|
| Debian packaging (`packaging/`) | working — builds `conch_<version>_<arch>.deb` |
| Image recipe | not started — nothing blocks it |
| kmscon / login config | not started |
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

## Session model

kmscon replaces getty on a tty, authenticates through `/bin/login -p`, and the login
shell is Conch. **Conch runs as the logged-in user, never as root.**

This is kmscon's out-of-the-box behaviour: `/bin/login -p` is already its default login
program, so nothing has to be overridden to get it. Autologin would be the deviation.

It is also why there is no privilege machinery here — no sudoers drop-in, no polkit, no
helper daemon. A registration that installs with `sudo apt-get` prompts for a password
in its terminal window, and the user types it, exactly as in any terminal. Conch runs
child processes on a real pty, so an interactive prompt works. The user needs to be in
the `sudo` group; anything installing per-user, such as `dotnet tool install -g`, needs
no privileges at all.

Two consequences worth knowing:

- **Exiting Conch is a logout.** kmscon respawns the login prompt, which is correct
  rather than a dead console. `conch@.service`'s `Restart=always` exists for the case
  where Conch is an init-managed session instead of a login shell, and is not the path
  this image takes.
- **Physical access does not grant a session.** If that tradeoff is ever unwanted — a
  kiosk that boots to a usable screen with no interaction — autologin *as the same
  unprivileged user* gets it, and still keeps the shell out of root. That is a change
  to this recipe, not a different design.

## Planned layout

```
packaging/    Debian package (done)
image/        image recipe and package selection
config/       kmscon, login, os-release, issue, motd
scripts/      build and QEMU boot-test entry points
docs/         design notes
```

## Open questions

- **Debian base, and where kmscon comes from.** kmscon is *not* in trixie proper. It is
  in `trixie-backports` (10.0.1), bookworm (9.0.0), and forky/testing and sid (10.0.3).
  So trixie means enabling backports for one package; forky gets 10.0.3 from main but is
  a moving target. The choice also pins the `libssl`/`libicu` alternatives in
  `packaging/debian/control.in`, which currently cover trixie.
- **The user account.** Whether the image ships a fixed default user or creates one on
  first boot, and how its password is set.
- **Catalog.** Baked into the image, pinned to a revision, or fetched at runtime.
- **Startup time.** Conch takes ~12 s from process start to catalog load on Linux,
  against ~1–2 s on Windows. Measured under a synthetic pty, so it needs confirming on
  a real console — but it matters for something that boots into this.
- **Recovery.** What the machine does when the shell exits or crashes.

## License

MIT. See [LICENSE](LICENSE).
