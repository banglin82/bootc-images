# Architecture

## OCI layering

```
rocky-bootc:10 -> base -> server
                     ├-> kiosk
                     └-> desktop -> engineering
                            └-> desktop-nvidia -> engineering-nvidia
```

Each flavor `FROM`s its parent, so shared layers (hardening, STIG, identity stack) are
built and stored once. A `bootc upgrade` only downloads layers that changed: a patched
`base` changes the lower layers of all flavors, while an update to VS Code only touches the
top layers of `engineering`. Putting `server` beside `desktop` (not above it) keeps the
headless image free of GNOME and its attack surface.

Within each Containerfile steps are ordered least- to most-frequently changing
(trust material, packages, configuration, FIPS, accounts, STIG, cleanup) to maximise layer
cache reuse. The repo root is the build context; build scripts, certificates, keys and
config are bind-mounted (`RUN --mount=type=bind,...,ro`) so they are not stored in layers.
Credentials use `--mount=type=secret`.

`finalize-image.sh` ends every flavor: it removes dnf state, logs and other regular files from
`/var`, clears RPM-created `/run` entries and writes a `tmpfiles.d` snippet that recreates the
`/var` directories shipped by packages. This is what lets `bootc container lint --fatal-warnings`
pass for images built with `dnf` instead of `rpm-ostree`.

`kiosk` also branches from `base` rather than `desktop`: a thin client needs only GDM, `gnome-kiosk` and
Firefox, so it avoids the desktop application set (Nautilus, terminal, control center) and its attack surface and size.
Its single session is a systemd-user `gnome-session` definition (`vdi-kiosk`) that executes only RPM-owned binaries, which
keeps it compatible with the fapolicyd default-deny policy. See `images/kiosk/README.md`.

`desktop-nvidia` uses a two-stage build: a `kmod-builder` stage compiles the NVIDIA modules with DKMS and
produces an RPM, and the final image only installs that RPM plus the userspace, so it carries no compilers or kernel headers beyond
its parent. `engineering-nvidia` inherits from `desktop-nvidia` and only adds the shared engineering layer (`common/scripts/install-engineering.sh`), so the driver layer exists once and nothing is compiled twice. See `docs/nvidia.md`.

Tetragon runs as a Podman Quadlet (`/usr/share/containers/systemd`), not as a host binary, so no eBPF agent binaries live in the image.
Smallstep Agent/Desktop RPMs are fetched and signature-verified in the builder stages (`fetch-smallstep-rpm.sh`); enrolment config lives in `/etc/step-agent/agent.yaml`.
The desktop's dconf profiles read `local`, `site` and `distro` databases; the GNOME classification banner extension is configured in `images/desktop/config/etc/dconf/db/local.d/20-classification-banner`.
The desktop installs `rocky-backgrounds` and sets an unlocked (user-changeable) default wallpaper from `images/desktop/config/usr/share/backgrounds/custom/` via `25-custom-background`.
The base/desktop package split (which tools live where) is described in `docs/base-tools.md`.

`base` also builds `elastic-agent-fips` in a throwaway `elastic-builder` stage and installs it as an RPM under `/usr/libexec`,
keeping build artifacts and `/var` content out of the image. See `docs/elastic-agent.md`.

## `/usr`, `/etc`, `/var`

- `/usr` is read-only at runtime and replaced atomically by each image. Anything that must
  be identical on every host (binaries, systemd drop-ins in `/usr/lib/systemd`, kargs, tmpfiles) lives here.
- `/etc` is writable; local changes are three-way merged with the image's `/etc` on upgrade.
  Defaults in this repo (sshd, sudoers, sysctl, fapolicyd rules, SSH keys for `aiadmin`) are shipped in `/etc`.
- `/var` is persistent machine state, initialised once and never touched by upgrades. The image
  must not ship content there; directories are recreated by `tmpfiles.d` (hence `/var/home/aiadmin`).
- Kernel arguments come from `/usr/lib/bootc/kargs.d/*.toml` (FIPS, SELinux, audit, hardening).
- FIPS: the crypto policy is set to `FIPS`, the initramfs carries the dracut `fips` module
  (`setup-fips.sh` regenerates it if missing) and `fips=1` is a karg.
- fapolicyd: its trust database lives in `/var/lib/fapolicyd`; `fapolicyd-bootc-sync.sh` discards it
  whenever the image's RPM database changed so it is rebuilt after each upgrade.

## Custom CA / GPG / repository workflow

Drop files into `common/certs`, `common/gpg-keys`, `common/repos` and rebuild `base`; see
`install-custom-trust.sh`. Repos with `gpgcheck=0` fail the build.

## Adding a flavor

1. Create `images/<name>/Containerfile` with `ARG BASE_IMAGE=localhost/rocky10-bootc-<parent>:latest` and `FROM ${BASE_IMAGE}`.
2. Install packages, overlay config with `common/scripts/install-config.sh`, optionally run
   `apply-stig.sh <bootc-host-profile>` (profiles in `common/stig/profiles/`, exceptions in `common/stig/exceptions.yaml`).
3. End with `finalize-image.sh <name>` and `bootc container lint --fatal-warnings`.
4. Add the flavor to `FLAVORS`/targets in the `Makefile`, to `scripts/build.sh`, `scripts/lint.sh`, `scripts/scan-stig.sh` and to the CI loops.
