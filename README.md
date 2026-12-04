# Cursix

A minimal Debian distribution that boots to [kmscon](https://www.freedesktop.org/wiki/Software/kmscon/),
logs in, and runs [Conch](https://github.com/tomlm/Conch) as the windowing shell. No X,
no Wayland, no desktop environment — the console *is* the desktop, and terminal
applications are the apps.

<img width="2107" height="1134" alt="image" src="https://github.com/user-attachments/assets/d4e92cab-815d-4b12-afed-c81453777242" />

## Status

**It boots.** Early, but real.

| | |
|---|---|
| Debian packaging (`packaging/`) | working — builds `conch_<version>_<arch>.deb` |
| Session model | decided (below) |
| Rootfs recipe (`scripts/build-rootfs.sh`) | working — 878 MB image in ~210 s |
| kmscon / login config (`config/`) | working — `kmsconvt@tty1` starts, login prompt appears |
| QEMU boot test (`scripts/boot-test.sh`) | working |
| First-boot account setup | working — asks for an account, then Conch |
| Conch launching on login | working — verified over the serial console |
| kmscon rendering | not yet looked at |
| Bootable disk image | not started |

A trixie image builds unprivileged in about 210 seconds and boots to
`graphical.target` under QEMU in roughly six. On first boot it asks for an
account, and logging in with it lands in Conch:

```
  Username: tom
  Full name (optional): Tom Laird-McConnell
  New password:  Retype new password:
  Account created. Cursix will start now.

cursix login: tom
Password:
login: pam_unix(login:session): session opened for user tom(uid=1000)

👨‍👩‍👧‍👦 WindowConch        Run  Tools
```

That was driven over the serial console, so it proves the session chain — kmscon or
getty, agetty and login, the login shell being Conch — but says nothing about how
Conch looks on kmscon's own KMS console. Run `boot-test.sh` without `--serial` to
see that.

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

kmscon replaces getty on a tty, something authenticates, and the login shell is Conch.
**Conch runs as the logged-in user, never as root.**

The chain is **kmscon → agetty → login → Conch**. kmscon's own default login program is
`/bin/login -p`, but the Debian package's `kmsconvt@.service` passes one explicitly:

```
ExecStart=kmscon --vt=%I --no-switchvt --login -- /sbin/agetty ... $TERM
```

and a command-line option beats `kmscon.conf`. agetty is visible from outside: it prints
`/etc/issue` before the prompt and `login(1)` does not, so `Cursix pts/0` above
`cursix login:` is agetty asking. To change the login program, override `ExecStart` with
a drop-in for `kmsconvt@.service` rather than setting `login=` in `kmscon.conf`.

Either way it is a real login, and autologin would be the deviation.

### The account

The image ships with **no account at all**. Baking one in means baking in its
password, so every machine from the image starts life with the same credentials —
published in a README, under a username nobody can guess.

`cursix-firstboot.service` asks for one instead, once, on the machine. It is
ordered `Before=systemd-user-sessions.service`, which every getty is ordered after,
so no login prompt can appear until the account exists. Naming the gettys
individually would not do: serial gettys are created at boot by a generator from
the kernel command line, so they have no fixed unit name to order against.

It writes to `/dev/console` rather than `/dev/tty1`, so the prompts appear wherever
the machine's console actually is. A headless or serial-only box would otherwise
show nothing — the case where being unable to log in hurts most.

The account gets `/usr/bin/conch` as its login shell and membership of `sudo`.
`passwd` handles the password, since it already does confirmation, strength policy
and retries. A stamp at `/var/lib/cursix/firstboot-done` stops it asking twice.

It is also why there is no privilege machinery beyond the stock kind — no sudoers
drop-in, no helper daemon. A registration that installs with `sudo apt-get` prompts for
a password in its terminal window, and the user types it, exactly as in any terminal.
Conch runs child processes on a real pty, so an interactive prompt works. The user needs
to be in the `sudo` group; anything installing per-user, such as `dotnet tool install -g`,
needs no privileges at all.

`polkitd` is installed, but as NetworkManager's requirement rather than a decision of its
own: without it nmtui can show connections and change none. Having it also means logind
authorises a local seat user to power the machine down directly, so Conch's Shut Down and
Restart no longer need the `sudo` hop they fall back to elsewhere.

Two consequences worth knowing:

- **Exiting Conch is a logout.** kmscon respawns the login prompt, which is correct
  rather than a dead console. `conch@.service`'s `Restart=always` exists for the case
  where Conch is an init-managed session instead of a login shell, and is not the path
  this image takes.
- **Physical access does not grant a session.** If that tradeoff is ever unwanted — a
  kiosk that boots to a usable screen with no interaction — autologin *as the same
  unprivileged user* gets it, and still keeps the shell out of root. That is a change
  to this recipe, not a different design.

## Building an image

Two stages. The rootfs builds unprivileged and QEMU boots the kernel straight out
of it, so the session model can be tested before anything deals with bootloaders
and partition tables.

```sh
# 1. the package (needs a Conch checkout)
./packaging/build-deb.sh --version 0.1.0 --conch-src ../Conch

# 2. the filesystem image
./scripts/build-rootfs.sh --conch-deb dist/conch_0.1.0_amd64.deb

# 3. boot it — finds the image from step 2 on its own
./scripts/boot-test.sh
```

A QEMU window opens and boots in a few seconds. On a fresh image the first thing
it asks for is an account; after that it is an ordinary login, and logging in
starts Conch.

`--serial` instead gives a headless boot with the messages on your terminal, which
is the only way to see anything that fails before kmscon takes the console.

### Where the image goes

The build needs about 3 GB and `dist/` is inside the repo, which on a laptop is
often the drive with no room left on it. `CURSIX_BUILD_DIR` moves both the build
output and where `boot-test.sh` looks, so it only has to be said once:

```sh
export CURSIX_BUILD_DIR=~/cursix          # or /mnt/h/temp/cursix, etc.
```

On WSL, prefer a path on the Linux filesystem over one under `/mnt`. Measured on
the same image: booting from ext4 reached the account prompt in about 19 seconds,
and from an NTFS drive over 9p in about 88. Copying an image across that boundary
is slower still, and does not stay sparse — an 8 GB image that occupies 904 MB on
ext4 becomes 8 GB of real bytes on the other side.

On Debian or Ubuntu, including WSL:

```sh
sudo apt-get install -y mmdebstrap genext2fs qemu-system-x86
sudo usermod -aG kvm "$USER"    # then restart the shell, or `wsl --shutdown`
```

`mmdebstrap` emits the ext4 image itself, so libguestfs is not needed — which
matters on a host with no kernel in `/boot`, such as WSL, where its appliance
cannot be built. Unprivileged builds need `/etc/subuid` and `/etc/subgid` entries
for your user, which Debian and Ubuntu set up by default.

Without `/dev/kvm` it still boots, slowly. `--serial` gives a headless boot whose
messages land on the terminal, which is the only way to see failures happening
before kmscon starts.

The first login is `conch` / `cursix`, expired, so it forces a password change.

### Layout

```
packaging/    Debian package (working)
image/        package selection
config/       kmscon config, branding, the in-chroot customize hook
scripts/      rootfs build and QEMU boot test
```

### What the recipe does

- Debian trixie via `mmdebstrap`, with `trixie-backports` added for what kmscon
  depends on.
- kmscon is [Cursix's fork](https://github.com/tomlm/kmscon), which draws the mouse
  pointer shapes Conch sets with OSC 22. Its "Cursix packages" workflow publishes
  kmscon and the libtsm 4.8 it needs as release `.deb`s built for trixie;
  `scripts/fetch-kmscon.sh` puts them in `dist/kmscon`, where `build-rootfs.sh`
  installs them and holds them. `--stock-kmscon` installs trixie-backports' kmscon
  instead.
- A small base: enough to boot, authenticate, get a network and draw a console.
  Applications are Conch's job, not the image's.
- Creates the `conch` user with `/usr/bin/conch` as its login shell and membership
  of `sudo`, password expired so first login must change it.
- Enables `kmsconvt@tty1` and disables `getty@tty1`. **getty keeps tty2–tty6**,
  which is the recovery path when Conch will not start.
- Generates a UTF-8 locale, because Conch draws with box-drawing characters and
  the app catalog assumes it.

## Open questions

- **Does any of it work.** Nothing here has been run. The first pass will be debugging
  the mmdebstrap hooks, not admiring the image.
- **Bootable disk.** `boot-test.sh` boots the kernel directly, which is fine for a VM
  and useless on hardware. A partitioned image with a bootloader is still to do.
- **Wifi firmware.** NetworkManager and `wpasupplicant` are installed, so nmtui's wifi
  picker works — but only on hardware whose driver needs no blob. `non-free-firmware` is
  not among the enabled components, so most laptop wifi will show an empty list.
- **Catalog.** Baked into the image, pinned to a revision, or fetched at runtime.
- **Rendering speed.** Drawing is sluggish under QEMU. Two causes were self-inflicted
  and are fixed — `hwaccel` was on, which kmscon warns slows rendering without capable
  hardware, and the boot test presented two GPUs so kmscon chose the emulated one.
  Whether anything remains after that, and whether it is kmscon or Conch's own redraw,
  is answered by comparing the login prompt with Conch: the prompt is kmscon alone.
- **Recovery.** What the machine does when the shell exits or crashes.

Settled:

- **Startup time.** An earlier note here claimed Conch took ~12 s to start on Linux
  against ~1–2 s on Windows. It does not. That measurement came from running Conch
  under `script` in WSL to capture its output, and the pty was the cost. Booted
  normally it starts promptly.

## License

MIT. See [LICENSE](LICENSE).
