# Conchix

Pronounced *conk-ix*.

A minimal Debian distribution that boots straight to [kmscon](https://www.freedesktop.org/wiki/Software/kmscon/)
with [Conch](https://github.com/tomlm/Conch) as the windowing shell. No X, no Wayland,
no desktop environment — the console *is* the desktop, and terminal applications are
the apps.

## Status

Early. Nothing boots yet. This repo is the image recipe; the shell itself lives in
[tomlm/Conch](https://github.com/tomlm/Conch) and is already working.

## How this repo relates to Conch

The boundary between the two is a package, not a source tree.

| | Conch | Conchix |
|---|---|---|
| Builds | the shell (`dotnet`) | the image (`mmdebstrap` / `live-build`) |
| Ships | `conch` .deb + `conch.service` (disabled) | bootable image |
| Owns | how Conch runs | distro policy: kmscon config, fonts, keymap, autologin, branding |

Conch packages itself and ships its own systemd unit, disabled by default, the way any
Debian package would. Conchix installs that package, enables the unit, and decides
everything about the machine around it.

Keeping the split means Conch stays usable on its own — it runs on any Linux, and on
Windows via WSL — instead of becoming distro-internal plumbing.

## Planned layout

```
image/        image recipe and package selection
config/       kmscon, getty autologin, os-release, issue, motd
scripts/      build and QEMU boot-test entry points
docs/         design notes
```

## Building Conch into the image

Two paths, one recipe:

- **Release** — install the published `conch` .deb from an apt source. This is how a
  real image is built.
- **Development** — stage a locally published Conch tree into `payload/` and have the
  build copy it into the rootfs. Round-tripping a .deb for every shell change during
  bring-up is too slow to live with.

## Open questions

- Privilege model for package installs from inside the shell. Conch's registrations
  install with `sudo apt-get`; the appliance needs polkit, a narrow sudoers rule, or a
  privileged helper. Unresolved.
- Whether the app catalog is baked into the image, pinned to a revision, or fetched.
- Recovery: what the machine does when the shell dies or is exited.

## License

MIT. See [LICENSE](LICENSE).
