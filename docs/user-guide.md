# User and operator guide

How the images in this repository are built, installed, operated and audited. For changing the repository see [contributing.md](contributing.md).

## 1. Overview and how bootc works here

The images are [bootc](https://containers.github.io/bootc/) images: an OCI container image is the operating system. A host runs the image directly, and updates replace the whole image transactionally.

| Command | Purpose |
|---|---|
| `sudo bootc status` | Show the booted, staged and rollback images |
| `sudo bootc switch <registry>/rocky10-bootc-<flavor>:<tag>` | Follow a different image or registry |
| `sudo bootc upgrade` | Pull and stage the newest image for the tracked reference, then reboot to apply |
| `sudo bootc rollback` | Boot the previous image on the next reboot |

Filesystem semantics:

- `/usr` is read-only and replaced atomically with each image. Binaries, kernel arguments (`/usr/lib/bootc/kargs.d/*.toml`), systemd units and tmpfiles live here.
- `/etc` is writable. Local changes are three-way merged with the new image's `/etc` on upgrade.
- `/var` is persistent state (logs, containers, user data) and is created once; upgrades never touch it. `/home` is a symlink to `/var/home`, so home directories live in `/var/home/<user>`.
- Inside a container image `/var` and `/boot` must stay empty. `common/scripts/finalize-image.sh` runs last in every flavor: it removes package-manager state, logs and regular files from `/var`, clears `/run` leftovers and `/boot`, and writes `tmpfiles.d` and `sysusers.d` snippets so directories and RPM-created accounts are recreated on a host. `bootc container lint --fatal-warnings` then enforces the result.

Security posture built into `base` (every flavor inherits it):

- FIPS 140-3: `fips=1` kernel argument (`common/kargs/01-fips.toml`), crypto policy `FIPS`, and an initramfs that carries the dracut `fips` module (`common/scripts/setup-fips.sh`).
- SELinux `enforcing`, policy `targeted` (`common/kargs/02-selinux.toml`, `/etc/selinux/config`). `%wheel` is mapped to `staff_u` and sudo elevates to `sysadm_r`.
- `fapolicyd` in default-deny with the RPM database as trust source. `/usr/libexec/fapolicyd-bootc-sync.sh` discards the trust database when the image's RPM database changes, so it is rebuilt after each upgrade.
- DISA RHEL 10 STIG (V1R3) applied with [stigctl](https://github.com/banglin82/stigctl) v0.2.0 at build time and available on every host (`/usr/share/stigctl`). See [stig-exceptions.md](stig-exceptions.md).
- SSSD, Kerberos and smartcard support (`authselect` with `with-smartcard with-faillock with-mkhomedir`), `auditd`, `chronyd`, `rsyslog`, `firewalld`, `sshd` with root login disabled.
- Elastic Agent FIPS ([elastic-agent.md](elastic-agent.md)), Smallstep Agent, and Tetragon as a Podman Quadlet. Tools are listed in [base-tools.md](base-tools.md).

## 2. Choosing a flavor

```
git.resf.org/sig_containers/rocky-bootc:10      upstream base (override with BASE_IMAGE)
  └── base
        ├── server
        ├── kiosk
        └── desktop
              ├── engineering
              └── desktop-nvidia
                    └── engineering-nvidia
```

| Flavor | Parent | Use case | Adds |
|---|---|---|---|
| `base` | upstream `rocky-bootc:10` | Common foundation, not normally deployed | Hardening, FIPS, SELinux, fapolicyd, STIG, identity stack, agents, CLI tools, rootless Podman |
| `server` | `base` | Headless servers | `jq`, `vim-enhanced`, `bind-utils`, `sysstat`; firewalld public zone with ssh only; default target `multi-user` |
| `kiosk` | `base` | Thin clients for web VDI | GDM, `gnome-kiosk`, Firefox with enterprise policy, single `vdi-kiosk` session ([images/kiosk/README.md](../images/kiosk/README.md)) |
| `desktop` | `base` | GNOME workstations | GDM, GNOME, smartcard login, dconf lockdowns, classification banner, `rocky-backgrounds` plus a custom default wallpaper, Podman Desktop, Smallstep Agent Desktop, `jq`, `yq`, `gh` |
| `desktop-nvidia` | `desktop` | Workstations with NVIDIA GPUs | Prebuilt NVIDIA kernel modules, userspace driver, FIPS initramfs, nouveau blacklisted ([nvidia.md](nvidia.md)) |
| `engineering` | `desktop` | Developers | VS Code, Python 3.12 with pip, gcc/g++/make/cmake, scoped `fapolicyd` rules |
| `engineering-nvidia` | `desktop-nvidia` | Developers with NVIDIA GPUs | The engineering layer on top of `desktop-nvidia` |

`engineering-nvidia` derives from `desktop-nvidia`, not from `engineering`, so the NVIDIA modules are compiled once and the driver layer is stored once. Remediation (`stigctl apply`) runs only in `base`, `desktop` and `kiosk`; every other flavor inherits it.

## 3. Repository structure

| Path | Contents |
|---|---|
| `images/<flavor>/` | `Containerfile` per flavor, optional `config/` overlay (`desktop`, `engineering`, `kiosk`) |
| `common/admin/` | Bootstrap account inputs: `authorized_keys.example` and a README ([common/admin/README.md](../common/admin/README.md)) |
| `common/certs/`, `common/gpg-keys/`, `common/repos/` | Drop-in organisation CAs, RPM GPG keys and `.repo` files (installed by `install-custom-trust.sh`) |
| `common/config/` | Overlay copied onto `/` in `base`: sshd, sudoers, sysctl, fapolicyd, krb5, sssd, containers policy, tmpfiles, sysusers, Quadlet units |
| `common/kargs/` | Kernel argument files for `/usr/lib/bootc/kargs.d/` (FIPS, SELinux, STIG hardening) |
| `common/nvidia/` | NVIDIA repository file, modprobe config and `20-nvidia.toml` kargs |
| `common/scripts/` | Build helpers run inside `RUN` steps (RPM builders, `apply-stig.sh`, `finalize-image.sh`, ...) |
| `common/stig/` | `profiles/`, `exceptions.yaml`, `baselines/` (accepted STIG findings), optional `source/` for the DISA XCCDF |
| `common/packages/baselines/` | Accepted RPM manifests per flavor |
| `disk-configs/` | bootc-image-builder blueprints (`server.toml`, `workstation.toml`, `kiosk.toml`) and installer ISO kickstarts (`iso-<flavor>.toml`) |
| `scripts/` | Host-side tools: `build.sh`, `lint.sh`, `scan-stig.sh`, `compare-stig.py`, `compare-packages.py`, `export-packages.sh`, `stigctl-to-summary.py`, `build-disk.sh`, `test-vm.sh` |
| `ci/` | Harness, GitHub Actions and GitLab pipelines, `sign-image.sh` |
| `docs/` | This documentation |

## 4. Building images

Prerequisites: rootless Podman, `make`, `python3`, `jq`, network access to `git.resf.org`, the Rocky mirrors and the upstream download sites. `bootc-image-builder` additionally needs rootful Podman (`sudo`).

```bash
make help
make all                      # every flavor in DAG order
make desktop                  # one flavor (parents are rebuilt first, cached when unchanged)
make lint                     # all flavors; make lint-<flavor> for one
CI_BUILD=1 make all           # CI optimisations, see below
```

Images are tagged `localhost/rocky10-bootc-<flavor>:latest`.

`scripts/build.sh` has two modes. Local builds keep layers for fast cached rebuilds. `CI_BUILD=1` is for small CI scratch disks and sets these defaults, each overridable:

| Variable | CI default | Local default | Effect |
|---|---|---|---|
| `BUILD_LAYERS` | `0` | `1` | `0` adds `--layers=false`: no intermediate or builder-stage layers |
| `SQUASH_BASE` | `1` | `0` | `--squash-all` for `base` (one clean layer) |
| `SQUASH_DERIVED` | `1` | `0` | `--squash` for the other flavors (only the flavor's own layers; parent layers stay shared) |
| `PRUNE_BUILDERS` | `1` | `0` | `podman image prune -f` after each build |

Key variables (all exported by the `Makefile`; defaults in `Makefile` lines 1-36):

| Variable | Default | Meaning |
|---|---|---|
| `REGISTRY`, `IMAGE_PREFIX`, `TAG` | `localhost`, `rocky10-bootc`, `latest` | Image reference: `<REGISTRY>/<IMAGE_PREFIX>-<flavor>:<TAG>` |
| `BASE_IMAGE` | `git.resf.org/sig_containers/rocky-bootc:10` | Upstream base |
| `PODMAN` | `podman` | Container engine binary |
| `ADMIN_SSH_KEY_FILE` | empty | Public key installed for `aiadmin` (build secret) |
| `ADMIN_PASSWORD_HASH` | empty | Crypt hash for `aiadmin`, or `lock` for no password login (build secret) |
| `KIOSK_VDI_URL`, `KIOSK_ALLOWED_DOMAINS` | `https://vdi.example.com`, empty | Kiosk homepage and optional Firefox allow-list |
| `NVIDIA_FLAVOR`, `NVIDIA_VERSION` | `open`, empty | `open` or `proprietary` driver; optional version pin (applies to `desktop-nvidia`) |
| `MOK_KEY_FILE`, `MOK_CERT_FILE` | empty | Secure Boot signing key and certificate for the NVIDIA modules |
| `STIGCTL_VERSION` | `0.2.0` | stigctl release |
| `ELASTIC_AGENT_VERSION` | `9.6.0` | Elastic Agent FIPS |
| `TETRAGON_IMAGE` | `quay.io/cilium/tetragon:v1.8.0` | Tetragon container image (point at an internal mirror if needed) |
| `PODMAN_DESKTOP_VERSION` | `1.31.0` | Podman Desktop (`desktop`) |
| `KUBECTL_MINOR` | `v1.38` | kubectl repository minor |
| `OPENBAO_VERSION`, `OPENTOFU_VERSION`, `FLUX_VERSION`, `KREW_VERSION`, `KUBELOGIN_VERSION`, `TALOSCTL_VERSION`, `OMNICTL_VERSION` | `2.7.4`, `1.13.12`, `2.10.2`, `0.5.0`, `1.36.5`, `1.14.8`, `1.15.1` | CLI tool versions in `base` |
| `SMALLSTEP_VERSION`, `SMALLSTEP_CHANNEL` | `0.73.1`, `edge` | Smallstep Agent (`base`) and Agent Desktop (`desktop`) |

Credentials are passed as Podman build secrets, never as build arguments:

```bash
make base ADMIN_SSH_KEY_FILE=~/.ssh/id_ed25519.pub
ADMIN_PASSWORD_HASH="$(openssl passwd -6)" make base
```

## 5. Disk images, installer ISOs and VM testing

Output goes to `output/<flavor>-<type>/`. `scripts/build-disk.sh` copies the image into rootful Podman storage (`sudo`) and runs bootc-image-builder (`BIB_IMAGE`). ISO builds use the Rocky 10 repositories `ISO_BASEOS_REPO` and `ISO_APPSTREAM_REPO`.

| Target | Result |
|---|---|
| `make iso-<flavor>` | Unattended Anaconda installer ISO using `disk-configs/iso-<flavor>.toml` (`desktop-nvidia` uses `iso-desktop.toml`, `engineering-nvidia` uses `iso-engineering.toml`): GPT, `/boot`, LVM on LUKS2 (`pbkdf2`), separate `/var`, `/var/log`, `/var/log/audit`, `/var/tmp`, `/var/home` with `nodev,nosuid,noexec` where the STIG requires it, `fips=1`, TPM2 auto-unlock when a TPM is present |
| `make raw-<flavor>` | Raw disk image for flashing, using `server.toml`, `kiosk.toml` or `workstation.toml` |
| `make disk-server`, `disk-workstation`, `disk-kiosk`, `disk-engineering`, `disk-desktop-nvidia`, `disk-engineering-nvidia` | Disk image of `DISK_TYPE=qcow2` (default), `raw` or `iso` |

Flavors available for `iso-` and `raw-`: `server`, `kiosk`, `desktop`, `desktop-nvidia`, `engineering`, `engineering-nvidia`.

LUKS2 passphrase of the ISO: the default bootstrap passphrase is `ChangeMe-Initial-LUKS!`. Override at build time with `LUKS_PASSPHRASE=<value>` or `LUKS_PASSPHRASE_FILE=<file>`, or use `LUKS_PASSPHRASE=prompt` so Anaconda asks (this also skips the unattended TPM2 enrolment).

```bash
make iso-desktop
LUKS_PASSPHRASE_FILE=~/.secrets/luks make iso-server
make raw-kiosk
make disk-workstation DISK_TYPE=raw
```

Local VM test of an installer ISO:

```bash
make vm-desktop                       # installs output/desktop-iso/bootiso/install.iso into a fresh VM
scripts/test-vm.sh desktop --reset --bg --no-viewer   # options are only available when calling the script
```

`scripts/test-vm.sh` starts KVM with UEFI (OVMF), a virtual TPM 2.0 (`swtpm`), a 120 GiB sparse qcow2, VNC and SSH forwarding. State lives in `output/vm-<flavor>/` (`disk.qcow2`, `OVMF_VARS.fd`, `tpm/`, `qemu.pid`). The first free VNC display (from `:0`) and SSH port (from 2222) are chosen automatically and printed. Disk is `bootindex=1`, ISO `bootindex=2`: a blank disk installs from the ISO and the installed disk boots afterwards. Options: `--reset` recreates the VM directory, `--no-viewer` does not open `remote-viewer`, `--bg` runs in the background. Environment overrides: `VM_MEM` (MiB), `VM_CPUS`, `VM_DISK_SIZE`, `VM_SSH_PORT`, `VM_VNC_DISPLAY`, `VM_ISO`, `VM_DIR`. Stop with `kill $(cat output/vm-<flavor>/qemu.pid)`.

## 6. Deploying and day-1 operations

### Bootstrap access

| Item | Value | Action |
|---|---|---|
| Login | `aiadmin` (groups `wheel`, `tss`) | Root is locked and SSH root login is disabled |
| Password | `Pa$$word123456` (SHA-512, password aging 1/60/7 days) | Rotate at once: `sudo passwd aiadmin`. Plain `passwd` fails on day 1 because of the 1-day minimum age; `sudo passwd aiadmin` bypasses it |
| LUKS2 (ISO installs) | `ChangeMe-Initial-LUKS!` in keyslot 0 | `sudo cryptsetup luksChangeKey /dev/<luks-partition>` |
| TPM2 | Enrolled at install (`systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=0+7`, `crypttab` option `tpm2-device=auto`) | Re-enrol after firmware or Secure Boot changes; keep the passphrase (or `systemd-cryptenroll --recovery-key`) as recovery; clevis is also present in the initramfs |

Use `ADMIN_SSH_KEY_FILE`, `ADMIN_PASSWORD_HASH` (or `lock`) at build time to avoid the default password ([common/admin/README.md](../common/admin/README.md)). The home directory `/var/home/aiadmin` is created at first boot by `tmpfiles.d` and seeded from `/etc/skel`.

### Following an image registry

```bash
sudo bootc switch registry.example.com/platform/rocky10-bootc-desktop:<tag>
sudo bootc upgrade && sudo systemctl reboot
sudo bootc rollback
```

The images ship `/etc/containers/policy.json` accepting any image so local builds work. For production enforce signatures with `sigstoreSigned` for your registry; the cosign workflow and a policy example are in [signing-and-cicd.md](signing-and-cicd.md). Sign with `make sign-<flavor>` (`ci/sign-image.sh`).

### Identity and agents

- Directory enrolment: `sudo realm join <domain>` (Active Directory or FreeIPA through `realmd`; `sssd-ad`, `sssd-ipa`, `adcli` and `oddjob-mkhomedir` are installed). Template for smartcard settings: `/etc/sssd/conf.d/10-smartcard.conf.example`.
- Smartcard-only login is not forced so `aiadmin` can log in first. After enrolment: `sudo authselect enable-feature with-smartcard-required`.
- Elastic Agent: starts once `/etc/elastic-agent/fleet.yml` exists; enrol with `sudo elastic-agent enroll --url=... --enrollment-token=...` ([elastic-agent.md](elastic-agent.md)).
- Smallstep Agent: `step-agent.service` starts once `/etc/step-agent/agent.yaml` exists; the PKCS#11 socket is enabled. `aiadmin` is in `tss` and the `staff_tpm` SELinux module (installed by `common/scripts/setup-admin-user.sh`) allows the confined `staff_t` domain read/write on `/dev/tpmrm0`. Other users need `tss` membership and the same SELinux allowance.
- Tetragon runs as the Quadlet `/usr/share/containers/systemd/tetragon.container` (generated `tetragon.service`). Put TracingPolicies in `/etc/tetragon/tetragon.tp.d/`; `sudo tetra getevents -o compact` works through a wrapper around `podman exec`. The first start pulls the image.
- USBGuard is installed but not enabled (V-280963): generate a policy on the target hardware (`usbguard generate-policy`) before enabling `usbguard.service`.
- Kubernetes, secrets and infrastructure CLIs (`kubectl` with krew and `oidc-login`, `flux`, `bao`, `tofu`, `talosctl`, `omnictl`) are in [base-tools.md](base-tools.md).

### Desktop and engineering

- GNOME classification banner: extension `classification-banner@gnome-shell-extensions.gcampax.github.com`, configured and locked in `/etc/dconf/db/local.d/20-classification-banner`; change in `images/desktop/config/etc/dconf/db/local.d/` and rebuild.
- Wallpaper: `rocky-backgrounds` is installed and the organisation default `/usr/share/backgrounds/custom/default.svg` is set in `25-custom-background`. It is not locked, so users can change it in Settings.
- Dotfiles: new users get `/etc/skel`; `aiadmin` is seeded by `10-admin-home.conf`.
- Environment modules: `module avail`, `module load <name>`; add modulefiles under `/etc/modulefiles` (per host) or `/usr/share/modulefiles` (in an image).
- Containers: rootless Podman works out of the box (user namespaces enabled by `99-rootless-podman.conf`, netavark with pasta, `podman.socket` enabled for every user). Podman Desktop is in the `desktop` family.
- `fapolicyd` trusts RPM-owned files. Scripts and binaries in home directories are denied, except Python 3.12 sources and extensions and the VS Code binary in the engineering flavors (`/etc/fapolicyd/rules.d/30-engineering.rules`). Add trust with `sudo fapolicyd-cli --file add <path> --trust-file <name> && sudo fapolicyd-cli --update`.

## 7. Compliance scanning, change gating and CI/CD

Image validation (offline, from the built image):

```bash
make lint                # bootc container lint plus FIPS, SELinux, fapolicyd, SSH, identity and tool checks
make scan                # stigctl scan of every flavor; make scan-<flavor> for one
```

Artifacts in `reports/` (`REPORTS_DIR` to change):

| File | Content |
|---|---|
| `<flavor>-stigctl.json` | Raw stigctl results |
| `<flavor>-junit.xml` | JUnit XML, one test case per rule |
| `<flavor>-summary.json` | Counts and failing V-IDs |
| `<flavor>-packages.json` | RPM manifest |
| `<flavor>.cklb` | DISA STIG Viewer 3 checklist, only when the XCCDF is available |

Flavors are scanned with the offline profiles: `base`, `server` with `bootc-base`; `kiosk` with `bootc-kiosk`; the four workstation flavors with `bootc-desktop`. Set `STIG_XCCDF_FILE=<path>` or place the DISA XCCDF at `common/stig/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml` to produce `.cklb` files. `STIG_MAX_FAILS=<n>` or `STIG_STRICT=1` makes the scan exit 2 above the threshold after all files are written.

A container cannot evaluate kernel, boot loader, partition, service and SELinux runtime state, so the offline profiles waive those checks (see [stig-exceptions.md](stig-exceptions.md)). Verify them on a booted host:

```bash
sudo stigctl --content-root /usr/share/stigctl scan rhel10:v1r3 \
    --profile bootc-host-desktop --format cklb -o host.cklb     # or bootc-host-server, bootc-host-kiosk
```

Baseline comparison and approval:

| Target | Compares | Exit |
|---|---|---|
| `make compare-stig` | `reports/` against `common/stig/baselines/` | 3 on new findings |
| `make compare-packages` | `reports/*-packages.json` against `common/packages/baselines/` | 3 on added, removed or changed packages |
| `make compare-changes` | both, always printing both diffs | 3 if either needs approval |
| `make update-baselines` | writes new STIG and package baselines from `reports/` | |

Results are in `reports/stig-diff.{json,md,env}` and `reports/pkg-diff.{json,md,env}`. `ci/harness-pipeline.yaml` runs on a self-hosted Kubernetes cluster (`KubernetesDirect`) with `CI_BUILD=1`: stage 1 builds, lints, scans, compares, exports reports and pushes unsigned candidates; stage 2 is a Harness approval that runs only when new STIG findings or package changes exist; stage 3 signs the pushed digests with cosign and promotes the approved baselines. Hosts enforcing `sigstoreSigned` therefore cannot pull anything that skipped the gate. Details: [signing-and-cicd.md](signing-and-cicd.md).

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Permission denied` running a script or binary in a home directory or `/tmp` | `fapolicyd` default-deny; only RPM-owned files and rule-scoped paths are trusted | Package it as an RPM, add trust (`fapolicyd-cli --file add`, then `--update`), or add a scoped rule in `/etc/fapolicyd/rules.d/`; check with `sudo journalctl -u fapolicyd` and `fagenrules --check` |
| `passwd` says you must wait longer to change your password | Minimum password age of 1 day (STIG) | `sudo passwd aiadmin` |
| `bootc container lint` fails with `/var` or `/run` content, `/boot` not empty, or missing tmpfiles/sysusers | A build step left files behind | Run `finalize-image.sh <flavor>` as the last step; remove the leftover in the step that created it |
| A service or application fails and `ausearch -m avc` shows denials | SELinux enforcing, confined user or domain lacks a rule | `sudo ausearch -m avc -ts recent`, then fix the label (`restorecon`, `semanage fcontext`) or ship a small policy module; do not disable SELinux |
| A kernel argument does not apply | Missing or invalid file in `/usr/lib/bootc/kargs.d/`, or the host has not rebooted into the new deployment | Check `cat /proc/cmdline`, the TOML syntax (`kargs = [...]`) and `sudo bootc status` |
| Login or sudo fails after install | Wrong password, locked account | Console login as `aiadmin` with the bootstrap password; reinstall with a different `ADMIN_PASSWORD_HASH` if needed |
| LUKS prompt appears despite TPM2 | TPM absent, PCR 0+7 changed (firmware or Secure Boot state), or installed with `LUKS_PASSPHRASE=prompt` | Enter the passphrase, then `systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=0+7 /dev/<luks-partition>` |
| Podman builds in Kubernetes CI use huge amounts of disk or are very slow | Podman fell back to the `vfs` storage driver (no overlay support in the pod) | Run the build container privileged on a node with overlay support and an `emptyDir` or PVC at `/var/lib/containers`, build with `CI_BUILD=1`, and check `podman info --format '{{.Store.GraphDriverName}}'` prints `overlay` (see [signing-and-cicd.md](signing-and-cicd.md)) |
| `make compare-changes` exits 3 | New STIG findings or package changes | Read `reports/stig-diff.md` and `reports/pkg-diff.md`; fix the cause or update baselines after review |
| `make iso-<flavor>` fails to start | Rootful Podman not available (`sudo`), or not enough space in rootful storage | Ensure `sudo podman` works and `/var/lib/containers` has room for the image |
